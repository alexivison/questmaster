import QuestmasterCore
import Testing

struct ModelDisplayNameTests {
    @Test static func aReportedNameIsTidied() {
        let names = [
            ("anthropic/claude-haiku-4-5", "Claude Haiku 4.5 (latest)", "Haiku 4.5"),
            ("anthropic/claude-opus-5-5", "Claude Opus 5.5", "Opus 5.5"),
            ("anthropic/claude-3-5-sonnet", "Claude 3.5 Sonnet", "Claude 3.5 Sonnet"),
            ("openrouter/google/gemini-3.8-flash:batch", "Google: Gemini 3.8 Flash (batch)", "Gemini 3.8 Flash (batch)"),
            ("mistral/mistral-medium-2604", " Mistral Medium 3.5 ", "Mistral Medium 3.5"),
            ("zai/glm-5.4", "GLM-5.4", "GLM-5.4"),
        ]
        for (id, reported, name) in names {
            let got = ModelDisplayName.name(for: id, reported: reported)
            expect(got == name, "\(reported) should read \(name), got \(got)")
        }
    }

    /// Pi repeats the id of a model it has no name for.
    @Test static func aRepeatedIDIsNoName() {
        for reported in ["", "  ", "gemini-3-pro-preview", "google/gemini-3-pro-preview"] {
            let got = ModelDisplayName.name(for: "google/gemini-3-pro-preview", reported: reported)
            expect(got == "Gemini 3 Pro Preview", "\(reported) should give way to the id's own words, got \(got)")
        }
    }

    @Test static func anUnnamedModelIsNamedByItsID() {
        let names = [
            "claude-opus-5-6": "Opus 5.6",
            "claude-opus-5.5": "Opus 5.5",
            "claude-fable-5": "Fable 5",
            "claude-haiku-4-5-20251001": "Haiku 4.5",
            "claude-opus-5-5-fast": "Opus 5.5 Fast",
            "claude-opus-5-6[1m]": "Opus 5.6 1M",
            "claude-3-5-haiku": "Claude 3.5 Haiku",
            "anthropic/claude-sonnet-5-5": "Sonnet 5.5",
            "openai-codex/gpt-5.6-sol": "GPT-5.6 Sol",
            "gpt-5.1-codex-max": "GPT-5.1 Codex Max",
            "gpt-5-2025-08-07": "GPT-5",
            "gpt-4o": "GPT-4o",
            "gpt-oss-120b": "GPT Oss 120B",
            "google/gemini-3.8-flash": "Gemini 3.8 Flash",
            "xai/grok-4-1-fast": "Grok 4.1 Fast",
            "opus": "Opus",
            "sonnet[1m]": "Sonnet 1M",
            "local-model": "Local Model",
        ]
        for (id, name) in names {
            expect(ModelDisplayName.name(for: id) == name, "\(id) should read \(name), got \(ModelDisplayName.name(for: id))")
        }
    }

    @Test static func anIDThatIsNoPlainWordsStaysAsItIs() {
        let ids = ["", "/", "-", "claude-", "us.anthropic.claude-opus-4-5-20251101-v1:0", "claude-opus-5-6@eu", "ollama/llama3.1:8b", "host/My_Model"]
        for id in ids {
            expect(ModelDisplayName.name(for: id) == id, "\(id) should stay as it is, got \(ModelDisplayName.name(for: id))")
        }
    }
}
