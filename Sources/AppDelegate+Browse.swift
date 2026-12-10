// AppDelegate+Browse.swift — The panel's browse pages: YouTube search / History / Playlists, Podcasts, the Music library.
// (Split out of main.swift; see MAP.md.)

import Cocoa

extension AppDelegate {
    // "Search YouTube for …" from the Now Playing row or the artwork window: results open in the panel.
    func searchYouTube(for query: String) {
        presentPanel()
        searchField.stringValue = query
        search(query)
    }
    // MARK: YouTube browse pages (search · History · Playlists)
    func search(_ q: String, remember: Bool = true) {
        liveSearch.cancel()
        if remember { RecentSearches.shared.add(q); rebuildSearchMenu() }
        if activeSearchQuery == q, let page = browseStack.last?.page {
            switch page {
            case .loading, .results, .shows, .songs: return   // Return during live search must not restart it.
            default: break                           // Explicit Return retries a failed search.
            }
        }
        if searchService == .podcasts {
            let cached = podcastCache.value(for: q).map { BrowsePage.shows(q, $0) }
            openPage("“\(q)”", root: true, initial: cached, note: "Searching podcasts…", search: q, podcastSearchFetch(q))
        } else if searchService == .music {
            openPage("“\(q)”", root: true, note: "Searching your Music library…", search: q, librarySearchFetch(q))
        } else {
            let cached = searchCache.value(for: q).map { BrowsePage.results(q, $0) }
            openPage("“\(q)”", root: true, initial: cached, note: "Searching YouTube…", search: q, searchFetch(q, limit: YouTube.searchLimit))
        }
        activeSearchQuery = q
    }
    // The YouTube | Podcasts tabs above a search's results: the same query, looked up in the other place.
    @objc func searchServiceChosen(_ sender: NSSegmentedControl) {
        let service = SearchService(rawValue: sender.selectedSegment) ?? .youtube
        guard service != searchService, let q = browseStack.last?.search else { return }
        searchService = service
        activeSearchQuery = nil
        search(q, remember: false)
    }
    private func searchTabs() -> NSView {
        let tabs = NSSegmentedControl(labels: ["YouTube", "Podcasts", "Music"], trackingMode: .selectOne, target: self,
                                      action: #selector(searchServiceChosen(_:)))
        tabs.selectedSegment = searchService.rawValue
        tabs.controlSize = .small
        tabs.refusesFirstResponder = true                    // typing stays in the field
        tabs.setAccessibilityLabel("Search in")
        let wrap = NSStackView(views: [tabs]); wrap.edgeInsets = NSEdgeInsets(top: 2, left: 4, bottom: 4, right: 0)
        return wrap
    }

    private func podcastSearchFetch(_ q: String) -> BrowseFetch {
        return { [weak self] done in
            guard let self = self else { return nil }
            let token = self.browseToken
            self.performPodcastSearch(q) { [weak self] shows, e in
                guard let self = self, token == self.browseToken else { return }
                guard let shows = shows else {
                    done(.message("“\(q)”", "Couldn't search podcasts. Check your connection, then try again.\n\n\(e)", action: .retry)); return
                }
                self.podcastCache.store(shows, for: q)
                done(.shows(q, shows))
            }
            return nil
        }
    }
    // A show's episodes: an Apple Podcasts show link or a feed.
    func openPodcast(_ link: String, title: String = "Podcast", root: Bool) {
        openPage(title, root: root, note: "Loading episodes…") { [weak self] done in
            self?.fetchEpisodes(link) { show, episodes, e in
                guard let show = show else {
                    done(.message(title, "Couldn't read this podcast. Check your connection, then try again.\n\n\(e)", action: .retry)); return
                }
                done(.episodes(show, episodes))
            }
            return nil
        }
    }
    static func showLink(_ show: PodcastShow) -> String? {
        show.appleID.map { "https://podcasts.apple.com/podcast/id\($0)" } ?? show.feedURL
    }
    // Play an episode now, in the music window, with Up Next carrying on after it.
    func playEpisode(_ episode: PodcastEpisode) {
        liveSearch.cancel()
        pauseMusicForWatch(asking: true)
        upNext.playNow([episode.queueItem()])
        showQueue()
    }
    // An Apple Podcasts episode link (the field, Recent Links, the URL scheme): Up Next looks it up and plays it.
    func playEpisodeLink(_ link: String) {
        recordLink(link, probe: false)                        // its title and picture arrive with the lookup (makeUpNext)
        pauseMusicForWatch(asking: true)
        upNext.playNow([QueueItem(url: link, source: .podcast)])
        showQueue()
    }
    private func showRow(_ show: PodcastShow) -> BrowseRowView {
        let row = BrowseRowView(thumb: show.artwork, title: show.title, meta: show.author ?? "Podcast", accessory: nil, square: true)
        let link = Self.showLink(show)
        row.toolTip = link
        row.onClick = { [weak self] in if let l = link { self?.openPodcast(l, title: show.title, root: false) } }
        row.onMenu = { [weak self] in
            let m = NSMenu()
            m.addItem(ClosureMenuItem("Show Episodes") { if let l = link { self?.openPodcast(l, title: show.title, root: false) } })
            if let id = show.appleID, let u = URL(string: "https://podcasts.apple.com/podcast/id\(id)") {
                m.addItem(ClosureMenuItem("Open in Apple Podcasts") { NSWorkspace.shared.open(u) })
            }
            if let l = link { m.addItem(ClosureMenuItem("Copy Link") { self?.copyLink(l) }) }
            return m
        }
        return row
    }
    private static let episodeDate: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; f.doesRelativeDateFormatting = true; return f
    }()
    private func episodeRow(_ e: PodcastEpisode, _ marks: LibraryMarks) -> BrowseRowView {
        let item = e.queueItem(), key = item.resumeKey
        let meta = [e.published.map { Self.episodeDate.string(from: $0) } ?? "", formatDuration(e.duration)].filter { !$0.isEmpty }.joined(separator: " · ")
        var progress: Double?
        if let p = PlaybackPositions.shared.position(for: key), let d = e.duration, d > 0 { progress = p / d }
        let later = ClosureButton(symbol: "text.badge.plus", tip: "Play Later — ⌥-click: Play Next") { [weak self] _ in
            self?.enqueue([e.queueItem()], NSEvent.modifierFlags.contains(.option) ? .next : .later)
        }
        var buttons: [NSView] = [later]
        if let page = e.page.flatMap(URL.init(string:)) {
            buttons.append(ClosureButton(symbol: "arrow.up.right.square", tip: "Open in Apple Podcasts") { _ in NSWorkspace.shared.open(page) })
        }
        buttons.append(ClosureButton(symbol: "arrow.down.circle", tip: "Download") { [weak self] b in
            self?.popDownloadMenu(for: e.audioURL, title: e.title, from: b)
        })
        let accessory = NSStackView(views: buttons); accessory.spacing = 4
        let row = BrowseRowView(thumb: e.artwork, title: e.title, meta: meta, accessory: accessory, watched: marks.watched.contains(key),
                                progress: progress, square: true)
        row.toolTip = e.page ?? e.audioURL
        row.onClick = { [weak self] in self?.playEpisode(e) }
        row.onMenu = { [weak self] in self?.episodeMenu(e) }
        return row
    }
    func episodeMenu(_ e: PodcastEpisode) -> NSMenu {
        let m = NSMenu(), key = e.queueItem().resumeKey
        m.addItem(ClosureMenuItem("Play") { [weak self] in self?.playEpisode(e) })
        m.addItem(ClosureMenuItem("Play Next") { [weak self] in self?.enqueue([e.queueItem()], .next) })
        m.addItem(ClosureMenuItem("Play Later") { [weak self] in self?.enqueue([e.queueItem()], .later) })
        let dl = NSMenuItem(title: "Download", action: nil, keyEquivalent: "")
        dl.submenu = downloadMenu(for: e.audioURL, title: e.title); m.addItem(dl)
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Copy Link") { [weak self] in self?.copyLink(e.page ?? e.audioURL) })
        if let page = e.page.flatMap(URL.init(string:)) { m.addItem(ClosureMenuItem("Open in Apple Podcasts") { NSWorkspace.shared.open(page) }) }
        m.addItem(.separator())
        let played = WatchedVideos.shared.isWatched(key)
        m.addItem(ClosureMenuItem(played ? "Mark as Unplayed" : "Mark as Played") { [weak self] in
            if played { WatchedVideos.shared.unmark(key) } else { WatchedVideos.shared.mark(key) }
            PlaybackPositions.shared.clear(key)
            self?.libraryChanged()
        })
        return m
    }
    func copyLink(_ link: String) {
        let pb = NSPasteboard.general
        pb.clearContents(); pb.setString(link, forType: .string)
        lastClipboardChangeCount = pb.changeCount            // copying from Watch isn't a newly copied link
    }

