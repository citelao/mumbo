import AVFoundation
import os
import Testing
@testable import Mumbo

/// These play silence through the real audio engine.
@Suite(.timeLimit(.minutes(1)))
struct VoicePlayerTests {
    let voices = FakeVoices()

    /// Without this, iOS silences us when the phone locks. The Simulator doesn't, so only this would notice.
    @Test func isAllowedToPlayInTheBackground() {
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String]
        #expect(modes?.contains("audio") == true)
        #expect(modes?.contains("voip") == true) // or iOS refuses to start calls
    }

    @Test func buffersHoldEverySampleAsAFloat() {
        let buffer = VoicePlayer.buffer([-32768, 0, 16384])
        #expect(buffer.frameLength == 3)
        #expect((0..<3).map { buffer.floatChannelData![0][$0] } == [-1, 0, 0.5])
    }

    /// Asking for more than it plays would leave voices further and further behind.
    @Test func voicesDoNotFallBehind() async throws {
        let player = voices.player()
        try player.start()
        defer { player.stop() }
        await voices.waitForAsks(100)

        let asked = Double(voices.asked) * 0.01 // seconds
        let time = try #require(player.player.lastRenderTime.flatMap(player.player.playerTime))
        let played = Double(time.sampleTime) / time.sampleRate
        #expect(asked - played < 0.15) // 40 ms queued, plus what the hardware holds
    }

    /// Stopping can deadlock with a piece that's just finishing, so try many times.
    @Test func stopsAskingOnceStopped() async throws {
        for _ in 0..<20 {
            let voices = FakeVoices()
            let player = voices.player()
            try player.start()
            await voices.waitForAsks(6) // 4 to start with, then as each finishes
            player.stop()
            #expect(!player.engine.isRunning)

            let asked = voices.asked
            player.queue.sync {} // let anything still waiting run
            #expect(voices.asked == asked)
        }
    }

    @Test func stopsAskingOnceThereIsNoMore() throws {
        voices.next = { nil }
        let player = voices.player()
        try player.start()
        player.stop()
        #expect(voices.asked == 4) // once for each it tries to queue at the start
        #expect(voices.errors == 0)
    }

    @Test func anErrorStopsPlayingAndIsReportedOnce() throws {
        voices.next = { throw SessionError.Failed(reason: "Bad audio") }
        let player = voices.player()
        try player.start()
        player.stop()
        #expect(voices.asked == 1)
        #expect(voices.errors == 1)
    }

    /// As the system does when headphones come or go.
    private func changeOutput(of engine: AVAudioEngine) {
        NotificationCenter.default.post(name: .AVAudioEngineConfigurationChange, object: engine)
    }

    @Test func reportsOutputChangesUntilStopped() throws {
        let player = voices.player()
        try player.start()
        changeOutput(of: player.engine)
        #expect(voices.outputChanges == 1)

        player.stop()
        changeOutput(of: player.engine)
        #expect(voices.outputChanges == 1)
    }

    @Test func ignoresOtherPlayersOutputChanges() throws {
        let player = voices.player()
        try player.start()
        defer { player.stop() }
        changeOutput(of: AVAudioEngine())
        #expect(voices.outputChanges == 0)
    }

    /// A sound in another format would crash the app when played.
    @Test(arguments: Sound.allCases) func soundsAreInTheFormatWePlay(sound: Sound) throws {
        #expect(try AVAudioFile(forReading: sound.url).processingFormat == VoicePlayer.soundFormat)
    }

    private func isPlayingSound(_ player: VoicePlayer) -> Bool { player.queue.sync { player.isPlayingSound } }

    @Test(arguments: Sound.allCases) func soundsPlayOverTheVoicesThenFinish(sound: Sound) async throws {
        let player = voices.player()
        try player.start()
        defer { player.stop() }
        player.play(sound)
        #expect(isPlayingSound(player))

        let asked = voices.asked
        let started = ContinuousClock.now
        while isPlayingSound(player), !Task.isCancelled { try await Task.sleep(for: .milliseconds(20)) }
        #expect(ContinuousClock.now - started > .milliseconds(500)) // they last 0.7 seconds
        #expect(voices.asked > asked + 40)
    }

    @Test func finishingPlaysTheWholeSoundThenStops() async throws {
        let player = voices.player()
        try player.start()
        player.play(.join) // which shouldn't delay it

        let started = ContinuousClock.now
        await player.finish(playing: .leave)
        #expect(ContinuousClock.now - started > .milliseconds(690))
        #expect(ContinuousClock.now - started < .milliseconds(1300))
        #expect(!player.engine.isRunning)
    }

    /// Such as when it couldn't start.
    @Test func finishingWithoutHavingStartedDoesNotWait() async {
        let started = ContinuousClock.now
        await voices.player().finish(playing: .leave)
        #expect(ContinuousClock.now - started < .milliseconds(300))
    }

    /// Stopping can deadlock with a sound that's still playing.
    @Test func stopsDuringASound() async throws {
        for _ in 0..<20 {
            let player = voices.player()
            try player.start()
            player.play(.join)
            await voices.waitForAsks(6)
            player.stop()
            player.play(.leave) // nor should this do anything
        }
    }

    @Test func playingDoesNotKeepItAlive() async throws {
        weak var released: VoicePlayer?
        do {
            let player = voices.player()
            released = player
            try player.start()
            await voices.waitForAsks(6)
        }
        // A callback may still be using it for a moment.
        while released != nil, !Task.isCancelled { await Task.yield() }
        #expect(released == nil)
    }
}

/// Set `next` before playing; the rest is safe to use at any time.
final class FakeVoices: @unchecked Sendable {
    var next: () throws -> [Int16]? = { Array(repeating: 0, count: 480) } // 10 ms of silence
    private let counts = OSAllocatedUnfairLock(initialState: (asked: 0, errors: 0, outputChanges: 0))
    private let asks = AsyncStream.makeStream(of: Void.self)
    var asked: Int { counts.withLock { $0.asked } }
    var errors: Int { counts.withLock { $0.errors } }
    var outputChanges: Int { counts.withLock { $0.outputChanges } }

    func nextAudio() throws -> [Int16]? {
        counts.withLock { $0.asked += 1 }
        asks.continuation.yield()
        return try next()
    }

    /// Waits until `nextAudio` has been called `count` times, not counting earlier waits.
    func waitForAsks(_ count: Int) async {
        for await _ in asks.stream.prefix(count) {}
    }

    func player() -> VoicePlayer {
        VoicePlayer(
            nextAudio: { [self] in try nextAudio() },
            onError: { [self] _ in counts.withLock { $0.errors += 1 } },
            onOutputChange: { [self] in counts.withLock { $0.outputChanges += 1 } })
    }
}
