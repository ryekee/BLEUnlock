// Run with swiftc BLEUnlock/PlaybackController.swift tests/Playback/main.swift -o /tmp/test-playback
// No live media, app discovery or Apple events.
final class Player: PlaybackTarget {
    var isPlaying = true
    var position = 14.0
    var pausedPosition: Double? { isPlaying ? nil : position }
    var trackID: String? = "A"
    var acceptsPause = true
    var pauses = 0
    var resumes = 0
    func pause() {
        pauses += 1
        if acceptsPause { isPlaying = false }
    }
    func resume() { resumes += 1; isPlaying = true }
}

var session = PlaybackSession()
let p = Player()
session.resume()
session.pause([p, Player()])
precondition(p.pauses == 0)
p.isPlaying = false
session.pause([p])
session.resume()
precondition(p.resumes == 0)
p.isPlaying = true
p.acceptsPause = false
session.pause([p])
p.isPlaying = false
session.resume()
precondition(p.resumes == 0)
p.acceptsPause = true
p.isPlaying = true
session.pause([p])
p.trackID = "B"
session.resume()
precondition(p.resumes == 0)
p.isPlaying = true
session.pause([p])
p.position += 10
session.resume()
precondition(p.resumes == 0)
p.isPlaying = true
session.pause([p])
p.isPlaying = true
session.resume()
precondition(p.resumes == 0)
session.pause([p])
session.pause([p])
session.resume()
session.resume()
precondition(p.resumes == 1)
p.trackID = nil
session.pause([p])
session.resume()
precondition(p.isPlaying && p.resumes == 1)
let other = Player()
session.pause([other], isCurrent: { false })
precondition(other.pauses == 0)
session.pause([other])
session.resume(isCurrent: { false })
precondition(other.resumes == 0)
session.resume()
precondition(other.resumes == 1)
print("Playback session checks passed")
