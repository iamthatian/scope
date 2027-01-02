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
    typealias MarkdownInputCodec = @Sendable (String, [UInt64]) -> RichDocument.Imported?
    typealias PasteCodec = @Sendable (String, [DocumentEmbed]) -> RichDocument
    typealias ExportCodec = @Sendable (Data) -> FragmentRepresentations?
    static let standardExport: ExportCodec = { FragmentRepresentations.export($0) }
    public enum Preview: String, CaseIterable, Sendable {
        case math, diagram, image, media, entity
        #if os(macOS)
        case table
        #endif
    }
    enum CodeRenderer: Sendable { case treeSitter }

    private struct Registration: Sendable {
        let id: String
        let rules: [InputRule]
        let providers: [DecorationProvider]
        let markdownInput: MarkdownInputCodec?
        let paste: PasteCodec?
        let export: ExportCodec?
        let previews: Set<Preview>
        let codeRenderer: CodeRenderer?
        let priority: Int
    }

    private var registrations: [Registration] = []
    public private(set) var inputRules: [InputRule] = []
    public private(set) var decorationProviders: [DecorationProvider] = []
    public var registeredExtensions: [String] { registrations.map(\.id) }

    private(set) var markdownInput: MarkdownInputCodec?
    private(set) var paste: PasteCodec?
    // Export remains available in read-only and reduced-feature hosts.
    private(set) var export: ExportCodec = Self.standardExport
    private(set) var previews = Set<Preview>()
    private(set) var codeRenderer: CodeRenderer?

    public init() {}

    /// Returns false without changing the registry if the extension ID is already in use.
    @discardableResult
    public mutating func register(
        extensionID: String,
        inputRules: [InputRule] = [],
        decorationProviders: [DecorationProvider] = []
    ) -> Bool {
        register(extensionID: extensionID, priority: 0, inputRules: inputRules,
                 decorationProviders: decorationProviders)
    }

    @discardableResult
    mutating func register(
        extensionID: String, priority: Int,
        inputRules: [InputRule] = [], decorationProviders: [DecorationProvider] = [],
        markdownInput: MarkdownInputCodec? = nil, codeRenderer: CodeRenderer? = nil,
        paste: PasteCodec? = nil, export: ExportCodec? = nil, previews: Set<Preview> = []
    ) -> Bool {
        guard !registrations.contains(where: { $0.id == extensionID }) else { return false }
        let index = registrations.firstIndex { $0.id > extensionID } ?? registrations.endIndex
        registrations.insert(Registration(id: extensionID, rules: inputRules, providers: decorationProviders,
                                          markdownInput: markdownInput, paste: paste, export: export,
                                          previews: previews, codeRenderer: codeRenderer,
                                          priority: priority), at: index)

        let ordered = registrations.sorted { $0.priority > $1.priority }
        self.markdownInput = ordered.lazy.compactMap(\.markdownInput).first
        self.paste = ordered.lazy.compactMap(\.paste).first
        if let codec = ordered.lazy.compactMap(\.export).first { self.export = codec }
        self.previews.formUnion(previews)
        self.codeRenderer = ordered.lazy.compactMap(\.codeRenderer).first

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

    static func listShortcut(_ prefix: String) -> (kind: String, number: UInt32)? {
      switch prefix {
      case "[]", "[ ]", "[x]", "- [ ]", "• [ ]", "• [x]", "- [x]": return ("checklist", 1)
      case "-", "*", "+": return ("bullet", 1)
      default:
        guard prefix.hasSuffix("."), prefix.utf16.count <= 10,
          prefix.dropLast().allSatisfy({ $0.isASCII && $0.isNumber }),
          let n = UInt32(prefix.dropLast()), n > 0 else { return nil }
        return ("ordered", n)
      }
    }

    /// Match the proposed line including the character that completes the rule.
    /// The importer resolves ambiguous separators (divider vs Setext vs table)
    /// using the preceding paragraph. A quote shortcut creates a plain quote.
    public static func haruDefaults(markdownInput: Bool = true, syntaxHighlighting: Bool = true,
                                    previews: Set<Preview> = Set(Preview.allCases)) -> ExtensionRegistry {
        var registry = ExtensionRegistry()
        registry.register(extensionID: "haru.clipboard.export", priority: 0,
                          export: standardExport)
        for kind in previews {
            registry.register(extensionID: "haru.preview." + kind.rawValue, priority: 0, previews: [kind])
        }
        if markdownInput {
            registry.register(extensionID: "haru.markdown.import", priority: 0,
                              markdownInput: { RichDocument.importMarkdown($0, offsets: $1) },
                              paste: { RichDocument.pasted($0, embeds: $1) })
        }
        if syntaxHighlighting {
            registry.register(extensionID: "haru.code.highlight", priority: 0, codeRenderer: .treeSitter)
        }
        registry.register(extensionID: "haru.markdown.inputRules", inputRules: [
            .line("heading", priority: 100, trigger: " ", command: "setHeading") { prefix in
                guard (1...6).contains(prefix.utf16.count), prefix.allSatisfy({ $0 == "#" }) else { return nil }
                return String(prefix.utf16.count)
            },
            .line("quote", trigger: " ", command: "setQuote") { $0 == ">" ? "1" : nil },
            .line("callout", priority: 100, trigger: " ", command: "setCallout") {
                ($0 == "!!" || $0 == "> [!NOTE]") ? "NOTE" : nil
            },
            .line("list", trigger: " ", command: "wrapInList") { listShortcut($0) == nil ? nil : $0 },
            .line("codeFenceSpace", priority: 80, trigger: " ", command: "insertCodeBlock") { prefix in
                (prefix == "```" || prefix == "~~~") ? "" : nil
            },
            .line("codeFence", priority: 80, trigger: "\n", command: "insertCodeBlock") { prefix in
                guard prefix.hasPrefix("```") || prefix.hasPrefix("~~~") else { return nil }
                let language = String(prefix.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                guard !language.contains("\u{fffc}"), !language.contains("`") else { return nil }
                return language
            },
            .line("separator", trigger: "\n", command: "importSeparator") { prefix in
                let trimmed = prefix.trimmingCharacters(in: .whitespaces)
                return trimmed.count >= 3 && trimmed.allSatisfy { "|:- =*_".contains($0) } ? "" : nil
            },
            .line("block", priority: -1, trigger: "\n", command: "importBlock") { prefix in
                guard !prefix.hasPrefix("```"), !prefix.hasPrefix("~~~") else { return nil }
                if prefix.contains("|") { return "table" }
                if prefix.hasPrefix(": ") { return "definition" }
                return prefix.hasPrefix("[^") ? "footnote" : nil
            },
            .line("footnoteDefinition", trigger: ":", command: "defineFootnote") { $0.isEmpty ? nil : $0 },
            .line("footnote", priority: 10, trigger: "]", command: "insertFootnote") { prefix in
                guard let start = prefix.range(of: "[^", options: .backwards) else { return nil }
                let label = String(prefix[start.upperBound...])
                guard !label.isEmpty, !label.contains(where: { $0.isWhitespace || "[]\u{fffc}".contains($0) })
                else { return nil }
                return label
            },
            InputRule(id: "inline") { line, caret in
                guard caret == line.utf16.count, let last = line.last, "*_~=+`)]>$^;".contains(last),
                      line.count > 1 else { return nil }
                let prefix = String(line.dropLast())
                let value = String(last)
                if "*_~$".contains(last), !prefix.hasSuffix(value),
                   prefix.components(separatedBy: value + value).count.isMultiple(of: 2) { return nil }
                return InputRuleMatch(ruleID: "inline", matchedRange: NSRange(location: 0, length: caret),
                                      commandName: "importInline")
            },
        ])
        return registry
    }
}

private extension InputRule {
    static func line(_ id: String, priority: Int = 0, trigger: Character, command: String,
                     payload: @escaping @Sendable (String) -> String?) -> InputRule {
        InputRule(id: id, priority: priority) { line, caret in
            guard line.last == trigger, caret == line.utf16.count,
                  let value = payload(String(line.dropLast())) else { return nil }
            return InputRuleMatch(ruleID: id, matchedRange: NSRange(location: 0, length: caret),
                                  commandName: command, payload: value)
        }
    }
}
