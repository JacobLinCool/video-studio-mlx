import Foundation

// MARK: - Requests / Results

public struct TTSRequest: Codable, Sendable {
    public var text: String
    /// Voice design instruction, e.g. "female, low pitch, british accent".
    public var instruct: String?
    /// Path to a 3-10s reference clip for voice cloning.
    public var refAudio: String?
    /// Transcript of the reference clip (required with refAudio).
    public var refText: String?
    public var language: String?
    /// Playback speed (native OmniVoice parameter).
    public var speed: Float?
    /// Force total output duration in seconds.
    public var durationS: Float?
    /// Diffusion steps: 16 = faster, 32 = better (default).
    public var numSteps: Int?
    /// Output wav path; auto-generated when omitted.
    public var output: String?
    /// Also run forced alignment and return word timestamps.
    public var align: Bool?
    public var alignLanguage: String?

    enum CodingKeys: String, CodingKey {
        case text, instruct, language, speed, output, align
        case refAudio = "ref_audio"
        case refText = "ref_text"
        case durationS = "duration_s"
        case numSteps = "num_steps"
        case alignLanguage = "align_language"
    }

    public init(text: String) { self.text = text }
}

public struct TTSResult: Codable, Sendable {
    public var path: String
    public var durationS: Double
    public var sampleRate: Int
    public var items: [AlignedItem]?

    enum CodingKeys: String, CodingKey {
        case path, items
        case durationS = "duration_s"
        case sampleRate = "sample_rate"
    }

    public init(path: String, durationS: Double, sampleRate: Int, items: [AlignedItem]? = nil) {
        self.path = path
        self.durationS = durationS
        self.sampleRate = sampleRate
        self.items = items
    }
}

public struct ASRRequest: Codable, Sendable {
    public var audio: String
    public var language: String?
    /// Hotwords / domain text for context biasing.
    public var context: String?

    public init(audio: String) { self.audio = audio }
}

public struct ASRResult: Codable, Sendable {
    public var text: String
    public var language: String?
    public var audio: String

    public init(text: String, language: String?, audio: String) {
        self.text = text
        self.language = language
        self.audio = audio
    }
}

public struct AlignRequest: Codable, Sendable {
    public var audio: String
    public var text: String
    public var language: String?

    public init(audio: String, text: String) {
        self.audio = audio
        self.text = text
    }
}

public struct AlignedItem: Codable, Sendable {
    public var text: String
    public var start: Double
    public var end: Double

    public init(text: String, start: Double, end: Double) {
        self.text = text
        self.start = start
        self.end = end
    }
}

public struct AlignResult: Codable, Sendable {
    public var audio: String
    public var language: String
    public var items: [AlignedItem]

    public init(audio: String, language: String, items: [AlignedItem]) {
        self.audio = audio
        self.language = language
        self.items = items
    }
}

// MARK: - Configuration

public struct EngineConfig: Sendable {
    public var ttsModel: String
    public var asrModel: String
    public var alignModel: String
    public var outputDir: String

    public init(
        ttsModel: String? = nil,
        asrModel: String? = nil,
        alignModel: String? = nil,
        outputDir: String? = nil
    ) {
        let env = ProcessInfo.processInfo.environment
        self.ttsModel = ttsModel ?? env["VSM_TTS_MODEL"] ?? "mlx-community/OmniVoice-bf16"
        self.asrModel = asrModel ?? env["VSM_ASR_MODEL"] ?? "mlx-community/Qwen3-ASR-1.7B-8bit"
        self.alignModel =
            alignModel ?? env["VSM_ALIGN_MODEL"] ?? "mlx-community/Qwen3-ForcedAligner-0.6B-8bit"
        self.outputDir = outputDir ?? env["VSM_OUTPUT_DIR"] ?? "output"
    }
}

public enum EngineError: Error, CustomStringConvertible {
    case invalidInput(String)
    case fileNotFound(String)

    public var description: String {
        switch self {
        case .invalidInput(let message): return message
        case .fileNotFound(let path): return "file not found: \(path)"
        }
    }
}

/// Map ISO-639-1 codes ("en") to Qwen language names ("English"); pass names through.
public func normalizeLanguage(_ language: String?) -> String? {
    guard let language, !language.isEmpty else { return nil }
    let codes: [String: String] = [
        "en": "English", "zh": "Chinese", "yue": "Cantonese", "ja": "Japanese",
        "ko": "Korean", "fr": "French", "de": "German", "es": "Spanish",
        "it": "Italian", "pt": "Portuguese", "ru": "Russian", "ar": "Arabic",
        "th": "Thai", "vi": "Vietnamese", "id": "Indonesian", "nl": "Dutch",
        "tr": "Turkish",
    ]
    if let mapped = codes[language.lowercased()] { return mapped }
    return language.prefix(1).uppercased() + language.dropFirst().lowercased()
}

/// Remove non-verbal tags like [laughter] before forced alignment.
public func stripTags(_ text: String) -> String {
    let withoutTags = text.replacingOccurrences(
        of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
    return withoutTags
        .replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        .trimmingCharacters(in: .whitespacesAndNewlines)
}
