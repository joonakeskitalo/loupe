import Foundation
import SwiftUI

/// The transport surface a video backend must expose so the viewer's control
/// bar and keyboard shortcuts can drive it without caring which engine decodes
/// the frames.
///
/// Loupe has two backends: `VideoController` (AVFoundation) handles everything
/// the system can demux — mov/mp4/m4a and friends — while `MPVController`
/// (libmpv) handles the containers AVFoundation can't, notably Matroska
/// (`.mkv`) and WebM (`.webm`). Both publish the same observable state and the
/// same commands, so `MediaViewer` binds to either through this protocol.
///
/// Refines `ObservableObject` so SwiftUI redraws on state changes, and is
/// `@MainActor` because all playback state is touched from the main actor.
@MainActor
protocol PlaybackController: ObservableObject {
    /// Whether playback is currently running.
    var isPlaying: Bool { get }
    /// Current playback position in seconds.
    var currentTime: Double { get }
    /// Total duration in seconds (0 until known; reported asynchronously).
    var duration: Double { get }
    /// Output volume, 0...1. Persisted across videos and launches.
    var volume: Double { get set }

    /// The group that mirrors this player's transport onto its siblings when
    /// the multi-video "keep in sync" option is on. `nil` outside the grid.
    var syncGroup: PlaybackSyncGroup? { get set }

    /// Seek to an absolute time in seconds. Does not propagate to a sync group;
    /// it's what the group itself uses to align followers.
    func seek(to seconds: Double)

    /// Toggle play/pause.
    func togglePlay()
    /// Begin playback.
    func play()
    /// Pause playback.
    func pause()

    /// Swap in a new file, resetting transport state.
    func load(url: URL)
    /// Stop playback and release observers/resources.
    func teardown()

    /// Seek to a fraction (0...1) of the total duration. No-op until the
    /// duration is known.
    func seek(toFraction fraction: Double)
    /// Skip forward (positive) or backward (negative) by a number of seconds.
    func skip(by seconds: Double)
    /// Step by a number of frames (negative = backward). Pauses first so the
    /// step is frame-accurate.
    func stepFrame(by count: Int)

    /// Called when the user starts dragging the scrubber.
    func beginScrubbing()
    /// Called continuously while the scrubber is dragged.
    func scrub(to seconds: Double)
    /// Called when the user releases the scrubber.
    func endScrubbing()
}

extension PlaybackController {
    /// Seeks in response to a sideways scroll over the video. Fingers moving
    /// left (negative `dx`) seek backward, right (positive) seek forward. The step
    /// scales with the clip length so long videos are still easy to traverse.
    func scrubByScroll(dx: Double) {
        let perPoint = max(0.05, duration / 1500)
        skip(by: dx * perPoint)
    }
}

/// Shared persistence for the video player volume so every player starts at the
/// level the user last chose.
enum PlaybackVolume {
    private static let key = "videoVolume"

    static var stored: Double {
        get {
            guard UserDefaults.standard.object(forKey: key) != nil else { return 1 }
            return min(max(UserDefaults.standard.double(forKey: key), 0), 1)
        }
        set { UserDefaults.standard.set(min(max(newValue, 0), 1), forKey: key) }
    }
}

/// Keeps several players (the tiles of the multi-item viewer) in step. When the
/// "sync" option is on, play/pause/seek/scrub/frame-step on any member is
/// mirrored to the others, and a slow timer pulls members that have drifted
/// apart while playing back to the first playing member's position.
@MainActor
final class PlaybackSyncGroup {
    static let defaultsKey = "syncMultiVideoPlayback"
    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    /// Playback positions further apart than this (seconds) get corrected.
    private static let driftThreshold = 0.4

    private struct Member { weak var object: AnyObject? }
    private var members: [Member] = []
    /// Set while mirroring an action, so followers don't echo it back.
    private var isPropagating = false
    private var timer: Timer?

    private var live: [any PlaybackController] {
        members.compactMap { $0.object as? any PlaybackController }
    }

    func register(_ controller: any PlaybackController) {
        members.removeAll { $0.object == nil }
        if !members.contains(where: { $0.object === controller }) {
            members.append(Member(object: controller))
        }
        controller.syncGroup = self
        startTimer()
    }

    func unregister(_ controller: any PlaybackController) {
        members.removeAll { $0.object == nil || $0.object === controller }
        controller.syncGroup = nil
        if members.isEmpty { stopTimer() }
    }

    /// Runs `action` on every member except `source`, if sync is enabled.
    func propagate(from source: any PlaybackController,
                   _ action: (any PlaybackController) -> Void) {
        guard Self.isEnabled, !isPropagating else { return }
        isPropagating = true
        defer { isPropagating = false }
        for member in live where (member as AnyObject) !== (source as AnyObject) {
            action(member)
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.correctDrift() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func correctDrift() {
        guard Self.isEnabled, !isPropagating else { return }
        let playing = live.filter { $0.isPlaying }
        guard let reference = playing.first else { return }
        isPropagating = true
        defer { isPropagating = false }
        for member in playing.dropFirst()
        where abs(member.currentTime - reference.currentTime) > Self.driftThreshold {
            member.seek(to: reference.currentTime)
        }
    }
}

private struct PlaybackSyncGroupKey: EnvironmentKey {
    static var defaultValue: PlaybackSyncGroup? { nil }
}

extension EnvironmentValues {
    /// The sync group of the enclosing multi-item grid, if any.
    var playbackSyncGroup: PlaybackSyncGroup? {
        get { self[PlaybackSyncGroupKey.self] }
        set { self[PlaybackSyncGroupKey.self] = newValue }
    }
}
