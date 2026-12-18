# Watch: direction (Watch 4)

Agreed with the owner on 2026-12-18. The long version, with the research behind it, is the doc
"Watch: direction and overhaul plan". This file is the part the code has to follow.

## What Watch is
A native Mac menu-bar media companion, built to the standard of software millions of people use. Three jobs:

1. **Play** — any video or audio handed to it (YouTube and other sites, local files, podcasts, live streams) in light
   floating windows, with no ads and no web pages, resuming where it was left.
2. **Show and control** — whatever else plays on the Mac (Music, Spotify, browser tabs, QuickTime…), with artwork and
   simple controls.
3. **Line up** — one "now playing, then up next" across all of it, plus search (YouTube, Podcasts, the Music library),
   favourites, history and downloads.

## Rules that never break
1. Adding to Up Next never interrupts what's playing, in any app. Only Play Now interrupts.
2. One playback brain decides every start, pause and hand-off, by the rule table below. No window or view decides on its own.
3. Other apps are controlled only as a result of the user's own action: a click, or an Up Next list they built.
4. No surprise pop-ups: never AppleScript an app that isn't running, check Automation silently, ask only on a click or drag,
   and don't read the clipboard where macOS would ask.
5. YouTube never falls back to its web page; cookies only for the one signed-in retry; failures show YouTube's own reason.
6. Everything Watch needs is bundled; never Terminal or Homebrew.
7. Every rule has a test; a bug gets a test that reproduces it before the fix.
8. Light when idle: events over polling, close to zero CPU with nothing open.

## The playback rule table
Pure code in `Sources/Core/Handoff.swift` (`QueueRoute`, `Playback`, `Handoff.judge`, `OwnPlayback`), tested in
`Tests/QueueChecks.swift`. Change a rule here first, with its check, then wire it up.

| When the user… | and this is playing | Watch does |
|---|---|---|
| adds to Up Next (Play Next / Later, +, drop) | an Up Next list already runs | inserts into it (`.add`) |
| adds to Up Next | one of Watch's own video windows | queues after that video, in that window (`.afterVideo`) |
| adds to Up Next | any other app (Music, Spotify, browser, QuickTime, Podcasts…) | waits for its item to end (`.slotIn`), pauses it, plays the list |
| adds to Up Next | nothing | starts the list now (`.start`) |
| — the other app's item ends (or it stops at the end) | | pause it (Music/Spotify: by AppleScript, rewound; others: through Now Playing, only while they hold it), play the next item |
| — the list runs out | slotted in after Music/Spotify | that app carries on with its own queue |
| — the list runs out | slotted in after any other app | it stays paused |
| picks something else in that app early | | Watch lets go; the list shows Resume |
| plays something (Play Now) | anything | it plays now; Music/Spotify pause if that preference is on |

## Phases
| Phase | Version | What |
|---|---|---|
| 1 Foundation | 4.0 | code in `Sources/Core` (pure, tested), `Media`, `System`, `UI`, `App`; Core can't import AppKit |
| 2 One playback brain | 4.0 | the rule table above for every source; browser sign-in found by profile; honest failure cards; clipboard only where allowed |
| 3 YouTube that keeps working | 4.1 | yt-dlp refreshes itself from its official release with a checked signature; PO-token provider |
| 4 Plays anything | 4.2 | an engine interface behind the player; mpv or VLCKit for MKV/WebM/AV1 |
| 5 Look, feel, accessibility | 4.3 | one Up Next view in sections; VoiceOver and keyboard; retire AppleScript browser-tab detection |
| 6 Ready to share | 4.4 | Developer ID signing + notarization, Sparkle updates, opt-in crash reports (needs the owner's Apple Developer membership) |

Not yet done from phase 1 (honest list): Swift 6 language mode and Swift Testing (the plain `expect` harness stays for now).
