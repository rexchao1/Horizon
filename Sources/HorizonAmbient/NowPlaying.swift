import Foundation

public enum MusicPlayer: String, Sendable, CaseIterable {
    case appleMusic, spotify

    public var title: String { self == .appleMusic ? "Apple Music" : "Spotify" }
    /// The player posts this to every app on the Mac; hearing it needs no permission.
    var notificationName: Notification.Name {
        Notification.Name(self == .appleMusic ? "com.apple.Music.playerInfo" : "com.spotify.client.PlaybackStateChanged")
    }
}

public struct NowPlaying: Sendable, Equatable {
    public var player: MusicPlayer
    public var title: String
    public var artist: String
    public var isPlaying: Bool
    /// Seconds into the track at `observedAt`. `nil` when the player does not say: Apple Music never does.
    public var position: TimeInterval?
    public var duration: TimeInterval?
    public var observedAt: Date

    public func position(at now: Date) -> TimeInterval? {
        guard let position else { return nil }
        let value = isPlaying ? position + max(0, now.timeIntervalSince(observedAt)) : position
        return min(max(0, value), duration ?? .greatestFiniteMagnitude)
    }
}

public enum NowPlayingEvent: Sendable, Equatable {
    case track(NowPlaying)
    case stopped(MusicPlayer)

    /// Reads a player's notification. `nil` when it says nothing usable.
    public static func parse(_ userInfo: [AnyHashable: Any], from player: MusicPlayer, at now: Date) -> NowPlayingEvent? {
        func number(_ key: String) -> Double? { (userInfo[key] as? NSNumber)?.doubleValue }
        let isPlaying: Bool
        switch userInfo["Player State"] as? String {
        case "Playing": isPlaying = true
        case "Paused": isPlaying = false
        case "Stopped": return .stopped(player)
        default: return nil
        }
        guard let title = userInfo["Name"] as? String, !title.isEmpty else { return nil }
        // Lengths are in milliseconds; Spotify's position is already in seconds.
        let length = number(player == .appleMusic ? "Total Time" : "Duration").map { $0 / 1000 }
        return .track(NowPlaying(
            player: player, title: title, artist: userInfo["Artist"] as? String ?? "", isPlaying: isPlaying,
            position: player == .spotify ? number("Playback Position") : nil,
            duration: length.flatMap { $0 > 0 ? $0 : nil }, observedAt: now
        ))
    }
}

/// Picks what to show when both players have something: the one playing, else the latest heard.
public struct NowPlayingModel: Sendable {
    private var tracks: [MusicPlayer: NowPlaying] = [:]

    public init() {}

    public var current: NowPlaying? {
        tracks.values.max { ($0.isPlaying ? 1 : 0, $0.observedAt) < ($1.isPlaying ? 1 : 0, $1.observedAt) }
    }

    public mutating func apply(_ event: NowPlayingEvent) {
        switch event {
        case .track(let track): tracks[track.player] = track
        case .stopped(let player): tracks[player] = nil
        }
    }
}

/// Listens to both players. It knows nothing until one of them next changes.
@MainActor
public final class NowPlayingObserver: NSObject {
    private var model = NowPlayingModel()
    private let onChange: (NowPlaying?) -> Void

    public init(onChange: @escaping (NowPlaying?) -> Void) {
        self.onChange = onChange
        super.init()
        for player in MusicPlayer.allCases {
            // Horizon is rarely the active app, and by default delivery waits until it is.
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(receive), name: player.notificationName, object: nil, suspensionBehavior: .deliverImmediately
            )
        }
    }

    deinit { DistributedNotificationCenter.default().removeObserver(self) }

    @objc private func receive(_ notification: Notification) {
        guard let player = MusicPlayer.allCases.first(where: { $0.notificationName == notification.name }),
              let event = NowPlayingEvent.parse(notification.userInfo ?? [:], from: player, at: Date())
        else { return }
        let before = model.current
        model.apply(event)
        if model.current != before { onChange(model.current) }
    }
}
