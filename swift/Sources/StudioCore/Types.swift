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
    /// Classifier-free guidance scale.
    public var guidanceScale: Float?
    /// Diffusion time shift.
    public var tShift: Float?
    /// Position sampling temperature.
    public var positionTemperature: Float?
    /// Class sampling temperature.
    public var classTemperature: Float?
    /// Layer penalty factor.
    public var layerPenaltyFactor: Float?
    /// Add denoise conditioning where supported.
    public var denoise: Bool?
    /// Trim and normalize generated waveform.
    public var postprocessOutput: Bool?
    /// Output wav path; auto-generated when omitted.
    public var output: String?
    /// Also run forced alignment and return word timestamps.
    public var align: Bool?
    public var alignLanguage: String?

    enum CodingKeys: String, CodingKey {
        case text, instruct, language, speed, denoise, output, align
        case refAudio = "ref_audio"
        case refText = "ref_text"
        case durationS = "duration_s"
        case numSteps = "num_steps"
        case guidanceScale = "guidance_scale"
        case tShift = "t_shift"
        case positionTemperature = "position_temperature"
        case classTemperature = "class_temperature"
        case layerPenaltyFactor = "layer_penalty_factor"
        case postprocessOutput = "postprocess_output"
        case alignLanguage = "align_language"
    }

    public init(text: String) { self.text = text }
}

public struct TTSDurationEstimateRequest: Codable, Sendable {
    public var text: String
    public var speed: Float?
    public var safetyMinMultiplier: Float?
    public var safetyMaxMultiplier: Float?

    enum CodingKeys: String, CodingKey {
        case text, speed
        case safetyMinMultiplier = "safety_min_multiplier"
        case safetyMaxMultiplier = "safety_max_multiplier"
    }

    public init(text: String) {
        self.text = text
    }
}

public struct TTSDurationEstimateResult: Codable, Sendable {
    public var estimatedDurationS: Float
    public var minDurationS: Float
    public var maxDurationS: Float
    public var estimatedTokens: Int
    public var tokensPerSecond: Float
    public var safetyMinMultiplier: Float
    public var safetyMaxMultiplier: Float

    enum CodingKeys: String, CodingKey {
        case estimatedTokens = "estimated_tokens"
        case estimatedDurationS = "estimated_duration_s"
        case minDurationS = "min_duration_s"
        case maxDurationS = "max_duration_s"
        case tokensPerSecond = "tokens_per_second"
        case safetyMinMultiplier = "safety_min_multiplier"
        case safetyMaxMultiplier = "safety_max_multiplier"
    }

    public init(
        estimatedDurationS: Float,
        minDurationS: Float,
        maxDurationS: Float,
        estimatedTokens: Int,
        tokensPerSecond: Float,
        safetyMinMultiplier: Float,
        safetyMaxMultiplier: Float
    ) {
        self.estimatedDurationS = estimatedDurationS
        self.minDurationS = minDurationS
        self.maxDurationS = maxDurationS
        self.estimatedTokens = estimatedTokens
        self.tokensPerSecond = tokensPerSecond
        self.safetyMinMultiplier = safetyMinMultiplier
        self.safetyMaxMultiplier = safetyMaxMultiplier
    }
}

public struct StudioTTSRequest: Codable, Sendable {
    public var text: String
    public var instruct: String?
    /// Path to a 3-10s reference clip for voice cloning (with refText).
    public var refAudio: String?
    /// Transcript of the reference clip (required with refAudio).
    public var refText: String?
    public var language: String?
    public var targetDurationS: Float?
    public var maxAttempts: Int?
    public var maxWordErrorRate: Float?
    public var adjustmentStepRatio: Float?
    public var numSteps: Int?
    /// Run DeepFilterNet noise removal on the generated audio before ASR
    /// validation (default: true). Distinct from TTSRequest.denoise, which is
    /// OmniVoice's cloning-only conditioning token.
    public var denoise: Bool?
    public var output: String?
    public var align: Bool?

