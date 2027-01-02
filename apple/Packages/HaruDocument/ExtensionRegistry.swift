import Foundation

/// Composable V3 extension architecture separated into 4 distinct surfaces
/// (schema, behavior/input rules, presentation/decorations, codecs — V3 Sections 38–42).
///
/// Extensions never bypass schema validation, never mutate native storage directly,
/// and never trigger during active IME composition.

public struct InputRuleMatch: Equatable, Sendable {
    public let ruleID: String
    public let matchedRange: NSRange
    public let commandName: String
    public let payload: String

    public init(ruleID: String, matchedRange: NSRange, commandName: String, payload: String = "") {
        self.ruleID = ruleID
        self.matchedRange = matchedRange
        self.commandName = commandName
        self.payload = payload
    }
}

public struct InputRule: Sendable {
    public let id: String
    public let priority: Int
    public let matcher: @Sendable (_ lineText: String, _ caretUTF16: Int) -> InputRuleMatch?

    public init(
        id: String,
        priority: Int = 0,
        matcher: @escaping @Sendable (_ lineText: String, _ caretUTF16: Int) -> InputRuleMatch?
    ) {
        self.id = id
        self.priority = priority
        self.matcher = matcher
    }
}

public enum DecorationKind: String, Equatable, Sendable {
    case searchMatch
    case activeSearchMatch
    case codeHighlight
    case diagnostic
    case foldedIndicator
}

public struct EditorDecoration: Equatable, Sendable {
    public let id: String
    public let nodeID: String
    public let utf16Range: NSRange
    public let kind: DecorationKind
    public let label: String?

    public init(
        id: String,
        nodeID: String,
        utf16Range: NSRange,
        kind: DecorationKind,
        label: String? = nil
    ) {
        self.id = id
        self.nodeID = nodeID
        self.utf16Range = utf16Range
        self.kind = kind
        self.label = label
    }
}

public struct DecorationProvider: Sendable {
    public let id: String
    public let priority: Int
    public let provide: @Sendable (_ nodeID: String, _ text: String) -> [EditorDecoration]

    public init(
        id: String,
        priority: Int = 0,
        provide: @escaping @Sendable (_ nodeID: String, _ text: String) -> [EditorDecoration]
    ) {
        self.id = id
        self.priority = priority
        self.provide = provide
    }
}

public struct ExtensionRegistry: Sendable {
    private struct Registration: Sendable {
        let id: String
        let rules: [InputRule]
        let providers: [DecorationProvider]
    }

    private var registrations: [Registration] = []
    public private(set) var inputRules: [InputRule] = []
    public private(set) var decorationProviders: [DecorationProvider] = []
    public var registeredExtensions: [String] { registrations.map(\.id) }

    public init() {}

    /// Returns false without changing the registry if the extension ID is already in use.
    @discardableResult
    public mutating func register(
        extensionID: String,
        inputRules: [InputRule] = [],
        decorationProviders: [DecorationProvider] = []
    ) -> Bool {
        guard !registrations.contains(where: { $0.id == extensionID }) else { return false }
        let index = registrations.firstIndex { $0.id > extensionID } ?? registrations.endIndex
        registrations.insert(Registration(id: extensionID, rules: inputRules, providers: decorationProviders), at: index)

        // Stable priority sorting preserves extension ID order, then declaration order for ties.
        self.inputRules = registrations.flatMap(\.rules).sorted { $0.priority > $1.priority }
        self.decorationProviders = registrations.flatMap(\.providers).sorted { $0.priority > $1.priority }
        return true
    }

    /// Evaluates input rules in deterministic priority order.
    /// Automatically suppressed when `composition.isComposing == true` (V3 Section 17.1).
    public func matchInputRule(
        lineText: String,
        caretUTF16: Int,
        composition: CompositionCoordinator
    ) -> InputRuleMatch? {
        guard composition.shouldTriggerInputRules, !inputRules.isEmpty else { return nil }
        for rule in inputRules {
            if let match = rule.matcher(lineText, caretUTF16) {
                return match
            }
        }
        return nil
    }

    /// Computes non-semantic decorations for a single node (never mutates document state).
    public func decorations(forNodeID nodeID: String, text: String) -> [EditorDecoration] {
        guard !decorationProviders.isEmpty else { return [] }
        var result: [EditorDecoration] = []
        for provider in decorationProviders {
            result.append(contentsOf: provider.provide(nodeID, text))
        }
        return result
    }

    /// Default Haru writing extensions: Markdown heading (`# `..`###### `),
    /// code fence and horizontal divider (`---`).
    public static func haruDefaults() -> ExtensionRegistry {
        var reg = ExtensionRegistry()
        reg.register(
            extensionID: "haru.markdown.inputRules",
            inputRules: [
                InputRule(id: "heading", priority: 100) { line, caret in
                    guard caret == line.utf16.count else { return nil }
                    for level in (1...6).reversed() {
                        let prefix = String(repeating: "#", count: level) + " "
                        if line == prefix {
                            return InputRuleMatch(
                                ruleID: "heading",
                                matchedRange: NSRange(location: 0, length: prefix.utf16.count),
                                commandName: "setHeading",
                                payload: "\(level)"
                            )
                        }
                    }
                    return nil
                },
                InputRule(id: "divider", priority: 90) { line, caret in
                    guard caret == line.utf16.count, line == "---" else { return nil }
                    return InputRuleMatch(
                        ruleID: "divider",
                        matchedRange: NSRange(location: 0, length: 3),
                        commandName: "insertDivider"
                    )
                },
                InputRule(id: "codeFence", priority: 80) { line, caret in
                    guard caret == line.utf16.count, line.hasPrefix("```") else { return nil }
                    let lang = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    return InputRuleMatch(
                        ruleID: "codeFence",
                        matchedRange: NSRange(location: 0, length: line.utf16.count),
                        commandName: "insertCodeBlock",
                        payload: lang
                    )
                },
            ]
        )
        return reg
    }
}
