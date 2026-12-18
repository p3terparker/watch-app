// AppDelegate+Music.swift — The music window and Now Playing: other apps' songs, Watch's own Now Playing, pausing Music/Spotify, the ticker.
// (Split out of main.swift; see MAP.md.)

import Cocoa

extension AppDelegate {
    // macOS's single "now playing" report. 3.28: whatever plays — Music, a YouTube tab in Safari or Chrome, a video app —
    // reaches the row, the menu-bar line and the floating window (NowPlayingInfo.isShowable); only Watch's own playback stays
    // out (its windows show it). A paused report never pushes aside another app that is still playing
    // (NowPlayingInfo.replaces). Nothing playing at all clears it only when it was the shown app that stopped.
    func nowPlayingChanged(_ info: NowPlayingInfo?) {
        let previous = electedApp
        electedApp = info?.appBundleID
        if let info = info {
            if info.isShowable(ignoring: Self.ownBundleIDs), NowPlayingInfo.replaces(info, over: nowPlayingInfo) { setMusic(info) }
        } else if previous != nil, previous == nowPlayingInfo?.appBundleID {
            setMusic(nil)
        }
        refreshControllable()
    }
    static let ownBundleIDs: Set<String> = [Bundle.main.bundleIdentifier ?? "com.jacob.watch", "com.jacob.watch"]
    private func setMusic(_ info: NowPlayingInfo?) {
        if let i = info, AppVolume.supported.contains(i.appBundleID) { musicPlaying[i.appBundleID] = i.isPlaying }
        if info?.artwork != nowPlayingInfo?.artwork { nowPlayingImage = info?.artwork.flatMap { NSImage(data: $0) } }
        nowPlayingInfo = info
        rebuildNowPlayingRow()
        refreshTicker()
        upNext.externalChanged(info)                // a queue waiting for this song to end
        if artworkWindow?.window.isVisible == true, !upNext.showsOwnItem { artworkWindow?.show(info) }
        queueDrawer?.reload()
    }
    // The music window's buttons dim when what it shows can't be controlled (Watch's own queue items always can).
    func refreshControllable() {
        artworkWindow?.setControllable(upNext.showsOwnItem || canControl(nowPlayingInfo?.appBundleID))
    }
    // Music / Spotify said their track or state changed. A new track seen only this way (a video holds the "now playing"
    // slot) gets its artwork from the app itself when Watch is allowed to ask; otherwise the window's usual grace + icon.
    @objc func musicBroadcast(_ n: Notification) {
        if let app = NowPlayingInfo.broadcasts[n.name.rawValue] {    // for Preferences ▸ pause while Watch plays, always
            musicPlaying[app] = (n.userInfo?["Player State"] as? String) == "Playing"
        }
        guard Prefs.showNowPlaying || Prefs.showTicker, let app = NowPlayingInfo.broadcasts[n.name.rawValue] else { return }
        guard let heard = NowPlayingInfo.broadcast(n.userInfo ?? [:], app: app) else {
            if nowPlayingInfo?.appBundleID == app { setMusic(nil) }         // stopped
            return
        }
        let merged = NowPlayingInfo.merge(heard, onto: nowPlayingInfo)
        guard NowPlayingInfo.replaces(merged, over: nowPlayingInfo) else { return }   // a paused song never hides a playing tab
        let newTrack = merged.itemKey != nowPlayingInfo?.itemKey
        setMusic(merged)
        refreshControllable()
        guard newTrack, merged.artwork == nil, electedApp != app else { return }
        musicControl.artwork(app) { [weak self] data in
            guard let self = self, let data = data, var current = self.nowPlayingInfo, current.itemKey == merged.itemKey, current.artwork == nil else { return }
            current.artwork = data
            self.setMusic(current)
        }
    }
    // Music/Spotify take commands addressed to them; other music apps only through the "now playing" slot, i.e. while
    // they hold it.
    private func canControl(_ app: String?) -> Bool {
        guard let app = app else { return false }
        return AppVolume.supported.contains(app) || app == electedApp || app == UniversalQueue.ownID
    }
    private func send(_ request: NowPlayingRequest, to app: String) {
        if app == UniversalQueue.ownID { upNext.command(request); return }       // the queue's own item: Watch plays it
        if AppVolume.supported.contains(app) {
            musicControl.perform(request, bundleID: app) { [weak self] sent in
                guard !sent, let self = self else { return }
                if self.electedApp == app { self.nowPlayingRemote.send(request) } else { NSSound.beep() }   // not allowed: the slot, if it's theirs
            }
        } else if app == electedApp {
            nowPlayingRemote.send(request)
        } else {
            NSSound.beep()
        }
    }
    // The artwork window takes the panel's spot and the panel hides, as with the first video; it then follows the music.
    // `fullScreen` (the row's Open Full Screen) goes straight on to macOS full screen.
    // 3.28: also without artwork (the window shows the app's icon until a picture comes).
    func openArtwork(fullScreen: Bool = false) {
        guard let info = nowPlayingInfo else { return }
        let viewer = artworkWindow ?? makeArtworkWindow()
        presentMusicWindow(viewer, upNext.ownInfo ?? info, takePanelSpot: true)
        refreshControllable()
        if fullScreen && !viewer.inFullScreen { viewer.toggleFullScreen() }
    }
    // The panel's spot when no video is there (and `takePanelSpot`: the panel then hides); otherwise beside the open
    // windows — never on top of a video.
    func presentMusicWindow(_ viewer: ArtworkWindowController, _ info: NowPlayingInfo, takePanelSpot: Bool) {
        nowPlaying.want(.viewer, true)              // before the panel lets go, so the adapter keeps running
        let panelShown = dropdown.isVisible && dropdown.isOnActiveSpace
        let players = windowManager.players.map { $0.window.frame }
        viewer.present(info, screen: dropdown.screen ?? statusItem?.button?.window?.screen) { [weak self] size in
            guard let self = self else { return nil }
            if panelShown && takePanelSpot {
                let spot = WindowManager.frame(replacing: self.dropdown.frame, size: size)
                if !players.contains(where: { $0.intersects(spot) }) { return spot }
            }
            return self.windowManager.freeFrame(size: size, anchor: self.statusItem)
        }
        if panelShown && takePanelSpot { stopPanelSearch(); dropdown.orderOut(nil); stopPanelMonitors() }
        else if panelShown { dropdown.makeKeyAndOrderFront(nil) }      // adding from the panel: keep typing there
    }
    func makeArtworkWindow() -> ArtworkWindowController {
        let viewer = ArtworkWindowController()
        viewer.onClose = { [weak self] in
            self?.nowPlaying.want(.viewer, false)
            self?.queueDrawer?.hide()
            self?.upNext.musicWindowClosed()
        }
        viewer.onSearch = { [weak self] q in self?.searchYouTube(for: q) }
        viewer.onLivePicture = { [weak self] info in self?.showLivePicture(info, fromMusicWindow: true) }
        viewer.onQueue = { [weak self] in self?.toggleQueueDrawer() }
        // Double-click: the music in its app — or, for the queue's own item, the file / page / Spotify.
        viewer.onOpenSource = { [weak self] info in
            guard let self = self else { return }
            if info.appBundleID == UniversalQueue.ownID { self.upNext.openSource(); return }
            ArtworkActions.showApp(info)
            self.musicControl.reveal(info.appBundleID)
        }
        viewer.musicApp = musicControl
        viewer.onCommand = { [weak self, weak viewer] request in
            guard let app = viewer?.info?.appBundleID else { return }
            self?.send(request, to: app)
        }
        // New players open beside the music window, never on it (full screen is its own Space).
        windowManager.keepClear = { [weak viewer, weak self] in
            guard let w = viewer?.window, w.isVisible, !w.styleMask.contains(.fullScreen) else { return [] }
            guard let list = self?.queueDrawer, list.isShown else { return [w.frame] }
            return [w.frame, list.window.frame]                // and its Up Next list
        }
        artworkWindow = viewer
        return viewer
    }

