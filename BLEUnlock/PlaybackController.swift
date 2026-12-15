import AppKit
import ScriptingBridge

// Scripting Bridge supplies these selectors dynamically from each app's dictionary.
// No global play/pause toggle: a different foreground app must never receive play.
@objc private protocol PlayerCommands {
    @objc optional var playerState: UInt32 { get }
    @objc optional var currentTrack: SBObject { get }
    @objc optional var playerPosition: Double { get }
    @objc optional func pause()
    @objc optional func playOnce(_ once: Bool)
    @objc optional func play()
}

@objc private protocol TrackIdentity {
    @objc optional var persistentID: String { get }
    @objc optional var spotifyUrl: String { get }
}

extension SBApplication: PlayerCommands {}
extension SBObject: TrackIdentity {}

protocol PlaybackTarget: AnyObject {
    var isPlaying: Bool { get }
    var pausedPosition: Double? { get }
    var trackID: String? { get }
    func pause()
    func resume()
}

private final class PlaybackErrorHandler: NSObject, SBApplicationDelegate {
    var failed = false
    func eventDidFail(_ event: UnsafePointer<AppleEvent>, withError error: Error) -> Any? {
        failed = true
        return nil
    }
}

private final class RunningPlayer: PlaybackTarget {
    private let process: NSRunningApplication
    private let app: SBApplication
    private var commands: PlayerCommands { app }
    private let errors = PlaybackErrorHandler()

    init?(_ process: NSRunningApplication) {
        guard !process.isTerminated, let app = SBApplication(processIdentifier: process.processIdentifier) else { return nil }
        self.process = process
        self.app = app
        app.timeout = 120 // Apple event timeout in ticks (2 seconds)
        app.delegate = errors
    }

    private var available: Bool { !errors.failed && !process.isTerminated }
    var isPlaying: Bool { available && commands.playerState == 0x6B505350 && available } // kPSP
    var pausedPosition: Double? {
        guard available, commands.playerState == 0x6B505370, // kPSp
              let position = commands.playerPosition, available, position.isFinite else { return nil }
        return position
    }
    var trackID: String? {
        guard available, let track = commands.currentTrack as TrackIdentity? else { return nil }
        let id = process.bundleIdentifier == "com.apple.Music" ? track.persistentID : track.spotifyUrl
        guard available, let id, !id.isEmpty else { return nil }
        return id
    }
    func pause() { if available { commands.pause?() } }
    func resume() {
        guard available else { return }
        if process.bundleIdentifier == "com.apple.Music" {
            commands.playOnce?(false)
        } else {
            commands.play?()
        }
    }
}

// Accessed exclusively on PlaybackController's serial queue.
struct PlaybackSession {
    private var paused: (player: PlaybackTarget, track: String, position: Double)?

    mutating func pause(_ players: @autoclosure () -> [PlaybackTarget], isCurrent: () -> Bool = { true }) {
        guard paused == nil, isCurrent() else { return }
        let playing = players().filter { $0.isPlaying }
        guard playing.count == 1, let player = playing.first, let track = player.trackID,
              player.isPlaying, isCurrent() else { return }
        player.pause()
        guard let position = player.pausedPosition, player.trackID == track else { return }
        paused = (player, track, position)
    }

    mutating func resume(isCurrent: () -> Bool = { true }) {
        guard let previous = paused, isCurrent() else { return }
        paused = nil
        let player = previous.player
        guard player.trackID == previous.track, let position = player.pausedPosition,
              abs(position - previous.position) < 0.5 else { return }
        guard isCurrent() else { return }
        player.resume()
    }
}

final class PlaybackController {
    private let queue = DispatchQueue(label: "BLEUnlock.playback", qos: .userInitiated)
    private var session = PlaybackSession()

    // A permission prompt may outlive the lock. Recheck intent after Apple events.
    private let lock = NSLock()
    private var generation = 0

    private func nextRequest() -> () -> Bool {
        lock.lock()
        generation &+= 1
        let request = generation
        lock.unlock()
        return {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.generation == request
        }
    }

    func pauseIfPlaying() {
        let isCurrent = nextRequest()
        let players = ["com.apple.Music", "com.spotify.client"].flatMap {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0)
        }
        queue.async {
            self.session.pause(players.compactMap(RunningPlayer.init), isCurrent: isCurrent)
        }
    }

    func resumeIfPausedByUs() {
        let isCurrent = nextRequest()
        queue.async { self.session.resume(isCurrent: isCurrent) }
    }

    func cancel() {
        _ = nextRequest()
        queue.async { self.session = PlaybackSession() }
    }
}
