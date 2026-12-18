// WindowManager.swift — WindowManager — owns every open player window; tiles and places them.
// (Split out of main.swift; see MAP.md.)

import Cocoa

// ============================================================================
// MARK: - WindowManager (B2) — owns every open player window; tiles/anchors them.
// ============================================================================
final class WindowManager {
    private(set) var players: [PlayerWindowController] = []
    // Other Watch windows a new player must not cover (AppDelegate: the music window while it's open).
    var keepClear: () -> [NSRect] = { [] }
    private var activityToken: NSObjectProtocol?
    var onInfo: ((String, LinkInfo) -> Void)?                    // (sourceURL, what yt-dlp resolved: title, thumbnail, …)
    var onDownload: ((String, String?, DownloadKind) -> Void)?   // (sourceURL, title, kind)
    // 3.29 mirrors: what the mirrored app's Now Playing says (AppDelegate), sending it a command (true if it went), and a
    // mirror opening or closing (the Now Playing reader runs while any is open).
    var mirrorState: ((String) -> MirrorRemoteState)?
    var mirrorCommand: ((NowPlayingRequest, String) -> Bool)?
    var onMirrorsChanged: (() -> Void)?
    var hasMirrors: Bool { players.contains { $0.isMirror } }
    var videoPlayers: [PlayerWindowController] { players.filter { !$0.isMirror } }
    func mirrorsChanged() { onMirrorsChanged?() }

    // `replacing` = the control panel's frame when the video takes the panel's place (see AppDelegate.play).
    @discardableResult
    func open(_ input: String, anchor: NSStatusItem?, queue: PlayQueue? = nil, replacing: NSRect? = nil) -> PlayerWindowController {
        let pc = PlayerWindowController(manager: self)
        if let f = replacing { take(f, for: pc.window) } else { place(pc.window, anchor: anchor) }
        players.append(pc)
        pc.load(input, queue: queue)
        NSApp.activate(ignoringOtherApps: true)
        return pc
    }
    // 3.29: a new window mirroring another app's window (Mirror a Window…, Show Live Picture…). `replacing`: the spot it takes
    // (the panel's, or the music window's when it came from there).
    @discardableResult
    func openMirror(_ session: MirrorSession, anchor: NSStatusItem?, replacing: NSRect? = nil) -> PlayerWindowController {
        let pc = PlayerWindowController(manager: self)
        if let f = replacing { take(f, for: pc.window) } else { place(pc.window, anchor: anchor) }
        players.append(pc)
        pc.startMirror(session)
        NSApp.activate(ignoringOtherApps: true)
        return pc
    }
    func removed(_ pc: PlayerWindowController) {
        players.removeAll { $0 === pc }
        if players.isEmpty { endPlaybackActivity() }
    }
    func closeAll() { players.forEach { $0.window.close() } }

