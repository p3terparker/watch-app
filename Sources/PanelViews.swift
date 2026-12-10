// PanelViews.swift — Views and small types the control panel builds from: browse rows, pages, closure menu items/buttons.
// (Split out of main.swift; see MAP.md.)

import Cocoa

// ============================================================================
// MARK: - DragReceiverView (B4) — overlay on the status-item button for drag-and-drop
// ============================================================================
final class DragReceiverView: NSView {
    var onDrop: ((String) -> Void)?
    var onDropMany: (([QueueItem]) -> Void)?             // several items, or any with ⌥ held: Up Next
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL, .URL, .string]) }
    required init?(coder: NSCoder) { fatalError() }
    // Forward ordinary clicks to the button underneath so the icon still opens the panel.
    override func mouseDown(with event: NSEvent) { nextResponder?.mouseDown(with: event) }
    override func mouseUp(with event: NSEvent) { nextResponder?.mouseUp(with: event) }
    override func rightMouseUp(with event: NSEvent) { nextResponder?.rightMouseUp(with: event) }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        let items = QueueDrawer.items(from: pb)
        if let many = onDropMany, items.count > 1 || (!items.isEmpty && NSEvent.modifierFlags.contains(.option)) { many(items); return true }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], let u = urls.first {
            onDrop?(u.isFileURL ? u.path : u.absoluteString); return true
        }
        if let s = pb.string(forType: .string), !s.isEmpty { onDrop?(s); return true }
        return false
    }
}

// ============================================================================
// MARK: - Browse rows (search results · history · playlists) — compact, click to play/open
// ============================================================================
final class ThumbView: NSImageView {
    private static var cache: [String: NSImage] = [:]     // main-thread only
    private var wanted: String?
    func load(_ s: String?) {
        wanted = s
        image = sym("play.rectangle")
        guard let s = s, let url = URL(string: s) else { return }
        if let img = Self.cache[s] { image = img; return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data = data, let img = NSImage(data: data) else { return }
            DispatchQueue.main.async { Self.cache[s] = img; if self.wanted == s { self.image = img } }
        }.resume()
    }
    func show(_ img: NSImage) { wanted = nil; image = img }   // an in-memory picture (Now Playing artwork)
}

// One row style for every list in the panel: thumbnail · title · details line · optional accessory button.
// `compact` (Recent Links) is one title line with a small thumbnail — links don't need a big picture.
// `favourite` puts a ★ before the details line and `watched` a ✓ (plus a dimmed thumbnail). `progress` draws a resume
// bar along the thumbnail's bottom edge. `image` shows an in-memory picture instead of loading `thumb`; `square` makes the
// thumbnail 24×24 (album artwork, in the Now Playing row). `isHighlighted` is the keyboard selection
// (↑/↓ from the search field); `onMenu` supplies the right-click menu.
final class BrowseRowView: NSView {
    var onClick: (() -> Void)?
    var onMenu: (() -> NSMenu?)?
    var isHighlighted = false { didSet { updateBackground() } }
    private var hovering = false

    init(thumb: String?, title: String, meta: String, accessory: NSView?, compact: Bool = false,
         favourite: Bool = false, watched: Bool = false, progress: Double? = nil, image: NSImage? = nil, square: Bool = false) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 6
        let t = ThumbView()
        if let img = image { t.show(img) } else { t.load(thumb) }
        t.imageScaling = .scaleProportionallyUpOrDown
        t.wantsLayer = true; t.layer?.cornerRadius = 4; t.layer?.masksToBounds = true
        t.contentTintColor = .tertiaryLabelColor
        let titleField: NSTextField
        if compact {
            titleField = NSTextField(labelWithString: title)
        } else {
            titleField = NSTextField(wrappingLabelWithString: title); titleField.maximumNumberOfLines = 2
        }
        titleField.font = .systemFont(ofSize: 12, weight: .medium)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let metaField = NSTextField(labelWithString: meta)
        metaField.font = .systemFont(ofSize: 10.5); metaField.textColor = .secondaryLabelColor; metaField.lineBreakMode = .byTruncatingTail
        metaField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var metaLine: NSView = metaField
        var marks: [NSView] = []
        for (on, symbol, tint, tip) in [(favourite, "star.fill", NSColor.systemYellow, "Favourite"),
                                        (watched, "checkmark.circle.fill", NSColor.secondaryLabelColor, "Watched")] where on {
            let mark = NSImageView(image: sym(symbol))
            mark.symbolConfiguration = .init(pointSize: 8, weight: .semibold); mark.contentTintColor = tint
            mark.toolTip = tip
            marks.append(mark)
        }
        if !marks.isEmpty {
            let line = NSStackView(views: marks + [metaField]); line.spacing = 3; line.alignment = .centerY
            line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            metaLine = line
        }
        if watched { t.alphaValue = 0.5 }
        let texts = NSStackView(views: [titleField, metaLine]); texts.orientation = .vertical; texts.alignment = .leading; texts.spacing = 2
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        texts.setHuggingPriority(.defaultLow, for: .horizontal)
        var views: [NSView] = [t, texts]
        if let a = accessory { views.append(a) }
        // .fill: the text column takes the free width, so the accessory sits at the trailing edge even beside a short title.
        let h = NSStackView(views: views); h.spacing = 8; h.alignment = .centerY; h.distribution = .fill
        h.translatesAutoresizingMaskIntoConstraints = false
        addSubview(h)
        let (w, ht, inset): (CGFloat, CGFloat, CGFloat) = square ? (24, 24, 3) : compact ? (32, 18, 3) : (80, 45, 4)
        NSLayoutConstraint.activate([
            t.widthAnchor.constraint(equalToConstant: w), t.heightAnchor.constraint(equalToConstant: ht),
            h.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), h.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            h.topAnchor.constraint(equalTo: topAnchor, constant: inset), h.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -inset),
        ])
        if let f = progress, f > 0 {
            let track = NSView(), bar = NSView()
            for v in [track, bar] { v.wantsLayer = true; v.translatesAutoresizingMaskIntoConstraints = false; t.addSubview(v) }
            track.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
            bar.layer?.backgroundColor = NSColor.systemRed.cgColor
            NSLayoutConstraint.activate([
                track.leadingAnchor.constraint(equalTo: t.leadingAnchor), track.trailingAnchor.constraint(equalTo: t.trailingAnchor),
                track.bottomAnchor.constraint(equalTo: t.bottomAnchor), track.heightAnchor.constraint(equalToConstant: compact ? 2 : 3),
                bar.leadingAnchor.constraint(equalTo: t.leadingAnchor), bar.bottomAnchor.constraint(equalTo: t.bottomAnchor),
                bar.heightAnchor.constraint(equalTo: track.heightAnchor),
                bar.widthAnchor.constraint(equalTo: t.widthAnchor, multiplier: CGFloat(min(1, max(0.03, f)))),
            ])
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    private func updateBackground() {
        layer?.backgroundColor = isHighlighted ? NSColor.controlAccentColor.withAlphaComponent(0.32).cgColor
            : hovering ? NSColor.white.withAlphaComponent(0.08).cgColor : nil
    }
    override func mouseEntered(with e: NSEvent) { hovering = true; updateBackground() }
    override func mouseExited(with e: NSEvent) { hovering = false; updateBackground() }
    override func mouseUp(with e: NSEvent) { if bounds.contains(convert(e.locationInWindow, from: nil)) { onClick?() } }
    override func mouseDown(with e: NSEvent) {}   // keep the click here instead of dragging the panel
    override func menu(for event: NSEvent) -> NSMenu? { onMenu?() }
}

