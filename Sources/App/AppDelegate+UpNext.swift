// AppDelegate+UpNext.swift — The universal queue (Up Next) under the music window: enqueueing, the drop-down list.
// (Split out of main.swift; see MAP.md.)

import Cocoa

extension AppDelegate {
    // MARK: the universal queue — Play Next / Play Later from anywhere, played under the music window (UpNext.swift)
    func makeUpNext() -> UniversalQueue {
        let q = UniversalQueue()
        q.control = musicControl
        // Any other app (a browser tab, QuickTime…) only through macOS's Now Playing, and only while it's the app playing.
        q.slotCommand = { [weak self] request, app in
            guard let self = self, self.electedApp == app else { return false }
            return self.nowPlayingRemote.send(request) != nil
        }
        q.onChange = { [weak self] in self?.queueDrawer?.reload(); self?.refreshControllable(); self?.ensureSystemTick(); self?.refreshTicker() }
        q.show = { [weak self] info in self?.showQueueItem(info) }
        q.showList = { [weak self] in self?.showQueue() }
        q.resolveEpisode = { [weak self] link, done in
            guard let self = self else { done(nil); return }
            self.resolveEpisode(link) { e in
                // A looked-up episode link names its Recent Links row.
                if let e = e, self.links.link(for: link) != nil, self.links.link(for: link)?.title == nil {
                    self.links.update(link, with: LinkInfo(title: e.title, thumbnail: e.artwork, duration: e.duration)); self.rebuildClipSection()
                }
                done(e)
            }
        }
        q.openVideo = { [weak self] link, _ in
            guard let self = self else { return nil }
            let pc = self.windowManager.open(link, anchor: self.statusItem)
            if !isLocalMedia(link) { self.recordLink(pc.sourceURL, probe: false) }
            return pc
        }
        return q
    }
    // The queue's own item (Watch's audio player, or a video playing beside) in the music window — nil: back to the music app.
    private func showQueueItem(_ info: NowPlayingInfo?) {
        guard let info = info else {
            guard let viewer = artworkWindow else { return }
            viewer.musicApp = musicControl
            if viewer.window.isVisible { viewer.show(nowPlayingInfo) }
            refreshControllable()
            return
        }
        ensureSystemTick()
        let viewer = artworkWindow ?? makeArtworkWindow()
        viewer.musicApp = ownControl
        if viewer.window.isVisible { viewer.show(info) } else { presentMusicWindow(viewer, info, takePanelSpot: false) }
        viewer.setControllable(true)
    }
    // Shows the music window (what the queue or the music app is playing) with the Up Next list under it.
    func showQueue() {
        let viewer = artworkWindow ?? makeArtworkWindow()
        if !viewer.window.isVisible {
            let first = upNext.queue?.current
            let info = upNext.ownInfo ?? nowPlayingInfo
                ?? NowPlayingInfo(title: first?.title ?? "Up Next", artist: first?.subtitle, album: nil, bundleID: UniversalQueue.ownID, isPlaying: false)
            presentMusicWindow(viewer, info, takePanelSpot: false)
        }
        refreshControllable()
        (queueDrawer ?? makeQueueDrawer()).show(under: viewer.window)
    }
    func toggleQueueDrawer() {
        guard let viewer = artworkWindow, viewer.window.isVisible else { showQueue(); return }
        (queueDrawer ?? makeQueueDrawer()).toggle(under: viewer.window)
    }
    private func makeQueueDrawer() -> QueueDrawer {
        let d = QueueDrawer()
        d.queue = { [weak self] in self?.upNext.queue }
        // No queue yet: the song the music window follows.
        d.nowPlaying = { [weak self] in
            guard let info = self?.nowPlayingInfo else { return nil }
            let source: MediaSource = info.appBundleID == SpotifyLink.bundleID ? .spotify : info.appBundleID == UniversalQueue.musicID ? .music : .audio
            return QueueItem(url: "", title: info.title, subtitle: info.artist, duration: info.duration, source: source)
        }
        d.continueIn = { [weak self] in
            guard let self = self else { return nil }
            if let q = self.upNext.queue { return q.handBack.map(ArtworkActions.appName) }
            guard let app = self.nowPlayingInfo?.appBundleID, AppVolume.supported.contains(app) else { return nil }
            return ArtworkActions.appName(app)
        }
        d.held = { [weak self] in self?.upNext.held ?? false }
        d.onPlay = { [weak self] id in self?.upNext.jump(to: id) }
        d.onRemove = { [weak self] ids in self?.upNext.remove(ids) }
        d.onMove = { [weak self] ids, position in self?.upNext.move(ids, to: position) }
        d.onInsert = { [weak self] items, position in
            guard let self = self else { return }
            if let p = position, self.upNext.isRunning { self.upNext.insert(items, at: p); self.fillDetails(items) }
            else { self.enqueue(items, .later) }
        }
        d.onClear = { [weak self] in self?.upNext.clearAdded() }
        d.onResume = { [weak self] in self?.upNext.resume() }
        d.savedCount = { [weak self] in self?.upNext.saved?.items.count }
        d.onResumeSaved = { [weak self] in self?.upNext.resumeSaved() }
        d.extraMenu = { [weak self] item in self?.queueItemMenu(item) ?? [] }
        queueDrawer = d
        return d
    }
    // A queue row's own menu: where it lives, Copy Link, Favourites.
    private func queueItemMenu(_ item: QueueItem) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if item.source == .podcast, let page = (item.page ?? (PodcastLinks.isEpisode(item.url) ? item.url : nil)).flatMap(URL.init(string:)) {
            items.append(ClosureMenuItem("Open in Apple Podcasts") { NSWorkspace.shared.open(page) })
        } else if item.url.hasPrefix("/") || item.url.hasPrefix("file://") {
            let path = item.url.hasPrefix("file://") ? (URL(string: item.url)?.path ?? item.url) : item.url
            items.append(ClosureMenuItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) })
        } else if SpotifyLink.uri(item.url) != nil {
            items.append(ClosureMenuItem("Open in Spotify") { if let u = URL(string: SpotifyLink.uri(item.url) ?? "") { NSWorkspace.shared.open(u) } })
        } else if let page = VideoLinks.webURL(item.url) {
            items.append(ClosureMenuItem("Open in Browser") { NSWorkspace.shared.open(page) })
        }
        if !item.url.isEmpty, !item.url.hasSuffix(":") {
            let link = SpotifyLink.isSpotify(item.url) ? SpotifyLink.webURL(item.url) : item.page ?? item.url
            items.append(ClosureMenuItem("Copy Link") { [weak self] in
                let pb = NSPasteboard.general
                pb.clearContents(); pb.setString(link, forType: .string)
                self?.lastClipboardChangeCount = pb.changeCount
            })
        }
        if item.source == .web || item.source == .file {
            let favourite = favourites.contains(item.url)
            items.append(ClosureMenuItem(favourite ? "Remove from Favourites" : "Add to Favourites") { [weak self] in
                self?.setFavourite(item.url, !favourite, info: LinkInfo(title: item.title, thumbnail: item.artwork, duration: item.duration))
            })
        }
        return items
    }
    // Play Next / Play Later from anywhere (row menus, the + buttons, ⌥Return, drops, the URL scheme). 4.0: adding never
    // interrupts (QueueRoute, the rule table). While another app plays — Music, Spotify, a browser tab, QuickTime — the items
    // wait for its item to end; while one of Watch's own videos plays they follow it in that window; only when nothing plays
    // do they start now. For Music/Spotify macOS is asked once — this is the user's own action — for Watch to pause it then.
    func enqueue(_ items: [QueueItem], _ placement: PlayQueue.Placement) {
        guard !items.isEmpty else { return }
        let playingApp = nowPlayingInfo.flatMap { $0.isPlaying ? $0.appBundleID : nil }
        let videos = windowManager.videoPlayers
        let playingVideo = videos.lastIndex { $0.isPlaying && $0.onEnded == nil }   // the newest one playing
        let route = QueueRoute.pick(queueRunning: upNext.isRunning, playingApp: playingApp, playingVideo: playingVideo)
        let what = items.count == 1 ? "“\(items[0].title ?? QueueRowView.fallbackTitle(items[0]))”" : "\(items.count) items"
        PlaybackLog.shared.append("Up Next: \(items.count) item(s), \(placement == .next ? "next" : "later") → \(route)")
        let go: (QueueRoute) -> Void = { [weak self] r in
            guard let self = self else { return }
            if case .afterVideo(let i) = r, videos.indices.contains(i) {
                self.upNext.adopt(videos[i], items: items, placement)
            } else {
                self.upNext.add(items, placement, route: r, current: self.nowPlayingInfo)
            }
            self.fillDetails(items)
            self.showQueue()
            switch r {
            case .slotIn(let app): self.flash("After this in \(ArtworkActions.appName(app)): \(what)")
            case .afterVideo:      self.flash("After this video: \(what)")
            case .add:             self.flash(placement == .next ? "Playing next: \(what)" : "Added to Up Next: \(what)")
            case .start:           self.flash("Playing \(what)")
            }
        }
        if items.contains(where: { $0.source == .spotify }) { musicControl.requestAccess(SpotifyLink.bundleID) { _ in } }
        guard case .slotIn(let app) = route, Playback.addressable(app) else { go(route); return }
        musicControl.requestAccess(app) { [weak self] access in
            if access == .granted { go(route); return }
            go(.start)
            self?.flash("Allow Watch to control \(ArtworkActions.appName(app)) so it can wait for the song")
        }
    }
    // A link from a row or the field: a playlist link queues its videos (one flat read), anything else itself.
    func enqueueLink(_ url: String, title: String?, info: LinkInfo? = nil, _ placement: PlayQueue.Placement) {
        if YouTube.isPlaylistLink(url) {
            flash("Reading the playlist…")
            YouTube.playlist(url) { [weak self] _, videos in
                guard let self = self else { return }
                guard !videos.isEmpty else { self.flash("Couldn't read that playlist"); return }
                self.enqueue(videos.map { QueueItem(url: $0.url, title: $0.title, subtitle: $0.channel.isEmpty ? nil : $0.channel,
                                                    artwork: $0.thumbnail, duration: $0.duration) }, placement)
            }
            return
        }
        enqueue([QueueItem(url: url, title: title ?? info?.title ?? links.link(for: url)?.title,
                           artwork: VideoLinks.thumbnail(url) ?? info?.thumbnail, duration: info?.duration)], placement)
    }
    // Titles and pictures for queued links that arrived bare (a drop, a pasted link): Recent Links, Spotify's oEmbed, yt-dlp.
    private func fillDetails(_ items: [QueueItem]) {
        for item in items where item.title == nil {
            if let known = links.link(for: item.url), known.title != nil {
                upNext.update(item.id, title: known.title, artwork: VideoLinks.thumbnail(item.url) ?? known.thumbnail); continue
            }
            if item.source == .spotify {
                SpotifyOEmbed.info(item.url) { [weak self] info in self?.upNext.update(item.id, title: info?.title, artwork: info?.thumbnail) }
            } else if item.source == .podcast, PodcastLinks.isEpisode(item.url) {
                resolveEpisode(item.url) { [weak self] e in self?.upNext.update(item.id, title: e?.title, artwork: e?.artwork) }
            } else if item.source == .web {
                probeLink(item.url) { [weak self] info in self?.upNext.update(item.id, title: info?.title, artwork: VideoLinks.thumbnail(item.url) ?? info?.thumbnail) }
            }
        }
    }
    // A Spotify link: a song or episode plays in Spotify as the queue's next item; an album, playlist or artist opens there.
    func playSpotify(_ link: String) {
        guard SpotifyLink.uri(link) != nil else {
            if let u = URL(string: SpotifyLink.isSpotify(link) && link.hasPrefix("spotify:") ? link : SpotifyLink.webURL(link)) { NSWorkspace.shared.open(u) }
            return
        }
        let item = QueueItem(url: link)
        upNext.playNow([item])
        fillDetails([item])
        showQueue()
        if looksLikeURL(link) { recordLink(link, probe: false) }
    }
}