    // MARK: Mirror a Window (3.29) — another app's window, live, in a player window (WindowMirror.swift)
    // Panel ••• ▸ Mirror a Window…: Apple's window picker with every app's windows.
    @objc func mirrorAWindow() { startMirroring(only: nil) }
    // Show Live Picture… (the Now Playing row, its menu, the music window's menu): the picker with only that app's windows.
    func showLivePicture(_ info: NowPlayingInfo, fromMusicWindow: Bool = false) {
        startMirroring(only: info.appBundleID, fromMusicWindow: fromMusicWindow)
    }
    // The picker opens on the user's click — the only way a window is ever chosen. The panel steps aside so it doesn't sit on the
    // window to be picked; the mirror then opens where the panel was (with no other player open), or where the music window was
    // when it came from there (that window closes: the live picture replaces its still one), else beside the open windows.
    func startMirroring(only app: String?, fromMusicWindow: Bool = false) {
        guard #available(macOS 14.0, *) else { return }
        let panelShown = dropdown.isVisible && dropdown.isOnActiveSpace
        let panelSpot = panelShown && windowManager.players.isEmpty ? dropdown.frame : nil
        let musicSpot = fromMusicWindow && artworkWindow?.window.isVisible == true && artworkWindow?.inFullScreen == false
            ? artworkWindow?.window.frame : nil
        if panelShown { stopPanelSearch(); dropdown.orderOut(nil); stopPanelMonitors() }
        MirrorPicker.shared.present(only: app) { [weak self] filter in
            guard let self = self else { return }
            let session = MirrorController(filter: filter, fallbackApp: app)
            if musicSpot != nil { self.artworkWindow?.close() }
            let spot = musicSpot ?? panelSpot.flatMap { f in
                self.artworkWindow?.window.isVisible == true && self.windowManager.takeFrame(replacing: f).intersects(self.artworkWindow!.window.frame) ? nil : f
            }
            self.windowManager.openMirror(session, anchor: self.statusItem, replacing: spot)
        }
    }
    // What a mirror's clicks can do to `app`: only while it is the app macOS calls now playing (Music and Spotify always, by their
    // own scripting) — otherwise a command through Now Playing would reach some other app.
    func mirrorState(_ app: String) -> MirrorRemoteState {
        let info = nowPlayingInfo?.appBundleID == app ? nowPlayingInfo : nil
        let controllable = app == electedApp || AppVolume.supported.contains(app)
        return MirrorRemoteState(controllable: controllable, playing: info?.isPlaying ?? false,
                                 position: info?.position(at: Date()), duration: info?.duration)
    }
    func mirrorCommand(_ request: NowPlayingRequest, to app: String) -> Bool {
        guard mirrorState(app).controllable else { return false }
        send(request, to: app)
        return true
    }