// A panel "page" pushed over the main view: History, Playlists, search results, a playlist's videos.
// The button under a message page. 3.23: the Music tab's Open Music / Allow… / Open System Settings.
enum MessageAction { case none, signIn, retry, updateAndRetry, openMusic, allowMusic, automationSettings }
// One YouTube search's results so far: `requested` is how many were asked for, `more` whether YouTube had that many.
struct SearchPage { var videos: [YTVideo]; var requested: Int; var more: Bool }
enum BrowsePage {
    case loading(String, note: String = "Loading…")
    case videos(String, [YTVideo])
    case results(String, SearchPage)                  // a YouTube search: (query, results)
    case playlists([YTPlaylist])
    case message(String, String, action: MessageAction)
    case shows(String, [PodcastShow])                 // a podcast search: (query, shows) (3.22)
    case episodes(PodcastShow, [PodcastEpisode])      // a show's episodes, newest first
    case songs(String, [LibrarySong])                 // a search of your Music library: (query, songs) (3.23)
    var title: String {
        switch self {
        case .loading(let t, _), .videos(let t, _), .message(let t, _, _): return t
        case .results(let q, _), .shows(let q, _), .songs(let q, _): return "“\(q)”"
        case .playlists: return "Playlists"
        case .episodes(let show, _): return show.title
        }
    }
}
// What the field's searches look in: YouTube, podcasts, or your Music library (the tabs above search results). Kept until
// Watch quits.
enum SearchService: Int { case youtube, podcasts, music }
// A page plus how to load it again (Try Again). The fetch returns the yt-dlp task when it can be cancelled. `search` is
// the query of a search page (its YouTube | Podcasts tabs).
typealias BrowseFetch = (@escaping (BrowsePage) -> Void) -> YtDlpTask?
struct BrowseEntry { var page: BrowsePage; let fetch: BrowseFetch?; var search: String? = nil }

// A menu item that runs a closure (row context menus).
final class ClosureMenuItem: NSMenuItem {
    private var handler: (() -> Void)?
    convenience init(_ title: String, handler: @escaping () -> Void) {
        self.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self; self.handler = handler
    }
    @objc private func fire() { handler?() }
}

// ============================================================================
// MARK: - App Delegate (the control panel)
// ============================================================================
// Carries a download choice through an NSMenuItem.
final class DownloadRequest: NSObject {
    let link: String, title: String?, kind: DownloadKind
    init(_ link: String, _ title: String?, _ kind: DownloadKind) { self.link = link; self.title = title; self.kind = kind }
}
// "Advanced Formats" submenu: fetched once, the first time it opens.
final class FormatsMenu: NSMenu {
    var link = "", videoTitle: String?, loaded = false
}
// A button that runs a closure (rows build these per item).
final class FlippedView: NSView { override var isFlipped: Bool { true } }   // scroll documents that start at the top

final class ClosureButton: NSButton {
    var handler: ((NSButton) -> Void)?
    convenience init(symbol: String, tip: String, handler: @escaping (NSButton) -> Void) {
        self.init(title: "", image: sym(symbol), target: nil, action: nil)
        isBordered = false; contentTintColor = .secondaryLabelColor; toolTip = tip
        target = self; action = #selector(fire); self.handler = handler
        widthAnchor.constraint(equalToConstant: 20).isActive = true
    }
    @objc private func fire() { handler?(self) }
}
