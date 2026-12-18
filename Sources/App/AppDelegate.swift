// AppDelegate.swift — AppDelegate — app lifecycle, status item, playback entry point, clipboard watch, menus, hotkey.
// (Split out of main.swift; see MAP.md.)

import Cocoa
import Carbon
import ServiceManagement

class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate, NSSearchFieldDelegate {
    var statusItem: NSStatusItem!
    var dropdown: NSWindow!
    var hotKeyRef: EventHotKeyRef?
    var settingsController: SettingsController?
    var welcomeController: WelcomeController?
    var signInController: YouTubeSignInController?
    var suppressMoveSave = false
    var dragView: DragReceiverView?
    var pendingURLPlays: [String] = []
    var pendingFiles: [String] = []                  // Finder ▸ Open With before launch finished (3.24)
    // macOS's Now Playing for Watch's own playback, and pausing Music/Spotify while Watch plays (3.24; systemTick).
    lazy var systemNowPlaying: SystemNowPlaying = {
        let s = SystemNowPlaying()
        s.onCommand = { [weak self] request in self?.systemCommand(request) ?? false }
        return s
    }()
    var systemTimer: Timer?
    var systemSource = OwnPlayback.Source.none
    weak var systemPlayer: PlayerWindowController?
    var lastPlayed: [ObjectIdentifier: Date] = [:]
    var watchWasPlaying: Set<ObjectIdentifier> = []      // what of Watch's played at the last tick (a window, or the queue)
    var pausedForWatch: String?          // the music app Watch paused, to play again when Watch is done
    var musicPlaying: [String: Bool] = [:]    // Music/Spotify's own broadcasts, whatever the Now Playing preference
    var playerArtwork: (url: String, data: Data?)?

    let windowManager = WindowManager()
    let mediaMonitor = MediaMonitor()
    let downloads = DownloadManager()
    var mediaItems: [MediaItem] = []
    var browsersAwaitingAccess: [Browser] = []
    // Now Playing: what another app is playing (NowPlaying.swift) — the list's first row; its artwork opens in
    // `artworkWindow`, which then follows the music. The adapter runs only while the panel or that window shows.
    // Every app's report comes through (Watch's own included) — isMusicSource decides what the music window follows.
    let nowPlaying = NowPlayingMonitor(ignoring: [])
    var musicControl = MusicAppControl()            // Music/Spotify: volume, artwork, commands addressed to that app
    var electedApp: String?                         // what macOS calls "now playing" — may well be a video
    let nowPlayingRemote = NowPlayingRemote()       // the artwork window's controls — only on a click
    var nowPlayingInfo: NowPlayingInfo?
    var nowPlayingImage: NSImage?               // decoded once per artwork change
    var nowPlayingRow: NSStackView!
    var nowPlayingBars: PlayingBarsView?     // the row's playing indicator (checked by the harness)
    var ticker: MenuBarTicker?                  // 3.26: the song in the menu bar (Prefs.showTicker)
    var artworkWindow: ArtworkWindowController?
    // The universal queue under the music window (UpNext.swift) and its drop-down list (QueueDrawer.swift).
    lazy var upNext: UniversalQueue = makeUpNext()
    lazy var ownControl: OwnPlaybackControl = { let c = OwnPlaybackControl(); c.queue = self.upNext; return c }()
    var queueDrawer: QueueDrawer?
    var lastClipboardChangeCount = NSPasteboard.general.changeCount
    var clipboardTimer: Timer?

    // The one field: search YouTube, or paste a link to play it. Typing filters Recent Links; ↑/↓ + Return
    // pick a row (`highlighted`); Esc clears, goes back, then hides the panel.
    var searchField: NSSearchField!
    var pasteDownloadButton: NSButton!
    var highlighted: Int?
    var mediaHeader: NSView!
    var mediaSection: NSStackView!
    var mainScroll: NSScrollView!
    // Browse pages (search results · History · Playlists) slide over the main view; Back pops.
    var browseView: NSView!
    var browseScroll: NSScrollView!
    var browseList: NSStackView!
    var browseTitle: NSTextField!
    var browseAction: NSButton!
    var browseStack: [BrowseEntry] = []
    var browseToken = 0
    var browseTask: YtDlpTask?                  // the page's running yt-dlp call; a newer page or Back cancels it
    var searchCache = SearchCache<SearchPage>()
    var podcastCache = SearchCache<[PodcastShow]>()
    var searchService = SearchService.youtube
    let liveSearch = LiveSearch()
    var activeSearchQuery: String?
    var downloadsHeader: NSView!
    var downloadsSection: NSStackView!
    var clipSection: NSStackView!
    var clipTitle: NSTextField!                 // "Matching Links" while the field filters; the tabs otherwise
    var listTabs: NSStackView!                  // Recent Links | ★ Favourites (Prefs.showFavourites)
    var recentTab: NSButton!
    var favouritesTab: NSButton!
    var statusLabel: NSTextField!