    // MARK: Watch in macOS's Now Playing, and Music/Spotify paused while Watch plays (3.24)
    // Runs once a second while anything of Watch's is open (started by play(), the queue and showQueueItem; stops itself).
    func ensureSystemTick() {
        guard systemTimer == nil else { return }
        systemTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.systemTick() }
    }
    func systemTick() {
        refreshTicker()                                 // Watch's own song changing state
        let players = windowManager.videoPlayers.filter { $0.onStep == nil }   // a window Up Next runs is the queue's own item;
                                                                             // a mirror (3.29) plays nothing of Watch's
        let now = Date()
        for p in players where p.isPlaying { lastPlayed[ObjectIdentifier(p)] = now }
        let own = upNext.ownInfo
        let states = players.enumerated().map { i, p in
            OwnPlayback.PlayerState(id: i, playing: p.isPlaying, lastPlayed: lastPlayed[ObjectIdentifier(p)] ?? .distantPast)
        }
        let source = OwnPlayback.pick(queueItem: own != nil, queuePlaying: own?.isPlaying == true, players: states,
                                      musicPlaying: playingMusicApp() != nil)
        systemSource = source
        switch source {
        case .none:          systemPlayer = nil; systemNowPlaying.publish(nil)
        case .queue:         systemPlayer = nil; systemNowPlaying.publish(own)
        case .player(let i): systemPlayer = players[i]; systemNowPlaying.publish(playerInfo(players[i]))
        }
        // Watch began playing: pause the music app (only if already allowed — this isn't a click). Watch is done: play it again.
        // A window closed since the last tick doesn't count as still playing: closing one video and opening another within
        // the second is a fresh start, so the music app (playing again by then) pauses for it too.
        var watchPlaying = Set(players.filter { $0.isPlaying }.map { ObjectIdentifier($0) })
        if own?.isPlaying == true { watchPlaying.insert(ObjectIdentifier(upNext)) }
        let open = Set(windowManager.players.map { ObjectIdentifier($0) })
        let stillPlaying = watchWasPlaying.filter { open.contains($0) || $0 == ObjectIdentifier(upNext) }
        if !watchPlaying.isEmpty && stillPlaying.isEmpty { pauseMusicForWatch(asking: false) }
        watchWasPlaying = watchPlaying
        let active = !windowManager.videoPlayers.isEmpty || upNext.showsOwnItem
        if let app = pausedForWatch,
           MusicPause.shouldResume(enabled: Prefs.resumeMusicAfter, paused: app, watchActive: active, appPlaying: musicPlaying[app] == true) {
            pausedForWatch = nil
            musicControl.performIfAllowed(.command(.play), bundleID: app) { _ in }
        }
        lastPlayed = lastPlayed.filter { open.contains($0.key) }
        if windowManager.videoPlayers.isEmpty && !upNext.showsOwnItem && pausedForWatch == nil {
            systemTimer?.invalidate(); systemTimer = nil
            watchWasPlaying = []
            systemNowPlaying.publish(nil)
        }
    }
    // The music app playing now (its own broadcasts, or the Now Playing reading) — nil when none is.
    private func playingMusicApp() -> String? {
        if let info = nowPlayingInfo, info.isPlaying, info.appBundleID != UniversalQueue.ownID,
           musicPlaying[info.appBundleID] != false { return info.appBundleID }      // its own broadcast is the fresher word
        return musicPlaying.first { $0.value }?.key
    }
    // Preferences ▸ Pause Music or Spotify while Watch plays. `asking`: the user's own click started it, so macOS may ask once.
    func pauseMusicForWatch(asking: Bool) {
        let queueUses: Bool = {
            if case .external = upNext.engine { return true }
            return upNext.queue?.handBack != nil && upNext.queue?.handBack == playingMusicApp()
        }()
        guard let app = MusicPause.toPause(enabled: Prefs.pauseMusicWhilePlaying, playingApp: playingMusicApp(), queueUsesApp: queueUses) else { return }
        let done: (Bool) -> Void = { [weak self] paused in
            guard paused, let self = self else { return }
            self.pausedForWatch = app; self.musicPlaying[app] = false
            self.ensureSystemTick()
        }
        if asking { musicControl.perform(.command(.pause), bundleID: app, completion: done) }
        else { musicControl.performIfAllowed(.command(.pause), bundleID: app, completion: done) }
    }
    // Media keys / Control Center → whatever of Watch's owns Now Playing.
    func systemCommand(_ request: NowPlayingRequest) -> Bool {
        switch systemSource {
        case .none: return false
        case .queue: upNext.command(request)
        case .player:
            guard let p = systemPlayer else { return false }
            switch request {
            case .command(.play):     p.setPaused(false)
            case .command(.pause):    p.setPaused(true)
            case .command(.next):     p.nextItem()
            case .command(.previous): p.previousItem()
            case .seek(let t):        p.seek(toSeconds: t)
            }
        }
        systemTick()
        return true
    }
    private func playerInfo(_ p: PlayerWindowController) -> NowPlayingInfo {
        let site = VideoLinks.site(p.sourceURL)
        var info = NowPlayingInfo(title: p.mediaTitle ?? site, artist: site, album: nil, bundleID: UniversalQueue.ownID, isPlaying: p.isPlaying)
        info.duration = p.playbackDuration
        info.elapsed = p.playbackTime.isFinite ? p.playbackTime : 0
        info.elapsedAt = Date()
        info.rate = 1
        info.artwork = artwork(for: p.sourceURL)
        return info
    }
    // A video's picture for Control Center: its thumbnail, fetched once per video.
    private func artwork(for url: String) -> Data? {
        if let known = playerArtwork, known.url == url { return known.data }
        playerArtwork = (url, nil)
        if let s = links.link(for: url)?.thumbnail ?? VideoLinks.thumbnail(url), let u = URL(string: s), u.scheme?.hasPrefix("http") == true {
            URLSession.shared.dataTask(with: u) { [weak self] data, _, _ in
                DispatchQueue.main.async { if self?.playerArtwork?.url == url { self?.playerArtwork = (url, data) } }
            }.resume()
        }
        return nil
    }

    func nowPlayingSettingsChanged() {
        if !Prefs.showNowPlaying { artworkWindow?.close() }   // its onClose releases the adapter
        nowPlaying.want(.panel, Prefs.showNowPlaying && dropdown.isVisible)
        rebuildNowPlayingRow()
    }
    // 3.26: Preferences ▸ the menu-bar ticker. The Now Playing reader runs for it whenever it's on (that is what "always" costs),
    // and stops again when it's off. It shows the music window's song: Watch's own item, else what Music/Spotify/… plays.
    func tickerSettingChanged() {
        nowPlaying.want(.ticker, Prefs.showTicker)
        refreshTicker()
    }
    func refreshTicker() {
        guard Prefs.showTicker, let info = upNext.ownInfo ?? nowPlayingInfo,
              let line = TickerText.line(title: info.title, artist: info.artist) else {
            ticker?.hide(); ticker = nil
            return
        }
        if ticker == nil {
            ticker = MenuBarTicker(onClick: { [weak self] in self?.togglePanel() },
                                   onDoubleClick: { [weak self] in self?.openNowPlayingWindow() })
        }
        ticker?.show(line, playing: info.isPlaying)
    }
    // 3.28: double-clicking the menu-bar line opens what it shows in the floating window, as the panel's row does: the queue's own
    // item, else what another app plays. The line's first click has opened the panel by then; the window takes its spot.
    func openNowPlayingWindow() {
        if let own = upNext.ownInfo {
            let viewer = artworkWindow ?? makeArtworkWindow()
            presentMusicWindow(viewer, own, takePanelSpot: true)
            refreshControllable()
        } else {
            openArtwork()
        }
    }
}
