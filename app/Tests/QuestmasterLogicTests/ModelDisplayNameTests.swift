import QuestmasterCore
import Testing

struct ModelDisplayNameTests {
    @Test static func idsAreNamedByTheirShape() {
        let names = [
            "claude-opus-5-6": "Opus 5.6",
            "claude-opus-5.5": "Opus 5.5",
            "claude-fable-5": "Fable 5",
            "claude-haiku-4-5-20251001": "Haiku 4.5",
            "claude-opus-5-5-fast": "Opus 5.5 Fast",
            "claude-opus-5-6[1m]": "Opus 5.6 1M",
            "claude-newfamily-12-3": "Newfamily 12.3",
            "anthropic/claude-sonnet-5-5": "Sonnet 5.5",
            "openai-codex/gpt-5.6-sol": "GPT-5.6 Sol",
            "gpt-6-astra": "GPT-6 Astra",
            "gpt-5.1-codex-max": "GPT-5.1 Codex Max",
            "opus": "Opus",
            "sonnet[1m]": "Sonnet 1M",
        ]
        for (id, name) in names {
            expect(ModelDisplayName.name(for: id) == name, "\(id) should read \(name), got \(ModelDisplayName.name(for: id))")
        }
    }

    @Test static func otherShapesStayAsTheyAre() {
        let ids = [
            "", "/", "-", "claude-", "gpt-", "local-model", "claude-3-5-haiku", "claude-opus-latest", "gpt-5-2025-08-07",
            "us.anthropic.claude-opus-4-5-20251101-v1:0", "claude-opus-5-6@eu", "google/gemini-3-pro", "local-model[1m]",
        ]
        for id in ids {
            expect(ModelDisplayName.name(for: id) == id, "\(id) should stay as it is, got \(ModelDisplayName.name(for: id))")
        }
    }
}
