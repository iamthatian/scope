#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum ExtensionRegistryTests {
    static func rule(_ id: String, priority: Int = 0) -> InputRule {
        InputRule(id: id, priority: priority) { text, _ in
            guard priority == 0 || text == id else { return nil }
            return InputRuleMatch(ruleID: id, matchedRange: NSRange(location: 0, length: 0), commandName: id)
        }
    }

    static func provider(_ id: String, priority: Int = 0) -> DecorationProvider {
        DecorationProvider(id: id, priority: priority) { nodeID, _ in
            [EditorDecoration(id: id, nodeID: nodeID, utf16Range: NSRange(location: 0, length: 0), kind: .diagnostic)]
        }
    }

    @MainActor static func checkNativeRouting() {
        func check(_ projection: EditorProjection, _ prefix: String, _ trigger: String,
                   key: String? = nil, payload: String = "") {
            let storage = NSTextStorage(string: prefix)
            var replacements = 0
            var marks = 0
            let handled = Formatting.input(trigger, in: storage, target: NSRange(location: storage.length, length: 0),
                projection: projection, typingAttributes: [:], rememberInlineRule: { _ in preconditionFailure() },
                replaceRich: { range, text in
                    precondition(range == NSRange(location: 0, length: storage.length) && text.length == 0)
                    replacements += 1
                }, setMark: { name, value in
                    precondition(name == RichRun.key(key!) && payload == value)
                    marks += 1
                })
            precondition(handled == (key != nil))
            precondition(replacements == (handled ? 1 : 0) && marks == replacements)
        }

        let standard = EditorProjection()
        for (input, command) in [
            ("1. ", "wrapInList"), ("- [x] ", "wrapInList"), ("---\n", "importSeparator"),
            ("a | b\n", "importBlock"), ("[^한글]", "insertFootnote"), ("한글:", "defineFootnote"),
            ("**abc**", "importInline")
        ] {
            let match = standard.session.extensions.matchInputRule(lineText: input, caretUTF16: input.utf16.count,
                composition: standard.session.composition)
            precondition(match?.commandName == command)
        }
        check(standard, "##", " ", key: "heading", payload: "2")
        check(standard, ">", " ", key: "quote", payload: "1")
        check(standard, "~~~ swift ", "\n", key: "fence", payload: "swift")
        check(standard, "#######", " ")
        check(standard, "```bad`", "\n")
        precondition(BlockSchema.spec(for: .code).exitsOnDoubleReturn)

        var registry = ExtensionRegistry()
        let disabled = EditorProjection(extensions: registry)
        registry = .haruDefaults()
        registry.register(extensionID: "override", inputRules: [
            InputRule(id: "quoteInstead", priority: 101) { text, caret in
                guard text == "## " else { return nil }
                return InputRuleMatch(ruleID: "quoteInstead", matchedRange: NSRange(location: 0, length: caret),
                                      commandName: "setQuote", payload: "1")
            }
        ])
        let custom = EditorProjection(extensions: registry)
        let record = UUID()
        disabled.bind(to: standard.session.document, record: record)
        custom.bind(to: standard.session.document, record: record)
        check(disabled, "##", " ")
        check(custom, "##", " ", key: "quote", payload: "1")
        check(standard, "##", " ", key: "heading", payload: "2")
        custom.session.composition.beginComposition(nodeID: "p", originSelection: .init(nodeID: "p", utf16Offset: 0),
            markedRange: NSRange(location: 0, length: 1), provisionalText: "ㅎ")
        check(custom, "##", " ")
        custom.session.composition.cancelComposition()
        check(custom, "##", " ", key: "quote", payload: "1")
    }

    @MainActor static func checkCapabilities() {
        let standard = ExtensionRegistry.haruDefaults()
        let plain = ExtensionRegistry.haruDefaults(markdownInput: false, syntaxHighlighting: false)
        let storage = NSTextStorage(string: "**한글*")
        storage.addAttribute(RichRun.key("italic"), value: "1", range: NSRange(location: 2, length: 2))
        func importInline(_ registry: ExtensionRegistry, expected: Bool) {
            var replacements = 0
            var remembered = 0
            let handled = Formatting.input("*", in: storage, target: NSRange(location: storage.length, length: 0),
                projection: EditorProjection(extensions: registry), typingAttributes: [:],
                rememberInlineRule: { _ in remembered += 1 },
                replaceRich: { _, rich in
                    replacements += 1
                    precondition(rich.string == "한글")
                    for key in ["bold", "italic"] {
                        precondition(rich.attribute(RichRun.key(key), at: 1, effectiveRange: nil) != nil)
                    }
                }, setMark: { _, _ in preconditionFailure() })
            precondition(handled == expected && replacements == (expected ? 1 : 0) && remembered == replacements)
        }
        importInline(plain, expected: false)
        importInline(.haruDefaults(syntaxHighlighting: false), expected: true)
        for order in [["alpha", "beta"], ["beta", "alpha"]] {
            var registry = plain
            for id in order {
                registry.register(extensionID: id, priority: 1, markdownInput: { body, offsets in
                    guard id == "alpha" else { preconditionFailure("Only the winning codec should run") }
                    return RichDocument.importMarkdown(body, offsets: offsets)
                })
            }
            let duplicate = registry.register(extensionID: "alpha", priority: 10,
                markdownInput: { _, _ in nil }, codeRenderer: .treeSitter)
            precondition(!duplicate && registry.codeRenderer == nil)
            importInline(registry, expected: true)
            // Invalid mapping must refuse the conversion without retrying another codec.
            registry.register(extensionID: "override", priority: 2, markdownInput: { _, _ in
                .init(body: "한글", richRuns: [], offsets: [])
            })
            importInline(registry, expected: false)
        }

        let code = NSTextStorage(string: "let a = 1", attributes: [RichRun.key("fence"): "swift"])
        let runs = RichDocument.runs(in: code)
        var requests = 0
        for registry in [standard, plain, .haruDefaults(markdownInput: false)] {
            let enabled = registry.codeRenderer != nil
            let prior = requests
            Formatting.paint(code, base: HaruDocumentTypography.bodyFont(), extensions: registry,
                tokenProvider: { _, _, _, _ in requests += 1; return [] })
            precondition(requests == prior + (enabled ? 1 : 0))
            for key in [Formatting.codeTokenRecord, Formatting.codeBlockSlot] {
                precondition((code.attribute(key, at: 0, effectiveRange: nil) != nil) == enabled)
            }
            precondition(code.string == "let a = 1" && RichDocument.runs(in: code) == runs)
        }
    }

    @MainActor static func run() {
        checkCapabilities()
        checkNativeRouting()
        for order in [["alpha", "beta"], ["beta", "alpha"]] {
            var registry = ExtensionRegistry()
            for id in order {
                // Local names deliberately sort against both extension and declaration order.
                let names = id == "alpha" ? ["z", "y"] : ["b", "a"]
                let priority = id == "alpha" ? -1 : 1
                let accepted = registry.register(
                    extensionID: id,
                    inputRules: names.map { rule($0) } + [rule(id, priority: priority)],
                    decorationProviders: names.map { provider($0) } + [provider(id, priority: priority)]
                )
                precondition(accepted)
            }
            let duplicate = registry.register(
                extensionID: "beta",
                inputRules: [rule("replacement", priority: 2)],
                decorationProviders: [provider("replacement", priority: 2)]
            )
            precondition(!duplicate)
            let expected = ["beta", "z", "y", "b", "a", "alpha"]
            precondition(registry.registeredExtensions == ["alpha", "beta"])
            precondition(registry.inputRules.map(\.id) == expected)
            precondition(registry.decorationProviders.map(\.id) == expected)
            precondition(registry.decorations(forNodeID: "node", text: "").map(\.id) == expected)
            let match = registry.matchInputRule(lineText: "", caretUTF16: 0, composition: CompositionCoordinator())
            precondition(match?.ruleID == "z")
        }
        print("PASS ExtensionRegistry Markdown import, renderer fallback and restoration, native routing, IME, duplicate rejection and deterministic ordering")
    }
}
