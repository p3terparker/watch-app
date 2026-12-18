import Foundation

// The universal queue and the music apps (UpNext.swift). Watch can't see or edit Music's or Spotify's own queue, so while
// one of their songs is the queue's current item it waits for that song to end, pauses the app (which has already moved
// on to its own next song), plays the queue's next item, and hands back to the app when the queue runs out. These rules
// decide what each report from the app means, and where Play Next / Play Later go. Pure, so test.sh covers it.
enum Handoff {
    // How close to its end a song must have been for a change of song to count as it finishing.
    static let endMargin: Double = 3

    enum Event: Equatable {
        case none        // the same song (paused, resumed, sought), or another app's report
        case finished    // it played to its end: pause the app, go on with the queue
        case skipped     // moved on early while the app was in the background (media keys, AirPods, Control Center)
        case detached    // you picked something else in the app itself, or it quit: stop following it — never fight you
    }

    // `song`: the song Watch follows in `app`, as last reported. `report`: the app's new state (nil: it stopped or went
    // quiet). `fallback`: how far into the song Watch reckons it is when the app gave no position.
    // 4.0: `musicApp` is false for every other app (a browser tab, QuickTime, Podcasts…). Those often just stop at the end of
    // their video instead of moving on, so "paused at the end" counts as finished for every app; and when such an app's report
    // goes away early (the tab closed, the page changed) Watch lets go rather than waiting for it forever.
    static func judge(song: NowPlayingInfo, report: NowPlayingInfo?, app: String, now: Date, fallback: Double?,
                      frontmost: Bool, running: Bool, musicApp: Bool = true) -> Event {
        let position = song.position(at: now) ?? fallback
        let nearEnd = song.duration.map { (position ?? 0) >= $0 - endMargin } ?? false
        guard let report = report else { return nearEnd ? .finished : (running && musicApp ? .none : .detached) }
        guard report.appBundleID == app else { return .none }
        if report.itemKey == song.itemKey {
            if !report.isPlaying, let d = report.duration ?? song.duration, d > endMargin,
               let p = report.position(at: now) ?? position, p >= d - endMargin { return .finished }
            return .none
        }
        if nearEnd { return .finished }
        return frontmost ? .detached : .skipped
    }

    // Spotify plays a song or episode by its URI. Only a URI SpotifyLink accepts (letters and digits) goes into the script.
    static func spotifyPlayScript(_ link: String) -> String? {
        guard let uri = SpotifyLink.uri(link) else { return nil }
        return "tell application id \"\(SpotifyLink.bundleID)\" to play track \"\(uri)\""
    }
}

// Where Play Next / Play Later go — the first rows of Watch's playback rule table (docs/DIRECTION.md). 4.0: adding never
// interrupts. Before 4.0 only Music and Spotify counted as "something playing", so with a browser or QuickTime playing an
// addition started at once over it (Jacob's report, 2026-12-18).
enum QueueRoute: Equatable {
    case add                 // into the queue that's running
    case slotIn(String)      // another app is playing: after its item; Music/Spotify then carry on when the list ends
    case afterVideo(Int)     // one of Watch's own video windows is playing (its index): after its video, in that window
    case start               // nothing is playing: a new queue, starting now
    static func pick(queueRunning: Bool, playingApp: String?, playingVideo: Int? = nil) -> QueueRoute {
        if queueRunning { return .add }
        if let w = playingVideo { return .afterVideo(w) }
        if let app = playingApp, !app.isEmpty, app != Playback.ownID { return .slotIn(app) }
        return .start
    }
}

// The rest of the rule table: how Watch may act on another app, and what a hand-off does to it.
enum Playback {
    static let ownID = "com.jacob.watch"
    // Music and Spotify take commands addressed to them (AppleScript, by bundle id); every other app only through macOS's
    // Now Playing, which reaches whichever app holds it, so Watch sends those only while that app is the one playing.
    static func addressable(_ app: String) -> Bool { AppVolume.supported.contains(app) }
    // When Up Next runs out after slotting in: Music and Spotify carry on with their own next song; a browser or video
    // app stays paused (its "next" is whatever the page autoplays, which nobody asked for).
    static func handsBack(_ app: String) -> Bool { AppVolume.supported.contains(app) }
    // At the hand-off the app has already moved on to its own next item: Music and Spotify are rewound to its start so it's
    // ready for the hand-back; other apps are only paused.
    static func rewindsAtHandOff(_ app: String) -> Bool { AppVolume.supported.contains(app) }
}

// Watch's own playback in macOS's Now Playing (3.24: Control Center, media keys, AirPods): which of Watch's players owns it.
// Something playing wins — the universal queue's own item, else the video window that played most recently; while nothing
// of Watch's plays, the last of them keeps it (so ⏯ resumes it) unless a music app is playing.
enum OwnPlayback {
    enum Source: Equatable { case none, queue, player(Int) }
    struct PlayerState: Equatable { var id: Int; var playing: Bool; var lastPlayed: Date }

    static func pick(queueItem: Bool, queuePlaying: Bool, players: [PlayerState], musicPlaying: Bool) -> Source {
        func latest(_ ps: [PlayerState]) -> PlayerState? { ps.max { $0.lastPlayed < $1.lastPlayed } }
        if queueItem && queuePlaying { return .queue }
        if let p = latest(players.filter { $0.playing }) { return .player(p.id) }
        if musicPlaying { return .none }
        if queueItem { return .queue }
        return latest(players).map { .player($0.id) } ?? .none
    }
}

// Preferences ▸ "Pause Music or Spotify while Watch plays" / "…and resume it afterwards" (3.24).
enum MusicPause {
    // Watch just began playing: the music app to pause — the one playing now, unless Up Next is already handing off with it.
    static func toPause(enabled: Bool, playingApp: String?, queueUsesApp: Bool) -> String? {
        guard enabled, !queueUsesApp, let app = playingApp, AppVolume.supported.contains(app) else { return nil }
        return app
    }
    // The app Watch paused plays again once nothing of Watch's is left (its videos closed, Up Next done) — unless it's
    // already playing again (you resumed it yourself).
    static func shouldResume(enabled: Bool, paused: String?, watchActive: Bool, appPlaying: Bool) -> Bool {
        enabled && paused != nil && !watchActive && !appPlaying
    }
}
