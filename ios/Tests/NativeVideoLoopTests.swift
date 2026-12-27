import AVFoundation

@main @MainActor struct NativeVideoLoopTests {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let movie = try await SharedMediaFixtures.create(in: root).movie
        let player = AVPlayer(url: movie)
        let loop = Task { await NativeVideoLoop.observe(player) }
        defer { loop.cancel(); player.pause() }

        func waitForEnd() async throws {
            try await wait { player.rate == 0 && player.currentTime().seconds >= 0.99 }
        }

        // Only the first play starts at a search hit.
        let hit = CMTime(value: 3, timescale: 4)
        await player.seek(to: hit, toleranceBefore: .zero, toleranceAfter: .zero)
        player.play()
        try await waitForEnd()
        let ended = ContinuousClock.now
        try await wait { player.rate > 0 && player.currentTime().seconds < 0.5 }
        precondition(ended.duration(to: .now) >= .milliseconds(900))

        try await waitForEnd()
        await player.seek(to: hit, toleranceBefore: .zero, toleranceAfter: .zero)
        try await Task.sleep(for: .milliseconds(1200))
        precondition(player.rate == 0 && player.currentTime() == hit)

        player.play()
        try await waitForEnd()
        loop.cancel()
        try await Task.sleep(for: .milliseconds(1200))
        precondition(player.rate == 0 && player.currentTime().seconds >= 0.99)
        print("Video loop: held the last frame, replayed from zero, respected seek and cancellation.")
    }

    private static func wait(until ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !ready() {
            precondition(ContinuousClock.now < deadline, "Timed out waiting for video playback")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
