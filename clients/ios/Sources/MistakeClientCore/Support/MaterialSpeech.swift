import Foundation

#if canImport(AVFoundation)
  import AVFoundation
#endif

@MainActor
public final class MaterialSpeech {
  public static let shared = MaterialSpeech()
  public private(set) var generation = 0
  #if canImport(AVFoundation)
    private let synthesizer = AVSpeechSynthesizer()
  #endif
  public init() {}
  public func stop() {
    generation += 1
    #if canImport(AVFoundation)
      synthesizer.stopSpeaking(at: .immediate)
    #endif
  }
  public func speak(visibleText: String, speed: Double = 0.4) -> Bool {
    stop()
    guard !visibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
    #if canImport(AVFoundation)
      guard let voice = AVSpeechSynthesisVoice(language: "zh-CN") else { return false }
      let utterance = AVSpeechUtterance(string: String(visibleText.prefix(12000)))
      utterance.voice = voice
      utterance.rate = Float(min(0.7, max(0.2, speed)))
      synthesizer.speak(utterance)
      return true
    #else
      return false
    #endif
  }
}
