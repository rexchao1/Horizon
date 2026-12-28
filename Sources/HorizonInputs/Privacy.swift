import Foundation

/// The app bundle's Info.plist needs these keys before the matching `start()` or command:
///
///     NSMotionUsageDescription              AirPodsMotion
///     NSAppleEventsUsageDescription         MediaControl
///     NSMicrophoneUsageDescription          VoiceCommands
///     NSSpeechRecognitionUsageDescription   VoiceCommands
///
/// A hardened-runtime build also needs the entitlements
/// `com.apple.security.automation.apple-events` and `com.apple.security.device.audio-input`.
enum Privacy {
    static let motion = "NSMotionUsageDescription"
    static let microphone = "NSMicrophoneUsageDescription"
    static let speech = "NSSpeechRecognitionUsageDescription"

    /// macOS kills a process that asks for protected data without saying why, so ask this first:
    /// an unbundled `swift run` then gets an error instead of a crash.
    static func declares(_ keys: String...) -> Bool {
        keys.allSatisfy { Bundle.main.object(forInfoDictionaryKey: $0) != nil }
    }
}