    enum CodingKeys: String, CodingKey {
        case text, instruct, language, denoise, output, align
        case refAudio = "ref_audio"
        case refText = "ref_text"
        case targetDurationS = "target_duration_s"
        case maxAttempts = "max_attempts"
        case maxWordErrorRate = "max_word_error_rate"
        case adjustmentStepRatio = "adjustment_step_ratio"
        case numSteps = "num_steps"
    }

    public init(text: String) {
        self.text = text
    }
}

public struct StudioTTSAttempt: Codable, Sendable {
    public var attempt: Int
    public var requestedDurationS: Float
    public var actualDurationS: Double
    public var path: String
    public var transcript: String
    public var normalizedExpected: String
    public var normalizedTranscript: String
    public var wordErrorRate: Float
    public var passed: Bool

    enum CodingKeys: String, CodingKey {
        case attempt, path, transcript, passed
        case requestedDurationS = "requested_duration_s"
        case actualDurationS = "actual_duration_s"
        case normalizedExpected = "normalized_expected"
        case normalizedTranscript = "normalized_transcript"
        case wordErrorRate = "word_error_rate"
    }

    public init(
        attempt: Int,
        requestedDurationS: Float,
        actualDurationS: Double,
        path: String,
        transcript: String,
        normalizedExpected: String,
        normalizedTranscript: String,
        wordErrorRate: Float,
        passed: Bool
    ) {
        self.attempt = attempt
        self.requestedDurationS = requestedDurationS
        self.actualDurationS = actualDurationS
        self.path = path
        self.transcript = transcript
        self.normalizedExpected = normalizedExpected
        self.normalizedTranscript = normalizedTranscript
        self.wordErrorRate = wordErrorRate
        self.passed = passed
    }
}

public struct StudioTTSResult: Codable, Sendable {
    public var path: String
    public var durationS: Double
    public var sampleRate: Int
    public var estimatedDurationS: Float
    public var targetDurationS: Float
    public var finalRequestedDurationS: Float
    public var validationPassed: Bool
    public var transcript: String
    public var normalizedExpected: String
    public var normalizedTranscript: String
    public var wordErrorRate: Float
    public var attempts: [StudioTTSAttempt]
    public var items: [AlignedItem]?

    enum CodingKeys: String, CodingKey {
        case path, transcript, attempts, items
        case durationS = "duration_s"
        case sampleRate = "sample_rate"
        case estimatedDurationS = "estimated_duration_s"
        case targetDurationS = "target_duration_s"
        case finalRequestedDurationS = "final_requested_duration_s"
        case validationPassed = "validation_passed"
        case normalizedExpected = "normalized_expected"
        case normalizedTranscript = "normalized_transcript"
        case wordErrorRate = "word_error_rate"
    }

    public init(
        path: String,
        durationS: Double,
        sampleRate: Int,
        estimatedDurationS: Float,
        targetDurationS: Float,
        finalRequestedDurationS: Float,
        validationPassed: Bool,
        transcript: String,
        normalizedExpected: String,
        normalizedTranscript: String,
        wordErrorRate: Float,
        attempts: [StudioTTSAttempt],
        items: [AlignedItem]? = nil
    ) {
        self.path = path
        self.durationS = durationS
        self.sampleRate = sampleRate
        self.estimatedDurationS = estimatedDurationS
        self.targetDurationS = targetDurationS
        self.finalRequestedDurationS = finalRequestedDurationS
        self.validationPassed = validationPassed
        self.transcript = transcript
        self.normalizedExpected = normalizedExpected
        self.normalizedTranscript = normalizedTranscript
        self.wordErrorRate = wordErrorRate
        self.attempts = attempts
        self.items = items
    }
}