    private func librarySearchFetch(_ q: String) -> BrowseFetch {
        return { [weak self] done in
            guard let self = self else { return nil }
            let token = self.browseToken
            self.performLibrarySearch(q) { [weak self] answer in
                guard let self = self, token == self.browseToken else { return }
                let title = "“\(q)”"
                switch answer {
                case .songs(let songs): done(.songs(q, songs))
                case .notRunning:       done(.message(title, "Open Music to search your library.", action: .openMusic))
                case .needsAccess:      done(.message(title, "Allow Watch to search your Music library — macOS asks once.", action: .allowMusic))
                case .denied:
                    done(.message(title, "Watch isn't allowed to use Music. Turn on Music for Watch in System Settings ▸ Privacy & Security ▸ Automation.",
                                  action: .automationSettings))
                case .failed:           done(.message(title, "Music didn't answer. Try again.", action: .retry))
                }
            }
            return nil
        }
    }
    // Open Music (in the background) for the Music tab, then search again once it answers.
    @objc func openMusicForSearch() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: MusicLibrary.bundleID) else { NSSound.beep(); return }
        let options = NSWorkspace.OpenConfiguration(); options.activates = false
        NSWorkspace.shared.openApplication(at: url, configuration: options) { _, _ in }
        var tries = 0
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            tries += 1
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier: MusicLibrary.bundleID).isEmpty
            guard running || tries >= 20 else { return }
            timer.invalidate()
            if running { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.reloadPage() } }
        }
    }
    // The user's click: macOS asks once whether Watch may use Music; then the search runs again.
    @objc func allowMusicForSearch() {
        musicControl.requestAccess(MusicLibrary.bundleID) { [weak self] access in
            if access == .granted { self?.reloadPage() } else { self?.flash("Watch can't search Music without permission") }
        }
    }
    @objc func openAutomationSettings() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(u) }
    }
    private func songRow(_ song: LibrarySong) -> BrowseRowView {
        let meta = [song.artist ?? "", song.album ?? "", formatDuration(song.duration)].filter { !$0.isEmpty }.joined(separator: " · ")
        let later = ClosureButton(symbol: "text.badge.plus", tip: "Play Later — ⌥-click: Play Next") { [weak self] _ in
            self?.enqueue([song.queueItem], NSEvent.modifierFlags.contains(.option) ? .next : .later)
        }
        let row = BrowseRowView(thumb: nil, title: song.title, meta: meta, accessory: later, image: sym("music.note"), square: true)
        row.onClick = { [weak self] in self?.playLibrarySong(song) }
        row.onMenu = { [weak self] in
            let m = NSMenu()
            m.addItem(ClosureMenuItem("Play") { self?.playLibrarySong(song) })
            m.addItem(ClosureMenuItem("Play Next") { self?.enqueue([song.queueItem], .next) })
            m.addItem(ClosureMenuItem("Play Later") { self?.enqueue([song.queueItem], .later) })
            return m
        }
        return row
    }
    // A library song now: Music plays it as Up Next's item, and carries on with its own Up Next after the list.
    func playLibrarySong(_ song: LibrarySong) {
        liveSearch.cancel()
        upNext.playNow([song.queueItem])
        showQueue()
    }
    private func searchFetch(_ q: String, limit: Int) -> BrowseFetch {
        return { [weak self] done in
            guard let self = self else { return nil }
            let token = self.browseToken
            return self.performSearch(q, limit: limit) { [weak self] vs, e in
                guard let self = self, token == self.browseToken else { return }
                guard let vs = vs else {
                    done(.message("“\(q)”", Self.failureText("Search failed.", e), action: Self.failureAction(e))); return
                }
                let page = SearchPage(videos: vs, requested: limit, more: vs.count >= limit && limit < YouTube.maxSearchResults)
                self.searchCache.store(page, for: q)
                done(.results(q, page))
            }
        }
    }
    // "Show More Results": ask for one more page; yt-dlp re-reads from the top, so only new videos are appended.
    @objc func loadMoreResults(_ sender: NSButton) {
        guard let top = browseStack.last, case .results(let q, let shown) = top.page else { return }
        sender.isEnabled = false; sender.title = "Loading…"
        let limit = min(shown.requested + YouTube.searchLimit, YouTube.maxSearchResults)
        browseTask?.cancel()
        let token = browseToken, depth = browseStack.count
        browseTask = performSearch(q, limit: limit) { [weak self] vs, e in
            guard let self = self, token == self.browseToken, self.browseStack.count == depth else { return }
            self.browseTask = nil
            guard let vs = vs else {
                sender.isEnabled = true; sender.title = "Show More Results"
                self.flash(e == YtDlp.timedOutError ? "YouTube didn't answer in time" : "Couldn't load more results")
                return
            }
            let seen = Set(shown.videos.map(\.url))
            let page = SearchPage(videos: shown.videos + vs.filter { !seen.contains($0.url) }, requested: limit,
                                  more: vs.count >= limit && limit < YouTube.maxSearchResults)
            self.searchCache.store(page, for: q)
            self.browseStack[depth - 1].page = .results(q, page)
            self.renderBrowse(keepScroll: true)
        }
    }
    private static func failureText(_ lead: String, _ e: String) -> String {
        if e == YtDlp.timedOutError { return "YouTube didn't answer in time. Check your connection, then try again." }
        if e == YtDlp.notFoundError { return "Watch’s included media tools could not be found. Replace Watch with a fresh copy from your sender, then open Setup Guide to check the tools." }
        let fix = SearchFailure.suggestsUpdate(e) ? " YouTube may have changed — ask your sender for an updated Watch installer." : ""
        return "\(lead)\(fix)\n\n\(e)"
    }
    private static func failureAction(_ e: String) -> MessageAction {
        e == YtDlp.notFoundError ? .none : (SearchFailure.suggestsUpdate(e) ? .updateAndRetry : .retry)
    }
    @objc func showHistory() {
        presentPanel()
        guard Prefs.youtubeConnected else { showSignedOut("History"); return }
        openPage("History", root: true) { done in
            YouTube.history { vs, e in done(vs.map { .videos("History", $0) } ?? .message("History", Self.signInHelp("history", e), action: .signIn)) }
            return nil
        }
    }
    @objc func showPlaylists() {
        presentPanel()
        guard Prefs.youtubeConnected else { showSignedOut("Playlists"); return }
        openPage("Playlists", root: true) { done in
            YouTube.playlists { ps, e in done(ps.map { .playlists($0) } ?? .message("Playlists", Self.signInHelp("playlists", e), action: .signIn)) }
            return nil
        }
    }
    private func showSignedOut(_ title: String) {
        browseTask?.cancel(); browseTask = nil
        browseToken += 1
        browseStack = [BrowseEntry(page: .message(title, "Sign in to YouTube to see your \(title.lowercased()) here. Watch uses the sign-in from your browser — the assistant walks you through it.", action: .signIn), fetch: nil)]
        renderBrowse()
    }
    // "YouTube Account…" on sign-in pages: the assistant when signed out, Preferences otherwise.
    @objc func youtubeAccountButton() { Prefs.youtubeConnected ? openSettings() : openYouTubeSignIn() }
    func openPlaylist(_ url: String, title: String, root: Bool) {
        openPage(title, root: root) { done in
            YouTube.playlistVideos(url) { vs, e in
                done(vs.map { .videos(title, $0) } ?? .message(title, Self.failureText("Couldn't load this playlist.", e), action: Self.failureAction(e)))
            }
            return nil
        }
    }
    private static func signInHelp(_ what: String, _ err: String) -> String {
        let browser = Prefs.cookieSource == "safari" ? "Safari" : (Prefs.cookieSource == "chrome" ? "Chrome" : "Safari or Chrome")
        return "Couldn't read your YouTube \(what). Make sure you're signed in to YouTube in \(browser) — see Preferences ▸ YouTube Account.\n\n\(err)"
    }
    func presentPanel() { if !(dropdown.isVisible && dropdown.isOnActiveSpace) { togglePanel() } }
    // Push a page that shows a spinner until `fetch` delivers its content (`initial`, e.g. cached results, shows
    // at once instead). A newer page or Back cancels the running fetch and drops its late result.
    private func openPage(_ title: String, root: Bool, initial: BrowsePage? = nil, note: String = "Loading…", search: String? = nil,
                          _ fetch: @escaping BrowseFetch) {
        liveSearch.cancel()
        activeSearchQuery = nil
        browseTask?.cancel(); browseTask = nil
        if root { browseStack = [] }
        browseStack.append(BrowseEntry(page: initial ?? .loading(title, note: note), fetch: fetch, search: search))
        browseToken += 1
        renderBrowse()
        if initial == nil { runFetch(fetch) }
    }
    private func runFetch(_ fetch: BrowseFetch) {
        let token = browseToken, depth = browseStack.count
        browseTask = fetch { [weak self] page in
            guard let self = self, token == self.browseToken, self.browseStack.count == depth else { return }
            self.browseStack[depth - 1].page = page
            self.browseTask = nil
            self.renderBrowse()
        }
    }
    // Try Again on a failed page: run its fetch again in place.
    @objc func reloadPage() {
        guard let top = browseStack.last, let fetch = top.fetch else { return }
        browseTask?.cancel(); browseTask = nil
        browseToken += 1
        browseStack[browseStack.count - 1].page = .loading(top.page.title, note: "Trying again…")
        renderBrowse()
        runFetch(fetch)
    }
    @objc func updateAndReloadPage() { showMediaToolUpdateHelp() }
    @objc func browseBack() {
        liveSearch.cancel()
        activeSearchQuery = nil
        browseTask?.cancel(); browseTask = nil
        browseToken += 1
        if !browseStack.isEmpty { browseStack.removeLast() }
        // Back home: the query that led to the page would otherwise filter Recent Links.
        if browseStack.isEmpty, !searchField.stringValue.isEmpty { searchField.stringValue = ""; rebuildClipSection() }
        renderBrowse()
    }
    func renderBrowse(keepScroll: Bool = false) {
        highlighted = nil
        guard let page = browseStack.last?.page else {
            browseView.isHidden = true; mainScroll.isHidden = false; return
        }
        let offset = browseScroll.contentView.bounds.origin
        mainScroll.isHidden = true; browseView.isHidden = false
        browseTitle.stringValue = page.title
        browseAction.isHidden = true
        browseList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        func add(_ v: NSView, fill: Bool = true) {
            browseList.addArrangedSubview(v)
            if fill { v.widthAnchor.constraint(equalTo: browseList.widthAnchor).isActive = true }
        }
        // Video rows; the page itself becomes the player's Up Next list, from whichever row was clicked.
        let marks = LibraryMarks.current()
        func addVideos(_ vs: [YTVideo], queueName name: String) {
            let items = vs.map { QueueItem(url: $0.url, title: $0.title) }
            for (i, v) in vs.enumerated() {
                let meta = [v.channel, v.isLive ? "LIVE" : formatViews(v.views), formatDuration(v.duration)].filter { !$0.isEmpty }.joined(separator: " · ")
                var progress: Double?
                let key = VideoLinks.key(v.url)
                if let p = PlaybackPositions.shared.position(for: key), let d = v.duration, d > 0 { progress = p / d }
                let row = BrowseRowView(thumb: v.thumbnail, title: v.title, meta: meta, accessory: rowButtons(v.url, title: v.title),
                                        favourite: marks.favourites.contains(key), watched: marks.watched.contains(key), progress: progress)
                row.toolTip = v.url
                row.onClick = { [weak self] in
                    self?.play(v.url, queue: PlayQueue(kind: .list, name: name, items: items, startAt: i, shuffled: Prefs.shuffle))
                }
                let info = LinkInfo(title: v.title, thumbnail: v.thumbnail, duration: v.duration, isLive: v.isLive)
                row.onMenu = { [weak self, weak row] in self?.linkMenu(v.url, title: v.title, removable: false, info: info, play: row?.onClick) }
                add(row)
            }
        }
        if browseStack.last?.search != nil { add(searchTabs(), fill: false) }
        switch page {
        case .loading(_, let note):
            let sp = NSProgressIndicator(); sp.style = .spinning; sp.controlSize = .small; sp.startAnimation(nil)
            let row = NSStackView(views: [sp, hint(note)]); row.spacing = 8
            row.edgeInsets = NSEdgeInsets(top: 10, left: 6, bottom: 0, right: 0)
            add(row, fill: false)
        case .message(_, let text, let action):
            let l = hint(text); l.preferredMaxLayoutWidth = browseList.bounds.width > 0 ? browseList.bounds.width - 12 : panelW - 40
            let wrap = NSStackView(views: [l]); wrap.orientation = .vertical; wrap.alignment = .leading; wrap.spacing = 10
            wrap.edgeInsets = NSEdgeInsets(top: 10, left: 6, bottom: 0, right: 6)
            let button: NSButton?
            switch action {
            case .none:           button = nil
            case .signIn:         button = NSButton(title: Prefs.youtubeConnected ? "YouTube Account…" : "Sign In to YouTube…", target: self, action: #selector(youtubeAccountButton))
            case .retry:          button = NSButton(title: "Try Again", target: self, action: #selector(reloadPage))
            case .updateAndRetry: button = NSButton(title: "How to Update Watch…", target: self, action: #selector(updateAndReloadPage))
            case .openMusic:      button = NSButton(title: "Open Music", target: self, action: #selector(openMusicForSearch))
            case .allowMusic:     button = NSButton(title: "Allow…", target: self, action: #selector(allowMusicForSearch))
            case .automationSettings: button = NSButton(title: "Open System Settings", target: self, action: #selector(openAutomationSettings))
            }
            if let b = button { b.bezelStyle = .rounded; wrap.addArrangedSubview(b) }
            add(wrap)
        case .videos(let name, let vs):
            if vs.isEmpty { add(hint("No videos found."), fill: false) }
            addVideos(vs, queueName: name)
        case .results(let q, let results):
            if results.videos.isEmpty { add(hint("No videos found for “\(q)”."), fill: false) }
            addVideos(results.videos, queueName: "“\(q)”")
            if results.more {
                let more = NSButton(title: "Show More Results", target: self, action: #selector(loadMoreResults(_:)))
                more.bezelStyle = .rounded; more.controlSize = .small
                let wrap = NSStackView(views: [more]); wrap.edgeInsets = NSEdgeInsets(top: 6, left: 4, bottom: 4, right: 0)
                add(wrap, fill: false)
            }
        case .shows(let q, let shows):
            if shows.isEmpty { add(hint("No podcasts found for “\(q)”."), fill: false) }
            shows.forEach { add(showRow($0)) }
        case .episodes(_, let episodes):
            if episodes.isEmpty { add(hint("This podcast has no episodes Watch can play."), fill: false) }
            episodes.forEach { add(episodeRow($0, marks)) }
        case .songs(let q, let songs):
            if songs.isEmpty { add(hint("No songs in your library match “\(q)”."), fill: false) }
            songs.forEach { add(songRow($0)) }
        case .playlists(let ps):
            browseAction.isHidden = ps.isEmpty
            if ps.isEmpty { add(hint("No playlists found."), fill: false) }
            for p in ps {
                let dl = ClosureButton(symbol: "arrow.down.circle", tip: "Download playlist") { [weak self] _ in
                    self?.startDownload(p.url, title: p.title, kind: .playlist)
                }
                let row = BrowseRowView(thumb: p.thumbnail, title: p.title, meta: p.count.map { "\($0) videos" } ?? "Playlist", accessory: dl)
                row.onClick = { [weak self] in self?.openPlaylist(p.url, title: p.title, root: false) }
                add(row)
            }
        }
        browseList.layoutSubtreeIfNeeded()
        browseScroll.contentView.scroll(to: keepScroll ? offset : .zero)
        browseScroll.reflectScrolledClipView(browseScroll.contentView)
    }
    @objc func downloadAllPlaylists() {
        guard case .playlists(let ps)? = browseStack.last?.page else { return }
        guard let dir = downloadFolder(for: "\(ps.count) playlists") else { return }
        ps.forEach { downloads.start(url: $0.url, title: $0.title, kind: .playlist, dir: dir) }
        flash("Queued \(ps.count) playlists")
    }
}
