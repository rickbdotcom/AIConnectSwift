import AVFoundation
import Observation

/// Reads narrations aloud. Text can arrive in pieces as the model writes it: each finished sentence is spoken
/// right away, so the voice starts long before the whole answer is in.
@MainActor
@Observable
final class Narrator: NSObject {
  /// The place being read aloud, if any.
  private(set) var speakingID: String?

  @ObservationIgnored private let synthesizer = AVSpeechSynthesizer()
  @ObservationIgnored private var pending: Set<ObjectIdentifier> = []
  @ObservationIgnored private var buffer = ""
  @ObservationIgnored private var isFinished = true

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  /// Starts a new narration, cutting off the one before.
  func begin(_ id: String) {
    stop()
    speakingID = id
    isFinished = false
  }

  func feed(_ text: String) {
    guard speakingID != nil, !isFinished else { return }
    buffer += text
    // Cut after the last sentence end: punctuation followed by a space, or a line break.
    // "1.2 km" or "St.Louis" stay whole because no space follows the dot.
    var cut: String.Index?
    var index = buffer.startIndex
    while index < buffer.endIndex {
      let next = buffer.index(after: index)
      let character = buffer[index]
      if character.isNewline || (".!?".contains(character) && next < buffer.endIndex && buffer[next].isWhitespace) {
        cut = next
      }
      index = next
    }
    if let cut {
      speak(String(buffer[..<cut]))
      buffer = String(buffer[cut...])
    }
  }

  /// No more text is coming: speaks what is left.
  func finish() {
    guard speakingID != nil, !isFinished else { return }
    speak(buffer)
    buffer = ""
    isFinished = true
    if pending.isEmpty { ended() }
  }

  func stop() {
    buffer = ""
    isFinished = true
    pending.removeAll()
    synthesizer.stopSpeaking(at: .immediate)
    if speakingID != nil { ended() }
  }

  private func speak(_ text: String) {
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    if pending.isEmpty { activateAudio() }
    let utterance = AVSpeechUtterance(string: text)
    utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
    pending.insert(ObjectIdentifier(utterance))
    synthesizer.speak(utterance)
  }

  private func utteranceEnded(_ id: ObjectIdentifier) {
    // Utterances cut off by `stop` were already forgotten.
    guard pending.remove(id) != nil else { return }
    if pending.isEmpty && isFinished { ended() }
  }

  private func ended() {
    speakingID = nil
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
  }

  /// Lowers music and pauses podcasts while speaking, as a navigation prompt does, in the car too.
  private func activateAudio() {
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.playback, mode: .voicePrompt,
                             options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
    try? session.setActive(true)
  }
}

extension Narrator: AVSpeechSynthesizerDelegate {
  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in self.utteranceEnded(id) }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    let id = ObjectIdentifier(utterance)
    Task { @MainActor in self.utteranceEnded(id) }
  }
}
