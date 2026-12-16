import Foundation

public enum TranslationLanguage: String, CaseIterable, Codable, Identifiable, Sendable {
    case english = "en"
    case arabic = "ar"
    case bengali = "bn"
    case burmese = "my"
    case cantonese = "yue"
    case chinese = "zh"
    case traditionalChinese = "zh-Hant"
    case czech = "cs"
    case dutch = "nl"
    case filipino = "tl"
    case french = "fr"
    case german = "de"
    case gujarati = "gu"
    case hebrew = "he"
    case hindi = "hi"
    case indonesian = "id"
    case italian = "it"
    case japanese = "ja"
    case kazakh = "kk"
    case khmer = "km"
    case korean = "ko"
    case malay = "ms"
    case marathi = "mr"
    case mongolian = "mn"
    case persian = "fa"
    case polish = "pl"
    case portuguese = "pt"
    case russian = "ru"
    case spanish = "es"
    case tamil = "ta"
    case telugu = "te"
    case thai = "th"
    case tibetan = "bo"
    case turkish = "tr"
    case ukrainian = "uk"
    case urdu = "ur"
    case uyghur = "ug"
    case vietnamese = "vi"

    public static let `default`: TranslationLanguage = .english

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .english: "English"
        case .arabic: "Arabic"
        case .bengali: "Bengali"
        case .burmese: "Burmese"
        case .cantonese: "Cantonese"
        case .chinese: "Chinese (Simplified)"
        case .traditionalChinese: "Chinese (Traditional)"
        case .czech: "Czech"
        case .dutch: "Dutch"
        case .filipino: "Filipino"
        case .french: "French"
        case .german: "German"
        case .gujarati: "Gujarati"
        case .hebrew: "Hebrew"
        case .hindi: "Hindi"
        case .indonesian: "Indonesian"
        case .italian: "Italian"
        case .japanese: "Japanese"
        case .kazakh: "Kazakh"
        case .khmer: "Khmer"
        case .korean: "Korean"
        case .malay: "Malay"
        case .marathi: "Marathi"
        case .mongolian: "Mongolian"
        case .persian: "Persian"
        case .polish: "Polish"
        case .portuguese: "Portuguese"
        case .russian: "Russian"
        case .spanish: "Spanish"
        case .tamil: "Tamil"
        case .telugu: "Telugu"
        case .thai: "Thai"
        case .tibetan: "Tibetan"
        case .turkish: "Turkish"
        case .ukrainian: "Ukrainian"
        case .urdu: "Urdu"
        case .uyghur: "Uyghur"
        case .vietnamese: "Vietnamese"
        }
    }

    /// Translation prompts use full English names to identify the requested language.
    public var promptName: String {
        switch self {
        case .chinese: "Chinese"
        case .traditionalChinese: "Traditional Chinese"
        default: displayName
        }
    }
}
