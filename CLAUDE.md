# Watch App

**Direction (2026-12-18): Watch 4.** Read `docs/DIRECTION.md` first: what Watch is for, the rules that never break, the
playback **rule table** (`Sources/Core/Handoff.swift`) every start/pause/hand-off goes through, and the phased plan. Code
layout: `Sources/Core` (pure, no AppKit — the build enforces it — and the only code `test.sh` compiles), `Sources/Media`,
`Sources/System`, `Sources/UI`, `Sources/App` (see MAP.md "Code layout").

A "plays almost any video" menu-bar player. **Current: v4.0** (Watch 4; stable release: v3.29).
Binary `Watch` · bundle `com.jacob.watch` · hotkey **⌥⌘Y** ·
frameworks: Cocoa, WebKit, Carbon, ServiceManagement, **AVKit, AVFoundation, MediaPlayer, ScreenCaptureKit**.

**What it is now:** the dropdown is a **control panel**: one field (search YouTube or paste a link; ⬇ Download beside it), download
progress, videos open in browser tabs (Safari + Chromium via AppleScript + in-page JS), and recently-copied
link history. **Playback pipeline:** a player window opens instantly, `resolveStream` runs one `yt-dlp -j`
and builds ordered plans, and everything plays in **AVPlayer** — YouTube HD (≤1080p60) through
`DashHLSBridge` (split fMP4 → in-memory HLS with byte ranges), live streams via their HLS manifest, other
sites via best HLS/MP4. Fallbacks: next plan → (YouTube) a failure card with the reason, never YouTube's web page;
(other sites) the page. **Downloads** run yt-dlp
in-app (`DownloadManager`: Video = Original / MP4 highest quality, Audio = Original / MP3 at source bit rate, plus presets, live recording; optional ask-where-to-save per download). **Player windows** are tiled by
`WindowManager`; drop a link/file on a player to replace it, or on the menu-bar icon to open a new one.
**YouTube browsing (3.6, from the retired Tube app):** search results / History / Playlists are in-panel pages (History +
Playlists via the ••• menu); sign-in (cookie browser, account, profile) is in Preferences ▸ YouTube Account.
**Up Next (3.8):** every player window has a queue — the panel list the video came from, the playlist a
`list=` link carried, what youtube.com would play next for a lone video (`YouTubeUpNext` reads the watch
page's own autoplay pick + sidebar), or a local file's folder. The "…"/right-click menu has Previous · Next ·
Up Next ▸ (⌘←/⌘→) and Autoplay · Repeat All · Repeat One · Shuffle (per window, last choice persists).
**3.10:** the panel is short (320×250, was 320×520: 2 recent links; "All ▾" grows the panel downward
to list the rest); the first video opens on the panel's spot and the panel hides; every video resumes where it was
left off (`PlaybackPositions`, `Sources/Core/PlaybackPositions.swift`).
**3.11:** search + paste merged into one pinned field (`OmniboxInput`; ↑/↓/Return/Esc via the field delegate;
recent searches in the magnifier menu); Recent Links are thumbnail rows (`BrowseRowView` compact, resume bar),
one per video, removable; only video links are captured (`VideoLinks.classify`); search has Show More, a 25 s
timeout, cancellation, a 10-min cache and Try Again / Update yt-dlp. Pure logic: `Sources/Core/Links.swift`,
`Sources/Core/SearchSupport.swift` (both covered by `test.sh`).
**3.12:** Recent Links thumbnails are small (32×18); right-click ▸ Pin/Unpin (`ClipboardLink.pinned` — pinned sort
first, skip the cap, survive Clear; pinning a search result adds it); every row has ↗ Open in YouTube beside ⬇
(`rowButtons`, `VideoLinks.webURL` adds the resume `t=`).
**3.13:** player menu starts Close · Pin; Picture in Picture removed (players already float). **Tile Windows** (player
menu + panel •••, shown with 2+ players) grids every player to fill one screen (`WindowManager.tile`; pure math in
`Sources/Core/Tiling.swift`, covered by `test.sh`).
**3.14:** click zones on the player (`PlayerZone`, `Sources/Core/PlayerZones.swift`, tested): centre click = play/pause,
double-click left/right thirds below the top = ∓10 s (stacking via `skipTarget`), top third + bottom middle = resize.
Playback bar is 20 pt, inset 16 pt/6 pt off the resize corners, with ⟲10/⟳10 buttons. Skips seek within ±0.5 s.
Other apps/scripts hand off playback with `glasskit-watch://play?url=<percent-encoded-video-url>`.
**3.15:** library state in `Sources/Core/Library.swift` (tested): **watched marks** (`WatchedVideos`, key `watchedVideos`; 90% or
the last 15 s, or played to the end — ✓ + dimmed thumbnail on every row, dimmed in Up Next ▸, right-click Mark as
Watched/Unwatched), **Favourites** (`Favourites`, key `watchFavourites`; they replace 3.12's Recent Links pins, imported
once and unpinned — panel tabs Recent Links | ★ Favourites, `Prefs.showFavourites`; Add/Remove in row and player menus;
favourites play with the list as Up Next), and **playlist progress** (`PlaylistProgress`, key `playlistProgress`: a
playlist link reopens at the video it was on, or the next if that was finished). Resume made visible: a
"Resumed at 12:34 · Start Over" / "Playlist: 8 of 20 · Start from the Top" chip (6 s, top-left); resume seeks within
±0.5 s.

**3.16:** all Recent Links and Favourites are listed in the existing 320×250 scrolling panel; no All/Less button or automatic window growth. Typing searches after a 350 ms pause (`LiveSearch`), with immediate cancellation on edits, no auto-play for links/paths, and Return still searching immediately. See `UX_SPEC.md`. `Tests/panel.py` exercises the real UI with isolated preferences and delayed fixture responses.

**3.17:** self-contained universal helpers in `Contents/Helpers`: yt-dlp/Python/EJS, FFmpeg, ffprobe and Deno. `MediaTools.swift` owns paths, environment and readiness checks; `Welcome.swift` provides the no-Terminal guide. Helpers update only with app replacement. `scripts/watch_helpers.py` verifies pinned inputs and builds FFmpeg/LAME without Homebrew dynamic dependencies. `Tests/bundled.py` exercises real helpers in a clean temporary home.

**3.19 — Now Playing artwork:** while a music app plays something (Music, Spotify, Podcasts…) the panel's
list starts with a **Now Playing** row (24×24 artwork · title · "Artist · App · Paused"; hidden while filtering, when
nothing plays, or with Preferences ▸ "Show what's playing in other apps" off). Click (or ⤢) opens the artwork in a
floating `ArtworkWindowController` window that takes the panel's spot and **follows the music** (cross-fade, never takes
focus); right-click / "…": Copy · Save… (original bytes, "Artist – Album.jpg") · Open in Preview · Search YouTube · Show
‹App›. **Full screen** (double-click the top/bottom middle, ⌃⌘F/F, menu, or the row's Open Full Screen; Esc leaves): macOS full screen with the
artwork centred over a gradient of its own two main colours or black (Full-Screen Background ▸,
`Prefs.artworkColourBackground`), caption under it, chrome + pointer hidden when idle; colour picking and layout are pure
in `Sources/Core/ArtworkStyle.swift` (tested). Source: macOS Now Playing via the bundled **mediaremote-adapter** (BSD-3, pinned commit in `Dependencies.json`
"sources") — since macOS 15.4 only Apple-signed processes may read MediaRemote, so `/usr/bin/perl` loads
`Contents/Frameworks/MediaRemoteAdapter.framework`. Watch reads with its `stream --micros` command, only while the
panel or the artwork window is showing (`NowPlayingMonitor` demand set, clean perl environment, 2/10/60 s restart
back-off then give up). **Playback controls** (build 50): resting the pointer on the artwork window's caption slides in a
timeline (elapsed / -remaining), ⏮ ⏯ ⏭ and — for Music/Spotify — the app's own volume (`AppVolume` via AppleScript
`sound volume`, Automation asked once on the first drag's release). Commands go out only on a click (`NowPlayingRemote`:
one short adapter `send`/`seek` run each). Thin white sliders (`ThinSlider`, `Sources/UI/ThinSlider.swift`) are shared with the
video player, whose speaker icon pops up a volume slider on hover (3.26: vertical, above the speaker; ↑/↓ keys too; `Prefs.playerVolume`). Pure logic +
monitor in `Sources/Core/NowPlaying.swift` (tested by `test.sh`); window, controls and actions in `Sources/UI/ArtworkWindow.swift`.
**Build 51:** YouTube never falls back to its web page (that page caused the ads, the missing click zones and the video
thumbnail in the music window): `PlayerFailureView` with yt-dlp's reason, one signed-in retry for bot/age checks when a
YouTube Account is connected, `PlaybackLog`. **Quality follows the window** (`StreamLadder` H.264 ladder in the bridge's
master + `preferredMaximumResolution` on resize; "Playing at 720p" in the menu). The music window was **music only** until 3.28
(`NowPlayingInfo.isMusicSource`, removed in 3.28; Music/Spotify distributed notifications keep it current while a video holds the slot;
Music/Spotify commands by AppleScript to that app, `MusicAppControl`) and uses the player's `PlayerSurfaceView`/`PlayerZone`
(centre = play/pause, sides ∓10 s, top/bottom middle = full screen). `WindowManager.freeFrame`/`keepClear`: players and the
music window open beside each other, never on top (cascade only when the screen is full). Pure parts in `Sources/Core/StreamSupport.swift` (tested). UX_SPEC's **Always works** list
is checked by `Tests/panel.py` with an FFmpeg-made fixture video and fixture renditions.
**3.20 (music window only):** the controls are **one row** under the caption (`ArtworkLayout.controlRow`, pure + tested:
⏮ ⏯ ⏭ · elapsed · timeline · remaining · 🔀 🔁 · volume, dropping parts in a fixed order when narrow), shown while the pointer
is on the caption or just above it (3.25; 3.20 showed them on hovering anywhere over the window). 🔀/🔁 set **Music's/Spotify's own** shuffle and
repeat (`AppVolume.modesScript`/`shuffleScript`/`repeatScript`, `AppRepeat`, `AppModes`; `MusicAppControl.modes`/`setMode`,
same Automation rules as the volume). Clicks use `MusicZone` (`Sources/Core/PlayerZones.swift`): a click anywhere = play/pause
after `clickDelay` (3.25: ≈ 0.32 s; 3.20 waited the whole system double-click interval), double-click = `openSource` (bring the
app forward / launch it; Music reveals the track when already allowed), double-click in far-edge strips (15%, ≥36 pt) = ∓10 s.
Full screen only via F/⌃⌘F/menu.
Pushes whose commit message contains `[no preview]` are built and tested but don't replace the **Current build** (`build.yml`).
**Versioning:** one version number per **phase** — the batch of changes asked for together — not per change: every push of
that phase keeps the number; bump it only when a new phase starts or the user says it's a new version. The Releases page
holds the stable `vX.Y` release(s) and at most one pre-release, **Current build** (tag `current-build`), which each passing
push replaces; there are no per-version previews. A stable release is made by running the **Promote to stable** workflow
(`promote.yml`, see docs/RELEASE.md) once `docs/releases/vX.Y.md` is on `main`. The installer is named with the release
number: `package.sh` makes `dist/Watch-<version>.dmg` (e.g. `Watch-3.28.dmg`).
**3.21 — Up Next under the music window:** `PlayQueue`/`QueueItem` (+ `MediaSource`, `SpotifyLink`) moved to
`Sources/Core/Queue.swift` with Play Next/Later insertion, edits, sections and `handBack` (tested); `Sources/Core/Handoff.swift` has the
pure song-boundary reducer and `QueueRoute` (tested). `UniversalQueue` (`Sources/Media/UpNext.swift`) plays the current item in
Music/Spotify (`.external`, waiting for the song to end, pausing + rewinding the app, handing back), Watch's own AVPlayer
(`.native`, shown in the music window via `NowPlayingInfo` with `OwnPlaybackControl`) or a queue-driven video window
(`PlayerWindowController.onEnded/onStep/onClosed`). `QueueDrawer` (`Sources/UI/QueueDrawer.swift`) is the drop-down list.
AppDelegate: `enqueue`, `enqueueLink`, `showQueue`, `playSpotify`; `setMusic` feeds `upNext.externalChanged`.
**3.22 — Podcasts:** `Sources/Core/Podcasts.swift` (tested): Apple Podcasts links (`PodcastLinks`), iTunes Search/Lookup JSON
(`ITunesPodcasts`), RSS (`PodcastFeed`), `PodcastEpisode.queueItem()` (source `.podcast`, `page` = its Apple Podcasts link);
`PodcastDirectory` does the network calls (no account). Search results have **YouTube | Podcasts** tabs (`searchService`,
`BrowseEntry.search`); `.shows`/`.episodes` pages; a show link or feed in the field opens its episodes (`OmniboxInput.podcast`),
an episode link plays (`playEpisodeLink`; older episodes via yt-dlp in `resolveEpisode`). Episodes play in the music window
(`UniversalQueue.playPodcast` → `playNative`), resume (`QueueItem.resumeKey`, `podcast:<episode id>` in `PlaybackPositions`)
and get ✓ like videos. The harness overrides `performPodcastSearch`/`fetchEpisodes`/`resolveEpisode`. The Up Next list never
sits on the music window (`DrawerLayout`, `Sources/Core/Tiling.swift`: the window moves up for it when needed).
**3.23 — Up Next in video windows + your Music library:** every `PlayerWindowController` can drop its own list down
(`toggleUpNextList`, ⌥⌘U / "…" menu; `QueueDrawer` with `emptyHint`/`idleHint`; drops via `insertIntoUpNext`, a late
playlist/recommendations list `merged(into:)` around them; queue-driven windows' `onShowList` opens the music window's list
instead; lists hide for Tile Windows and count in `freeFrame`). Search's third tab **Music** (`SearchService.music`):
`Sources/Core/MusicLibrary.swift` (tested) builds the escaped library-search script and parses Music's answer
(`LibrarySong`, `LibraryAnswer`); `MusicAppControl.searchLibrary` runs it only while Music runs and Watch is already allowed
(never asks; the page's Open Music / Allow… / Open System Settings buttons act on a click). Songs are `music:<persistent ID>`
queue items Music plays via `MusicLibrary.playScript` (`MusicAppControl.playScript`, which also plays Spotify URIs). A queue
started with a Music/Spotify song hands back to that app at its end.
**3.24 — system integration:** `Sources/System/SystemNowPlaying.swift` publishes Watch's own playback to macOS's Now Playing
(`MPNowPlayingInfoCenter`) and takes media keys / Control Center / headphone commands (`MPRemoteCommandCenter`, on only while
it publishes). `AppDelegate.systemTick` (1 s, only while something of Watch's is open) picks the source with the pure
`OwnPlayback.pick` (`Sources/Core/Handoff.swift`, tested): the queue's own item or the latest video window; nothing while only a
music app plays. Preferences ▸ "Pause Music or Spotify while Watch plays" / "…and play it again when Watch's videos are
closed" (`Prefs.pauseMusicWhilePlaying`, `resumeMusicAfter`, both on; `MusicPause`, tested): a click that starts playback may
ask Automation once (`perform`); anything else only acts if already allowed (`MusicAppControl.performIfAllowed`). Up Next is
saved (`PlayQueue.snapshot`/`QueueSnapshot`, key `upNextQueue`) and offered back ("Up Next from before — Resume") after the
music window closes or Watch relaunches; a list played to its end is forgotten. Finder ▸ Open With ▸ Watch
(`CFBundleDocumentTypes`, Alternate rank; `application(_:open:)` → `openFiles`): one video plays in a window, audio, folders and
several files go to Up Next.
**3.25 — music window hover and clicks (music window only):** the caption, "…" and ≡ still show on hovering anywhere, but the
**playback controls** come up only when the pointer rests (`revealDwell` 0.08 s) on the caption band or the 40 pt above it
(`ArtworkLayout.revealZone`, pure + tested; `reveal` zone, then a larger `keep` zone once they're up so the lift can't make them
flicker), ease in (0.25 s) and go `hideDelay` (0.4 s) after the pointer leaves that zone or the window (0.3 s ease-in-out; never
mid-drag). Full screen is unchanged. Clicks are timed by Watch, not AppKit's `clickCount`: `MusicClicks` (`Sources/Core/PlayerZones.swift`,
tested) joins a click to a run only within `MusicZone.doubleClickWindow` (`min(system interval, 0.3 s)`) of the previous one, so a
single click plays/pauses after ≈ 0.32 s (was ≈ 0.55 s), a double-click opens the app only if quick, and a slow second click is a
fresh single click. Video windows keep the 3.14 zones and timings.

**3.26 — star, menu-bar ticker, volume, full-screen resize:** (1) the music window's controls row has a **★** left of shuffle for
Apple Music only (`AppVolume.favouriteReadScript/WriteScript` — `favorited` of the current track, `loved` as the fallback;
`MusicAppControl.favourite/setFavourite`; `ArtworkWindowController.refreshFavourite/toggleFavourite`, `isFavourite`): read when the
controls come up and on a new song (only when Watch is already allowed), a click sets it in the background (Music is never brought
forward; may ask Automation once) — separate from Watch's own Favourites. **Spotify has no star**: its scripting has no like
command (Web API deliberately not used). (2) Preferences ▸ "Show the playing song and artist in the menu bar" (`Prefs.showTicker`,
off by default): `MenuBarTicker` (`Sources/UI/MenuBarTicker.swift`) is a second status item holding one 11 pt line "Song – Artist" that
scrolls like iTunes's display when wider than 150 pt (`Marquee`/`TickerText`, `Sources/Core/Marquee.swift`, tested; one
CAKeyframeAnimation, no timer; still when paused or with Reduce Motion); it exists only while a song is known; the Now Playing
reader runs for it all the time (`NowPlayingMonitor.Client.ticker`); `AppDelegate.refreshTicker`. (3) Volume: the slider is **always
hidden** and pops **up** (vertical, `ThinSlider.vertical`) in a small panel above the speaker only while the pointer is on the speaker
or the panel (`VolumePopupView`, a sibling of the controls in their parent, added by `viewDidMoveToSuperview`; `VolumePopup.frame`
fits it above the speaker at **any window size**, `VolumeHover.zone` joins speaker and panel) — music window `ArtworkControlsView
.volumeOpen`, video bar `PlayerControlBar`; the row no longer holds a slider (`ArtworkLayout.controlRow(volume: .icon)`). A click on
the speaker mutes; press-and-drag **up/down** (`DragButton.dragAxis = .vertical`, `VolumeGesture`, `VolumeHover`, `VolumePopup` in
`PlayerZones.swift`, tested) moves the level **from where it is** by 1/80 per point (no jump), and `ThinSlider.relative` makes the
slider itself drag the same way. The 3.21 queue is **on hold**: the ≡ button is gone from the music window; Up Next is only in the
right-click / "…" menu (⌥⌘U) and the Play Next / Play Later row menus. (4) Full screen: dragging resizes the picture
(`PlayerSurfaceView.dragIsResize/onResizeDrag` → `ArtworkWindowController.resizeArtwork`, `ArtworkLayout.resizedScale`, factor
`fullScreenScale`, `Prefs.artworkFullScreenScale`; a quarter of the usual size up to filling the screen); past the point where it and
the caption stack fit together it stays on the top edge and grows downward, caption and controls slide down with it and fade
(`ArtworkLayout.fullScreen(...).chrome`) — gone when it fills the height.

