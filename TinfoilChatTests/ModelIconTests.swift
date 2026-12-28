import Testing
@testable import TinfoilChat

struct ModelIconTests {
    @Test
    func collapsedPickerUsesCompactLabelForModelsAndLevelForAuto() {
        let model = ModelType(Components.Schemas.SessionModel(
            id: "deepseek-v4-1-flash-1214",
            label: "DeepSeek V4.1 Flash 1214",
            shortLabel: "DeepSeek V4.1 Flash",
            compactLabel: "DS V4.1 Flash",
            icon: "deepseek.png",
            description: "",
            badges: [],
            deprecated: false,
            multimodal: true
        ))

        #expect(model.collapsedPickerLabel(autoIntelligence: .high) == "DS V4.1 Flash")
        #expect(model.displayName == "DeepSeek V4.1 Flash")
        #expect(model.responseDisplayName == "DeepSeek V4.1 Flash 1214")
        #expect(ModelType.auto.collapsedPickerLabel(autoIntelligence: .high) == AutoIntelligence.high.displayName)
    }
}
