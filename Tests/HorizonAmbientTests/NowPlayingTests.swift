import Foundation
import Testing
@testable import HorizonAmbient

private let now = Date(timeIntervalSince1970: 1_000_000)

private func track(_ info: [String: Any], _ player: MusicPlayer, at date: Date = now) -> NowPlaying? {
    guard case .track(let value) = NowPlayingEvent.parse(info, from: player, at: date) else { return nil }
    return value
}

@Test func spotifyGivesPosition() {
    let value = track(["Player State": "Playing", "Name": "Song", "Artist": "Band", "Duration": 200_000, "Playback Position": 12.5], .spotify)
    #expect(value == NowPlaying(player: .spotify, title: "Song", artist: "Band", isPlaying: true, position: 12.5, duration: 200, observedAt: now))
    #expect(value?.position(at: now.addingTimeInterval(10)) == 22.5)
    #expect(value?.position(at: now.addingTimeInterval(1000)) == 200)
}

@Test func appleMusicHasNoPosition() {
    let value = track(["Player State": "Paused", "Name": "Song", "Total Time": NSNumber(value: 180_500)], .appleMusic)
    #expect(value?.duration == 180.5)
    #expect(value?.position(at: now) == nil)
    #expect(value?.artist == "")
    #expect(value?.isPlaying == false)
}

@Test func unusableNotificationsAreIgnored() {
    #expect(NowPlayingEvent.parse([:], from: .spotify, at: now) == nil)
    #expect(NowPlayingEvent.parse(["Player State": "Playing"], from: .spotify, at: now) == nil)
    #expect(NowPlayingEvent.parse(["Player State": "Seeking", "Name": "x"], from: .appleMusic, at: now) == nil)
    #expect(NowPlayingEvent.parse(["Player State": "Stopped"], from: .appleMusic, at: now) == .stopped(.appleMusic))
}

@Test func thePlayingPlayerWins() {
    var model = NowPlayingModel()
    func event(_ player: MusicPlayer, _ state: String, _ seconds: TimeInterval) -> NowPlayingEvent {
        NowPlayingEvent.parse(["Player State": state, "Name": "x"], from: player, at: now.addingTimeInterval(seconds))!
    }
    model.apply(event(.spotify, "Playing", 0))
    model.apply(event(.appleMusic, "Paused", 1))
    #expect(model.current?.player == .spotify)
    model.apply(event(.spotify, "Paused", 2))
    #expect(model.current?.player == .spotify)
    model.apply(event(.spotify, "Stopped", 3))
    #expect(model.current?.player == .appleMusic)
    model.apply(event(.appleMusic, "Stopped", 4))
    #expect(model.current == nil)
}
