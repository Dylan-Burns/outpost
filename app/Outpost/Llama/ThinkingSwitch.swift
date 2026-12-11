import Foundation

/// Asks a model that thinks before answering (Qwen3) not to, when the node
/// says so ("think": false, as it tells Ollama). Its chat template has a
/// reasoning block; Qwen3 turns it off when the question ends in /no_think.
enum ThinkingSwitch {
    static func apply(_ messages: [[String: Any]], think: Bool?, template: String?) -> [[String: Any]] {
        guard think == false, let template, template.contains("<think>"),
              let last = messages.lastIndex(where: { $0["role"] as? String == "user" }) else { return messages }
        var out = messages
        let content = out[last]["content"] as? String ?? ""
        if !content.hasSuffix("/no_think") { out[last]["content"] = content + " /no_think" }
        return out
    }
}