    // Tile Windows: every visible player goes into one grid filling `screen` (the one the command came from).
    // Windows keep their reading order (top row left to right, …), so re-tiling respects a window dragged elsewhere.
    func tile(on screen: NSScreen?) {
        players.forEach { $0.hideUpNextList() }        // the grid fills the screen; a list would sit on a neighbour
        let tiled = players.filter { $0.window.isVisible && !$0.window.isMiniaturized && !$0.window.styleMask.contains(.fullScreen) }
        guard tiled.count > 1, let vis = (screen ?? tiled.last.flatMap { Self.screen(for: $0.window.frame) })?.visibleFrame else { return }
        let (cols, slots) = Tiling.grid(count: tiled.count, in: vis)
        let order = Tiling.readingOrder(tiled.map { $0.window.frame }, columns: cols)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.25
            for (slot, i) in order.enumerated() { tiled[i].moveToTile(slots[slot]) }
        }
    }

    // The last player window's frame (position + size) is remembered across windows and launches.
    // Saved whenever a player moves, resizes, or closes (PlayerWindowController delegate callbacks).
    private static let frameKey = "lastPlayerFrame"
    func rememberFrame(_ f: NSRect) {
        guard f.width >= 60, f.height >= 34 else { return }
        UserDefaults.standard.set(NSStringFromRect(f), forKey: Self.frameKey)
    }
    private func rememberedFrame() -> NSRect? {
        guard let s = UserDefaults.standard.string(forKey: Self.frameKey) else { return nil }
        let r = NSRectFromString(s)
        return (r.width >= 60 && r.height >= 34) ? r : nil
    }

    // New window: first one opens at the remembered frame (or under the menu-bar icon the very first
    // time); further ones take the remembered SIZE and sit beside an existing player without overlap.
    // Existing windows are never moved.
    private func place(_ window: NSWindow, anchor: NSStatusItem?) {
        let saved = rememberedFrame()
        let size = saved?.size ?? window.frameRect(forContentRect: NSRect(origin: .zero, size: PlayerWindowController.standardSize)).size
        window.setFrame(freeFrame(size: size, anchor: anchor, remembered: saved, excluding: window), display: true)
    }
    // Where a new window of `size` goes. With nothing open: the remembered spot (players), else under the menu-bar icon.
    // Otherwise beside an open window — players and `keepClear` (the music window) alike — without overlapping any;
    // cascade if there's no room. Shared by players and the music window.
    func freeFrame(size: NSSize, anchor: NSStatusItem?, remembered: NSRect? = nil, excluding: NSWindow? = nil) -> NSRect {
        let open = players.filter { $0.window !== excluding }.flatMap { [$0.window.frame] + ($0.upNextListFrame.map { [$0] } ?? []) },
            clear = keepClear()
        let others = open + clear
        if open.isEmpty {
            // The first player goes where the last one was — unless the music window is there now.
            if let f = remembered, let vis = Self.screen(for: f)?.visibleFrame, !clear.contains(where: { $0.intersects(Self.clamp(f, to: vis)) }) {
                return Self.clamp(f, to: vis)
            }
            if clear.isEmpty {
                if let a = anchor, let f = Self.frame(under: a, size: size) { return f }
                let vis = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                return NSRect(x: vis.midX - size.width / 2, y: vis.midY - size.height / 2, width: size.width, height: size.height)
            }
        }
        let gap: CGFloat = 12
        for prev in others.reversed() {
            guard let vis = Self.screen(for: prev)?.visibleFrame else { continue }
            let candidates = [
                NSRect(x: prev.maxX + gap, y: prev.maxY - size.height, width: size.width, height: size.height),   // right
                NSRect(x: prev.minX - gap - size.width, y: prev.maxY - size.height, width: size.width, height: size.height), // left
                NSRect(x: prev.minX, y: prev.minY - gap - size.height, width: size.width, height: size.height),   // below
                NSRect(x: prev.minX, y: prev.maxY + gap, width: size.width, height: size.height),                 // above
            ]
            if let f = candidates.first(where: { c in vis.contains(c) && !others.contains(where: { $0.intersects(c) }) }) { return f }
        }
        // No free spot beside any window — cascade off the most recent one.
        let last = others.last!
        let vis = Self.screen(for: last)?.visibleFrame ?? last
        return Self.clamp(NSRect(x: last.minX + 28, y: last.maxY - 28 - size.height, width: size.width, height: size.height), to: vis)
    }
    // Sit where the panel was: the usual player size (remembered, else standard), centred on the panel's top edge.
    private func take(_ panel: NSRect, for window: NSWindow) {
        window.setFrame(takeFrame(replacing: panel), display: true)
    }
    func takeFrame(replacing panel: NSRect) -> NSRect {
        let size = rememberedFrame()?.size ?? NSWindow.frameRect(forContentRect: NSRect(origin: .zero, size: PlayerWindowController.standardSize),
                                                                    styleMask: [.titled, .closable, .resizable, .fullSizeContentView]).size
        return Self.frame(replacing: panel, size: size)
    }
    // Shared with the artwork window: centred on the panel's top edge, kept on screen.
    static func frame(replacing panel: NSRect, size: NSSize) -> NSRect {
        let f = NSRect(x: panel.midX - size.width / 2, y: panel.maxY - size.height, width: size.width, height: size.height)
        guard let vis = screen(for: panel)?.visibleFrame else { return f }
        return clamp(f, to: vis)
    }
    // Just under the menu-bar icon, kept inside its screen horizontally.
    static func frame(under anchor: NSStatusItem, size: NSSize) -> NSRect? {
        guard let b = anchor.button, let bw = b.window else { return nil }
        let on = bw.convertToScreen(b.convert(b.bounds, to: nil))
        var f = NSRect(x: on.midX - size.width / 2, y: on.minY - size.height - 4, width: size.width, height: size.height)
        if let vis = bw.screen?.visibleFrame { f.origin.x = min(max(f.origin.x, vis.minX + 8), vis.maxX - f.width - 8) }
        return f
    }
    static func screen(for f: NSRect) -> NSScreen? {
        func overlap(_ s: NSScreen) -> CGFloat { let i = s.visibleFrame.intersection(f); return i.isNull ? 0 : i.width * i.height }
        guard let best = NSScreen.screens.max(by: { overlap($0) < overlap($1) }), overlap(best) > 0 else { return NSScreen.main }
        return best
    }
    static func clamp(_ f: NSRect, to vis: NSRect) -> NSRect {
        var r = f
        r.size.width = min(r.width, vis.width); r.size.height = min(r.height, vis.height)
        r.origin.x = min(max(r.minX, vis.minX), vis.maxX - r.width)
        r.origin.y = min(max(r.minY, vis.minY), vis.maxY - r.height)
        return r
    }
    // Disables App Nap while any player is open, so a visible-but-unfocused video isn't throttled.
    func beginPlaybackActivity() {
        guard activityToken == nil else { return }
        activityToken = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "Watch video playback")
    }
    func endPlaybackActivity() {
        if let t = activityToken { ProcessInfo.processInfo.endActivity(t); activityToken = nil }
    }
}
