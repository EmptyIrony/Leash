import Foundation

extension MacVoiceInput {
    enum EngineChoice: String, CaseIterable, Identifiable {
        case local = "local"
        case aiStudio = "aiStudio"

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .local: "本地模型"
            case .aiStudio: "AI Studio 实时转写"
            }
        }
    }

    enum LocaleChoice: String, CaseIterable, Identifiable {
        case auto = "auto"
        case chinese = "zh-CN"
        case english = "en-US"

        var id: String { rawValue }

        var shortLabel: String {
            switch self {
            case .auto: "自动"
            case .chinese: "中"
            case .english: "EN"
            }
        }

        var displayName: String {
            switch self {
            case .auto: "自动（中英混说）"
            case .chinese: "中文"
            case .english: "English"
            }
        }

        var senseVoiceCode: String {
            switch self {
            case .auto: "auto"
            case .chinese: "zh"
            case .english: "en"
            }
        }

        var appleLocaleID: String {
            switch self {
            case .auto: Locale.preferredLanguages.first?.hasPrefix("zh") == true ? "zh-CN" : "en-US"
            case .chinese: "zh-CN"
            case .english: "en-US"
            }
        }

        var geminiLanguageCodes: [String] {
            switch self {
            case .auto: []
            case .chinese: ["zh-CN"]
            case .english: ["en-US"]
            }
        }

        var next: LocaleChoice {
            switch self {
            case .auto: .chinese
            case .chinese: .english
            case .english: .auto
            }
        }
    }

}
