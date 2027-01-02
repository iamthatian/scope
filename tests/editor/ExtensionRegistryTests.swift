import Foundation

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

    static func run() {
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
        print("PASS ExtensionRegistry duplicate rejection and deterministic ordering")
    }
}
