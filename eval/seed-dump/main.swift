// seed-dump <language> — prints the polish system prompt MyType's warm Claude Code session runs with (MODE=strict|light|medium).
// Build: swiftc -O -o seed-dump main.swift stubs.swift ../../MyType/VoiceInput/LLMRewriter+Prompt.swift ../../MyType/VoiceInput/VoiceInputTypes.swift
import Foundation
let a = CommandLine.arguments
print(LLMRewriter.buildSystemPrompt(language: VoiceInputLanguage(rawValue: a.count > 1 ? a[1] : "") ?? .auto))
