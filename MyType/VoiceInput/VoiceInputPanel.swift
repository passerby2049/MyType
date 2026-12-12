// Abstract:
// Non-activating floating NSPanel that hosts the voice input capsule.
// Stays on top of all windows without stealing focus from the target app.

import AppKit
import SwiftUI

// MARK: - NSPanel Wrapper

@MainActor
final class VoiceInputPanel {
    /// The transparent host around the 36pt capsule: room for the drop
    /// shadow and, while processing, the cancel button to its left.
    static let contentSize = CGSize(width: 240, height: 80)

    private var panel: NSPanel?
    private weak var manager: VoiceInputManager?
    private let fade = PanelFade()

    init(manager: VoiceInputManager) {
        self.manager = manager
    }

    func showPanel() {
        if panel == nil {
            createPanel()
        }

        guard let panel else { return }

        // Position the capsule near the bottom of whichever screen the
        // user is currently working on (the one containing the mouse),
        // not just NSScreen.main — matters in multi-monitor setups.
        // Hugs the dock the way Typeless does (~12pt clearance) so it
        // doesn't float in the middle of the screen.
        guard let screen = NSScreen.underMouse else { return }
        let screenFrame = screen.visibleFrame
        let panelWidth = Self.contentSize.width
        let panelHeight = Self.contentSize.height
        let x = screenFrame.midX - panelWidth / 2
        // visibleFrame already excludes the dock; add a small clearance
        // so the capsule sits just above it instead of touching.
        let bottomClearance: CGFloat = 12
        // The inner SwiftUI capsule (36pt high) isn't flush with the
        // panel's bottom edge — there's drop-shadow padding above and
        // below. Subtract half the panel padding so the visible pill
        // ends up at the requested clearance.
        let capsuleHeight: CGFloat = 36
        let y = screenFrame.minY + bottomClearance - (panelHeight - capsuleHeight) / 2

        panel.setFrame(
            NSRect(x: x, y: y, width: panelWidth, height: panelHeight),
            display: true
        )

        fade.show(panel, duration: 0.2)
    }

    func hidePanel() {
        guard let panel else { return }
        fade.hide(panel, duration: 0.25)
    }

    private func createPanel() {
        guard let manager else { return }

        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.contentSize),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )

        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // Let AppKit draw the drop shadow based on the alpha mask of the
        // content (non-transparent pixels only). This gives a shadow that
        // tightly hugs the pill, with no rectangular clipping artifacts
        // — the same technique the Dictionary popup and notification
        // banners use.
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false

        // Belt & braces: ensure the panel's own contentView doesn't
        // render any background of its own. Without this, the system
        // may paint a faint light rectangle behind the SwiftUI pill.
        if let contentView = panel.contentView {
            contentView.wantsLayer = true
            contentView.layer?.backgroundColor = NSColor.clear.cgColor
        }

        let hostingView = NSHostingView(
            rootView: VoiceInputOverlayView(manager: manager)
        )
        hostingView.frame = panel.contentView?.bounds ?? .zero
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView?.addSubview(hostingView)

        self.panel = panel
    }
}

/// Fades a panel in from transparent, and out and away. A fade-out orders
/// the panel out only if no fade-in came after it: a show during the
/// fade-out cuts it short, and its completion runs right after the show has
/// set the alpha to 0, so checking alphaValue there can't tell it apart from
/// a real hide (the pill vanished on a re-record within ~1 s).
@MainActor
final class PanelFade {
    private var generation = 0
    /// A fade-out is under way (the alpha may not have moved yet).
    private(set) var hiding = false

    func show(_ panel: NSPanel, duration: TimeInterval) {
        generation += 1
        hiding = false
        panel.animations = [:]
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = duration
            panel.animator().alphaValue = 1
        }
    }

    func hide(_ panel: NSPanel, duration: TimeInterval) {
        generation += 1
        hiding = true
        let generation = generation
        panel.animations = [:]
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak panel] in
            MainActor.assumeIsolated {
                guard let self, self.generation == generation else { return }
                self.hiding = false
                panel?.orderOut(nil)
            }
        })
    }
}

extension NSScreen {
    /// The screen the user is working on: the one with the pointer, else the
    /// main one; nil only with no screen attached.
    static var underMouse: NSScreen? {
        let mouse = NSEvent.mouseLocation
        return screens.first { $0.frame.contains(mouse) } ?? main ?? screens.first
    }
}