    // Short: the field and the newest links; everything else scrolls. The first video takes the panel's place
    // (see play).
    let panelW: CGFloat = 320, panelH: CGFloat = 250
    let headerH: CGFloat = 40, fieldH: CGFloat = 34   // header, then the pinned field row; pages fill the rest
    let links = ClipboardLinkStore.shared
    let favourites = Favourites.shared

    func applicationWillFinishLaunching(_ n: Notification) {
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleURLEvent(_:reply:)),
                                                     forEventClass: AEEventClass(kInternetEventClass),
                                                     andEventID: AEEventID(kAEGetURL))
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.accessory)
        UserDefaults.standard.removeObject(forKey: "watchFrame")   // legacy: panel no longer restores a detached frame
        Prefs.detached = false
        setupStatusItem()
        setupPanel()
        setupMainMenu()
        installHotkeyHandler()
        applyHotkey(keyCode: Prefs.hotkeyKeyCode, carbonModifiers: Prefs.hotkeyCarbon)
        registerLoginItem()
        favourites.importPins(from: links)          // once: 3.12's Recent Links pins become favourites
        VideoLinks.spotifyInstalled = NSWorkspace.shared.urlForApplication(withBundleIdentifier: SpotifyLink.bundleID) != nil
        startClipboardWatch()
        mediaMonitor.onUpdate = { [weak self] items, waiting in
            self?.mediaItems = items; self?.browsersAwaitingAccess = waiting; self?.rebuildMediaSection()
        }
        nowPlaying.onUpdate = { [weak self] info in self?.nowPlayingChanged(info) }
        nowPlaying.want(.ticker, Prefs.showTicker)
        // Music's and Spotify's own track-change broadcasts keep the music window right while a video holds the slot.
        for name in NowPlayingInfo.broadcasts.keys {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(musicBroadcast(_:)), name: Notification.Name(name), object: nil)
        }
        windowManager.onInfo = { [weak self] url, info in
            self?.links.update(url, with: info); self?.favourites.update(url, with: info); self?.rebuildClipSection()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(libraryChanged), name: .watchLibraryChanged, object: nil)
        windowManager.onDownload = { [weak self] url, title, kind in self?.startDownload(url, title: title, kind: kind) }
        windowManager.mirrorState = { [weak self] app in self?.mirrorState(app) ?? .unavailable }
        windowManager.mirrorCommand = { [weak self] request, app in self?.mirrorCommand(request, to: app) ?? false }
        windowManager.onMirrorsChanged = { [weak self] in
            guard let self = self else { return }
            self.nowPlaying.want(.mirror, self.windowManager.hasMirrors)
        }
        downloads.onChange = { [weak self] in self?.rebuildDownloadsSection() }
        downloads.onFinish = { [weak self] job in
            switch job.state {
            case .done:   self?.flash("Downloaded ✓")
            case .failed: self?.flash("Download failed")
            default: break
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(appResignedActive),
                                               name: NSApplication.didResignActiveNotification, object: nil)
        let queued = pendingURLPlays
        pendingURLPlays.removeAll()
        queued.forEach { play($0) }
        if !pendingFiles.isEmpty { let files = pendingFiles; pendingFiles = []; openFiles(files) }
        // First launch only: the setup guide (reopen any time from Preferences ▸ Setup Guide…).
        if !Prefs.hasSeenWelcome { Prefs.hasSeenWelcome = true; openWelcome() }
    }
    func applicationWillTerminate(_ n: Notification) {
        liveSearch.cancel(); browseTask?.cancel()
        windowManager.players.forEach { $0.savePosition() }
        upNext.quitting()
        downloads.stopAll()
        ticker?.hide()
        nowPlaying.stopAll()
    }
    @objc func handleURLEvent(_ e: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        // glasskit-watch://queue?url=…[&url=…][&at=next|later] — onto Up Next under the music window.
        if let raw = e.paramDescriptor(forKeyword: keyDirectObject)?.stringValue, let comps = URLComponents(string: raw),
           comps.scheme == "glasskit-watch", comps.host == "queue", statusItem != nil {
            let urls = (comps.queryItems ?? []).filter { $0.name == "url" }.compactMap(\.value).filter { !$0.isEmpty }
            let next = comps.queryItems?.first { $0.name == "at" }?.value == "next"
            enqueue(urls.map { QueueItem(url: $0) }, next ? .next : .later)
            return
        }
        guard let raw = e.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let comps = URLComponents(string: raw),
              comps.scheme == "glasskit-watch",
              comps.host == "play",
              let videoURL = comps.queryItems?.first(where: { $0.name == "url" })?.value,
              !videoURL.isEmpty else { return }
        if statusItem == nil { pendingURLPlays.append(videoURL) }
        else { play(videoURL) }
    }
    @objc func appResignedActive() {
        if dropdown.isVisible && !Prefs.pinned && !Prefs.detached { stopPanelSearch(); dropdown.orderOut(nil); stopPanelMonitors() }
    }

    // MARK: status item + drag-and-drop (B4)
    func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let b = statusItem.button {
            b.image = NSImage(systemSymbolName: "play.rectangle", accessibilityDescription: "Watch")
            b.action = #selector(statusClicked); b.target = self
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            let drag = DragReceiverView(frame: b.bounds)
            drag.autoresizingMask = [.width, .height]
            drag.onDrop = { [weak self] s in self?.play(s) }
            drag.onDropMany = { [weak self] items in self?.enqueue(items, .later) }   // several, or ⌥-drop: Up Next
            b.addSubview(drag)
            dragView = drag
        }
    }
    @objc func statusClicked() {
        if let e = NSApp.currentEvent, e.type == .rightMouseUp {
            statusItem.menu = appMenu(); statusItem.button?.performClick(nil); statusItem.menu = nil
        } else { togglePanel() }
    }

    // MARK: Finder ▸ Open With ▸ Watch (3.24)
    func application(_ sender: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL).map(\.path)
        guard !files.isEmpty else { return }
        if statusItem == nil { pendingFiles += files } else { openFiles(files) }
    }
    // One video plays in a window (its folder becomes its Up Next); audio, folders and several files go to Up Next under the
    // music window.
    func openFiles(_ paths: [String]) {
        let items = paths.flatMap { path -> [QueueItem] in
            var folder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: path, isDirectory: &folder) else { return [] }
            if folder.boolValue { return PlayQueue.media(inFolder: URL(fileURLWithPath: path)) }
            return PlayQueue.mediaKind((path as NSString).pathExtension) != nil ? [QueueItem(url: path)] : []
        }
        guard !items.isEmpty else { NSSound.beep(); return }
        if items.count == 1, items[0].source == .file { play(items[0].url); return }
        pauseMusicForWatch(asking: true)
        upNext.playNow(items)
        showQueue()
    }

    // MARK: podcasts (3.22) — iTunes Search / Lookup and feeds (Podcasts.swift); episodes play in the music window
    // Boundaries for live service calls; the isolated UI harness substitutes fixture answers.
    func performPodcastSearch(_ query: String, completion: @escaping ([PodcastShow]?, String) -> Void) {
        PodcastDirectory.search(query, completion: completion)
    }
    func fetchEpisodes(_ link: String, completion: @escaping (PodcastShow?, [PodcastEpisode], String) -> Void) {
        PodcastDirectory.episodes(link, completion: completion)
    }
    // An Apple Podcasts episode link → the episode: its show's lookup, else yt-dlp (which reads older episodes' pages).
    func resolveEpisode(_ link: String, completion: @escaping (PodcastEpisode?) -> Void) {
        PodcastDirectory.episode(link) { found in
            if let e = found { completion(e); return }
            YtDlp.captureWithError(["-J", "--no-playlist", "--no-warnings", link], timeout: 40) { data, _ in
                let j = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                guard let j = j, let audio = j["url"] as? String, let title = j["title"] as? String else { completion(nil); return }
                let ids = PodcastLinks.parse(link)
                completion(PodcastEpisode(title: title, audioURL: audio, duration: (j["duration"] as? Double) ?? (j["duration"] as? Int).map(Double.init),
                                          artwork: j["thumbnail"] as? String, show: (j["series"] as? String) ?? (j["uploader"] as? String),
                                          appleID: ids?.episode, showID: ids?.show))
            }
        }
    }
    // MARK: your Music library (3.23) — the Music tab (MusicLibrary.swift); songs play in Music through Up Next
    // Boundary for the AppleScript search; the isolated UI harness substitutes fixture answers.
    func performLibrarySearch(_ query: String, completion: @escaping (LibraryAnswer) -> Void) {
        musicControl.searchLibrary(query, completion: completion)
    }
    // One boundary for live service calls; the isolated UI harness substitutes delayed fixture results.
    func performSearch(_ query: String, limit: Int, completion: @escaping ([YTVideo]?, String) -> Void) -> YtDlpTask {
        YouTube.search(query, limit: limit, completion: completion)
    }
    // MARK: playback entry point — a window opens immediately and resolves its own stream (see PlayerWindowController.load)
    // `queue` is the list the video was picked from (search results, History, a playlist page); it becomes
    // that window's Up Next. Without one the player works out its own — see PlayerWindowController.ensureQueue.
    func play(_ raw: String, queue: PlayQueue? = nil) {
        liveSearch.cancel()
        let input = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        if SpotifyLink.isSpotify(input) { playSpotify(input); return }       // the Spotify app plays it, as Up Next's item
        if PodcastLinks.isEpisode(input) { playEpisodeLink(input); return }  // Watch plays the episode's audio in the music window
        let local = isLocalMedia(input)
        guard local || looksLikeURL(input) else { flash("Not a recognizable video link"); return }
        // The first video turns the panel into the player: it opens on the panel's spot and the panel hides
        // (the menu-bar icon brings it back). With players already open, new ones tile beside them.
        let panelShown = dropdown.isVisible && dropdown.isOnActiveSpace
        let musicFrame = artworkWindow?.window.isVisible == true ? artworkWindow?.window.frame : nil
        let takeOver = panelShown && windowManager.players.isEmpty
            && !(musicFrame.map { windowManager.takeFrame(replacing: dropdown.frame).intersects($0) } ?? false)
        let pc = windowManager.open(input, anchor: statusItem, queue: queue, replacing: takeOver ? dropdown.frame : nil)
        if takeOver { stopPanelSearch(); dropdown.orderOut(nil); stopPanelMonitors() }
        pauseMusicForWatch(asking: true)                       // your own click: macOS may ask once
        ensureSystemTick()
        if !local { recordLink(pc.sourceURL, probe: false) }   // the player reports title/thumbnail via onInfo
    }
    // Puts a video link on top of Recent Links. `probe` asks yt-dlp for its title, thumbnail and duration when
    // the list doesn't know them yet (a played video reports its own through WindowManager.onInfo).
    func recordLink(_ url: String, probe: Bool = true) {
        links.add(url)
        rebuildClipSection()
        guard probe, links.link(for: url)?.title == nil else { return }
        if SpotifyLink.isSpotify(url) {                       // yt-dlp can't read Spotify; its public oEmbed can
            SpotifyOEmbed.info(url) { [weak self] info in
                guard let self = self, let info = info else { return }
                self.links.update(url, with: info); self.rebuildClipSection()
            }
            return
        }
        probeLink(url) { [weak self] info in
            guard let self = self, let info = info else { return }
            self.links.update(url, with: info); self.rebuildClipSection()
        }
    }
    func flash(_ s: String) {
        statusLabel.stringValue = s
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in if self?.statusLabel.stringValue == s { self?.statusLabel.stringValue = "Watch" } }
    }

    // MARK: B5 clipboard watcher (continuous, lightweight — just an int compare per tick)
    // 4.0: since macOS 15.4 an app that reads the clipboard by itself can make macOS ask "Allow Watch to paste from …?" —
    // a pop-up nobody asked for. Watch notices copied links on its own only where that's allowed without asking (System
    // Settings ▸ Privacy & Security ▸ Paste from Other Apps ▸ Watch: Allow). Seeing that the clipboard changed reads
    // nothing; pasting into the field and the hotkey are your own actions and still work.
    static var mayWatchClipboard: Bool {
        if #available(macOS 15.4, *) { return NSPasteboard.general.accessBehavior == .alwaysAllow }
        return true
    }
    func startClipboardWatch() {
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.checkClipboard() }
    }
    func checkClipboard() {
        let pb = NSPasteboard.general
        guard pb.changeCount != lastClipboardChangeCount else { return }
        lastClipboardChangeCount = pb.changeCount
        guard Self.mayWatchClipboard else { return }
        guard let s = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), looksLikeURL(s) else { return }
        // Only video links. YouTube videos/playlists and media files go in right away; other video sites once
        // yt-dlp finds a single video there; anything else (docs, repos, articles) is never recorded or fetched.
        switch VideoLinks.classify(s) {
        case .video: recordLink(s)
        case .maybe:
            if links.link(for: s) != nil { recordLink(s); return }
            probeLink(s) { [weak self] info in
                guard let self = self, let info = info, !info.isList else { return }
                self.links.add(s); self.links.update(s, with: info); self.rebuildClipSection()
            }
        case .other: break
        }
    }

    // MARK: menus
    // Drops down from the ••• button itself (it used to pop at the panel's bottom-left corner).
    @objc func showDotMenu(_ sender: NSButton) { appMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender) }
    func appMenu() -> NSMenu {
        let m = NSMenu()
        func item(_ t: String, _ a: Selector, _ key: String = "", state: NSControl.StateValue? = nil, target: AnyObject? = nil) {
            let it = NSMenuItem(title: t, action: a, keyEquivalent: key); it.target = target ?? self
            if let s = state { it.state = s }
            m.addItem(it)
        }
        item("YouTube History", #selector(showHistory))
        item("YouTube Playlists", #selector(showPlaylists))
        m.addItem(.separator())
        item(Prefs.pinned ? "Unpin Panel" : "Pin Panel (Always on Top)", #selector(togglePin), state: Prefs.pinned ? .on : .off)
        if windowManager.players.count > 1 { item("Tile Windows", #selector(tileWindows)) }
        if #available(macOS 14.0, *) { item("Mirror a Window…", #selector(mirrorAWindow)) }
        item("Close All Players", #selector(closeAllPlayers))
        item("Clear Recent Links…", #selector(clearRecentLinks))
        item("Open Downloads Folder", #selector(openDownloadsFolder))
        item("Media Tool Updates…", #selector(updateYtDlpMenu))
        m.addItem(.separator())
        item("Preferences…", #selector(openSettings), ",")
        item("Quit Watch", #selector(NSApplication.terminate(_:)), "q", target: NSApp)
        return m
    }
    @objc func closeAllPlayers() { windowManager.closeAll() }
    @objc func tileWindows() { windowManager.tile(on: dropdown.screen) }
    @objc func openDownloadsFolder() { NSWorkspace.shared.open(URL(fileURLWithPath: Prefs.downloadDir)) }
    @objc func updateYtDlpMenu() { updateYtDlp() }
    func updateYtDlp() { showMediaToolUpdateHelp() }

    // MARK: menu / hotkey / login
    func setupMainMenu() {
        let main = NSMenu()

        // App menu
        let appItem = NSMenuItem(); main.addItem(appItem)
        let appMenu = NSMenu()
        let s = NSMenuItem(title: "Preferences…", action: #selector(openSettings), keyEquivalent: ","); s.target = self
        appMenu.addItem(s)
        let dup = NSMenuItem(title: "Duplicate Player", action: #selector(duplicateFrontPlayer), keyEquivalent: "d"); dup.target = self
        appMenu.addItem(dup)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Watch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appItem.submenu = appMenu

        // Edit menu — without it, ⌘X/⌘C/⌘V/⌘A never reach the panel's link field. nil targets route
        // each standard action down the responder chain to whatever text field is focused.
        let editItem = NSMenuItem(); main.addItem(editItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        editMenu.addItem(NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z"))
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editItem.submenu = editMenu

        NSApp.mainMenu = main
    }
    // ⌘D — duplicate the frontmost player window by replaying its source (and its Up Next list) into a fresh window.
    @objc func duplicateFrontPlayer() {
        guard let key = NSApp.keyWindow,
              let pc = windowManager.players.first(where: { $0.window === key }),
              !pc.sourceURL.isEmpty else { NSSound.beep(); return }
        play(pc.sourceURL, queue: pc.queue)
    }
    @objc func openYouTubeSignIn() { if signInController == nil { signInController = YouTubeSignInController() }; signInController?.show() }
    @objc func openWelcome() { if welcomeController == nil { welcomeController = WelcomeController() }; welcomeController?.show() }
    @objc func openSettings() { if settingsController == nil { settingsController = SettingsController(app: self) }; settingsController?.show() }
    // Only register when not already enabled — re-registering on every launch re-posts the
    // "Login Item Added" system notification.
    func registerLoginItem() {
        if #available(macOS 13.0, *), Prefs.launchAtLogin, SMAppService.mainApp.status != .enabled { try? SMAppService.mainApp.register() }
    }
    @objc func toggleLoginItem() {
        Prefs.launchAtLogin.toggle()
        if #available(macOS 13.0, *) { do { if Prefs.launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {} }
    }
    func installHotkeyHandler() {
        var et = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { (_, _, _) -> OSStatus in
            DispatchQueue.main.async { (NSApp.delegate as? AppDelegate)?.hotkeyPressed() }
            return noErr
        }, 1, &et, nil, nil)
    }
    func applyHotkey(keyCode: UInt32, carbonModifiers: UInt32) {
        if let ref = hotKeyRef { UnregisterEventHotKey(ref); hotKeyRef = nil }
        let id = EventHotKeyID(signature: OSType(0x57415443) /* 'WATC' */, id: 1)
        RegisterEventHotKey(keyCode, carbonModifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}
