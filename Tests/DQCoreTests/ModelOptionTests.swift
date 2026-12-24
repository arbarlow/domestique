import Testing

@testable import DQCore

@Suite struct ModelOptionTests {
    @Test func claudeDefaultIsListedOnce() {
        let models = [
            ModelOption(id: "default", displayName: "Opus 5.6", isDefault: true),
            ModelOption(id: "opus", displayName: "Opus 5.6"),
            ModelOption(id: "sonnet", displayName: "Sonnet 5.6"),
            ModelOption(id: "claude-opus-5-5", displayName: "Opus 5.5"),
        ]
        #expect(models.withoutDefaultDuplicates.map(\.id) == ["default", "sonnet", "claude-opus-5-5"])
        #expect(models.isDefaultModel(nil) && models.isDefaultModel("default") && models.isDefaultModel("opus"))
        #expect(!models.isDefaultModel("claude-opus-5-5") && !models.isDefaultModel("unknown"))
    }

    @Test func codexDefaultIsARealModel() {
        let models = [
            ModelOption(id: "gpt-a", displayName: "GPT A", isDefault: true),
            ModelOption(id: "gpt-b", displayName: "GPT B"),
        ]
        #expect(models.withoutDefaultDuplicates == models)
        #expect(models.isDefaultModel("gpt-a") && !models.isDefaultModel("gpt-b"))
    }

    @Test func listsWithoutADefaultAreUntouched() {
        let models = [ModelOption(id: "a", displayName: "A"), ModelOption(id: "b", displayName: "B")]
        #expect(models.withoutDefaultDuplicates == models)
        #expect(!models.isDefaultModel("a"))
    }
}
