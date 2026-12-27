import AVFoundation
import Combine
import SwiftUI

struct NativeVideoLoop: ViewModifier {
    let player: AVPlayer?
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        let activePlayer = scenePhase == .active ? player : nil
        content.task(id: activePlayer) {
            if let activePlayer { await Self.observe(activePlayer) }
        }
    }

    @MainActor static func observe(_ player: AVPlayer) async {
        guard let item = player.currentItem else { return }
        let center = NotificationCenter.default
        let ended = center.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
        let jumped = center.publisher(for: AVPlayerItem.timeJumpedNotification, object: item)
        // A seek or manual replay during the hold supersedes the previous ending.
        let events = ended.merge(with: jumped).debounce(for: .seconds(1), scheduler: DispatchQueue.main)
        for await event in events.values where event.name == AVPlayerItem.didPlayToEndTimeNotification {
            guard !Task.isCancelled, player.currentItem === item else { return }
            guard item.status == .readyToPlay, player.timeControlStatus == .paused else { continue }
            let rewound = await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            if rewound && !Task.isCancelled && player.currentItem === item { player.play() }
        }
    }
}
