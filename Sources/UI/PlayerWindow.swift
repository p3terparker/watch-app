// PlayerWindow.swift — PlayerWindowController — one video player window and its AVPlayer.
// (Split out of main.swift; see MAP.md.)

import Cocoa
import WebKit
import AVKit
import AVFoundation

// ============================================================================
// MARK: - PlayerWindowController (B2) — a single video player window
// ============================================================================
final class PlayerWindowController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate {
    static let sharedProcessPool = WKProcessPool()   // reuse instead of cold-spawning a web view per player
    static let standardSize = NSSize(width: 440, height: 247)   // 16:9 — every player stays this size
    static let barInset: CGFloat = 16                            // playback bar ↔ window sides (keeps off the corner resize)

    let window: NSWindow
    private var webView: WKWebView?
    private var videoView: PlayerVideoView?
    private var player: AVPlayer?
    private var timeObserver: Any?
    private var bridge: DashHLSBridge?               // must outlive the asset it serves playlists for
    private var statusObservation: NSKeyValueObservation?
    private var stallTimer: Timer?                    // StallWatch's ticks for the current item (3.27)
    var sourceURL: String = ""
    var mediaTitle: String?
    var isLocalFile = false
    var isLive = false
    var dotButton: NSButton!
    private let surface = PlayerSurfaceView()
    private let controls = PlayerControlBar()
    private var hideControlsWork: DispatchWorkItem?
    private var previousSize: NSSize?                // the size before the most recent resize — double-click returns here
    private var resizeStartSize: NSSize?
    private let loadingView = NSView()
    private let spinner = NSProgressIndicator()
    private let loadingLabel = NSTextField(labelWithString: "Loading…")
    weak var manager: WindowManager?
    var isPinned = false
    // Every load() bumps the token; async results carrying an older token are dropped, so a replaced or
    // closed window never gets hijacked by a slow yt-dlp/bridge/embed callback.
    private var loadToken = 0
    private var pendingPlans: [StreamPlan] = []
    private var youtubeID: String?
    private var youtubeStart = 0
    private var listID: String?                      // `list=` from the link that opened this video
    private var resolveTask: YtDlpTask?              // the running yt-dlp read; a new load or closing cancels it
    private var lastPlaybackError: String?           // AVPlayer's reason when the last native plan failed
    private var askedOtherClients = false            // this load already re-read with StreamWait.otherClients after a 403
    private var resolvedSignedIn = false             // the last read used the connected account's cookies
    private var unsignedError: String?               // 4.0: YouTube's answer to the read without cookies, kept for the card
    private var signInBrowser = ""                   // 4.0: the browser whose sign-in the retry read ("Chrome", "Safari"…)
    private let failureView = PlayerFailureView()    // "Couldn't play this video in Watch" + why — never YouTube's own page
    private var endObserver: NSObjectProtocol?
    // Resume where this video was left off (PlaybackPositions). An explicit `t=` wins over the saved spot.
    // `positionKey` belongs to the AVPlayer actually playing — startLoad of the next video leaves it alone,
    // so the outgoing video is saved under its own key when playAsset/ensureWebView tears it down.
    private var resumeAt: Double = 0
    private var positionKey: String?
    private var positionReady = false                // no saves until the start/resume seek has landed
    private var lastPositionSave = Date.distantPast
    // The playlist whose place this window keeps (PlaylistProgress): a playlist link's `list=`, or a YouTube
    // video link's. `playlistStart` is set when opening the playlist carried on past its first video; it belongs
    // to that one load (`token`), so a quick Next or a web fallback can't show it on a different video.
    private var playlistID: String?
    private var playlistStart: (index: Int, count: Int, token: Int)?
    private var info: LinkInfo?                      // what yt-dlp said about this video — Add to Favourites keeps it
    // "Resumed at 12:34 · Start Over": says where playback picked up, for a few seconds, and undoes it.
    private let resumeChip = FadingButton(title: "", target: nil, action: nil)
    private var resumeChipAction: (() -> Void)?
    private var hideChipWork: DispatchWorkItem?
    // Up Next + the playback modes acting on it. The modes start from the last choice made anywhere
    // (Prefs) and are then this window's own; the queue is built on demand — see ensureQueue.
    private(set) var queue: PlayQueue?
    private var queueLoading = false
    private var queueWaiters: [() -> Void] = []
    private var queueTried = false                   // don't re-fetch a list that came back empty on every tick
    private var queueToken = 0                       // a new video here drops an in-flight list
    var autoplay = Prefs.autoplay
    var repeatMode = RepeatMode(rawValue: Prefs.repeatMode) ?? .off
    var shuffle = Prefs.shuffle
    // Run by the universal queue (UpNext.swift), which decides what comes next: `onEnded` replaces Autoplay's step when the
    // video ends, `onStep` replaces Next/Previous (⌘←/⌘→, the menu), and `onClosed` says the window went.
    var onEnded: (() -> Void)?
    var onStep: ((Int) -> Void)?
    var onClosed: (() -> Void)?
    var onShowList: (() -> Void)?                    // ⌥⌘U: the universal queue's list (under the music window) instead of ours
    private(set) var upNextList: QueueDrawer?        // this window's own Up Next, dropped down under it (3.23)
    // 3.29: this window mirrors another app's window live (WindowMirror.swift) instead of playing something itself.
    private var mirror: MirrorSession?
    private var mirrorTimer: Timer?                  // keeps the playback bar in step with the app's Now Playing report

    init(manager: WindowManager) {
        self.manager = manager
        let size = Self.standardSize
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        setup(size: size)
    }
    private func setup(size: NSSize) {
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.standardWindowButton(.closeButton)?.isHidden = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.isMovableByWindowBackground = true
        window.backgroundColor = .black
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.contentAspectRatio = NSSize(width: 16, height: 9)
        window.minSize = NSSize(width: 68, height: 38)   // ~1.6x cursor-arrow height, still 16:9
        window.delegate = self

        // The whole content view is a drop target: dropping a link/file onto this window REPLACES
        // what it's playing (instead of opening a new window). The web/AV views sitting on top have
        // their own drag types unregistered (see ensureWebView / playAsset) so the drop falls to here.
        let drop = PlayerDropView(frame: NSRect(origin: .zero, size: size))
        drop.onDrop = { [weak self] s in self?.load(s) }
        window.contentView = drop

        // Loading state: spinner + title while yt-dlp resolves and AVPlayer buffers.
        loadingView.frame = drop.bounds; loadingView.autoresizingMask = [.width, .height]
        spinner.style = .spinning; spinner.appearance = NSAppearance(named: .darkAqua)
        spinner.frame = NSRect(x: (size.width - 32) / 2, y: size.height / 2 - 6, width: 32, height: 32)
        spinner.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        loadingLabel.font = .systemFont(ofSize: 11); loadingLabel.textColor = NSColor.white.withAlphaComponent(0.6)
        loadingLabel.alignment = .center; loadingLabel.lineBreakMode = .byTruncatingTail
        loadingLabel.frame = NSRect(x: 24, y: size.height / 2 - 30, width: size.width - 48, height: 16)
        loadingLabel.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        loadingView.addSubview(spinner); loadingView.addSubview(loadingLabel)
        drop.addSubview(loadingView)

        // Z-order (bottom → top): video/web view, loading, surface (drag · click zones · hover), controls, "…".
        surface.frame = drop.bounds; surface.autoresizingMask = [.width, .height]
        surface.onMultiClick = { [weak self] point, clicks in self?.multiClick(at: point, clicks: clicks) }
        surface.onHover = { [weak self] inside in
            self?.fadeDot(visible: inside)
            inside ? self?.showControls() : self?.hideControls()
        }
        surface.onRightClick = { [weak self] e in
            guard let self = self else { return }
            NSMenu.popUpContextMenu(self.playerMenu(), with: e, for: self.surface)
        }
        surface.onClick = { [weak self] down, up in
            guard let self = self else { return }
            if self.mirror != nil {
                let at = self.surface.convert(down.locationInWindow, from: nil)
                if PlayerZone.at(at, in: self.surface.bounds.size) == .playPause { self.togglePlay(); self.showControls() }
                return
            }
            if let wv = self.webView { self.window.makeFirstResponder(wv); wv.mouseDown(with: down); wv.mouseUp(with: up); return }
            let at = self.surface.convert(down.locationInWindow, from: nil)
            if self.player != nil, PlayerZone.at(at, in: self.surface.bounds.size) == .playPause { self.togglePlay(); self.showControls() }
        }
        surface.onScroll = { [weak self] e in self?.webView?.scrollWheel(with: e) }
        surface.onKey = { [weak self] e in self?.handleKey(e) ?? false }
        drop.addSubview(surface)
        failureView.frame = drop.bounds; failureView.autoresizingMask = [.width, .height]; failureView.isHidden = true
        failureView.onRetry = { [weak self] in guard let self = self else { return }; self.startLoad(self.sourceURL, title: self.mediaTitle) }
        failureView.onOpen = { [weak self] in self?.openInBrowser() }
        failureView.onSignIn = { (NSApp.delegate as? AppDelegate)?.openYouTubeSignIn() }
        drop.addSubview(failureView)

        resumeChip.isBordered = false; resumeChip.wantsLayer = true
        resumeChip.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.6).cgColor
        resumeChip.layer?.cornerRadius = 10
        resumeChip.alphaValue = 0
        resumeChip.target = self; resumeChip.action = #selector(resumeChipClicked)
        resumeChip.autoresizingMask = [.maxXMargin, .minYMargin]
        drop.addSubview(resumeChip)

