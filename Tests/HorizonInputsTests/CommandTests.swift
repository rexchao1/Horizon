import simd
import Testing
@testable import HorizonInputs

@Suite struct CommandMatcherTests {
    @Test func commands() {
        let cases: [(String, VoiceCommand)] = [
            ("Focus monitor one.", .focusMonitor(1)), ("focus on screen 2", .focusMonitor(2)),
            ("Focus monitor to", .focusMonitor(2)), ("focus monitor three", .focusMonitor(3)),
            ("focus screen for", .focusMonitor(4)), ("Exit focus", .exitFocus), ("Recenter!", .recenter),
            ("Re-center", .recenter), ("next monitor", .nextMonitor), ("please pause", .playPause),
            ("Play", .playPause), ("Next track", .nextTrack), ("previous song, please", .previousTrack),
            ("Quiet on", .quietOn), ("turn off quiet mode", .quietOff),
        ]
        for (spoken, command) in cases { #expect(CommandMatcher.match(spoken) == command, "\(spoken)") }
    }

    @Test(arguments: [
        "", "please", "focus", "focus monitor", "focus monitor five", "monitor one", "focus monitor one two",
        "don't pause", "can you play that again", "the next track is great", "playing", "nextmonitor",
        "quiet", "exit", "I will recenter later",
    ])
    func everythingElse(spoken: String) {
        #expect(CommandMatcher.match(spoken) == nil)
    }
}

@Suite @MainActor struct MediaControlTests {
    private final class Fake {
        var open: Set<MediaPlayer> = []
        var playing: MediaPlayer?
        var error: Int?
        var sent: [String] = []

        @MainActor var control: MediaControl {
            MediaControl(isRunning: { self.open.contains($0) }, run: { source in
                if source.contains("player state") {
                    return .success(String(self.playing.map { source.contains($0.rawValue) } ?? false))
                }
                self.sent.append(source)
                if let code = self.error { return .failure(.init(code: code)) }
                return .success(nil)
            })
        }
    }

    @Test func neverLaunches() async {
        let fake = Fake()
        #expect(await fake.control.perform(.playPause) == .notRunning)
        fake.open = [.spotify]
        #expect(await fake.control.perform(.next, on: .music) == .notRunning)
        #expect(fake.sent.isEmpty)
    }

    @Test func choosesThePlayingPlayer() async {
        let fake = Fake()
        fake.open = [.music, .spotify]
        #expect(await fake.control.perform(.next) == .sent(.music))
        fake.playing = .spotify
        #expect(await fake.control.perform(.previous) == .sent(.spotify))
        #expect(fake.sent.last?.contains("previous track") == true)
        #expect(fake.sent.last?.contains("is running") == true)
    }

    @Test func errorsAreResults() async {
        let fake = Fake()
        fake.open = [.music]
        fake.error = -1743
        #expect(await fake.control.perform(.playPause) == .permissionDenied(.music))
        fake.error = -600
        #expect(await fake.control.perform(.playPause) == .notRunning)
        fake.error = -1708
        #expect(await fake.control.perform(.playPause) == .failed(.music, code: -1708))
    }
}

@Suite struct HeadAxesTests {
    @Test func conversionIsARotation() {
        let x = HeadMotionSample.headAxes(SIMD3(1, 0, 0)), y = HeadMotionSample.headAxes(SIMD3(0, 1, 0))
        let z = HeadMotionSample.headAxes(SIMD3(0, 0, 1))
        #expect(z == SIMD3(0, 1, 0))
        #expect(y == SIMD3(0, 0, -1))
        #expect(simd_cross(x, y) == z)
    }
}
