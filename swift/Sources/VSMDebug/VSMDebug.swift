import ArgumentParser
import Foundation
import MLX
import MLXAudioCore
import MLXAudioTTS
import Tokenizers

/// Numerical-parity debug harness against the Python reference.
@main
struct VSMDebug: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vsm-debug",
        abstract: "Debug utilities for numerical parity with the Python reference",
        subcommands: [DecodeCodes.self, Tokenize.self, ForwardParity.self, Generate.self, EncodeParity.self]
    )
}

/// Encode the reference audio saved by scripts/dump_encode_parity.py and
/// compare the RVQ codes against the Python reference.
struct EncodeParity: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "encode-parity")

    @Option(help: "safetensors from scripts/dump_encode_parity.py")
    var data: String

    @Option(help: "Model repo or cache path for the tokenizer")
    var model: String = "mlx-community/OmniVoice"

    func run() async throws {
        let arrays = try MLX.loadArrays(url: URL(fileURLWithPath: data))
        guard let audio = arrays["audio_24k"], let pyCodes = arrays["codes"] else {
            throw ValidationError("missing audio_24k / codes in \(data)")
        }

        let tokenizer = try await OmniVoiceAudioTokenizer.fromPretrained(repoID: model)
        let swiftCodes = try tokenizer.encode(audio).transposed(1, 0)  // [T, 8]
        swiftCodes.eval()
        print("codes: swift \(swiftCodes.shape) vs python \(pyCodes.shape)")
        guard swiftCodes.shape == pyCodes.shape else {
            throw ValidationError("shape mismatch")
        }

        let eq = (swiftCodes .== pyCodes).asType(.float32)
        let total = eq.mean().item(Float.self)
        print(String(format: "token match: %.4f", total))
        for c in 0..<swiftCodes.shape[1] {
            let m = eq[0..., c].mean().item(Float.self)
            print(String(format: "  codebook %d: %.4f", c, m))
        }

        if let save {
            try MLX.save(arrays: ["codes": swiftCodes], url: URL(fileURLWithPath: save))
            print("saved swift codes to \(save)")
        }
    }

    @Option(help: "Optional path to save the Swift codes for analysis")
    var save: String?
}

/// Tokenize text with the model's text tokenizer and print the ids
/// (compare with the Python AutoTokenizer output).
struct Tokenize: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "tokenize")

    @Option(help: "Model folder containing tokenizer.json")
    var model: String =
        NSString(string: "~/.cache/huggingface/hub/mlx-audio/mlx-community_OmniVoice").expandingTildeInPath

    @Argument(help: "Text to tokenize")
    var text: String

    func run() async throws {
        let tokenizer = try await AutoTokenizer.from(
            modelFolder: URL(fileURLWithPath: model))
        let ids = try tokenizer.encode(text: text, addSpecialTokens: false)
        print("ids: \(ids)")
    }
}

/// Deterministic generation (no gumbel noise) for parity with the Python
/// reference run at position_temperature=0.
struct Generate: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "generate")

    @Option var text: String
    @Option var instruct: String = "female, warm, clear voice"
    @Option var duration: Float = 5.6
    @Option var positionTemperature: Float = 0.0
    @Option var output: String
    @Option var model: String = "mlx-community/OmniVoice"

    func run() async throws {
        let omni = try await OmniVoiceModel.fromPretrained(model)
        var params = OmniVoiceGenerateParameters()
        params.numStep = 32
        params.duration = duration
        params.positionTemperature = positionTemperature
        params.classTemperature = 0.0
        params.postprocessOutput = false

        let audio = try await omni.generate(
            text: text, voice: instruct, refAudio: nil, refText: nil,
            language: nil, ovParameters: params)
        audio.eval()
        let samples = audio.asArray(Float.self)
        let rms = (samples.map { $0 * $0 }.reduce(0, +) / Float(samples.count)).squareRoot()
        print(String(format: "generated %d samples, rms=%.4f dur=%.2fs",
                     samples.count, rms, Double(samples.count) / 24000))
        let writer = try StreamingWAVWriter(url: URL(fileURLWithPath: output), sampleRate: 24000)
        try writer.writeChunk(samples)
        _ = writer.finalize()
    }
}

/// Run one forward pass on inputs saved by Python and compare logits
/// element-wise against the Python reference.
struct ForwardParity: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "forward-parity")

    @Option(help: "safetensors with input_ids [1,L,C], audio_mask [1,L], logits [1,L,C,V]")
    var data: String

    @Option(help: "Model repo")
    var model: String = "mlx-community/OmniVoice"

    func run() async throws {
        let arrays = try MLX.loadArrays(url: URL(fileURLWithPath: data))
        guard let pyIds = arrays["input_ids"], let pyMask = arrays["audio_mask"],
              let pyLogits = arrays["logits"] else {
            throw ValidationError("missing arrays in \(data)")
        }
        // Python [1, L, C] -> Swift [1, C, L]
        let inputIds = pyIds.transposed(0, 2, 1)
        let audioMask = pyMask.asType(.bool)

        let omni = try await OmniVoiceModel.fromPretrained(model)
        let logits = omni.forward(inputIds: inputIds, audioMask: audioMask, attentionMask: MLXFast.ScaledDotProductAttentionMaskMode.none)
            .asType(.float32)
        logits.eval()
        print("swift logits shape: \(logits.shape), python: \(pyLogits.shape)")

        let diff = MLX.abs(logits - pyLogits)
        let maxDiff = diff.max().item(Float.self)
        let meanDiff = diff.mean().item(Float.self)
        print(String(format: "max abs diff: %.6f, mean abs diff: %.6f", maxDiff, meanDiff))

        // Argmax agreement over the target (audio) region
        let swiftTok = MLX.argMax(logits, axis: -1)
        let pyTok = MLX.argMax(pyLogits, axis: -1)
        let agree = (swiftTok .== pyTok).asType(.float32).mean().item(Float.self)
        print(String(format: "argmax agreement: %.4f", agree))
    }
}

/// Decode audio codes (saved by Python as safetensors) with the Swift
/// OmniVoiceAudioTokenizer and report waveform stats.
struct DecodeCodes: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "decode-codes")

    @Option(help: "safetensors file containing a 'codes' array [B, T, C]")
    var codes: String

    @Option(help: "Model repo or cache path for the tokenizer")
    var model: String = "mlx-community/OmniVoice"

    @Option(help: "Output wav path")
    var output: String

    func run() async throws {
        let arrays = try MLX.loadArrays(url: URL(fileURLWithPath: codes))
        guard let raw = arrays["codes"] else {
            throw ValidationError("no 'codes' array in \(codes)")
        }
        // Python layout [B, T, C] -> Swift layout [C, T]
        let tokens = raw[0].transposed(1, 0)
        print("codes shape: \(raw.shape) -> tokens \(tokens.shape)")

        let tokenizer = try await OmniVoiceAudioTokenizer.fromPretrained(repoID: model)
        let audio = try tokenizer.decode(tokens)
        audio.eval()

        let samples = audio.asArray(Float.self)
        let rms = (samples.map { $0 * $0 }.reduce(0, +) / Float(samples.count)).squareRoot()
        let peak = samples.map { abs($0) }.max() ?? 0
        print(String(format: "decoded: %d samples, rms=%.4f peak=%.4f dur=%.2fs",
                     samples.count, rms, peak, Double(samples.count) / 24000))

        let url = URL(fileURLWithPath: output)
        let writer = try StreamingWAVWriter(url: url, sampleRate: 24000)
        try writer.writeChunk(samples)
        _ = writer.finalize()
        print("wrote \(output)")
    }
}
