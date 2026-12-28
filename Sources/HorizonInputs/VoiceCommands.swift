import AVFoundation
import Speech

public enum VoiceError: Error, Equatable, Sendable {
    case missingUsageDescription
    case microphoneDenied
    case speechDenied
    /// No recogniser for this locale, or none that works without sending audio away.
    case onDeviceUnsupported
    case noMicrophone
    case notStarted
    case failed(String)
}

public struct VoiceResult: Equatable, Sendable {
    public var transcript: String
    /// Nil when the words were not a command.
    public var command: VoiceCommand?
}

/// Push-to-talk, recognised on this Mac only. `start` once to opt in, then `begin` and `end`
/// around each utterance. The microphone is open only between those two.
@MainActor
public final class VoiceCommands {
    /// Delivered once per utterance, shortly after `end`.
    public var onResult: ((Result<VoiceResult, VoiceError>) -> Void)?
    public var isListening: Bool { engine != nil }

    private let locale: Locale
    private var recognizer: SFSpeechRecognizer?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    /// Tells a late callback from an old utterance apart.
    private var utterance = 0
    private var held = false
    private var outcome: Result<VoiceResult, VoiceError>?

    /// The phrases are English.
    public init(locale: Locale = Locale(identifier: "en-US")) { self.locale = locale }

    /// Asks for speech and microphone permission. Records nothing.
    public func start() async throws(VoiceError) {
        guard Privacy.declares(Privacy.microphone, Privacy.speech) else { throw .missingUsageDescription }
        guard await Self.speechAuthorization() == .authorized else { throw .speechDenied }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw .microphoneDenied }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition else {
            throw .onDeviceUnsupported
        }
        self.recognizer = recognizer
    }

    public func stop() {
        cancel()
        recognizer = nil
    }

    public func begin() throws(VoiceError) {
        guard let recognizer else { throw .notStarted }
        guard !isListening else { return }
        cancel()
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false

        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        // Installing a tap on a missing input raises an exception that Swift cannot catch.
        guard format.sampleRate > 0, format.channelCount > 0 else { throw .noMicrophone }
        Self.tap(engine.inputNode, format, into: request)
        engine.prepare()
        do { try engine.start() } catch {
            engine.inputNode.removeTap(onBus: 0)
            throw .failed(error.localizedDescription)
        }
        self.engine = engine
        self.request = request
        held = true
        let current = utterance
        task = Self.recognise(recognizer, request) { [weak self] outcome in
            Task { @MainActor in self?.finish(outcome, utterance: current) }
        }
    }

    public func end() {
        guard held else { return }
        held = false
        closeMicrophone()
        request?.endAudio()
        deliver()
    }

    private func finish(_ outcome: Result<VoiceResult, VoiceError>, utterance: Int) {
        guard utterance == self.utterance else { return }
        self.outcome = outcome
        // The recogniser can finish on its own. Nothing acts until the button is let go.
        if held { closeMicrophone() } else { deliver() }
    }

    private func deliver() {
        guard let outcome else { return }
        cancel()
        onResult?(outcome)
    }

    private func closeMicrophone() {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
    }

    private func cancel() {
        utterance += 1
        held = false
        outcome = nil
        closeMicrophone()
        task?.cancel()
        task = nil
        request = nil
    }

    // These run their closures off the main thread, so they are kept out of the actor.

    private nonisolated static func speechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { done in
            SFSpeechRecognizer.requestAuthorization { done.resume(returning: $0) }
        }
    }

    private nonisolated static func tap(_ input: AVAudioInputNode, _ format: AVAudioFormat,
                                        into request: SFSpeechAudioBufferRecognitionRequest) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
    }

    private nonisolated static func recognise(
        _ recognizer: SFSpeechRecognizer, _ request: SFSpeechAudioBufferRecognitionRequest,
        done: @escaping @Sendable (Result<VoiceResult, VoiceError>) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                let text = result.bestTranscription.formattedString
                done(.success(VoiceResult(transcript: text, command: CommandMatcher.match(text))))
            } else if let error {
                done(.failure(.failed(error.localizedDescription)))
            }
        }
    }
}
