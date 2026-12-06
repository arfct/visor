/// The agent clients (and Multiplexer, the board that gathers them) Visor has a mark for, and which one a source's name refers to. An item with
/// no `icon` of its own shows its agent's mark; the marks themselves live in the app target.
public enum AgentMark: String, CaseIterable {
    case claude, chatgpt, gemini, cursor, vscode, lmstudio, multiplexer

    /// The agent `name` (a source id, such as `claude-code` or `codex`) names, if any: matched by
    /// the words in it, case and punctuation ignored, so `Claude Code`, `claude_code` and
    /// `claude-code` all count.
    public static func match(_ name: String) -> AgentMark? {
        let s = name.lowercased().filter { $0.isLetter || $0.isNumber }
        guard !s.isEmpty else { return nil }
        if s.contains("claude") { return .claude }
        if s.contains("codex") || s.contains("chatgpt") || s.contains("openai") { return .chatgpt }
        if s.contains("gemini") { return .gemini }
        if s.contains("cursor") { return .cursor }
        if s.contains("vscode") || s.contains("copilot") { return .vscode }
        if s.contains("lmstudio") { return .lmstudio }
        if s.contains("multiplexer") || s == "mux" { return .multiplexer }
        return nil
    }
}
