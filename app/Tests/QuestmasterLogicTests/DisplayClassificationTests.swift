import Foundation
import QuestmasterCore
import Testing

struct DisplayClassificationTests {
    @Test static func agentKindParsesKnownNamesAndFallsBack() {
        expect(AgentKind(name: "claude") == .claude, "claude mismatch")
        expect(AgentKind(name: "codex") == .codex, "codex mismatch")
        expect(AgentKind(name: "pi") == .pi, "pi mismatch")
        expect(AgentKind(name: "antigravity") == .antigravity, "antigravity mismatch")
        expect(AgentKind(name: "gemini") == .unknown, "unknown agent should fall back")
    }

    @Test static func agentDisplayNameCapitalizesKnownAndUnknown() {
        expect(AgentKind.displayName(for: "claude") == "Claude", "claude display mismatch")
        expect(AgentKind.displayName(for: "codex") == "Codex", "codex display mismatch")
        expect(AgentKind.displayName(for: "pi") == "Pi", "pi display mismatch")
        expect(AgentKind.displayName(for: "antigravity") == "Antigravity", "antigravity display mismatch")
        expect(AgentKind.displayName(for: "  Claude ") == "Claude", "display should trim/normalize")
        expect(AgentKind.displayName(for: "gemini") == "Gemini", "unknown agent should capitalize first letter")
        expect(AgentKind.displayName(for: "") == "Shell", "empty agent should display as Shell")
    }

    @Test static func agentKindParsesShellSessions() {
        expect(AgentKind(name: "") == .shell, "empty agent should be shell")
        expect(AgentKind(name: " shell ") == .shell, "shell agent should parse")
        expect(AgentKind.displayName(for: "shell") == "Shell", "shell display mismatch")
    }

    @Test static func sessionRoleKindParsesAliasesAndFallsBack() {
        expect(SessionRoleKind(role: "master") == .master, "master mismatch")
        expect(SessionRoleKind(role: "worker") == .worker, "worker mismatch")
        expect(SessionRoleKind(role: "tmux") == .tmux, "tmux mismatch")
        expect(SessionRoleKind(role: "orphan") == .orphan, "orphan mismatch")
        expect(SessionRoleKind(role: "agent") == .shell, "unrecognized role aliases should default to shell")
        expect(SessionRoleKind(role: "freeform") == .shell, "unknown role should default to shell")
    }

    @Test static func classificationIsCaseAndWhitespaceInsensitive() {
        expect(AgentKind(name: "  Claude ") == .claude, "agent should trim and lowercase")
        expect(SessionRoleKind(role: "WORKER") == .worker, "role should lowercase")
    }
}
