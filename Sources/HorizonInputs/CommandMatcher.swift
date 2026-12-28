import Foundation

public enum VoiceCommand: Equatable, Sendable {
    /// 1 to 4.
    case focusMonitor(Int)
    case exitFocus, recenter, nextMonitor
    case playPause, nextTrack, previousTrack
    case quietOn, quietOff
}

/// The whole utterance must be a known phrase. Talk that merely contains one does nothing.
public enum CommandMatcher {
    public static func match(_ utterance: String) -> VoiceCommand? {
        var words = utterance.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
        if words.first == "please" { words.removeFirst() }
        if words.last == "please" { words.removeLast() }
        return phrases[words.joined(separator: " ")]
    }

    static let phrases: [String: VoiceCommand] = {
        var table: [String: VoiceCommand] = [:]
        func add(_ command: VoiceCommand, _ spoken: [String]) {
            for phrase in spoken { table[phrase] = command }
        }
        // Includes what the recogniser writes for a number that sounds like another word.
        let numbers = [["one", "1", "won"], ["two", "2", "to", "too"], ["three", "3"], ["four", "4", "for"]]
        for (index, spellings) in numbers.enumerated() {
            for n in spellings {
                for noun in ["monitor", "screen"] {
                    add(.focusMonitor(index + 1), ["focus \(noun) \(n)", "focus on \(noun) \(n)"])
                }
            }
        }
        add(.exitFocus, ["exit focus", "leave focus", "stop focus", "stop focusing", "unfocus"])
        add(.recenter, ["recenter", "re center", "recentre", "re centre", "recenter view"])
        add(.nextMonitor, ["next monitor", "next screen"])
        add(.playPause, ["play", "pause", "play pause", "play music", "pause music"])
        add(.nextTrack, ["next track", "next song", "skip track", "skip song"])
        add(.previousTrack, ["previous track", "previous song", "last track", "last song"])
        add(.quietOn, ["quiet on", "quiet mode on", "turn quiet on", "turn on quiet mode"])
        add(.quietOff, ["quiet off", "quiet mode off", "turn quiet off", "turn off quiet mode"])
        return table
    }()
}