        // Inset well clear of the window's corner and bottom-edge resize areas.
        controls.frame = NSRect(x: Self.barInset, y: 6, width: size.width - 2 * Self.barInset, height: 20)
        controls.autoresizingMask = [.width, .maxYMargin]
        controls.alphaValue = 0
        controls.onPlayPause = { [weak self] in self?.togglePlay() }
        controls.onSkip = { [weak self] s in self?.skip(s); self?.showControls() }
        controls.onMute = { [weak self] in self?.player?.isMuted.toggle(); self?.refreshControls() }
        controls.onVolume = { [weak self] level in self?.setVolume(level) }
        controls.onSeek = { [weak self] f in self?.seek(toFraction: f) }
        drop.addSubview(controls)

        let dot = FadingButton(title: "", image: sym("ellipsis.circle.fill"), target: self, action: #selector(showMenu))
        dot.alphaValue = 0
        dot.isBordered = false; dot.contentTintColor = NSColor.white.withAlphaComponent(0.55)
        dot.imageScaling = .scaleProportionallyDown; dot.toolTip = "Menu"
        dot.frame = NSRect(x: size.width - 20, y: size.height - 20, width: 16, height: 16)
        dot.autoresizingMask = [.minXMargin, .minYMargin]
        drop.addSubview(dot)
        dotButton = dot
        window.makeFirstResponder(surface)
    }
    // The "…" button shows only while the cursor is over the window.
    private func fadeDot(visible: Bool) {
        let target: CGFloat = visible ? 1 : 0
        guard dotButton.alphaValue != target else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = visible ? 0.15 : 0.25; dotButton.animator().alphaValue = target }
    }
    private func showLoading(_ text: String) { loadingLabel.stringValue = text; loadingView.isHidden = false; spinner.startAnimation(nil) }
    private func hideLoading() { loadingView.isHidden = true; spinner.stopAnimation(nil) }

    // MARK: loading — the single entry point for new windows AND drop-to-replace, so the two never drift.
    // `queue` is the Up Next list this video came from (a playlist page, search results, History); without
    // one the window builds its own when Next is first needed (see ensureQueue). Stepping through Up Next
    // goes to startLoad instead, which keeps the list.
    func load(_ raw: String, queue: PlayQueue? = nil) {
        queueToken += 1
        queueLoading = false; queueWaiters = []; queueTried = queue != nil
        self.queue = queue
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let list = URLComponents(string: input)?.queryItems?.first { $0.name == "list" }?.value ?? ""
        playlistID = queue == nil && !list.isEmpty && (YouTube.isPlaylistLink(input) || parseYouTube(input) != nil) ? list : nil
        playlistStart = nil
        // A playlist link plays the playlist: read it flat first, then play the video it was left on.
        if queue == nil, YouTube.isPlaylistLink(input) { loadPlaylist(input); return }
        startLoad(input, title: queue?.current?.url == input ? queue?.current?.title : nil)
    }
    // A playlist link (…/playlist?list=…, or the search bar's "play this playlist"): one flat yt-dlp read
    // gives the whole list, so the first video starts quickly and the rest becomes Up Next. (Handing the
    // playlist URL straight to resolveStream made yt-dlp resolve every entry before anything played.)
    private func loadPlaylist(_ url: String) {
        loadToken += 1
        teardownMirror()
        sourceURL = url; isLocalFile = false; mediaTitle = nil; isLive = false
        if !window.isVisible { window.makeKeyAndOrderFront(nil) }
        showLoading("Loading playlist…")
        let token = queueToken
        YouTube.playlist(url) { [weak self] name, vs in
            guard let self = self, token == self.queueToken else { return }
            guard !vs.isEmpty else { self.playlistID = nil; self.startLoad(url); return }   // unreadable → let the normal pipeline try
            if let n = name { self.manager?.onInfo?(url, LinkInfo(title: n, thumbnail: vs.first?.thumbnail)) }
            self.startPlaylist(name: name, items: vs.map { QueueItem(url: $0.url, title: $0.title) })
        }
    }
    // The playlist becomes Up Next and plays from the video it was left on — the next one if that was finished
    // (PlaylistProgress.startIndex); the start chip then says so.
    private func startPlaylist(name: String?, items: [QueueItem]) {
        queueTried = true
        let start = PlaylistProgress.startIndex(keys: items.map { VideoLinks.key($0.url) },
                                                saved: playlistID.flatMap { PlaylistProgress.shared.video(for: $0) },
                                                finished: { WatchedVideos.shared.isWatched($0) && PlaybackPositions.shared.position(for: $0) == nil })
        queue = PlayQueue(kind: .list, name: name ?? "Playlist", items: items, startAt: start, shuffled: shuffle)
        guard let item = queue?.current else { return }
        startLoad(item.url, title: item.title)
        if start > 0 { playlistStart = (start, items.count, loadToken) }
    }
    private func startLoad(_ raw: String, title: String? = nil) {
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        let fileURL: URL? = input.hasPrefix("file://") ? URL(string: input)
            : (FileManager.default.fileExists(atPath: input) ? URL(fileURLWithPath: input) : nil)
        guard fileURL != nil || looksLikeURL(input) else { NSSound.beep(); return }
        loadToken += 1
        let token = loadToken
        teardownMirror()                              // a link dropped on a mirror plays here instead
        defer { upNextList?.reload() }                // the list's Now Playing moves with it
        pendingPlans = []; youtubeID = nil; youtubeStart = 0; listID = nil; lastPlaybackError = nil; askedOtherClients = false
        resolveTask?.cancel(); resolveTask = nil
        failureView.isHidden = true
        mediaTitle = title; isLive = false; resumeAt = 0; info = nil
        hideResumeChip()
        if let t = title { window.title = t }
        // Only a window that isn't on screen yet gets raised: autoplaying the next video mustn't yank
        // a player in front of whatever the user is doing.
        if !window.isVisible { window.makeKeyAndOrderFront(nil) }

        if let u = fileURL {
            sourceURL = input; isLocalFile = true
            mediaTitle = u.lastPathComponent; window.title = u.lastPathComponent
            showLoading(u.lastPathComponent)
            resumeAt = PlaybackPositions.shared.position(for: PlaybackPositions.key(source: input, youtubeID: nil)) ?? 0
            playAsset(AVURLAsset(url: u), token: token)
            return
        }
        isLocalFile = false
        if let yt = parseYouTube(input) {
            sourceURL = "https://www.youtube.com/watch?v=\(yt.id)"; youtubeID = yt.id; youtubeStart = yt.start
            listID = URLComponents(string: input)?.queryItems?.first { $0.name == "list" }?.value
        } else {
            sourceURL = input
        }
        if youtubeStart == 0 {
            resumeAt = PlaybackPositions.shared.position(for: PlaybackPositions.key(source: sourceURL, youtubeID: youtubeID)) ?? 0
        }
        recordPlaylistSpot()
        showLoading(title ?? "Loading…")
        resolve(token, signedIn: false)
    }
    // One yt-dlp read. If YouTube asks for a signed-in viewer and an account is connected (Preferences ▸ YouTube
    // Account), it's retried once with that browser's cookies — never otherwise. A slow answer is said, not abandoned:
    // yt-dlp itself gives up after 60 s, and the failure card explains.
    // `otherClients`: the second read after YouTube refused the first read's links (StreamWait.otherClients).
    private func resolve(_ token: Int, signedIn: Bool, otherClients: Bool = false) {
        let sources = YouTube.cookieSources()
        let browser = sources.first { BrowserCookies.availableHere($0, profile: Prefs.browserProfile) } ?? sources.first ?? "safari"
        let cookies = signedIn ? YouTube.cookieArgs(browser) : []
        signInBrowser = BrowserCookies.browser(browser)?.name ?? Prefs.cookieBrowserName
        if !signedIn { unsignedError = nil }
        resolvedSignedIn = signedIn
        resolveTask = resolveStream(sourceURL, cookies: cookies, extra: otherClients ? StreamWait.otherClients : []) { [weak self] res, error in
            guard let self = self, token == self.loadToken else { return }
            self.resolveTask = nil
            guard let res = res, !res.plans.isEmpty else {
                if !signedIn, self.youtubeID != nil, Prefs.youtubeConnected, PlaybackFailure.wantsSignIn(error) {
                    self.unsignedError = error
                    // No sign-in to read in the chosen browser: say so with YouTube's own reason instead of a cookie error.
                    guard YouTube.signInAvailable() else { self.couldNotPlay(token, error: error, signedIn: false, noSignIn: true); return }
                    self.loadingLabel.stringValue = "Trying with your YouTube account…"
                    self.resolve(token, signedIn: true)
                    return
                }
                self.couldNotPlay(token, error: error, signedIn: signedIn)
                return
            }
            if otherClients { PlaybackLog.shared.append("\(self.sourceURL) — re-read with the visionOS client: \(res.plans.count) plan(s)") }
            self.isLive = res.isLive
            if let t = res.title {
                self.mediaTitle = t; self.window.title = t; self.loadingLabel.stringValue = t
                let info = LinkInfo(title: t, thumbnail: res.thumbnail, duration: res.duration, isLive: res.isLive)
                self.info = info
                self.manager?.onInfo?(self.sourceURL, info)
            }
            self.pendingPlans = res.plans
            self.tryNextPlan(token)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let self = self, token == self.loadToken, self.resolveTask != nil else { return }
            self.loadingLabel.stringValue = "Still loading — YouTube is slow to answer…"
        }
    }
    private func tryNextPlan(_ token: Int) {
        guard token == loadToken else { return }
        guard !pendingPlans.isEmpty else { couldNotPlay(token, error: lastPlaybackError ?? "The stream wouldn't play", signedIn: false); return }
        let plan = pendingPlans.removeFirst()
        // YouTube's TV-client links answer 403 until their `available_at` (the ad they'd have shown): wait like yt-dlp does.
        let refs: [StreamRef]
        switch plan { case .single(let s): refs = [s]; case .split(let videos, let a): refs = videos + [a] }
        let wait = StreamWait.delay(refs.map { $0.availableAt }, now: Date().timeIntervalSince1970)
        if wait > StreamWait.rereadOver, youtubeID != nil, !askedOtherClients {
            askedOtherClients = true
            PlaybackLog.shared.append("\(sourceURL) — YouTube's links open in \(Int(wait)) s; asking for links without the wait")
            loadingLabel.stringValue = "Asking YouTube again…"
            resolve(token, signedIn: resolvedSignedIn, otherClients: true)
            return
        }
        guard wait == 0 else {
            loadingLabel.stringValue = "Starting in \(Int(wait)) s — YouTube's wait…"
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self = self, token == self.loadToken else { return }
                self.loadingLabel.stringValue = self.mediaTitle ?? "Loading…"
                self.pendingPlans.insert(plan, at: 0)
                self.tryPlan(token)
            }
            return
        }
        pendingPlans.insert(plan, at: 0)
        tryPlan(token)
    }
    private func tryPlan(_ token: Int) {
        guard token == loadToken, !pendingPlans.isEmpty else { return }
        switch pendingPlans.removeFirst() {
        case .single(let s):
            playAsset(AVURLAsset(url: s.url, options: s.assetOptions), token: token)
        case .split(let videos, let a):
            DashHLSBridge.make(videos: videos, audio: a) { [weak self] bridge, asset, refused in
                guard let self = self, token == self.loadToken else { return }
                // YouTube refused the best rendition or the audio (HTTP 403): read once more with links from another
                // client before settling for a lower quality, the 360p fallback or the failure card.
                if refused, self.youtubeID != nil, !self.askedOtherClients {
                    self.askedOtherClients = true
                    PlaybackLog.shared.append("\(self.sourceURL) — YouTube refused the stream links (HTTP 403); asking again")
                    self.loadingLabel.stringValue = "Asking YouTube again…"
                    self.resolve(token, signedIn: self.resolvedSignedIn, otherClients: true)
                    return
                }
                guard let bridge = bridge, let asset = asset else { self.tryNextPlan(token); return }
                self.playAsset(asset, bridge: bridge, token: token)
            }
        }
    }
    // Nothing native worked. YouTube: say why in Watch's own window, with Try Again / Open in Browser / Copy Details —
    // never YouTube's web player (ads, signed out, no Watch controls). Other sites: their page, the only way to show
    // them. Every failure is logged (PlaybackLog) so "Copy Details" or the log can be sent on.
    private func couldNotPlay(_ token: Int, error: String, signedIn: Bool, noSignIn: Bool = false) {
        guard token == loadToken else { return }
        PlaybackLog.shared.append("\(sourceURL) — \(error.isEmpty ? "no reason given" : error)\(signedIn ? " (signed in)" : noSignIn ? " (no sign-in found in \(signInBrowser))" : "")")
        guard youtubeID != nil else {
            if let u = URL(string: sourceURL) { ensureWebView().load(URLRequest(url: u)) }
            return
        }
        teardownAVPlayer(); teardownWebView(); hideLoading()
        let version = Bundle.main.infoDictionary.map { "\($0["CFBundleShortVersionString"] ?? "?") (\($0["CFBundleVersion"] ?? "?"))" } ?? "?"
        let offerSignIn = PlaybackFailure.wantsSignIn(error) && !Prefs.youtubeConnected
        let first = signedIn ? unsignedError : nil
        let text = offerSignIn ? "YouTube wants to check you're not a bot. Sign in once (your browser's YouTube session) and Watch plays it directly."
                 : noSignIn ? PlaybackFailure.afterSignIn(first: error, retry: nil, browser: signInBrowser)
                 : first.map { PlaybackFailure.afterSignIn(first: $0, retry: error, browser: signInBrowser) }
                 ?? PlaybackFailure.reason(error)
        let details = "Watch \(version) · macOS \(ProcessInfo.processInfo.operatingSystemVersionString)\n\(sourceURL)\n"
            + "Signed in: \(signedIn ? "yes (\(signInBrowser))" : noSignIn ? "no sign-in found in \(signInBrowser)" : "no")\n"
            + (first.map { "Without sign-in: \($0)\nWith sign-in: " } ?? "")
            + (error.isEmpty ? "No reason given" : error)
        failureView.show(reason: text, details: details, offerSignIn: offerSignIn)
    }
    private func playAsset(_ asset: AVURLAsset, bridge: DashHLSBridge? = nil, token: Int) {
        teardownWebView(); teardownAVPlayer()
        self.bridge = bridge
        let item = AVPlayerItem(asset: asset)
        item.preferredMaximumResolution = qualityCap()
        let p = AVPlayer(playerItem: item)
        p.volume = Float(Prefs.playerVolume)
        // A bare AVPlayerLayer, NOT AVPlayerView: AVPlayerView's built-in controls pin the view to ≥130pt tall,
        // which stops the window shrinking and letterboxes the video (see GOTCHAS).
        let vv = PlayerVideoView(frame: window.contentView!.bounds)
        vv.playerLayer.player = p
        vv.autoresizingMask = [.width, .height]
        window.contentView!.addSubview(vv, positioned: .below, relativeTo: loadingView)
        videoView = vv
        player = p
        positionKey = isLive ? nil : PlaybackPositions.key(source: sourceURL, youtubeID: youtubeID)
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] _ in
            guard let self = self else { return }
            if Date().timeIntervalSince(self.lastPositionSave) >= 5 { self.savePosition() }
            self.prefetchUpNext()
            guard self.controls.alphaValue > 0 else { return }
            self.refreshControls()
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self = self, token == self.loadToken else { return }
            self.itemDidEnd()
        }
        window.makeFirstResponder(surface)
        let start = youtubeStart > 0 ? Double(youtubeStart) : resumeAt
        let resumed = youtubeStart == 0 && resumeAt > 0      // a saved position, not a link's own t=
        var becameReady = false
        statusObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                guard let self = self, token == self.loadToken, item === self.player?.currentItem else { return }
                switch item.status {
                case .readyToPlay where !becameReady:
                    becameReady = true
                    self.hideLoading()
                    if start > 0 && !self.isLive, let p = self.player {
                        // Within ±0.5 s like skips: a default seek snaps to a keyframe, which in a local file can be
                        // many seconds before the spot (a 40 s clip resumed "at 0:20" landed on 0:16.7).
                        p.seek(to: CMTime(seconds: start, preferredTimescale: 600),
                               toleranceBefore: Self.skipTolerance, toleranceAfter: Self.skipTolerance) { [weak self] _ in
                            DispatchQueue.main.async {
                                guard let self = self, token == self.loadToken, p === self.player else { return }
                                self.positionReady = true
                                self.showStartChip(resumedAt: resumed ? start : nil)
                            }
                        }
                    } else { self.positionReady = true; self.showStartChip(resumedAt: nil) }
                case .failed where !becameReady:
                    self.lastPlaybackError = item.error?.localizedDescription
                    self.tryNextPlan(token)          // e.g. bridge/segment trouble → next plan (one rendition, muxed)
                case .failed:
                    self.recoverMidPlay(token, error: item.error?.localizedDescription)
                default: break
                }
            }
        }
        p.play()
        manager?.beginPlaybackActivity()
        if !isLocalFile { watchForStall(p, item: item, token: token) }
    }

    // A black picture with the controls up and the clock not moving (3.27): AVPlayer can sit like that without ever saying
    // .failed — its segments refused, or a rendition it won't decode. After StallWatch.startLimit without playback the
    // next plan gets a go (one rendition, then YouTube's own muxed file) from the same spot; if none is left the failure card
    // says why. Playback that stops after AVPlayer logged errors reloads with fresh links (recoverMidPlay). Either way
    // AVPlayer's own error log goes into playback.log, so a report says what it was.
    private func watchForStall(_ p: AVPlayer, item: AVPlayerItem, token: Int) {
        stallTimer?.invalidate()
        var watch = StallWatch(start: Date())
        stallTimer = Timer.scheduledTimer(withTimeInterval: StallWatch.interval, repeats: true) { [weak self] timer in
            guard let self = self, token == self.loadToken, p === self.player, item === p.currentItem else { timer.invalidate(); return }
            let t = p.currentTime().seconds
            let verdict = watch.tick(now: Date(), time: t.isFinite ? t : 0, paused: p.timeControlStatus == .paused && p.rate == 0,
                                     errors: item.errorLog()?.events.count ?? 0)
            guard verdict != .fine else { return }
            timer.invalidate(); self.stallTimer = nil
            let reason = Self.stallReason(p, item: item, played: watch.everPlayed)
            PlaybackLog.shared.append("\(self.sourceURL) — \(reason)")
            switch verdict {
            case .fine: break
            case .nextPlan:
                if t.isFinite, t > 1 { self.resumeAt = t; self.youtubeStart = 0 }   // the next plan starts where this one was
                self.lastPlaybackError = reason
                if self.pendingPlans.isEmpty { self.couldNotPlay(token, error: reason, signedIn: false) }
                else { self.showLoading(self.mediaTitle ?? "Loading…"); self.tryNextPlan(token) }
            case .reload:
                self.recoverMidPlay(token, error: reason)
            }
        }
    }
    // What AVPlayer said: its waiting reason, the picture size it got (0×0 = no video decoded) and its last errors.
    private static func stallReason(_ p: AVPlayer, item: AVPlayerItem, played: Bool) -> String {
        var parts = [played ? "stopped while playing" : "never started playing"]
        if let w = p.reasonForWaitingToPlay { parts.append("waiting: \(w.rawValue)") }
        parts.append("status \(item.status.rawValue)")
        parts.append("picture \(Int(item.presentationSize.width))×\(Int(item.presentationSize.height))")
        if let a = item.accessLog()?.events.last, a.indicatedBitrate > 0 { parts.append("variant \(Int(a.indicatedBitrate / 1000)) kb/s") }
        let errors = (item.errorLog()?.events ?? []).suffix(3).map { e in
            "\(e.errorDomain) \(e.errorStatusCode)\(e.errorComment.map { " \($0)" } ?? "")\(e.uri.flatMap { URL(string: $0)?.host }.map { " (\($0))" } ?? "")"
        }
        if !errors.isEmpty { parts.append("errors: " + errors.joined(separator: "; ")) }
        else if let e = item.error { parts.append("error: \(e.localizedDescription)") }
        return parts.joined(separator: " · ")
    }

    // Playback that dies after it had started — a link that expired hours into a long video, a dropped connection, a
    // segment the server refused — used to leave a frozen window. It reloads the same video instead (a fresh yt-dlp read,
    // fresh links), resuming where it was; at most once a minute, after that the failure card says why.
    private var lastMidPlayReload = Date.distantPast
    private func recoverMidPlay(_ token: Int, error: String?) {
        guard token == loadToken, !isLocalFile else { return }
        savePosition()
        let reason = error ?? "Playback stopped"
        guard Date().timeIntervalSince(lastMidPlayReload) > 60 else { couldNotPlay(token, error: reason, signedIn: false); return }
        lastMidPlayReload = Date()
        PlaybackLog.shared.append("\(sourceURL) — stopped while playing (\(reason)); reloading")
        startLoad(sourceURL, title: mediaTitle)
    }

    // Most pixels worth decoding for the video area right now (StreamLadder.cap) — resizing moves it, so AVPlayer
    // switches renditions with the window.
    private func qualityCap() -> CGSize {
        StreamLadder.cap(points: window.contentView?.bounds.size ?? Self.standardSize, scale: window.backingScaleFactor)
    }
    private func ensureWebView() -> WKWebView {
        teardownAVPlayer()
        if let wv = webView { return wv }
        let cfg = WKWebViewConfiguration()
        cfg.processPool = Self.sharedProcessPool
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.preferences.isElementFullscreenEnabled = true
        let wv = WKWebView(frame: window.contentView!.bounds, configuration: cfg)
        wv.autoresizingMask = [.width, .height]
        wv.navigationDelegate = self
        wv.uiDelegate = self
        // YouTube serves a broken/blocked player to WKWebView's default user-agent; a normal desktop
        // Safari UA gets the real player.
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"
        wv.setValue(false, forKey: "drawsBackground")
        wv.unregisterDraggedTypes()   // let drops fall through to the window's PlayerDropView (replace-in-place)
        window.contentView!.addSubview(wv, positioned: .below, relativeTo: loadingView)
        webView = wv
        return wv
    }
    private func teardownWebView() {
        webView?.removeFromSuperview(); webView = nil
    }
    private func teardownAVPlayer() {
        stallTimer?.invalidate(); stallTimer = nil
        savePosition(); positionKey = nil; positionReady = false; skipTarget = nil
        statusObservation = nil
        if let o = endObserver { NotificationCenter.default.removeObserver(o); endObserver = nil }
        if let t = timeObserver { player?.removeTimeObserver(t); timeObserver = nil }
        hideControlsWork?.cancel(); controls.collapseVolume(); controls.alphaValue = 0
        player?.pause(); videoView?.removeFromSuperview(); videoView = nil; player = nil; bridge = nil
    }

    // Remember where this video is (every 5s while playing, on pause, and when it's torn down or the app quits).
    // Near the start or end, PlaybackPositions forgets it instead.
    func savePosition() {
        guard positionReady, let key = positionKey, let p = player, let item = p.currentItem else { return }
        let d = item.duration, t = p.currentTime().seconds, duration = d.isNumeric && d.seconds > 0 ? d.seconds : nil
        PlaybackPositions.shared.save(t, duration: duration, for: key)
        if WatchedVideos.shared.noteProgress(t, duration: duration, for: key) { NotificationCenter.default.post(name: .watchLibraryChanged, object: nil) }
        lastPositionSave = Date()
    }
    private func markWatched(_ key: String) {
        guard !WatchedVideos.shared.isWatched(key) else { return }
        WatchedVideos.shared.mark(key)
        NotificationCenter.default.post(name: .watchLibraryChanged, object: nil)
    }
    // Remember which video of the window's playlist this is — only while the list being walked is that playlist
    // (not the recommendations an unreadable list falls back to).
    private func recordPlaylistSpot() {
        guard let list = playlistID, let id = youtubeID, queue == nil || queue?.kind == .list else { return }
        PlaylistProgress.shared.set(PlaybackPositions.key(source: sourceURL, youtubeID: id), for: list)
    }

    // MARK: the start chip — top-left, for a few seconds after playback starts somewhere other than the beginning:
    // a playlist that carried on past its first video ("Playlist: 8 of 20 at 3:10 · Start from the Top"), else a video
    // that resumed ("Resumed at 12:34 · Start Over"). Clicking it undoes that. Too-small windows skip it.
    private func showStartChip(resumedAt seconds: Double?) {
        if let (index, count, token) = playlistStart, token == loadToken {
            playlistStart = nil
            let at = seconds.map { " at \(formatDuration($0))" } ?? ""
            showResumeChip("Playlist: \(index + 1) of \(count)\(at)", "Start from the Top") { [weak self] in
                guard let self = self, let item = self.queue?.jump(toItem: 0) else { return }
                self.startLoad(item.url, title: item.title)
            }
        } else if let s = seconds {
            showResumeChip("Resumed at \(formatDuration(s))", "Start Over") { [weak self] in
                guard let p = self?.player else { return }
                self?.skipTarget = nil
                p.seek(to: .zero); p.play(); self?.refreshControls()
            }
        }
    }
    private func showResumeChip(_ text: String, _ undo: String, action: @escaping () -> Void) {
        let size = window.contentView?.bounds.size ?? Self.standardSize
        let white = NSColor.white
        let title = NSMutableAttributedString(string: text + "  ·  ", attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: white.withAlphaComponent(0.85)])
        title.append(NSAttributedString(string: undo, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: white]))
        let w = ceil(title.size().width) + 20
        guard size.width >= w + 60, size.height >= 90 else { return }
        resumeChip.attributedTitle = title
        resumeChip.toolTip = undo
        resumeChip.frame = NSRect(x: 10, y: size.height - 30, width: w, height: 20)
        resumeChipAction = action
        NSAnimationContext.runAnimationGroup { $0.duration = 0.2; resumeChip.animator().alphaValue = 1 }
        hideChipWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.hideResumeChip(animated: true) }
        hideChipWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: work)
    }
    private func hideResumeChip(animated: Bool = false) {
        hideChipWork?.cancel(); hideChipWork = nil; resumeChipAction = nil
        guard resumeChip.alphaValue > 0 else { return }
        if animated { NSAnimationContext.runAnimationGroup { $0.duration = 0.3; resumeChip.animator().alphaValue = 0 } }
        else { resumeChip.alphaValue = 0 }
    }
    @objc private func resumeChipClicked() {
        let action = resumeChipAction
        hideResumeChip(animated: true)
        action?()
    }

    // MARK: playback controls — tiny bar at the bottom, shown on hover, auto-hidden while playing
    private func refreshControls() {
        if mirror != nil {
            let state = mirrorRemote()
            if let d = state.duration, d > 0 {
                controls.update(playing: state.playing, muted: false, volume: 1, current: state.position ?? 0, duration: d)
            } else {
                controls.update(playing: state.playing, muted: false, volume: 1, current: 0, duration: nil)
            }
            return
        }
        guard let p = player, let item = p.currentItem else { return }
        let dur = item.duration
        let live = isLive || !(dur.isNumeric && dur.seconds > 0)
        controls.update(playing: p.timeControlStatus != .paused, muted: p.isMuted, volume: Double(p.volume),
                        current: p.currentTime().seconds, duration: live ? nil : dur.seconds)
    }
    private func togglePlay() {
        if mirror != nil { mirrorTogglePlay(); return }
        guard let p = player else { return }
        if p.timeControlStatus != .paused { p.pause(); savePosition() }
        else {
            if let d = p.currentItem?.duration, d.isNumeric, p.currentTime().seconds >= d.seconds - 0.25 { p.seek(to: .zero) }
            p.play()
        }
        refreshControls()
    }
    private func seek(toFraction f: Double) {
        if mirror != nil {
            let state = mirrorRemote()
            if let d = state.duration, d > 0, state.controllable { mirrorSend(.seek(f * d)) }
            scheduleControlsHide()
            return
        }
        guard let p = player, let d = p.currentItem?.duration, d.isNumeric, d.seconds > 0 else { return }
        skipTarget = nil
        p.seek(to: CMTime(seconds: f * d.seconds, preferredTimescale: 600))
        scheduleControlsHide()
    }
    // Rapid skips (a quick run of clicks, the ⟲/⟳ buttons, a held arrow key) stack on the last target instead of
    // re-reading currentTime while the previous seek is still in flight. A default-tolerance seek snaps to a
    // keyframe, which can be seconds away, so skips allow only half a second either side.
    private var skipTarget: Double?
    private static let skipTolerance = CMTime(seconds: 0.5, preferredTimescale: 600)
    private func skip(_ seconds: Double) {
        if mirror != nil {
            if let t = mirrorRemote().skipTarget(seconds) { mirrorSend(.seek(t)) } else { mirrorCantControl() }
            return
        }
        guard let p = player else { return }
        var t = max(0, (skipTarget ?? p.currentTime().seconds) + seconds)
        if let d = p.currentItem?.duration, d.isNumeric, d.seconds > 0 { t = min(t, d.seconds) }
        skipTarget = t
        p.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: Self.skipTolerance, toleranceAfter: Self.skipTolerance) { [weak self] _ in
            DispatchQueue.main.async { if self?.skipTarget == t { self?.skipTarget = nil } }
        }
    }
    // Second and later clicks of a quick run, by zone (PlayerZone): the left/right thirds below the top skip 10 s per
    // click, the top third and bottom middle resize on the double-click, the centre ignores it (its first click
    // already played/paused). Web fallback: the page has its own controls, so a double-click anywhere resizes.
    private func multiClick(at point: NSPoint, clicks: Int) {
        guard player != nil || mirror != nil else { if clicks == 2 { toggleSavedSize() }; return }
        switch PlayerZone.at(point, in: surface.bounds.size) {
        case .skipBack:    skip(-10); showControls()
        case .skipForward: skip(10); showControls()
        case .resize:      if clicks == 2 { toggleSavedSize() }
        case .playPause:   break
        }
    }
    private func handleKey(_ e: NSEvent) -> Bool {
        if mirror != nil {                           // space and ←/→ act on the mirrored app (through Now Playing)
            guard !e.modifierFlags.contains(.command) else { return false }
            switch e.keyCode {
            case 49:  togglePlay(); showControls()
            case 123: skip(-5); showControls()
            case 124: skip(5); showControls()
            default:  return false
            }
            return true
        }
        if e.modifierFlags.contains(.command) {      // ⌘←/⌘→ step through Up Next (same as the menu); ⌥⌘U its list
            switch e.keyCode {
            case 123: previousItem()
            case 124: nextItem()
            case 32 where e.modifierFlags.contains(.option): toggleUpNextList()
            default:  return false
            }
            return true
        }
        guard player != nil else { return false }
        switch e.keyCode {
        case 49:  togglePlay(); showControls()       // space
        case 123: skip(-5); showControls()           // ←
        case 124: skip(5); showControls()            // →
        case 126: setVolume(Double(player?.volume ?? 1) + 0.1); showControls()   // ↑
        case 125: setVolume(Double(player?.volume ?? 1) - 0.1); showControls()   // ↓
        default:  return false
        }
        return true
    }
    // The volume slider and ↑/↓: this window's volume, remembered for the next window. Any level above zero unmutes.
    private func setVolume(_ value: Double) {
        guard let p = player else { return }
        let level = min(1, max(0, (value * 100).rounded() / 100))
        p.volume = Float(level)
        if level > 0 { p.isMuted = false }
        Prefs.playerVolume = level
        refreshControls()
    }
    private func showControls() {
        if mirror != nil {                           // the bar only for an app that answers and reports a position
            let state = mirrorRemote()
            guard state.controllable, state.duration != nil, mirror?.isEditingCrop == false else { return }
        } else {
            guard player != nil, loadingView.isHidden else { return }
        }
        refreshControls()
        if controls.alphaValue < 1 {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.15; controls.animator().alphaValue = 1 }
        }
        scheduleControlsHide()
    }
    private func scheduleControlsHide() {
        hideControlsWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.autoHideControls() }
        hideControlsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }
    // Stays up while paused or while the cursor rests on the bar; otherwise fades out.
    private func autoHideControls() {
        guard let cv = window.contentView else { return }
        let m = cv.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let paused = mirror != nil ? !mirrorRemote().playing : player?.timeControlStatus == .paused
        if controls.isScrubbing || (cv.bounds.contains(m) && (paused || controls.frame.contains(m))) {
            scheduleControlsHide(); return
        }
        hideControls()
    }
    private func hideControls() {
        guard !controls.isScrubbing else { return }
        hideControlsWork?.cancel()
        guard controls.alphaValue > 0 else { return }
        NSAnimationContext.runAnimationGroup { $0.duration = 0.25; controls.animator().alphaValue = 0 }
    }

    // MARK: Up Next — Next/Previous, and what happens when a video ends
    // This window can have an Up Next list as long as there's somewhere to look for one.
    private var canQueue: Bool { onStep == nil && (isLocalFile || youtubeID != nil) }
    // Build the list if this window doesn't have one yet: the playlist a `list=` link carried, what
    // YouTube would play next after a lone video, or the folder a local file sits in. `done` runs either
    // way — callers check `queue` themselves.
    private func ensureQueue(_ done: @escaping () -> Void) {
        if queue != nil { done(); return }
        if queueLoading { queueWaiters.append(done); return }
        if isLocalFile {
            queueTried = true
            queue = PlayQueue.folder(for: sourceURL, shuffled: shuffle)
            done(); return
        }
        guard let id = youtubeID else { queueTried = true; done(); return }
        queueLoading = true; queueWaiters.append(done)
        let token = queueToken, here = QueueItem(url: sourceURL, title: mediaTitle)
        guard let list = listID else { loadRecommended(id: id, here: here, token: token); return }
        YouTube.playlist("https://www.youtube.com/playlist?list=\(list)") { [weak self] name, vs in
            guard let self = self else { return }
            let items = vs.map { QueueItem(url: $0.url, title: $0.title) }
            // Unreadable list (a `RD…` mix, or a private one we have no cookies for) → recommendations instead.
            guard !items.isEmpty else { self.loadRecommended(id: id, here: here, token: token); return }
            let start = items.firstIndex { parseYouTube($0.url)?.id == id } ?? 0
            self.finishQueue(PlayQueue(kind: .list, name: name ?? "Playlist", items: items,
                                       startAt: start, shuffled: self.shuffle), token: token)
        }
    }
    private func loadRecommended(id: String, here: QueueItem, token: Int) {
        YouTubeUpNext.load(id: id) { [weak self] items in
            guard let self = self else { return }
            self.finishQueue(items.isEmpty ? nil : PlayQueue(kind: .recommended, name: "YouTube Recommended",
                                                             items: [here] + items, shuffled: self.shuffle), token: token)
        }
    }
    private func finishQueue(_ q: PlayQueue?, token: Int) {
        guard token == queueToken else { return }       // a different video is in this window now
        queueLoading = false; queueTried = true
        if let q = q { queue = queue.map { $0.merged(into: q) } ?? q }   // dropped on the list meanwhile: kept, right after
        let waiting = queueWaiters; queueWaiters = []
        waiting.forEach { $0() }
        upNextList?.reload()
    }
    // With autoplay on, have the list ready before the video ends — but only in its last minute, so
    // opening five players at once doesn't fire five page fetches.
    private func prefetchUpNext() {
        guard queue == nil, !queueTried, !queueLoading, canQueue, autoplay || repeatMode != .off else { return }
        guard let p = player, let d = p.currentItem?.duration, d.isNumeric, d.seconds > 0,
              d.seconds - p.currentTime().seconds < 60 else { return }
        ensureQueue {}
    }
    // Step through Up Next. `auto` = the video ended by itself, so stay quiet when there's nowhere to go.
    private func advance(_ delta: Int, auto: Bool = false) {
        if let step = onStep { step(delta); return }
        if queue == nil, canQueue, !auto { showLoading("Up Next…") }
        ensureQueue { [weak self] in
            guard let self = self else { return }
            if let item = self.queue?.step(delta, wrap: self.repeatMode == .all) {
                self.startLoad(item.url, title: item.title); return
            }
            // Recommendations ran out: ask YouTube what comes after the video playing now.
            if delta > 0, self.queue?.kind == .recommended, let id = parseYouTube(self.sourceURL)?.id {
                let token = self.queueToken
                YouTubeUpNext.load(id: id) { [weak self] more in
                    guard let self = self, token == self.queueToken else { return }
                    if (self.queue?.append(more) ?? 0) > 0, let item = self.queue?.step(delta, wrap: false) {
                        self.startLoad(item.url, title: item.title)
                    } else { self.deadEnd(auto) }
                }
                return
            }
            self.deadEnd(auto)
        }
    }
    private func deadEnd(_ auto: Bool) {
        if player?.currentItem?.status == .readyToPlay { hideLoading() }
        if !auto { NSSound.beep() }
    }
    // Repeat One loops here; otherwise Autoplay (or Repeat All, which implies playing on) moves along.
    private func itemDidEnd() {
        if let k = positionKey { markWatched(k) }
        if repeatMode == .one { player?.seek(to: .zero); player?.play(); refreshControls(); return }
        if let ended = onEnded { ended(); return }
        guard autoplay || repeatMode == .all else { refreshControls(); return }
        advance(1, auto: true)
    }
    @objc func nextItem() { advance(1) }
    @objc func previousItem() { advance(-1) }
    // Previous / Next / the list itself. With no list yet (a lone video), opening the menu starts
    // fetching one, so a second look at it shows what's coming.
    private func addUpNext(_ m: NSMenu) {
        let wrap = repeatMode == .all
        let prev = addItem(m, "Previous", #selector(previousItem), key: NSLeftArrowFunctionKey)
        let ahead = queue?.peek(1, wrap: wrap)
        let next = addItem(m, ahead?.title.map { "Next: " + Self.shorten($0) } ?? "Next", #selector(nextItem), key: NSRightArrowFunctionKey)
        let list = NSMenuItem(title: upNextList?.isShown == true ? "Hide Up Next List" : "Show Up Next List",
                              action: #selector(toggleUpNextList), keyEquivalent: "u")
        list.keyEquivalentModifierMask = [.command, .option]; list.target = self
        defer { m.addItem(list) }
        guard let q = queue else {
            prev.isEnabled = false; next.isEnabled = canQueue
            if canQueue { ensureQueue {} }
            return
        }
        prev.isEnabled = q.peek(-1, wrap: wrap) != nil
        next.isEnabled = ahead != nil || q.kind == .recommended      // recommendations top themselves up
        let up = NSMenuItem(title: "Up Next", action: nil, keyEquivalent: "")
        up.submenu = queueMenu(q)
        m.addItem(up)
    }
    // The list in play order (so Shuffle is visible), current item checked, click to jump to any of it.
    private func queueMenu(_ q: PlayQueue) -> NSMenu {
        let sm = NSMenu()
        let watched = WatchedVideos.shared.keys()
        let head = NSMenuItem(title: q.name, action: nil, keyEquivalent: "")
        head.isEnabled = false
        sm.addItem(head); sm.addItem(.separator())
        for i in q.order.prefix(60) {
            let item = q.items[i]
            let it = NSMenuItem(title: Self.shorten(item.title ?? item.url), action: #selector(queueItemChosen(_:)), keyEquivalent: "")
            it.target = self; it.tag = i
            it.state = i == q.currentIndex ? .on : .off
            if watched.contains(VideoLinks.key(item.url)) {     // watched: dimmed, like the panel's ✓ rows
                it.attributedTitle = NSAttributedString(string: it.title, attributes: [.foregroundColor: NSColor.secondaryLabelColor])
                it.toolTip = "Watched"
            }
            sm.addItem(it)
        }
        return sm
    }
    private func addPlaybackModes(_ m: NSMenu) {
        let auto = addItem(m, "Autoplay", #selector(toggleAutoplay))
        auto.state = autoplay ? .on : .off
        auto.toolTip = "When a video ends, play the next thing in Up Next."
        let all = addItem(m, "Repeat All", #selector(toggleRepeatAll))
        all.state = repeatMode == .all ? .on : .off
        all.toolTip = "Play the whole Up Next list on a loop."
        let one = addItem(m, "Repeat One", #selector(toggleRepeatOne))
        one.state = repeatMode == .one ? .on : .off
        one.toolTip = "Replay this video when it ends."
        let shuf = addItem(m, "Shuffle", #selector(toggleShuffle))
        shuf.state = shuffle ? .on : .off
        shuf.toolTip = "Play Up Next in a random order."
    }
    private static func shorten(_ s: String, _ max: Int = 46) -> String {
        s.count <= max ? s : String(s.prefix(max - 1)) + "…"
    }
    @objc func queueItemChosen(_ sender: NSMenuItem) {
        guard let item = queue?.jump(toItem: sender.tag) else { return }
        startLoad(item.url, title: item.title)
    }
    @objc func toggleAutoplay() { autoplay.toggle(); Prefs.autoplay = autoplay }
    @objc func toggleRepeatAll() { setRepeat(repeatMode == .all ? .off : .all) }
    @objc func toggleRepeatOne() { setRepeat(repeatMode == .one ? .off : .one) }
    private func setRepeat(_ m: RepeatMode) { repeatMode = m; Prefs.repeatMode = m.rawValue }
    @objc func toggleShuffle() {
        shuffle.toggle(); Prefs.shuffle = shuffle
        queue?.setShuffle(shuffle)
        upNextList?.reload()
    }

    // MARK: Up Next list (3.23) — the music window's drop-down (QueueDrawer), for this window's own list: drag to reorder,
    // ⌫ removes, double-click plays, drops go in where they land and play in this window. A window the universal queue
    // runs shows that queue's list (under the music window) instead.
    @objc func toggleUpNextList() {
        if let show = onShowList { show(); return }
        let list = upNextList ?? makeUpNextList()
        if list.isShown { list.hide(); return }
        list.show(under: window)
        if queue == nil, canQueue { ensureQueue { [weak self] in self?.upNextList?.reload() } }   // a lone video: looked up now
    }
    func hideUpNextList() { upNextList?.hide() }
    var upNextListFrame: NSRect? { upNextList?.isShown == true ? upNextList?.window.frame : nil }
    private func makeUpNextList() -> QueueDrawer {
        let d = QueueDrawer()
        d.emptyHint = "Drop videos, files or links here — they play next in this window."
        d.idleHint = "Drop videos, files or links here to play them next in this window."
        d.queue = { [weak self] in self?.queue }
        d.nowPlaying = { [weak self] in
            guard let self = self, !self.sourceURL.isEmpty else { return nil }
            return QueueItem(url: self.sourceURL, title: self.mediaTitle, source: isLocalMedia(self.sourceURL) ? .file : .web)
        }
        d.onPlay = { [weak self] id in
            guard let self = self, let item = self.queue?.jump(to: id) else { return }
            self.startLoad(item.url, title: item.title)
        }
        d.onRemove = { [weak self] ids in self?.queue?.remove(ids: ids); self?.upNextList?.reload() }
        d.onMove = { [weak self] ids, position in self?.queue?.move(ids: ids, to: position); self?.upNextList?.reload() }
        d.onInsert = { [weak self] items, position in self?.insertIntoUpNext(items, at: position) }
        d.onClear = { [weak self] in self?.queue?.clearAdded(); self?.upNextList?.reload() }
        upNextList = d
        return d
    }
    // Dropped on the list: videos, files and links play here in turn (Music/Spotify songs belong to the music window's list).
    func insertIntoUpNext(_ items: [QueueItem], at position: Int?) {
        let here = items.filter { !$0.source.isExternal }
        if here.count < items.count { NSSound.beep() }
        guard !here.isEmpty else { return }
        if queue == nil {                                    // a lone video: these, then whatever its list turns out to be
            queue = PlayQueue(kind: .list, name: "Up Next", items: [QueueItem(url: sourceURL, title: mediaTitle)])
            queue?.insert(here, .later)
        } else if let p = position { queue?.insert(here, .at(p)) } else { queue?.insert(here, .later) }
        upNextList?.reload()
    }

    // MARK: mirror (3.29) — another app's window, live (WindowMirror.swift). The window keeps everything a player has (move,
    // resize, edges, Pin, Tile Windows, the click zones); clicks, keys and the playback bar act on the mirrored app through macOS's
    // Now Playing — only while that app is the one playing, else a chip says so and offers to bring it forward. Dropping a link on
    // the mirror plays that link here instead (startLoad tears the mirror down).
    var isMirror: Bool { mirror != nil }
    var mirroredApp: String? { mirror?.source.bundleID }
    func startMirror(_ session: MirrorSession) {
        loadToken += 1; queueToken += 1
        resolveTask?.cancel(); resolveTask = nil
        teardownAVPlayer(); teardownWebView(); teardownMirror()
        hideLoading(); failureView.isHidden = true; hideResumeChip()
        upNextList?.hide()
        queue = nil; queueTried = true; pendingPlans = []; youtubeID = nil; listID = nil; playlistID = nil
        sourceURL = ""; isLocalFile = false; isLive = false; info = nil
        mirror = session
        mirrorTitleChanged()
        guard let cv = window.contentView else { return }
        session.picture.frame = cv.bounds; session.picture.autoresizingMask = [.width, .height]
        cv.addSubview(session.picture, positioned: .below, relativeTo: loadingView)
        session.overlay.frame = cv.bounds; session.overlay.autoresizingMask = [.width, .height]
        cv.addSubview(session.overlay, positioned: .above, relativeTo: failureView)
        controls.showsVolume = false                 // the app's own volume isn't Watch's to set
        session.onAspectChange = { [weak self] a in self?.fitMirror(aspect: a, animate: true) }
        session.onCropFound = { [weak self] in
            self?.showResumeChip("Cropped to the video", "Show Whole Window") { [weak self] in self?.mirror?.showWholeWindow() }
        }
        session.onSourceChange = { [weak self] in self?.mirrorTitleChanged() }
        session.onUserStopped = { [weak self] in self?.window.close() }
        session.start()
        fitMirror(aspect: session.aspect, animate: false)
        if !window.isVisible { window.makeKeyAndOrderFront(nil) }
        window.makeFirstResponder(surface)
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self, self.controls.alphaValue > 0 else { return }
            self.refreshControls()
        }
        RunLoop.main.add(t, forMode: .common)
        mirrorTimer = t
        manager?.beginPlaybackActivity()             // App Nap would make a mirror in the background stutter
        manager?.mirrorsChanged()
    }
    private func teardownMirror(reshape: Bool = true) {
        guard let m = mirror else { return }
        m.onAspectChange = nil; m.onCropFound = nil; m.onSourceChange = nil; m.onUserStopped = nil
        m.stop()
        m.picture.removeFromSuperview(); m.overlay.removeFromSuperview()
        mirror = nil
        mirrorTimer?.invalidate(); mirrorTimer = nil
        hideControlsWork?.cancel(); controls.alphaValue = 0; controls.showsVolume = true
        hideResumeChip()
        window.contentAspectRatio = NSSize(width: 16, height: 9)
        if reshape, window.isVisible, window.frame.width > 0 {   // back to the players' 16:9 when something plays here instead
            let vis = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
            window.setFrame(MirrorLayout.windowFrame(aspect: 16.0 / 9, current: window.frame, visible: vis), display: true)
        }
        manager?.mirrorsChanged()
    }
    private func mirrorTitleChanged() {
        guard let s = mirror?.source else { return }
        mediaTitle = s.title ?? s.appName
        window.title = s.title.map { "\(s.appName) — \($0)" } ?? s.appName
    }
    // The window takes the picture's shape: same top-left corner and width (or height, for a tall picture), on screen.
    private func fitMirror(aspect: CGFloat, animate: Bool) {
        guard aspect > 0 else { return }
        window.contentAspectRatio = NSSize(width: (aspect * 1000).rounded(), height: 1000)
        let vis = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let f = MirrorLayout.windowFrame(aspect: aspect, current: window.frame, visible: vis)
        guard f != window.frame else { return }
        window.setFrame(f, display: true, animate: animate && window.isVisible)
    }
    private func mirrorRemote() -> MirrorRemoteState {
        guard let app = mirror?.source.bundleID else { return .unavailable }
        return manager?.mirrorState?(app) ?? .unavailable
    }
    private func mirrorSend(_ request: NowPlayingRequest) {
        guard let app = mirror?.source.bundleID, manager?.mirrorCommand?(request, app) == true else { mirrorCantControl(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.refreshControls() }
    }
    private func mirrorTogglePlay() {
        let state = mirrorRemote()
        guard state.controllable else { mirrorCantControl(); return }
        mirrorSend(state.toggleCommand)
    }
    // The app isn't the one macOS calls now playing (or doesn't say where it is): say so, and offer to bring it forward.
    private func mirrorCantControl() {
        guard let s = mirror?.source else { return }
        showResumeChip("Play and pause it in \(s.appName)", "Show \(s.appName)") { [weak self] in self?.showMirroredApp() }
    }
    @objc func showMirroredApp() {
        guard let id = mirror?.source.bundleID,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first else { return }
        app.activate(options: [])
    }
    @objc func findVideoAgain() { mirror?.findVideoAgain() }
    @objc func adjustCrop() { hideControls(); hideResumeChip(); mirror?.editCrop() }
    @objc func showWholeWindow() { mirror?.showWholeWindow() }
    @objc func chooseAnotherWindow() { mirror?.chooseAnotherWindow() }
    private func mirrorMenu() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        addItem(m, "Close", #selector(closeSelf))
        addItem(m, isPinned ? "Unpin" : "Pin (Always on Top)", #selector(togglePin))
        if (manager?.players.count ?? 0) > 1 { addItem(m, "Tile Windows", #selector(tileWindows)) }
        m.addItem(.separator())
        if let s = mirror?.source {
            let what = NSMenuItem(title: "Mirroring \(s.appName)", action: nil, keyEquivalent: ""); what.isEnabled = false
            m.addItem(what)
            if s.bundleID != nil { addItem(m, "Show \(s.appName)", #selector(showMirroredApp)) }
        }
        m.addItem(.separator())
        addItem(m, "Find the Video Again", #selector(findVideoAgain))
        addItem(m, "Adjust Crop…", #selector(adjustCrop))
        if mirror?.isCropped == true { addItem(m, "Show Whole Window", #selector(showWholeWindow)) }
        m.addItem(.separator())
        addItem(m, "Choose Another Window…", #selector(chooseAnotherWindow))
        return m
    }

    // MARK: double-click — back to the size the window had before its latest resize. Every manual resize
    // updates that size, and a double-click itself counts as a resize, so repeated double-clicks toggle.
    func windowWillStartLiveResize(_ n: Notification) { resizeStartSize = window.frame.size }
    func windowDidEndLiveResize(_ n: Notification) {
        if let start = resizeStartSize, start != window.frame.size { previousSize = start }
        resizeStartSize = nil
    }
    private func toggleSavedSize() {
        let current = window.frame
        let standard = mirror.map { NSSize(width: Self.standardSize.width, height: (Self.standardSize.width / $0.aspect).rounded()) } ?? Self.standardSize
        let target = previousSize ?? window.frameRect(forContentRect: NSRect(origin: .zero, size: standard)).size
        previousSize = current.size
        guard target != current.size else { return }
        var f = NSRect(x: current.minX, y: current.maxY - target.height, width: target.width, height: target.height)
        if let vis = (window.screen ?? NSScreen.main)?.visibleFrame {
            f.origin.x = min(max(f.minX, vis.minX), vis.maxX - f.width)
            f.origin.y = min(max(f.minY, vis.minY), vis.maxY - f.height)
        }
        window.setFrame(f, display: true, animate: true)
    }
    // A double-click that lands on the (invisible) title bar zooms instead — route it to the same toggle.
    func windowShouldZoom(_ w: NSWindow, toFrame newFrame: NSRect) -> Bool { toggleSavedSize(); return false }

    func webView(_ wv: WKWebView, didFinish navigation: WKNavigation!) { hideLoading() }
    // A site's page that won't load: stop the spinner (its error stays in the log).
    func webView(_ wv: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        hideLoading(); PlaybackLog.shared.append("\(sourceURL) — page: \(error.localizedDescription)")
    }
    func webView(_ wv: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { hideLoading() }

    func webView(_ wv: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let u = navigationAction.request.url { wv.load(URLRequest(url: u)) }
        return nil
    }

    // MARK: menus
    @discardableResult
    private func addItem(_ m: NSMenu, _ t: String, _ a: Selector, key: Int? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: t, action: a, keyEquivalent: key.flatMap { UnicodeScalar($0).map { String(Character($0)) } } ?? "")
        if key != nil { it.keyEquivalentModifierMask = .command }
        it.target = self; m.addItem(it)
        return it
    }
    @objc func showMenu() {
        playerMenu().popUp(positioning: nil, at: NSPoint(x: dotButton.frame.minX - 150, y: dotButton.frame.minY - 4), in: window.contentView)
    }
    private func playerMenu() -> NSMenu {
        if mirror != nil { return mirrorMenu() }
        let m = NSMenu()
        m.autoenablesItems = false
        addItem(m, "Close", #selector(closeSelf))
        addItem(m, isPinned ? "Unpin" : "Pin (Always on Top)", #selector(togglePin))
        if (manager?.players.count ?? 0) > 1 { addItem(m, "Tile Windows", #selector(tileWindows)) }
        if !sourceURL.isEmpty, !YouTube.isPlaylistLink(sourceURL) {
            addItem(m, Favourites.shared.contains(sourceURL) ? "Remove from Favourites" : "Add to Favourites", #selector(toggleFavourite))
        }
        m.addItem(.separator())
        addUpNext(m)
        m.addItem(.separator())
        addPlaybackModes(m)
        // Which rendition is showing — it follows the window's size (StreamLadder).
        if let h = player?.currentItem?.presentationSize.height, let label = StreamLadder.label(height: Double(h)) {
            let q = NSMenuItem(title: "Playing at \(label)", action: nil, keyEquivalent: ""); q.isEnabled = false
            m.addItem(.separator()); m.addItem(q)
        }
        if !isLocalFile {
            m.addItem(.separator())
            if isLive { addItem(m, "Record Live Stream", #selector(downloadVideo)) }
            else {
                func sub(_ title: String, _ items: [(String, DownloadKind)]) {
                    let it = NSMenuItem(title: title, action: nil, keyEquivalent: ""), sm = NSMenu()
                    for (t, k) in items {
                        let x = NSMenuItem(title: t, action: #selector(downloadKindChosen(_:)), keyEquivalent: "")
                        x.target = self; x.representedObject = DownloadRequest(sourceURL, mediaTitle, k); sm.addItem(x)
                    }
                    it.submenu = sm; m.addItem(it)
                }
                sub("Download Video", [("Original (Source Format)", .originalVideo), ("MP4 (Highest Quality)", .mp4Best)])
                sub("Download Audio", [("Original Audio", .originalAudio), ("MP3 (Source Bit Rate)", .mp3)])
            }
            m.addItem(.separator())
            addItem(m, "Copy Link", #selector(copyLink))
            addItem(m, "Open in Browser", #selector(openInBrowser))
        }
        return m
    }
    @objc func tileWindows() { manager?.tile(on: window.screen) }
    // Read-only state for the isolated UI checks (Tests/PanelMain.swift), which drive the real click surface and keys.
    var isPlayingNatively: Bool { player != nil && webView == nil }
    var isPlaying: Bool { player.map { $0.timeControlStatus != .paused } ?? false }
    var playbackTime: Double { player?.currentTime().seconds ?? 0 }
    var playbackVolume: Double { Double(player?.volume ?? 0) }
    var qualityLimit: CGSize { player?.currentItem?.preferredMaximumResolution ?? .zero }
    var videoArea: NSRect { videoView?.frame ?? .zero }
    var showsFailure: Bool { !failureView.isHidden }
    var clickSurface: PlayerSurfaceView { surface }
    var menuTitles: [String] { playerMenu().items.map(\.title) }
    // Driven from the music window while this video is the universal queue's current item.
    var playbackDuration: Double? {
        guard let d = player?.currentItem?.duration, d.isNumeric, d.seconds > 0 else { return nil }
        return d.seconds
    }
    func setPaused(_ paused: Bool) { if player != nil, paused == isPlaying { togglePlay() } }
    func seek(toSeconds t: Double) {
        guard let p = player else { return }
        skipTarget = nil
        p.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600), toleranceBefore: Self.skipTolerance, toleranceAfter: Self.skipTolerance)
        refreshControls()
    }
    func setPlaybackVolume(_ level: Double) { setVolume(level) }
    // A grid slot from Tile Windows. It counts as a resize, so a double-click afterwards returns to the old size.
    func moveToTile(_ f: NSRect) {
        if f.size != window.frame.size { previousSize = window.frame.size }
        window.animator().setFrame(f, display: true)
    }
    @objc func downloadVideo() { manager?.onDownload?(sourceURL, mediaTitle, .video) }
    @objc func downloadKindChosen(_ item: NSMenuItem) {
        guard let r = item.representedObject as? DownloadRequest else { return }
        manager?.onDownload?(r.link, r.title, r.kind)
    }
    @objc func togglePin() {
        isPinned.toggle()
        window.level = isPinned ? NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1) : .floating
    }
    @objc func toggleFavourite() {
        guard !sourceURL.isEmpty else { return }
        if Favourites.shared.contains(sourceURL) { Favourites.shared.remove(sourceURL) }
        else { Favourites.shared.add(sourceURL, info: info ?? LinkInfo(title: mediaTitle)) }
        NotificationCenter.default.post(name: .watchLibraryChanged, object: nil)
    }
    @objc func copyLink() {
        guard !sourceURL.isEmpty else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(sourceURL, forType: .string)
    }
    @objc func openInBrowser() { if let u = URL(string: sourceURL) { NSWorkspace.shared.open(u) } }
    @objc func closeSelf() { window.close() }
    // A mirror's shape is its own: only video windows set the size the next player opens at.
    func windowDidMove(_ n: Notification) { if mirror == nil { manager?.rememberFrame(window.frame) } }
    func windowDidResize(_ n: Notification) {
        if mirror == nil { manager?.rememberFrame(window.frame) }
        player?.currentItem?.preferredMaximumResolution = qualityCap()
    }
    func windowWillClose(_ n: Notification) {
        if mirror == nil { manager?.rememberFrame(window.frame) }
        resolveTask?.cancel(); resolveTask = nil
        loadToken += 1; queueToken += 1; queueWaiters = []
        teardownAVPlayer(); teardownWebView(); teardownMirror(reshape: false)
        upNextList?.hide()
        let closed = onClosed
        onClosed = nil; onEnded = nil; onStep = nil; onShowList = nil
        manager?.removed(self)
        closed?()
    }
}