**3.27 — windows stop at edges:** players and the music window move themselves (`PlayerSurfaceView.mouseDown`), so they never had
macOS's edge resistance. `EdgeDrag`/`EdgeAxis`/`WindowEdges` (`Sources/Core/WindowEdges.swift`, pure, tested) stop a dragged window where an edge
meets a screen's edge (frame and visible frame) from inside or another window's edge from outside; pushing `breakDistance` (24 pt) on, or a
throw faster than `passSpeed` (1600 pt/s), goes through; pulling back lets go; a passed stop holds again once back on its side. Other
windows: `EdgeTargets.windows` (CGWindowList bounds, layer 0, no Screen Recording needed; own child/parent skipped).
**3.27 — long YouTube videos:** `DashHLSBridge` declares each variant's measured peak/average (`SegmentIndex`, `Sources/Core/StreamSupport.swift`,
tested) — yt-dlp's `tbr` is an average and AVPlayer flagged busy segments (-12318); `fetchIndex` retries once and logs a dropped rendition;
a failure after playback started reloads and resumes (`recoverMidPlay`, once a minute). Diagnostic: `Tests/youtube_probe.py` +
`youtube-probe.yml` (real links on GitHub's Mac — most get bot-checked there — plus 3 h and past-4 GB fixtures).
A black picture that never starts (controls up, clock still) is caught by `StallWatch` (`StreamSupport.swift`, tested): 25 s with no
playback → the next plan from the same spot (then the failure card); stopped 20 s after new AVPlayer errors → `recoverMidPlay`; AVPlayer's
error log goes to `playback.log` (`stallReason`). **Playlists** (`YouTube.loadPublicFirst`) are read without cookies first, signed in only
if that fails and an account is connected (`PlaylistFailure`, `SearchSupport.swift`, tested) — an unreadable Chrome profile no longer
breaks public lists and Mixes.

**3.28 — whatever plays, everywhere:** the panel's Now Playing row, the menu-bar line and the floating (music) window now show
whatever plays in any app — a YouTube tab in Safari/Chrome (reported by its `com.apple.WebKit…` process with the browser as parent),
video apps, Music — via `NowPlayingInfo.isShowable` (only Watch's own playback and a parentless WebKit process are left out) and
`NowPlayingInfo.replaces` (a paused report never pushes aside another app that is still playing; also applied to Music/Spotify
broadcasts). Both pure + tested. The row has a playing indicator (`PlayingBarsView`, `Sources/UI/PlayingBars.swift`: three bars that bob
while playing, rest dimmed when paused, still with Reduce Motion), keeps a video thumbnail's wide shape, and a click / ⤢ / "Open in
Floating Window" opens anything in the floating window, with or without artwork (the app icon stands in). Double-clicking the menu-bar
line opens it there too (`MenuBarTicker.handleClick(count:)` → `AppDelegate.openNowPlayingWindow`; the first click has already opened the
panel, whose spot the window takes, so no click waits).

**3.29 — Mirror a Window (macOS 14+):** another app's window, live, in a Watch player window (ScreenCaptureKit), chosen only in
Apple's window picker (`SCContentSharingPicker`; never a window list, so no Screen Recording prompt of Watch's own) on a click: panel
••• ▸ Mirror a Window…, or Show Live Picture… / the Now Playing row's pip button (only that app's windows; not music apps). Watch crops
to the part of the window that moves once it is stable and video-shaped (`MotionRegionFinder`), the window takes its shape; Find the
Video Again / Adjust Crop… / Show Whole Window / Choose Another Window…. Clicks, keys and the bar act on the app through Now Playing
(only while it is the now-playing app). No audio captured. Browsers stop painting a fully covered/minimised window — the mirror says
so (`MirrorVisibility`). Pure parts `Sources/Core/MirrorSupport.swift` (tested), the rest `Sources/UI/WindowMirror.swift`; a mirror is a
`PlayerWindowController` without AVPlayer (`isMirror`; `WindowManager.videoPlayers` for anything about Watch's own playback).
**Separate previews:** a commit message with `[preview]` publishes its build as its own pre-release "Preview: Watch X.Y" (tag
`preview-X.Y`) and leaves the Current build alone; `watch-update.sh --preview X.Y` installs it. 3.29 was published that way and
became the stable **v3.29** release on 2026-12-18 at the owner's word.

**4.0 — Watch 4 phases 1+2 (2026-12-18):** (1) `main.swift` split into topic files under `Sources/Core|Media|System|UI|App`;
`watch_build.py` compiles them all and fails if a Core file imports AppKit/AVKit/WebKit/…; `test.sh` compiles Core + `Tests/*Checks.swift`.
(2) **Adding to Up Next never interrupts** (Jacob's report: a YouTube item added while a Chrome tab played replaced it and failed):
`QueueRoute.pick` → `.slotIn(app)` for **any** other playing app, `.afterVideo(i)` for Watch's own playing video window
(`UniversalQueue.adopt`); other apps are paused at the hand-off through Now Playing (`UniversalQueue.slotCommand`, only while
`electedApp` is that app) and stay paused at the end; `MediaSource.app` items; `Handoff.judge(... musicApp:)` (paused at the end =
finished). **Sign-in:** `BrowserCookies` (Safari, Chrome, Brave, Edge, Firefox, Vivaldi, Opera, Chromium; finds the profile holding
`Cookies`), Preferences lists them all, the retry is skipped when there's no sign-in, and `PlaybackFailure.afterSignIn` keeps
YouTube's reason first. **Clipboard:** copied links are read only when `NSPasteboard.accessBehavior == .alwaysAllow` (macOS 15.4+).

**Working routine (the owner's standing rules, 2026-10-30):** for each batch of changes asked for: make them, push to the session's
`claude/` branch (that publishes the **Current build** pre-release once the tests pass), and when the build is finalized and
ready to test, **update the owner's Mac with it**: run `curl -fsSL https://raw.githubusercontent.com/p3terparker/watch-app/<branch>/scripts/watch-update.sh | bash`
there (`scripts/watch-update.sh`). **How (the owner's setup, 2026-11-24):** the Mac ("jcmbp") doesn't let a cloud session attach to its
folders (`list_computer_folders` reports `not_available`), but the Claude app registers each one as a `bridge` environment. So:
`list_environments` → the bridge env `jcmbp:watch-app:…` → `create_session(environment_id, prompt)` asking it to update Watch → read
the result with `list_events` (kinds assistant/result). On the Mac, `~/watch-app` is a clone of this repo. The owner recorded a standing
permission there, in the local, uncommitted `CLAUDE.local.md` and `.claude/settings.local.json`, for exactly
`git pull && ./scripts/watch-update.sh`; that session asks the owner first if a pull changed the script. This needs the Claude app open with
Remote Control on and the Mac awake. If the session can't start, say so and give the owner the same command. Only after a finished wave of changes, or when asked — **never
on a schedule or per small push**; the owner decided against background polling. A finished build session ends with that.
**Never publish the official release until the owner says so:** no Promote to stable workflow, no `vX.Y` release or tag, no
merge to `main`, no `docs/releases/vX.Y.md` push meant for promotion. Use `[no preview]` in a commit message for pushes that
must not replace the Current build (docs-only, work in progress); remember a new push cancels a build still running on the branch.
**Updating a Mac:** `scripts/watch-update.sh` downloads the Current build with curl (no quarantine mark, so no "unidentified
developer" dialog), checks its SHA-256 from the release notes, quits Watch, replaces it where it lives and reopens it.
`--stable` follows the Latest release, `--dry-run` only reports, `--force` reinstalls.

**Gotchas (see GOTCHAS.md):** never AppleScript an app by name unless it's running (uninstalled names pop a
"Where is …?" chooser) and never send Apple Events without checking `AEDeterminePermissionToAutomateTarget`
with ask=false first — no unrequested popups. Remote fMP4 in AVFoundation is unusably slow → the HLS bridge.
A stale yt-dlp can cause YouTube failures — replace Watch with a newer build. Media tools are included. Browser-tab detection needs "Allow JavaScript from Apple Events" in the browser. App Nap is disabled while playing.
Now Playing: never run the adapter's `test` (it registers a fake player); `send`/`seek` only from a click on the artwork
window (controls, click zones, keys), never automatically. Never auto-load YouTube's embed or watch page; never send cookies
except the one retry after YouTube asked for a signed-in viewer with an account connected. AppleScript to Music/Spotify only for their volume, playback commands,
artwork, shuffle/repeat, playing a queued song (Spotify URI / Music persistent ID, validated) and the Music library search
(3.23: only while Music runs and Watch is already allowed), addressed by bundle id, asking Automation only on the user's own
drag or click (artwork and search only when already allowed; 3.3 removed the automatic probes for their prompts).

**Build:** `./build.sh` (build only → `build/native/Watch.app`; add `--install` for an explicit install after quitting the app).

**Records:** feature truth = `docs/FEATURES.md`; per-function code map = `MAP.md`
(3.19; native AVKit pipeline, DashHLSBridge, downloads, permission-safe browser detection and Now Playing).