public enum TranscriptValidator {
    public static func normalize(_ text: String) -> String {
        var tokens: [String] = []
        var current = ""

        for scalar in text.lowercased().unicodeScalars {
            if shouldKeep(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens.joined(separator: " ")
    }

    public static func wordErrorRate(expected: String, actual: String) -> Float {
        let expectedWords = normalize(expected).split(separator: " ").map(String.init)
        let actualWords = normalize(actual).split(separator: " ").map(String.init)
        guard !expectedWords.isEmpty else {
            return actualWords.isEmpty ? 0 : 1
        }

        var previous = Array(0...actualWords.count)
        for row in 1...expectedWords.count {
            var current = [row] + Array(repeating: 0, count: actualWords.count)
            for column in 1...actualWords.count {
                let substitution = previous[column - 1] + (expectedWords[row - 1] == actualWords[column - 1] ? 0 : 1)
                let insertion = current[column - 1] + 1
                let deletion = previous[column] + 1
                current[column] = min(substitution, insertion, deletion)
            }
            previous = current
        }
        return Float(previous[actualWords.count]) / Float(expectedWords.count)
    }

    private static func shouldKeep(_ scalar: Unicode.Scalar) -> Bool {
        if CharacterSet.alphanumerics.contains(scalar) {
            return true
        }
        switch scalar.properties.generalCategory {
        case .lowercaseLetter, .uppercaseLetter, .titlecaseLetter, .modifierLetter,
             .otherLetter, .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }
}

public enum TTSDurationEstimator {
    public static let tokensPerSecond: Float = 25.0

    public static func estimate(
        text: String,
        speed: Float = 1.0,
        safetyMinMultiplier: Float = 0.8,
        safetyMaxMultiplier: Float = 1.2
    ) -> TTSDurationEstimateResult {
        let safeSpeed = speed > 0 ? speed : 1.0
        let rawTokens = estimateRuleDurationTokens(
            targetText: text,
            refText: "Nice to meet you.",
            refDuration: 25.0
        )
        let estimatedTokens = max(10, Int(rawTokens * 1.15))
        let adjustedTokens = max(1, Int(Float(estimatedTokens) / safeSpeed))
        let estimatedDuration = Float(adjustedTokens) / tokensPerSecond
        return TTSDurationEstimateResult(
            estimatedDurationS: roundMillis(estimatedDuration),
            minDurationS: roundMillis(estimatedDuration * safetyMinMultiplier),
            maxDurationS: roundMillis(estimatedDuration * safetyMaxMultiplier),
            estimatedTokens: adjustedTokens,
            tokensPerSecond: tokensPerSecond,
            safetyMinMultiplier: safetyMinMultiplier,
            safetyMaxMultiplier: safetyMaxMultiplier
        )
    }

    private static func estimateRuleDurationTokens(
        targetText: String,
        refText: String,
        refDuration: Float,
        lowThreshold: Float = 50.0,
        boostStrength: Float = 3.0
    ) -> Float {
        guard refDuration > 0, !refText.isEmpty else { return 0 }
        let refWeight = phoneticWeight(refText)
        guard refWeight > 0 else { return 0 }

        let speedFactor = refWeight / refDuration
        let estimated = phoneticWeight(targetText) / speedFactor
        if estimated < lowThreshold {
            let alpha = 1.0 / boostStrength
            return lowThreshold * pow(estimated / lowThreshold, alpha)
        }
        return estimated
    }

    private static func phoneticWeight(_ text: String) -> Float {
        text.unicodeScalars.reduce(Float(0)) { $0 + phoneticWeight($1) }
    }

    private static func phoneticWeight(_ scalar: Unicode.Scalar) -> Float {
        let code = scalar.value
        if (65...90).contains(code) || (97...122).contains(code) { return 1.0 }
        if code == 32 { return 0.2 }
        if code == 0x0640 { return 0.0 }

        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark:
            return 0.0
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation,
             .mathSymbol, .currencySymbol, .modifierSymbol, .otherSymbol:
            return 0.5
        case .spaceSeparator, .lineSeparator, .paragraphSeparator:
            return 0.2
        case .decimalNumber, .letterNumber, .otherNumber:
            return 3.5
        default:
            return scriptWeight(for: code)
        }
    }

    private static func scriptWeight(for code: UInt32) -> Float {
        if code <= 0x02AF { return 1.0 }
        if code <= 0x03FF { return 1.0 }
        if code <= 0x052F { return 1.0 }
        if code <= 0x058F { return 1.0 }
        if code <= 0x05FF { return 1.5 }
        if code <= 0x08FF { return 1.5 }
        if code <= 0x0DFF { return 1.8 }
        if code <= 0x0EFF { return 1.5 }
        if code <= 0x0FFF { return 1.8 }
        if code <= 0x109F { return 1.8 }
        if code <= 0x10FF { return 1.0 }
        if code <= 0x11FF { return 2.5 }
        if code <= 0x139F { return 3.0 }
        if code <= 0x17FF { return 1.8 }
        if code <= 0x1C7F { return 1.8 }
        if code <= 0x1C8F { return 1.0 }
        if code <= 0x1CBF { return 1.0 }
        if code <= 0x1CFF { return 1.8 }
        if code <= 0x1EFF { return 1.0 }
        if code <= 0x309F { return 2.2 }
        if code <= 0x30FF { return 2.2 }
        if code <= 0x312F { return 3.0 }
        if code <= 0x318F { return 2.5 }
        if code <= 0x9FFF { return 3.0 }
        if code <= 0xA4CF { return 3.0 }
        if code <= 0xA69F { return 1.0 }
        if code <= 0xA7FF { return 1.0 }
        if code <= 0xA8FF { return 1.8 }
        if code <= 0xA97F { return 2.5 }
        if code <= 0xAADF { return 1.8 }
        if code <= 0xAB2F { return 3.0 }
        if code <= 0xAB6F { return 1.0 }
        if code <= 0xABFF { return 1.8 }
        if code <= 0xD7AF { return 2.5 }
        if code <= 0xFAFF { return 3.0 }
        if code <= 0xFEFF { return 1.5 }
        if code <= 0xFFEF { return 1.0 }
        if code > 0x20000 { return 3.0 }
        return 1.0
    }

    private static func roundMillis(_ value: Float) -> Float {
        (value * 1000).rounded() / 1000
    }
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

public struct DenoiseRequest: Codable, Sendable {
    /// Path to the noisy speech audio (any sample rate; mono is assumed).
    public var audio: String
    /// Output wav path; auto-generated when omitted.
    public var output: String?

    public init(audio: String) { self.audio = audio }
}

public struct DenoiseResult: Codable, Sendable {
    public var path: String
    public var durationS: Double
    public var sampleRate: Int

    enum CodingKeys: String, CodingKey {
        case path
        case durationS = "duration_s"
        case sampleRate = "sample_rate"
    }

    public init(path: String, durationS: Double, sampleRate: Int) {
        self.path = path
        self.durationS = durationS
        self.sampleRate = sampleRate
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
    public var denoiseModel: String
    public var outputDir: String

    public init(
        ttsModel: String? = nil,
        asrModel: String? = nil,
        alignModel: String? = nil,
        denoiseModel: String? = nil,
        outputDir: String? = nil
    ) {
        let env = ProcessInfo.processInfo.environment
        // Full checkpoint: the bf16 variant strips the semantic_model.* weights
        // that voice cloning needs (weights are cast to f32 at load either way).
        self.ttsModel = ttsModel ?? env["VSM_TTS_MODEL"] ?? "mlx-community/OmniVoice"
        self.asrModel = asrModel ?? env["VSM_ASR_MODEL"] ?? "mlx-community/Qwen3-ASR-1.7B-8bit"
        self.alignModel =
            alignModel ?? env["VSM_ALIGN_MODEL"] ?? "mlx-community/Qwen3-ForcedAligner-0.6B-8bit"
        self.denoiseModel =
            denoiseModel ?? env["VSM_DENOISE_MODEL"] ?? "mlx-community/DeepFilterNet-mlx"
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
