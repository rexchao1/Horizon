import AppKit

public enum MediaPlayer: String, CaseIterable, Sendable {
    case music = "com.apple.Music"
    case spotify = "com.spotify.client"
}

public enum MediaCommand: CaseIterable, Sendable {
    case playPause, next, previous

    var verb: String {
        switch self {
        case .playPause: "playpause"
        case .next: "next track"
        case .previous: "previous track"
        }
    }
}

public enum MediaResult: Equatable, Sendable {
    case sent(MediaPlayer)
    /// No player is open. None is ever launched.
    case notRunning
    /// The wearer refused, or has not allowed, control under Privacy & Security, Automation.
    case permissionDenied(MediaPlayer)
    case failed(MediaPlayer, code: Int)
}

/// Apple Music and Spotify over Apple Events. The first command to each app prompts; the answer is awaited
/// off the main thread, and a player that hangs is given two seconds.
///
/// AirPods stem presses already control the playing app through macOS. This does not intercept
/// them, and posts no synthetic keys.
@MainActor
public final class MediaControl {
    /// Runs AppleScript source; returns its string value or the error number.
    typealias Run = (String) -> Result<String?, ScriptError>
    struct ScriptError: Error { var code: Int }

    private let isRunning: (MediaPlayer) -> Bool
    private let run: Run
    private let mayControl: @Sendable (MediaPlayer) async -> Bool

    public convenience init() {
        self.init(isRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: $0.rawValue).isEmpty },
                  run: MediaControl.appleScript, mayControl: MediaControl.askPermission)
    }

    init(isRunning: @escaping (MediaPlayer) -> Bool, run: @escaping Run, mayControl: @escaping @Sendable (MediaPlayer) async -> Bool = { _ in true }) {
        self.mayControl = mayControl
        self.isRunning = isRunning
        self.run = run
    }

    /// With no `player`, the one that is playing, else the first one open.
    public func perform(_ command: MediaCommand, on player: MediaPlayer? = nil) async -> MediaResult {
        let running = (player.map { [$0] } ?? MediaPlayer.allCases).filter(isRunning)
        guard let first = running.first else { return .notRunning }
        var open: [MediaPlayer] = []
        for p in running where await mayControl(p) { open.append(p) }
        guard var target = open.first else { return .permissionDenied(first) }
        if open.count > 1, let playing = open.first(where: isPlaying) { target = playing }
        switch run(Self.script(command.verb, target)) {
        case .success: return .sent(target)
        case .failure(let error): return Self.result(error.code, target)
        }
    }

    private static let askPermission: @Sendable (MediaPlayer) async -> Bool = { player in
        await Task.detached {
            let target = NSAppleEventDescriptor(bundleIdentifier: player.rawValue)
            return AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true) == noErr
        }.value
    }

    private func isPlaying(_ player: MediaPlayer) -> Bool {
        if case .success(let state) = run(Self.script("return (player state is playing) as text", player)) {
            return state == "true"
        }
        return false
    }

    /// The script checks again, so a player that quit a moment ago is not reopened.
    static func script(_ statement: String, _ player: MediaPlayer) -> String {
        """
        if application id "\(player.rawValue)" is running then
            with timeout of 2 seconds
                tell application id "\(player.rawValue)"
                    \(statement)
                end tell
            end timeout
        else
            error number -600
        end if
        """
    }

    static func result(_ code: Int, _ player: MediaPlayer) -> MediaResult {
        switch code {
        // errAEEventNotPermitted, errAEEventWouldRequireUserConsent.
        case -1743, -1744: .permissionDenied(player)
        // procNotFound: it quit.
        case -600: .notRunning
        default: .failed(player, code: code)
        }
    }

    private static func appleScript(_ source: String) -> Result<String?, ScriptError> {
        var error: NSDictionary?
        let value = NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error { return .failure(ScriptError(code: error[NSAppleScript.errorNumber] as? Int ?? 0)) }
        return .success(value?.stringValue)
    }
}
