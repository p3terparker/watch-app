// AppDelegate+Panel.swift — The control panel: window, the one field, Recent Links / Favourites rows, downloads, panel show/hide.
// (Split out of main.swift; see MAP.md.)

import Cocoa

extension AppDelegate {
    // MARK: control panel window
    func setupPanel() {
        dropdown = NSWindow(contentRect: NSRect(x: 0, y: 0, width: panelW, height: panelH),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        dropdown.titleVisibility = .hidden
        dropdown.titlebarAppearsTransparent = true
        dropdown.standardWindowButton(.closeButton)?.isHidden = true
        dropdown.standardWindowButton(.miniaturizeButton)?.isHidden = true
        dropdown.standardWindowButton(.zoomButton)?.isHidden = true
        dropdown.isMovableByWindowBackground = true
        dropdown.level = .floating
        dropdown.collectionBehavior = [.moveToActiveSpace]
        dropdown.minSize = NSSize(width: 260, height: 200)
        dropdown.hidesOnDeactivate = false
        dropdown.isReleasedWhenClosed = false
        dropdown.delegate = self
        dropdown.contentView = makeGlassContentView()
        let content = dropdown.contentView!

        let header = NSView(frame: NSRect(x: 0, y: panelH - headerH, width: panelW, height: headerH))
        header.autoresizingMask = [.width, .minYMargin]
        let mini = NSButton(title: "", image: sym("menubar.arrow.up.rectangle"), target: self, action: #selector(minimizeToMenuBar))
        mini.isBordered = false; mini.contentTintColor = .secondaryLabelColor; mini.frame = NSRect(x: 12, y: 9, width: 24, height: 22)
        mini.toolTip = "Hide the panel (Esc)"; header.addSubview(mini)
        statusLabel = NSTextField(labelWithString: "Watch")
        statusLabel.alignment = .center; statusLabel.font = .systemFont(ofSize: 11); statusLabel.textColor = .secondaryLabelColor
        statusLabel.frame = NSRect(x: 40, y: 11, width: panelW - 110, height: 16); statusLabel.autoresizingMask = [.width]
        header.addSubview(statusLabel)
        let dots = NSButton(title: "", image: sym("ellipsis.circle"), target: self, action: #selector(showDotMenu(_:)))
        dots.isBordered = false; dots.contentTintColor = .secondaryLabelColor
        dots.frame = NSRect(x: panelW - 32, y: 9, width: 24, height: 22); dots.autoresizingMask = [.minXMargin]
        dots.toolTip = "Menu"; header.addSubview(dots)

        // The field row: pinned under the header, so it stays put while search results are showing.
        let fieldRow = NSView(frame: NSRect(x: 0, y: panelH - headerH - fieldH, width: panelW, height: fieldH))
        fieldRow.autoresizingMask = [.width, .minYMargin]
        searchField = NSSearchField(string: "")
        searchField.placeholderString = "Search YouTube or paste a link"
        searchField.sendsWholeSearchString = true
        searchField.cell?.sendsActionOnEndEditing = false
        searchField.delegate = self                  // Return / ↑ / ↓ / Esc: control(_:textView:doCommandBy:)
        searchField.target = self; searchField.action = #selector(searchFieldAction(_:))
        searchField.toolTip = "Type to search YouTube. Return searches now or plays a link — with the field empty, the copied link. ↑/↓ pick a row."
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pasteDownloadButton = NSButton(title: "", image: sym("arrow.down.circle"), target: self, action: #selector(showPasteDownloadMenu))
        pasteDownloadButton.isBordered = false; pasteDownloadButton.contentTintColor = .secondaryLabelColor
        pasteDownloadButton.toolTip = "Download this link (or the copied link)"
        pasteDownloadButton.widthAnchor.constraint(equalToConstant: 20).isActive = true
        let fieldStack = NSStackView(views: [searchField, pasteDownloadButton]); fieldStack.spacing = 6
        fieldStack.translatesAutoresizingMaskIntoConstraints = false
        fieldRow.addSubview(fieldStack)
        NSLayoutConstraint.activate([
            fieldStack.leadingAnchor.constraint(equalTo: fieldRow.leadingAnchor, constant: 14),
            fieldStack.trailingAnchor.constraint(equalTo: fieldRow.trailingAnchor, constant: -12),
            fieldStack.centerYAnchor.constraint(equalTo: fieldRow.centerYAnchor),
        ])
        rebuildSearchMenu()

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: panelW, height: panelH - headerH - fieldH))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false
        let outer = NSStackView(); outer.orientation = .vertical; outer.alignment = .leading; outer.spacing = 14
        outer.translatesAutoresizingMaskIntoConstraints = false
        // The document is a flipped view pinned to the clip view at zero, with the padding inside it. With the
        // stack itself as the (unflipped) document and offset constraints, content taller than the short panel
        // was scrolled to the document's origin — a blank band on top, text flush left (see GOTCHAS).
        let doc = FlippedView(); doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(outer)
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            outer.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 14),
            outer.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -14),
            outer.topAnchor.constraint(equalTo: doc.topAnchor, constant: 6),
            outer.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -10),
        ])

        // Now Playing — another app's media with its artwork; hidden unless something is playing (rebuildNowPlayingRow).
        nowPlayingRow = NSStackView(); nowPlayingRow.orientation = .vertical; nowPlayingRow.alignment = .leading
        nowPlayingRow.isHidden = true
        outer.addArrangedSubview(nowPlayingRow)
        nowPlayingRow.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
        outer.setCustomSpacing(8, after: nowPlayingRow)

        // Both library tabs list every stored item inside the existing compact scroll area.
        clipTitle = sectionLabel("Matching Links")
        recentTab = listTab("Recent Links", symbol: nil, tip: "Video links you've copied or played", #selector(showRecentList))
        favouritesTab = listTab("Favourites", symbol: "star.fill", tip: "Videos you've added to Favourites", #selector(showFavouritesList))
        listTabs = NSStackView(views: [recentTab, favouritesTab]); listTabs.spacing = 12
        let clipHeader = NSStackView(views: [listTabs, clipTitle, NSView()]); clipHeader.spacing = 6
        outer.addArrangedSubview(clipHeader)
        clipHeader.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true
        outer.setCustomSpacing(4, after: clipHeader)
        clipSection = NSStackView(); clipSection.orientation = .vertical; clipSection.alignment = .leading; clipSection.spacing = 2
        outer.addArrangedSubview(clipSection)
        clipSection.widthAnchor.constraint(equalTo: outer.widthAnchor).isActive = true

        // Downloads (hidden until there is one)
        downloadsHeader = sectionLabel("Downloads")
        outer.addArrangedSubview(downloadsHeader)
        downloadsSection = NSStackView(); downloadsSection.orientation = .vertical; downloadsSection.alignment = .leading; downloadsSection.spacing = 4
        outer.addArrangedSubview(downloadsSection)
        rebuildDownloadsSection()

        // Open media (B3) — the whole section is hidden unless a browser tab has a video
        let mh = NSStackView(views: [sectionLabel("Open in Browser Tabs"), NSView(), openAllButton()])
        mh.spacing = 6
        mediaHeader = mh
        outer.addArrangedSubview(mh)
        mediaSection = NSStackView(); mediaSection.orientation = .vertical; mediaSection.alignment = .leading; mediaSection.spacing = 4
        outer.addArrangedSubview(mediaSection)
        rebuildMediaSection()

        mainScroll = scroll
        content.addSubview(scroll)
        setupBrowseView(in: content)
        content.addSubview(fieldRow)
        content.addSubview(header)
        rebuildClipSection()
    }
    private func setupBrowseView(in content: NSView) {
        let barH: CGFloat = 30
        let v = NSView(frame: NSRect(x: 0, y: 0, width: panelW, height: panelH - headerH - fieldH))
        v.autoresizingMask = [.width, .height]; v.isHidden = true
        let bar = NSView(frame: NSRect(x: 0, y: v.bounds.height - barH, width: panelW, height: barH))
        bar.autoresizingMask = [.width, .minYMargin]
        let back = NSButton(title: "", image: sym("chevron.left"), target: self, action: #selector(browseBack))
        back.isBordered = false; back.contentTintColor = .secondaryLabelColor; back.toolTip = "Back (Esc)"
        back.frame = NSRect(x: 10, y: 5, width: 22, height: 20); bar.addSubview(back)
        browseTitle = NSTextField(labelWithString: "")
        browseTitle.font = .boldSystemFont(ofSize: 12); browseTitle.lineBreakMode = .byTruncatingTail
        browseTitle.frame = NSRect(x: 36, y: 7, width: panelW - 72, height: 16); browseTitle.autoresizingMask = [.width]
        bar.addSubview(browseTitle)
        browseAction = NSButton(title: "", image: sym("arrow.down.circle"), target: self, action: #selector(downloadAllPlaylists))
        browseAction.isBordered = false; browseAction.contentTintColor = .secondaryLabelColor; browseAction.toolTip = "Download all playlists"
        browseAction.frame = NSRect(x: panelW - 32, y: 5, width: 22, height: 20); browseAction.autoresizingMask = [.minXMargin]
        bar.addSubview(browseAction)
        v.addSubview(bar)

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: panelW, height: v.bounds.height - barH))
        scroll.autoresizingMask = [.width, .height]; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.drawsBackground = false
        let list = NSStackView(); list.orientation = .vertical; list.alignment = .leading; list.spacing = 2
        list.translatesAutoresizingMaskIntoConstraints = false
        // Same flipped-document arrangement as the main list (see GOTCHAS: blank band in a short scroll panel);
        // it also keeps the scroll position put when "Show More Results" appends rows.
        let doc = FlippedView(); doc.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(list)
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            list.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 8),
            list.trailingAnchor.constraint(equalTo: doc.trailingAnchor, constant: -8),
            list.topAnchor.constraint(equalTo: doc.topAnchor, constant: 2),
            list.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -8),
        ])
        v.addSubview(scroll)
        content.addSubview(v)
        browseView = v; browseScroll = scroll; browseList = list
    }
    private func sectionLabel(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s.uppercased())
        l.font = .boldSystemFont(ofSize: 10); l.textColor = .tertiaryLabelColor
        return l
    }
    // A list tab styled like a section label; the selected one is brighter (updateListTabs).
    private func listTab(_ s: String, symbol: String?, tip: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: s.uppercased(), target: self, action: action)
        b.isBordered = false; b.toolTip = tip
        if let name = symbol {
            b.image = sym(name).withSymbolConfiguration(.init(pointSize: 8, weight: .bold)); b.imagePosition = .imageLeading
        }
        return b
    }
    private func updateListTabs() {
        for (b, on) in [(recentTab!, !Prefs.showFavourites), (favouritesTab!, Prefs.showFavourites)] {
            let color: NSColor = on ? .labelColor : .tertiaryLabelColor
            b.attributedTitle = NSAttributedString(string: b.title, attributes: [.font: NSFont.boldSystemFont(ofSize: 10), .foregroundColor: color])
            b.contentTintColor = on && b === favouritesTab ? .systemYellow : color
        }
    }
    @objc func showRecentList() { selectList(favourites: false) }
    @objc func showFavouritesList() { selectList(favourites: true) }
    private func selectList(favourites on: Bool) {
        guard Prefs.showFavourites != on else { return }
        Prefs.showFavourites = on
        highlighted = nil
        rebuildClipSection()
        mainScroll.contentView.scroll(to: .zero)
        mainScroll.reflectScrolledClipView(mainScroll.contentView)
    }
    func hint(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: 12); l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = panelW - 40
        return l
    }
    private func openAllButton() -> NSButton {
        let b = NSButton(title: "Open All", target: self, action: #selector(openAllMedia))
        b.bezelStyle = .rounded; b.controlSize = .small
        return b
    }
    // Shown only while some browser tab has a video; otherwise the section (header included) disappears.
    // Granting browser access lives in Preferences ▸ "Allow Browser Access…".
    func rebuildMediaSection() {
        mediaSection.subviews.forEach { $0.removeFromSuperview() }
        let show = Prefs.showBrowserTabs && !mediaItems.isEmpty
        mediaHeader.isHidden = !show; mediaSection.isHidden = !show
        guard show else { return }
        let grouped = Dictionary(grouping: mediaItems, by: { $0.app })
        for app in grouped.keys.sorted() {
            let appLabel = NSTextField(labelWithString: app)
            appLabel.font = .boldSystemFont(ofSize: 11); appLabel.textColor = .secondaryLabelColor
            mediaSection.addArrangedSubview(appLabel)
            for item in grouped[app] ?? [] {
                let b = NSButton(title: (item.isPlaying ? "▶︎ " : "⏸ ") + item.title, target: self, action: #selector(mediaRowClicked(_:)))
                b.bezelStyle = .inline; b.alignment = .left; b.lineBreakMode = .byTruncatingTail
                b.widthAnchor.constraint(equalToConstant: panelW - 40).isActive = true
                b.toolTip = item.url
                mediaSection.addArrangedSubview(b)
            }
        }
    }
    // The Recent Links or Favourites tab — or, while the field has text, the favourites and links matching it
    // (favourites first) under a line saying what Return will do. Rows: thumbnail (with a resume bar), title,
    // ★/✓ marks, "site · resume/duration · when".
    func rebuildClipSection() {
        rebuildNowPlayingRow()                      // hidden while the field filters
        let keep = highlighted
        clipSection.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtering = !query.isEmpty, favs = favourites.all()
        clipTitle.isHidden = !filtering; listTabs.isHidden = filtering
        updateListTabs()
        let marks = LibraryMarks(favourites: Set(favs.map { VideoLinks.key($0.url) }), watched: WatchedVideos.shared.keys())
        var rows: [BrowseRowView] = []
        if filtering {
            clipSection.addArrangedSubview(returnHint(for: query))
            let matchedFavs = favourites.matching(query)
            let recent = links.matching(query).filter { !marks.favourites.contains(VideoLinks.key($0.url)) }
            rows = matchedFavs.prefix(40).map { favouriteRow($0, in: favs, marks) } + recent.prefix(max(0, 40 - matchedFavs.count)).map { linkRow($0, marks) }
        } else if Prefs.showFavourites {
            if favs.isEmpty { clipSection.addArrangedSubview(hint("Right-click a video ▸ Add to Favourites, or use a player's … menu.")) }
            rows = favs.map { favouriteRow($0, in: favs, marks) }
        } else {
            let all = links.all()
            if all.isEmpty { clipSection.addArrangedSubview(hint("Copy a video link to see it here.")) }
            rows = all.map { linkRow($0, marks) }
        }
        for row in rows {
            clipSection.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: clipSection.widthAnchor).isActive = true
        }
        highlighted = nil
        if browseView.isHidden, let k = keep, k < rows.count { setHighlight(k) }
    }
    // The list's first row while another app plays something: artwork, title, "Artist · App · Paused" (album in the
    // tooltip). Click opens the artwork — or, without one, brings that app forward; right-click adds Copy / Save /
    // Search YouTube. Never part of ↑/↓ (navRows reads clipSection only).
    func rebuildNowPlayingRow() {
        nowPlayingRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let filtering = !searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard Prefs.showNowPlaying, !filtering, let info = nowPlayingInfo else { nowPlayingRow.isHidden = true; return }
        nowPlayingRow.isHidden = false
        let parts: [String?] = [info.artist, ArtworkActions.appName(info.appBundleID), info.isPlaying ? nil : "Paused"]
        let meta = parts.compactMap { $0 }.joined(separator: " · ")
        let picture = nowPlayingImage ?? ArtworkActions.appIcon(info.appBundleID) ?? sym("music.note")
        // 3.28: bars that move while it plays (still when paused), then ⤢ to open it in the floating window.
        let bars = PlayingBarsView(); bars.playing = info.isPlaying
        let open = ClosureButton(symbol: "arrow.up.left.and.arrow.down.right", tip: "Open in a Floating Window") { [weak self] _ in self?.openArtwork() }
        var accessories: [NSView] = [bars]
        // 3.29: the app's own window, live (Mirror a Window), for apps that show a picture — a browser tab, VLC, QuickTime…
        if ArtworkActions.offersLivePicture(info) {
            accessories.append(ClosureButton(symbol: "pip", tip: "Show the Live Picture from \(ArtworkActions.appName(info.appBundleID))") { [weak self] _ in
                self?.showLivePicture(info)
            })
        }
        accessories.append(open)
        let accessory = NSStackView(views: accessories); accessory.spacing = 6; accessory.alignment = .centerY
        nowPlayingBars = bars
        // A video's thumbnail keeps its wide shape; album artwork is square.
        let wide = nowPlayingImage.map { $0.size.height > 0 && $0.size.width / $0.size.height > 1.2 } ?? false
        let row = BrowseRowView(thumb: nil, title: info.title, meta: meta, accessory: accessory, compact: true, image: picture, square: !wide)
        let tip: [String?] = [info.title, info.artist, info.album]
        row.toolTip = tip.compactMap { $0 }.joined(separator: " — ")
        row.onClick = { [weak self] in self?.openArtwork() }
        row.onMenu = { [weak self] in
            let m = NSMenu()
            ArtworkActions.menuItems(info, open: { self?.openArtwork() }, fullScreen: { self?.openArtwork(fullScreen: true) },
                                     livePicture: { self?.showLivePicture(info) },
                                     search: { self?.searchYouTube(for: $0) }).forEach(m.addItem)
            return m
        }
        nowPlayingRow.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: nowPlayingRow.widthAnchor).isActive = true
    }
    // Which videos get a ★ / ✓ — read once per redraw.
    struct LibraryMarks {
        var favourites: Set<String>, watched: Set<String>
        static func current() -> LibraryMarks {
            LibraryMarks(favourites: Set(Favourites.shared.all().map { VideoLinks.key($0.url) }), watched: WatchedVideos.shared.keys())
        }
    }
    private func returnHint(for query: String) -> NSTextField {
        let text: String
        switch OmniboxInput.parse(query) {
        case .play:            text = "Return plays this link · ⌥Return adds it to Up Next."
        case .playlist:        text = "Return lists this playlist · ⌥Return adds its videos to Up Next."
        case .podcast:         text = "Return lists this podcast's episodes."
        case .search(let q):
            let place = searchService == .podcasts ? "podcasts" : searchService == .music ? "your Music library" : "YouTube"
            text = "Searching \(place) for “\(q)”… Return searches now."
        case .empty:           text = ""
        }
        let l = hint(text); l.font = .systemFont(ofSize: 11); l.textColor = .tertiaryLabelColor
        return l
    }
    private static let relativeDate: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter(); f.unitsStyle = .short; f.dateTimeStyle = .named; return f
    }()
    private func linkRow(_ it: ClipboardLink, _ marks: LibraryMarks) -> BrowseRowView {
        let url = it.url, info = LinkInfo(title: it.title, thumbnail: it.thumbnail, duration: it.duration, isLive: it.isLive)
        let row = compactRow(url, info, date: it.date, marks)
        row.onClick = { [weak self] in self?.play(url) }
        row.onMenu = { [weak self] in self?.linkMenu(url, title: it.title, removable: true, info: info) }
        return row
    }
    // A favourite video plays with the Favourites list as its Up Next, from that row on. A favourite playlist
    // link opens as a playlist (and stays out of that list: handed to yt-dlp as one "video" it would resolve
    // every entry first).
    private func favouriteRow(_ f: FavouriteVideo, in all: [FavouriteVideo], _ marks: LibraryMarks) -> BrowseRowView {
        let url = f.url, info = LinkInfo(title: f.title, thumbnail: f.thumbnail, duration: f.duration, isLive: f.isLive)
        let row = compactRow(url, info, date: nil, marks)
        let videos = all.filter { !YouTube.isPlaylistLink($0.url) }
        row.onClick = { [weak self] in
            guard let start = videos.firstIndex(where: { $0.url == url }) else { self?.play(url); return }
            self?.play(url, queue: PlayQueue(kind: .list, name: "Favourites", items: videos.map { QueueItem(url: $0.url, title: $0.title) },
                                             startAt: start, shuffled: Prefs.shuffle))
        }
        row.onMenu = { [weak self, weak row] in self?.linkMenu(url, title: f.title, removable: false, info: info, play: row?.onClick) }
        return row
    }
    // The compact row both tabs use: "site · LIVE / resume / duration · when" (no date for favourites).
    private func compactRow(_ url: String, _ info: LinkInfo, date: Date?, _ marks: LibraryMarks) -> BrowseRowView {
        let key = VideoLinks.key(url)
        let resume = PlaybackPositions.shared.position(for: key)
        var meta = [VideoLinks.site(url)]
        if info.isLive == true { meta.append("LIVE") }
        else if let p = resume { meta.append(info.duration.map { "\(formatDuration(p)) / \(formatDuration($0))" } ?? "Resume \(formatDuration(p))") }
        else if let d = info.duration { meta.append(formatDuration(d)) }
        if let d = date { meta.append(Self.relativeDate.localizedString(for: d, relativeTo: Date())) }
        var progress: Double?
        if let p = resume, let d = info.duration, d > 0, info.isLive != true { progress = p / d }
        let bare = url.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
        // YouTube's small 16:9 still beats the full-size one yt-dlp reports; other sites use theirs.
        let row = BrowseRowView(thumb: VideoLinks.thumbnail(url) ?? info.thumbnail, title: info.title ?? bare,
                                meta: meta.filter { !$0.isEmpty }.joined(separator: " · "), accessory: rowButtons(url, title: info.title),
                                compact: true, favourite: marks.favourites.contains(key), watched: marks.watched.contains(key), progress: progress)
        row.toolTip = url
        return row
    }
    // A row's trailing buttons: + puts it on Up Next (Play Later; ⌥-click Play Next), ↗ opens the video's page in the
    // browser (a YouTube video where you left off), ⬇ downloads. Local files get no ↗, Spotify links no ⬇.
    func rowButtons(_ url: String, title: String?) -> NSView {
        let later = ClosureButton(symbol: "text.badge.plus", tip: "Play Later — ⌥-click: Play Next") { [weak self] _ in
            self?.enqueueLink(url, title: title, NSEvent.modifierFlags.contains(.option) ? .next : .later)
        }
        let dl = ClosureButton(symbol: "arrow.down.circle", tip: "Download") { [weak self] b in
            self?.popDownloadMenu(for: url, title: title, from: b)
        }
        var views: [NSView] = [later]
        if VideoLinks.webURL(url) != nil {
            let site = VideoLinks.site(url)
            let open = ClosureButton(symbol: "arrow.up.right.square", tip: site == "YouTube" ? "Open in YouTube" : "Open on \(site)") { _ in
                let resume = PlaybackPositions.shared.position(for: VideoLinks.key(url))
                if let page = VideoLinks.webURL(url, resumeAt: resume) { NSWorkspace.shared.open(page) }
            }
            views.append(open)
        }
        if !SpotifyLink.isSpotify(url) { views.append(dl) }           // Spotify's audio is the app's (DRM)
        let s = NSStackView(views: views); s.spacing = 4
        return s
    }
    func rebuildDownloadsSection() {
        downloadsSection.subviews.forEach { $0.removeFromSuperview() }
        let jobs = downloads.jobs
        downloadsHeader.isHidden = jobs.isEmpty
        downloadsSection.isHidden = jobs.isEmpty
        statusItem?.button?.image = NSImage(systemSymbolName: downloads.hasRunning ? "arrow.down.circle" : "play.rectangle", accessibilityDescription: "Watch")
        for job in jobs.prefix(8) {
            let kind = job.kind.label
            let status: String
            switch job.state {
            case .queued:  status = "Queued"
            case .running where job.converting: status = "Converting…"
            case .running: status = job.part > 1 && job.kind != .playlist && !job.kind.isAudio ? "\(Int(job.percent))% (audio)" : "\(Int(job.percent))%"
            case .done:    status = "✓"
            case .failed:  status = "⚠︎ Failed"
            case .stopped: status = "Stopped"
            }
            let b = NSButton(title: "\(status) · \(kind) · \(job.title)", target: self, action: #selector(downloadRowClicked(_:)))
            b.bezelStyle = .inline; b.alignment = .left; b.lineBreakMode = .byTruncatingTail
            b.widthAnchor.constraint(equalToConstant: panelW - 66).isActive = true
            b.identifier = NSUserInterfaceItemIdentifier(job.id.uuidString)
            b.toolTip = job.state == .done ? "Show in Finder" : (job.error ?? job.url)
            let x = NSButton(title: "", image: sym(job.state == .running ? "stop.circle" : "xmark.circle"), target: self, action: #selector(downloadRowDismiss(_:)))
            x.isBordered = false; x.contentTintColor = .secondaryLabelColor
            x.identifier = b.identifier
            x.toolTip = job.state == .running ? "Stop" : "Remove from list"
            let row = NSStackView(views: [b, x]); row.spacing = 4
            downloadsSection.addArrangedSubview(row)
        }
    }
    private func job(for sender: NSButton) -> DownloadJob? { downloads.jobs.first { $0.id.uuidString == sender.identifier?.rawValue } }
    @objc func downloadRowClicked(_ sender: NSButton) {
        guard let job = job(for: sender) else { return }
        switch job.state {
        case .done:
            if let p = job.filePath, FileManager.default.fileExists(atPath: p) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
            else { NSWorkspace.shared.open(URL(fileURLWithPath: job.dir)) }
        case .failed: flash(job.error ?? "Download failed")
        default: NSWorkspace.shared.open(URL(fileURLWithPath: job.dir))
        }
    }
    @objc func downloadRowDismiss(_ sender: NSButton) {
        guard let job = job(for: sender) else { return }
        if job.state == .running { downloads.stop(job) } else { downloads.remove(job) }
    }
    func startDownload(_ url: String, title: String?, kind: DownloadKind) {
        guard let dir = downloadFolder(for: title) else { return }
        downloads.start(url: url, title: title, kind: kind, dir: dir)
        flash(kind == .playlist ? "Downloading playlist…" : kind.isAudio ? "Downloading audio…" : "Downloading video…")
    }
    // The Preferences folder, or — with "Ask where to save each download" on — a folder picked now (nil = cancelled).
    func downloadFolder(for title: String?) -> String? {
        guard Prefs.askDownloadDir else { return Prefs.downloadDir }
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        p.canCreateDirectories = true; p.prompt = "Download Here"
        p.message = title.map { "Choose where to save “\($0)”" } ?? "Choose where to save this download"
        p.directoryURL = URL(fileURLWithPath: Prefs.downloadDir)
        NSApp.activate(ignoringOtherApps: true)
        return p.runModal() == .OK ? p.url?.path : nil
    }
    // ⬇ next to the field: the field's link if it holds one, else the copied link.
    @objc func showPasteDownloadMenu() {
        var typed: String?
        switch OmniboxInput.parse(searchField.stringValue) {
        case .play(let u), .playlist(let u): typed = looksLikeURL(u) ? u : nil
        default: break
        }
        let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let link = typed ?? (looksLikeURL(clip) ? clip : nil) else { flash("Paste or copy a video link first"); return }
        popDownloadMenu(for: link, title: links.link(for: link)?.title, from: pasteDownloadButton)
    }
    // One download menu for the field and every row (⬇ buttons, right-click ▸ Download): quick picks +
    // lazily-loaded exact formats.
    func downloadMenu(for link: String, title: String?) -> NSMenu {
        let m = NSMenu()
        func add(_ t: String, _ k: DownloadKind, _ menu: NSMenu) {
            let it = NSMenuItem(title: t, action: #selector(downloadChosen(_:)), keyEquivalent: "")
            it.target = self; it.representedObject = DownloadRequest(link, title, k); menu.addItem(it)
        }
        func header(_ t: String) { let h = NSMenuItem(title: t, action: nil, keyEquivalent: ""); h.isEnabled = false; m.addItem(h) }
        header("Video")
        add("Original (Source Format)", .originalVideo, m)
        add("MP4 (Highest Quality)", .mp4Best, m)
        m.addItem(.separator())
        header("Audio")
        add("Original Audio", .originalAudio, m)
        add("MP3 (Source Bit Rate)", .mp3, m)
        if YouTube.isPlaylistLink(link) { m.addItem(.separator()); add("Whole Playlist (MP4)", .playlist, m) }
        m.addItem(.separator())
        let more = NSMenuItem(title: "More", action: nil, keyEquivalent: ""), moreMenu = NSMenu()
        add("Compatible MP4 (H.264, ≤1080p)", .video, moreMenu)
        add("1080p", .videoUpTo(1080), moreMenu); add("720p", .videoUpTo(720), moreMenu); add("480p", .videoUpTo(480), moreMenu)
        moreMenu.addItem(.separator())
        add("Audio (M4A)", .audio, moreMenu)
        more.submenu = moreMenu; m.addItem(more)
        let adv = NSMenuItem(title: "Advanced Formats", action: nil, keyEquivalent: "")
        let sub = FormatsMenu(); sub.link = link; sub.videoTitle = title; sub.delegate = self
        sub.addItem(NSMenuItem(title: "Loading…", action: nil, keyEquivalent: ""))
        adv.submenu = sub; m.addItem(adv)
        return m
    }
    func popDownloadMenu(for link: String, title: String?, from button: NSView) {
        downloadMenu(for: link, title: title).popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 4), in: button)
    }
    func menuWillOpen(_ menu: NSMenu) {
        guard let fm = menu as? FormatsMenu, !fm.loaded else { return }
        fm.loaded = true
        YouTube.formats(fm.link) { [weak self, weak fm] formats in
            guard let self = self, let fm = fm else { return }
            fm.removeAllItems()
            if formats.isEmpty { fm.addItem(NSMenuItem(title: "No formats found", action: nil, keyEquivalent: "")) }
            for f in formats.prefix(40) {
                let it = NSMenuItem(title: f.label, action: #selector(self.downloadChosen(_:)), keyEquivalent: "")
                it.target = self; it.representedObject = DownloadRequest(fm.link, fm.videoTitle, .exact(f.selector, f.label))
                fm.addItem(it)
            }
        }
    }
    @objc func downloadChosen(_ item: NSMenuItem) {
        guard let r = item.representedObject as? DownloadRequest else { return }
        if [.play(r.link), .playlist(r.link)].contains(OmniboxInput.parse(searchField.stringValue)) {
            searchField.stringValue = ""; rebuildClipSection()
        }
        startDownload(r.link, title: r.title, kind: r.kind)
    }
    // Right-click on a Recent Links / Favourites row or a search result. `play` overrides the plain Play (a result
    // keeps its page as the player's Up Next). Add to Favourites keeps `info` (title, thumbnail, duration) with it;
    // Mark as Watched / Unwatched also forgets the resume point, so the video starts from the top either way.
    func linkMenu(_ url: String, title: String?, removable: Bool, info: LinkInfo? = nil, play playAction: (() -> Void)? = nil) -> NSMenu {
        let m = NSMenu()
        m.addItem(ClosureMenuItem("Play") { [weak self] in if let p = playAction { p() } else { self?.play(url) } })
        // Up Next under the music window (UpNext.swift): right after what's playing, or after your other additions.
        m.addItem(ClosureMenuItem("Play Next") { [weak self] in self?.enqueueLink(url, title: title, info: info, .next) })
        m.addItem(ClosureMenuItem("Play Later") { [weak self] in self?.enqueueLink(url, title: title, info: info, .later) })
        if !SpotifyLink.isSpotify(url) {
            let dl = NSMenuItem(title: "Download", action: nil, keyEquivalent: "")
            dl.submenu = downloadMenu(for: url, title: title); m.addItem(dl)
        }
        m.addItem(.separator())
        m.addItem(ClosureMenuItem("Copy Link") { [weak self] in
            let pb = NSPasteboard.general
            pb.clearContents(); pb.setString(url, forType: .string)
            self?.lastClipboardChangeCount = pb.changeCount   // copying from the list isn't a newly copied link
        })
        if looksLikeURL(url), let u = URL(string: url) { m.addItem(ClosureMenuItem("Open in Browser") { NSWorkspace.shared.open(u) }) }
        m.addItem(.separator())
        let favourite = favourites.contains(url)
        m.addItem(ClosureMenuItem(favourite ? "Remove from Favourites" : "Add to Favourites") { [weak self] in
            self?.setFavourite(url, !favourite, info: info)
        })
        if !YouTube.isPlaylistLink(url) {
            let key = VideoLinks.key(url), seen = WatchedVideos.shared.isWatched(key)
            m.addItem(ClosureMenuItem(seen ? "Mark as Unwatched" : "Mark as Watched") { [weak self] in
                if seen { WatchedVideos.shared.unmark(key) } else { WatchedVideos.shared.mark(key) }
                PlaybackPositions.shared.clear(key)
                self?.libraryChanged()
            })
        }
        if removable {
            m.addItem(ClosureMenuItem("Remove from Recent Links") { [weak self] in self?.links.remove(url); self?.rebuildClipSection() })
        }
        return m
    }
    func setFavourite(_ url: String, _ on: Bool, info: LinkInfo?) {
        if on { favourites.add(url, info: info) } else { favourites.remove(url) }
        flash(on ? "Added to Favourites" : "Removed from Favourites")
        libraryChanged()
    }
    // A watched mark or favourite changed (here or in a player): redraw what shows them. A hidden panel redraws
    // when it opens.
    @objc func libraryChanged() {
        guard dropdown.isVisible else { return }
        rebuildClipSection()
        if !browseStack.isEmpty { renderBrowse(keepScroll: true) }
    }
    @objc func clearRecentLinks() {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Clear Recent Links?"
        a.informativeText = "This removes every link from the list. Favourites, watched marks, resume positions and downloaded files aren't affected."
        a.addButton(withTitle: "Clear"); a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        links.clear()
        rebuildClipSection()
    }

    // MARK: the field — Return, ↑/↓ and Esc arrive through control(_:textView:doCommandBy:)
    // Return: a link plays, a playlist link is listed, anything else searches YouTube; an empty field plays the
    // copied link (what the old Play button did).
    func submitField() {
        liveSearch.cancel()
        switch OmniboxInput.parse(searchField.stringValue) {
        case .empty:            playClipboard()
        case .play(let s):      searchField.stringValue = ""; rebuildClipSection(); play(s)
        case .playlist(let s):  openPlaylist(s, title: "Playlist", root: true)
        case .podcast(let s):   openPodcast(s, root: true)
        case .search(let q):    search(q)
        }
    }
    // The field's own action only fires for its ✕ button (Return is handled in doCommandBy).
    @objc func searchFieldAction(_ sender: NSSearchField) {
        if sender.stringValue.isEmpty { fieldTextChanged() }
    }
    func controlTextDidChange(_ n: Notification) {
        guard (n.object as? NSSearchField) === searchField else { return }
        fieldTextChanged(composing: (searchField.currentEditor() as? NSTextView)?.hasMarkedText() == true)
    }
    func fieldTextChanged(composing: Bool = false) {
        // Invalidate immediately, not after the debounce: an older response may arrive while typing.
        liveSearch.cancel()
        browseToken += 1
        browseTask?.cancel(); browseTask = nil
        activeSearchQuery = nil
        browseStack.removeAll()
        highlighted = nil
        renderBrowse()
        rebuildClipSection()
        mainScroll.contentView.scroll(to: .zero)
        mainScroll.reflectScrolledClipView(mainScroll.contentView)
        liveSearch.update(searchField.stringValue, composing: composing) { [weak self] query in
            self?.search(query, remember: false)
        }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        guard control === searchField else { return false }
        if textView.hasMarkedText() { return false }
        switch sel {
        case #selector(NSResponder.moveDown(_:)):   moveHighlight(1); return true
        case #selector(NSResponder.moveUp(_:)):     moveHighlight(-1); return true
        case #selector(NSResponder.insertNewline(_:)):
            let rows = navRows()
            if let i = highlighted, i < rows.count { liveSearch.cancel(); rows[i].onClick?() } else { submitField() }
            return true
        case #selector(NSResponder.cancelOperation(_:)): escapePressed(); return true
        case #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):   // ⌥Return: a link or file goes to Up Next
            switch OmniboxInput.parse(searchField.stringValue) {
            case .play(let link), .playlist(let link):
                liveSearch.cancel()
                searchField.stringValue = ""; fieldTextChanged()
                enqueueLink(link, title: nil, .later)
            default: submitField()
            }
            return true
        default: return false
        }
    }
    // The rows ↑/↓ walk: search results / History / a playlist when a page is showing, else Recent Links.
    private func navRows() -> [BrowseRowView] {
        (browseView.isHidden ? clipSection : browseList).arrangedSubviews.compactMap { $0 as? BrowseRowView }
    }
    private func moveHighlight(_ delta: Int) {
        let rows = navRows()
        guard !rows.isEmpty else { return }
        liveSearch.cancel()   // choosing a local match must not be interrupted by the pending search
        let next = (highlighted ?? -1) + delta
        setHighlight(next < 0 ? nil : min(next, rows.count - 1))
    }
    private func setHighlight(_ i: Int?) {
        let rows = navRows()
        for (n, r) in rows.enumerated() { r.isHighlighted = n == i }
        highlighted = i
        if let i = i, i < rows.count { rows[i].scrollToVisible(rows[i].bounds.insetBy(dx: 0, dy: -6)) }
    }
    // Esc: clear the field, else leave the page, else hide the panel.
    private func escapePressed() {
        setHighlight(nil)
        if !searchField.stringValue.isEmpty { searchField.stringValue = ""; fieldTextChanged() }
        else if !browseStack.isEmpty { browseBack() }
        else { minimizeToMenuBar() }
    }
    // The magnifier's menu: recent searches (pick one to search again) and Clear. Our own store, not the
    // field's recents, so a pasted link is never remembered.
    func rebuildSearchMenu() {
        let m = NSMenu(title: "Recent Searches")
        let recents = RecentSearches.shared.all
        let head = NSMenuItem(title: recents.isEmpty ? "No Recent Searches" : "Recent Searches", action: nil, keyEquivalent: "")
        head.isEnabled = false; m.addItem(head)
        for q in recents {
            let it = NSMenuItem(title: q, action: #selector(recentSearchChosen(_:)), keyEquivalent: "")
            it.target = self; it.representedObject = q; m.addItem(it)
        }
        if !recents.isEmpty {
            m.addItem(.separator())
            let clear = NSMenuItem(title: "Clear Recent Searches", action: #selector(clearRecentSearches), keyEquivalent: "")
            clear.target = self; m.addItem(clear)
        }
        searchField.searchMenuTemplate = m
    }
    @objc func recentSearchChosen(_ item: NSMenuItem) {
        guard let q = item.representedObject as? String else { return }
        searchField.stringValue = q
        search(q)
    }
    @objc func clearRecentSearches() { RecentSearches.shared.clear(); rebuildSearchMenu() }

    func mediaSettingsChanged() {
        if !Prefs.showBrowserTabs { mediaItems = []; browsersAwaitingAccess = [] }
        rebuildMediaSection()
    }
    @objc func mediaRowClicked(_ sender: NSButton) { if let u = sender.toolTip { play(u) } }
    @objc func openAllMedia() { mediaItems.compactMap { $0.url }.forEach { play($0) } }
    @objc func playClipboard() {
        guard let s = NSPasteboard.general.string(forType: .string), looksLikeURL(s) else { flash("Clipboard has no video link"); return }
        play(s)
    }

    func applyLevel() {
        if Prefs.pinned { dropdown.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1) }
        else if Prefs.detached { dropdown.level = .normal }
        else { dropdown.level = .floating }
    }
    @objc func togglePanel() {
        if dropdown.isVisible && dropdown.isOnActiveSpace { stopPanelSearch(); dropdown.orderOut(nil); stopPanelMonitors(); return }
        // Every open anchors under the menu-bar icon. A drag-off detaches only until the panel is hidden.
        Prefs.detached = false
        suppressMoveSave = true
        positionUnderStatusItem()
        suppressMoveSave = false
        applyLevel()
        if browseStack.isEmpty { searchField.stringValue = "" }   // a stale query shouldn't filter the list
        rebuildClipSection()
        if !browseStack.isEmpty { renderBrowse(keepScroll: true) }   // ★/✓ marks may have changed while hidden
        mainScroll.contentView.scroll(to: .zero); mainScroll.reflectScrolledClipView(mainScroll.contentView)
        dropdown.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
        dropdown.makeFirstResponder(searchField)      // type to search or filter right away
        startPanelMonitors()
    }
    // Only while the panel shows: browser-tab polling and the Now Playing adapter.
    func startPanelMonitors() {
        mediaMonitor.start()
        if Prefs.showNowPlaying { nowPlaying.want(.panel, true) }
    }
    func stopPanelMonitors() { mediaMonitor.stop(); nowPlaying.want(.panel, false) }
    // Pressing the hotkey plays a copied video link directly; otherwise it toggles the panel.
    @objc func hotkeyPressed() {
        if Prefs.hotkeyPlaysClipboard, let s = NSPasteboard.general.string(forType: .string), looksLikeURL(s) { play(s); return }
        togglePanel()
    }
    func positionUnderStatusItem() {
        guard let b = statusItem.button, let bw = b.window else { return }
        let on = bw.convertToScreen(b.convert(b.bounds, to: nil))
        var f = dropdown.frame
        f.origin.x = on.midX - f.width / 2; f.origin.y = on.minY - f.height - 4
        if let vis = bw.screen?.visibleFrame { f.origin.x = min(max(f.origin.x, vis.minX + 8), vis.maxX - f.width - 8) }
        dropdown.setFrame(f, display: false)
    }
    func windowDidMove(_ n: Notification) {
        // Only a real user drag detaches — programmatic/system moves (screen changes, Space moves) don't.
        guard let w = n.object as? NSWindow, w === dropdown, !suppressMoveSave, NSEvent.pressedMouseButtons & 1 != 0 else { return }
        Prefs.detached = true; applyLevel()
    }
    func stopPanelSearch() {
        liveSearch.cancel()
        guard activeSearchQuery != nil, browseTask != nil else { return }
        browseToken += 1
        browseTask?.cancel(); browseTask = nil
        if case .loading? = browseStack.last?.page { browseStack.removeAll(); activeSearchQuery = nil }
        renderBrowse(keepScroll: true)
    }
    @objc func minimizeToMenuBar() { Prefs.detached = false; stopPanelSearch(); dropdown.orderOut(nil); stopPanelMonitors() }
    @objc func togglePin() { Prefs.pinned.toggle(); applyLevel() }
}
