// Abstract:
// Non-activating, IME-style floating panel for the polish preview.
// Anchors above (or below, when no room) the user's text selection
// using AX-derived screen rects, with sensible fallbacks.
//
// Visuals: the panel itself is a fully transparent borderless shell.
// All material / shadow / corner-radius lives in the SwiftUI content
// layer via `.glassEffect` (Liquid Glass on macOS 26+), matching the
// pattern used by Jot's HUDWindow.
//
// Sizing: the panel resizes to whatever the SwiftUI view reports as
// its fitting size. Short polished text → narrow card. Long text →
// caps at the SwiftUI view's maxWidth and wraps to multiple lines.

import AppKit
import SwiftUI

/// NSPanel subclass matching Jot's HUDWindow recipe — borderless +
/// fullSizeContentView + floating-panel + transparent — which is the
/// shape `.glassEffect` actually renders into. We additionally prevent
/// the panel from ever becoming key so fn+space doesn't yank the user
/// out of a fullscreen app's space.
private final class PolishPreviewWindow: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        // becomesKeyOnlyIfNeeded = true means the panel doesn't grab key
        // status when ordered front; it only becomes key when a control
        // inside it needs focus (e.g., user clicks the text to select).
        // That gives us text selection + Cmd+C without the panel stealing
        // focus on appearance.
        becomesKeyOnlyIfNeeded = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = false
        hasShadow = false
        backgroundColor = .clear
        isOpaque = false
    }

    // Allow becoming key so SwiftUI's .textSelection works (user can
    // drag-select polished text and Cmd+C). Combined with
    // becomesKeyOnlyIfNeeded = true above, the panel only takes key
    // status on explicit user interaction, not on appearance.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PolishPreviewPanel {
    static let shared = PolishPreviewPanel()

    let model = PolishPreviewViewModel()

    private var panel: NSPanel?
    private let fade = PanelFade()
    private var hostingView: NSHostingView<PolishPreviewView>?

    /// AX rect from the most recent show; cached so a state transition
    /// (loading → content) can re-anchor without another AX query.
    private var lastAnchorAXRect: CGRect?

    /// Width budget passed to the hosting view during measurement. The
    /// SwiftUI view enforces its own maxWidth internally, but we need a
    /// generous outer bound so its `frame(maxWidth:)` activates.
    private let measurementWidth: CGFloat = 600
    /// Gap between the card and the selection rect.
    private let selectionGap: CGFloat = 8

    // MARK: - Public API

    func showLoading(anchorAXRect: CGRect?) {
        let panel = self.panel ?? makePanel()
        lastAnchorAXRect = anchorAXRect
        model.state = .loading
        layOut(panel, animate: false)
        if !panel.isVisible || panel.alphaValue < 0.99 || fade.hiding {
            fade.show(panel, duration: 0.18)
        }
    }

    func showContent(_ text: String, original: String, footnote: String, anchorAXRect: CGRect?) {
        guard let panel else { return }
        if let r = anchorAXRect { lastAnchorAXRect = r }
        model.state = .content(text, original: original, footnote: footnote)
        // Measure once SwiftUI has applied the new state.
        DispatchQueue.main.async { [weak self] in
            self?.layOut(panel, animate: true)
        }
    }

    func dismiss() {
        guard let panel else { return }
        fade.hide(panel, duration: 0.16)
    }

    // MARK: - Panel

    private func makePanel() -> NSPanel {
        let panel = PolishPreviewWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 48))
        let host = NSHostingView(rootView: PolishPreviewView(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 48)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        self.panel = panel
        hostingView = host
        return panel
    }

    /// Size the card to what the SwiftUI view wants (the host is widened
    /// first so its `frame(maxWidth:)` engages) and put it just above the
    /// selection — below it when there's no room above — or in the middle
    /// of the screen without one; always 8 pt inside the screen.
    private func layOut(_ panel: NSPanel, animate: Bool) {
        var size = NSSize(width: 200, height: 48)
        if let host = hostingView {
            host.frame = NSRect(x: 0, y: 0, width: measurementWidth, height: 10_000)
            host.layoutSubtreeIfNeeded()
            let fitting = host.fittingSize
            size = NSSize(width: ceil(fitting.width), height: ceil(fitting.height))
        }
        let screenFrame = (NSScreen.underMouse ?? NSScreen()).frame
        var x = screenFrame.midX - size.width / 2
        var y = screenFrame.midY - size.height / 2
        if let axRect = lastAnchorAXRect, !axRect.isEmpty, let primary = NSScreen.screens.first {
            // AX rects are top-left based on the primary screen.
            let selection = NSRect(x: axRect.origin.x, y: primary.frame.height - axRect.maxY,
                                   width: axRect.width, height: axRect.height)
            x = selection.midX - size.width / 2
            let above = selection.maxY + selectionGap
            y = above + size.height > screenFrame.maxY - 4 ? selection.minY - selectionGap - size.height : above
        }
        let inset: CGFloat = 8
        x = max(screenFrame.minX + inset, min(x, screenFrame.maxX - size.width - inset))
        y = max(screenFrame.minY + inset, min(y, screenFrame.maxY - size.height - inset))
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true, animate: animate)
    }
}
