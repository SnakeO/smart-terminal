import AVFoundation
import Speech

/// Captures the microphone and transcribes it with SFSpeechRecognizer while the push-to-talk key is
/// held. On-device by default. Audio stays in memory; nothing is written to disk.
@MainActor
final class SpeechTranscriber {
    enum Failure: Error, Equatable {
        case notAuthorized, recognizerUnavailable, onDeviceUnavailable, noAudio
    }

    /// Live partial transcript, for the HUD.
    var onPartial: ((String) -> Void)?

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var latest = ""
    private var finalContinuation: CheckedContinuation<String, Never>?

    /// Holds a non-Sendable request so the audio-thread tap block can append to it under Swift 6.
    private final class Sink: @unchecked Sendable {
        let request: SFSpeechAudioBufferRecognitionRequest
        init(_ r: SFSpeechAudioBufferRecognitionRequest) { request = r }
        func append(_ buffer: AVAudioPCMBuffer) { request.append(buffer) }
    }

    static func authorizationStatus() -> (speech: Bool, mic: Bool) {
        (SFSpeechRecognizer.authorizationStatus() == .authorized,
         AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
    }

    static func requestAuthorization() async -> Bool {
        let speech = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0 == .authorized) }
        }
        let mic = await AVCaptureDevice.requestAccess(for: .audio)
        return speech && mic
    }

    func start(localeID: String?, onDeviceOnly: Bool, contextualStrings: [String]) throws {
        let auth = Self.authorizationStatus()
        guard auth.speech, auth.mic else { throw Failure.notAuthorized }
        let rec = (localeID.flatMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) }) ?? SFSpeechRecognizer()
        guard let rec, rec.isAvailable else { throw Failure.recognizerUnavailable }
        if onDeviceOnly, !rec.supportsOnDeviceRecognition { throw Failure.onDeviceUnavailable }

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = onDeviceOnly
        req.taskHint = .dictation
        req.addsPunctuation = true
        req.contextualStrings = contextualStrings
        request = req
        latest = ""

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noAudio }
        let sink = Sink(req)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in sink.append(buffer) }
        engine.prepare()
        try engine.start()

        task = rec.recognitionTask(with: req) { [weak self] result, error in
            let text = result?.bestTranscription.formattedString            // Sendable snapshot
            let isFinal = result?.isFinal ?? (error != nil)
            Task { @MainActor in self?.ingest(text: text, isFinal: isFinal) }
        }
    }

    private func ingest(text: String?, isFinal: Bool) {
        if let text, !text.isEmpty { latest = text; onPartial?(text) }
        if isFinal, let c = finalContinuation { finalContinuation = nil; c.resume(returning: latest) }
    }

    /// Stops capture and returns the final transcript (waiting up to `timeout` for a final result).
    func finish(timeout: TimeInterval = 8) async -> String {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        request?.endAudio()
        let result = await withCheckedContinuation { (c: CheckedContinuation<String, Never>) in
            finalContinuation = c
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeout))
                if let pending = self.finalContinuation { self.finalContinuation = nil; pending.resume(returning: self.latest) }
            }
        }
        cleanup()
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func cancel() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        task?.cancel()
        if let c = finalContinuation { finalContinuation = nil; c.resume(returning: "") }
        cleanup()
    }

    private func cleanup() { task = nil; request = nil }
}
