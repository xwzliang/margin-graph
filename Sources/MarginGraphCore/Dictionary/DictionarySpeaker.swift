import AVFoundation
import Foundation

/// Cross-platform offline pronunciation helper powered by `AVSpeechSynthesizer`.
@MainActor
public final class DictionarySpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    public static let shared = DictionarySpeaker()

    @Published public private(set) var speakingID: String?

    private var synthesizer: AVSpeechSynthesizer?
    private var activeUtterance: AVSpeechUtterance?

    public override init() {
        super.init()
    }

    private func ensureSynthesizer() -> AVSpeechSynthesizer {
        if let synthesizer {
            return synthesizer
        }
        // Create AVSpeechSynthesizer lazily so opening the lookup popover never
        // blocks the main thread spinning up the speech service until Speak is tapped.
        let created = AVSpeechSynthesizer()
        created.delegate = self
        synthesizer = created
        return created
    }

    /// Selects an appropriate BCP-47 voice language for the supplied term.
    public static func voiceLanguage(for text: String) -> String {
        DictionaryTextNormalizer.containsChinese(text) ? "zh-CN" : "en-US"
    }

    /// Builds a configured `AVSpeechUtterance` for the normalized text, or nil when empty.
    public static func makeUtterance(for rawText: String, language: String? = nil) -> AVSpeechUtterance? {
        let normalized = DictionaryTextNormalizer.normalize(rawText)
        guard !normalized.isEmpty else { return nil }
        let utterance = AVSpeechUtterance(string: normalized)
        let preferred = language ?? voiceLanguage(for: normalized)
        if let voice = AVSpeechSynthesisVoice(language: preferred) {
            utterance.voice = voice
        } else if preferred.hasPrefix("zh"), let fallback = AVSpeechSynthesisVoice(language: "zh-TW") {
            utterance.voice = fallback
        } else if preferred.hasPrefix("en"), let fallback = AVSpeechSynthesisVoice(language: "en-GB") {
            utterance.voice = fallback
        }
        return utterance
    }

    /// Speaks the normalized text using the device speaker, or stops if the same `id` is already playing.
    public func speak(_ rawText: String, id: String? = nil, language: String? = nil) {
        let normalized = DictionaryTextNormalizer.normalize(rawText)
        guard !normalized.isEmpty else { return }

        let targetID = id ?? normalized
        if speakingID == targetID, let synthesizer, synthesizer.isSpeaking || synthesizer.isPaused {
            stop()
            return
        }

        if let synthesizer, synthesizer.isSpeaking || synthesizer.isPaused {
            activeUtterance = nil
            synthesizer.stopSpeaking(at: .immediate)
        }

        guard let utterance = Self.makeUtterance(for: normalized, language: language) else { return }
        let synthesizer = ensureSynthesizer()
        activateAudioSession()
        activeUtterance = utterance
        speakingID = targetID
        synthesizer.speak(utterance)
    }

    /// Stops any active pronunciation playback.
    public func stop() {
        activeUtterance = nil
        speakingID = nil
        if let synthesizer, synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        deactivateAudioSession()
    }

    /// Stops playback only when the current utterance ID starts with the supplied prefix.
    public func stopIfPrefix(_ prefix: String) {
        guard let speakingID, speakingID.hasPrefix(prefix) else { return }
        stop()
    }

    private func activateAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true, options: [])
        #endif
    }

    private func deactivateAudioSession() {
        #if os(iOS)
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        #endif
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        handleCompletion(of: utterance)
    }

    nonisolated public func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        handleCompletion(of: utterance)
    }

    nonisolated private func handleCompletion(of utterance: AVSpeechUtterance) {
        nonisolated(unsafe) let finished = utterance
        Task { @MainActor [weak self] in
            guard let self, self.activeUtterance === finished else { return }
            self.activeUtterance = nil
            self.speakingID = nil
            self.deactivateAudioSession()
        }
    }
}
