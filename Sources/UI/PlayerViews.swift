// PlayerViews.swift — The player window's views: video surface, control bar, failure card, drop target.
// (Split out of main.swift; see MAP.md.)

import Cocoa
import AVFoundation

// ============================================================================
// MARK: - Player window views
// ============================================================================
// Hosts an AVPlayerLayer as its backing layer. No Auto Layout inside, so the window can shrink freely.
final class PlayerVideoView: NSView {
    let playerLayer = AVPlayerLayer()
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true }
    required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer {
        playerLayer.videoGravity = .resizeAspect
        playerLayer.backgroundColor = NSColor.black.cgColor
        return playerLayer
    }
}

// Transparent layer over the video: drag anywhere moves the window, hover reveals the controls. A click that
// doesn't turn into a drag goes to `onClick`; the rest of a quick run of clicks goes to `onMultiClick` with its
// location and count (2 = double-click) — what either does depends on the zone (PlayerZone).
final class PlayerSurfaceView: NSView {
    var onMultiClick: ((NSPoint, Int) -> Void)?
    var onHover: ((Bool) -> Void)?
    var onPointer: ((NSPoint?) -> Void)?                  // where the pointer is (nil once it leaves) — the music window's caption
    var onClick: ((NSEvent, NSEvent) -> Void)?
    var onScroll: ((NSEvent) -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var onKey: ((NSEvent) -> Bool)?
    // 3.26: in the music window's full screen a drag resizes the picture instead of moving the window: (where it began, where
    // it is now, finished), in this view's coordinates.
    var dragIsResize: (() -> Bool)?
    var onResizeDrag: ((NSPoint, NSPoint, Bool) -> Void)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError() }
    override var mouseDownCanMoveWindow: Bool { false }   // we move it ourselves, and keep title-bar clicks here
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with e: NSEvent) { onHover?(true); onPointer?(convert(e.locationInWindow, from: nil)) }
    override func mouseMoved(with e: NSEvent) { onHover?(true); onPointer?(convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { onHover?(false); onPointer?(nil) }
    override func scrollWheel(with e: NSEvent) { onScroll?(e) }
    override func rightMouseDown(with e: NSEvent) { onRightClick?(e) }
    override func keyDown(with e: NSEvent) { if onKey?(e) != true { super.keyDown(with: e) } }
    override func mouseDown(with e: NSEvent) {
        guard let win = window else { return }
        if e.clickCount >= 2 { onMultiClick?(convert(e.locationInWindow, from: nil), e.clickCount); return }
        let startMouse = NSEvent.mouseLocation, startOrigin = win.frame.origin
        let resizing = dragIsResize?() == true, pressed = convert(e.locationInWindow, from: nil)
        var dragging = false
        var edges: EdgeDrag?                                // 3.27: stops at screen and window edges (WindowEdges)
        while let next = win.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                if !dragging { onClick?(e, next) } else if resizing { onResizeDrag?(pressed, convert(next.locationInWindow, from: nil), true) }
                return
            }
            let now = NSEvent.mouseLocation
            let dx = now.x - startMouse.x, dy = now.y - startMouse.y
            if !dragging && hypot(dx, dy) < 3 { continue }
            dragging = true
            if resizing { onResizeDrag?(pressed, convert(next.locationInWindow, from: nil), false) }
            else {
                if edges == nil {
                    edges = EdgeDrag(size: win.frame.size, origin: startOrigin, time: e.timestamp,
                                     screens: EdgeTargets.screens(), windows: EdgeTargets.windows(besides: win))
                }
                win.setFrameOrigin(edges!.move(to: NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy), time: next.timestamp))
            }
        }
    }
}

// What a dragged window's edges stop at (WindowEdges), read once when the drag begins: every screen, whole and clear of the
// menu bar and Dock, and every ordinary window on screen, any app's, except this one and what moves with it (its Up Next
// list). Window bounds need no Screen Recording permission (only names and pictures do), so this never asks for anything.
enum EdgeTargets {
    static func screens() -> [CGRect] { NSScreen.screens.flatMap { [$0.frame, $0.visibleFrame] } }
    static func windows(besides win: NSWindow) -> [CGRect] {
        var skip: Set<Int> = [win.windowNumber]
        (win.childWindows ?? []).forEach { skip.insert($0.windowNumber) }
        if let parent = win.parent { skip.insert(parent.windowNumber) }
        guard let top = NSScreen.screens.first?.frame.maxY,      // CG window bounds are top-down from the main screen
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? Int, !skip.contains(number),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: bounds as CFDictionary), r.width >= 40, r.height >= 40 else { return nil }
            return CGRect(x: r.minX, y: top - r.maxY, width: r.width, height: r.height)
        }
    }
}

// A button that can't be clicked while faded out.
final class FadingButton: NSButton {
    override func hitTest(_ point: NSPoint) -> NSView? { alphaValue < 0.05 ? nil : super.hitTest(point) }
}

// The playback bar: ⟲10 · play/pause · ⟳10 · scrubber · time · volume. Parts drop out as the window narrows (the skip
// buttons first, then the time, then the volume). The volume is the speaker icon — its glyph shows the level, a click
// mutes — and hovering it pops a short vertical slider up above it (3.26: it needs no room in the bar, so it is there at any
// window size); it goes shortly after the pointer leaves. Press-and-drag up or down on the speaker sets the volume too, from
// where it already is (VolumeGesture), and a drag on the slider is relative as well. Both sliders are ThinSliders.
final class PlayerControlBar: NSView {
    var onPlayPause: (() -> Void)?
    var onSkip: ((Double) -> Void)?
    var onMute: (() -> Void)?
    var onSeek: ((Double) -> Void)?
    var onVolume: ((Double) -> Void)?
    // Dragging the scrubber or the volume: the bar stays up, and refreshes leave that slider where the finger is.
    var isScrubbing: Bool { scrubber.isTracking || volumeSlider.isTracking || muteButton.isDragging || volumeOpen }
    private(set) var volumeOpen = false                // the volume pop-up is up
    var showsVolume = true { didSet { if !showsVolume { collapseVolume() }; layoutParts() } }   // 3.29: no speaker on a mirror
    private let backButton = NSButton(title: "", image: NSImage(), target: nil, action: nil)
    private let playButton = NSButton(title: "", image: NSImage(), target: nil, action: nil)
    private let forwardButton = NSButton(title: "", image: NSImage(), target: nil, action: nil)
    private let muteButton = DragButton(title: "", image: NSImage(), target: nil, action: nil)
    private var volumeGesture: VolumeGesture?        // a drag that began on the speaker
    private let scrubber = ThinSlider()
    private let volumeSlider = ThinSlider()
    // 3.26: the slider lives in a panel above the speaker (a sibling of this bar in its parent, so not clipped to the bar): it
    // pops up while the pointer is on the speaker or the panel, in a window of any size.
    private lazy var volumePopup = VolumePopupView(slider: volumeSlider)
    private let timeLabel = NSTextField(labelWithString: "")
    private var isLiveStream = false
    private var longClock = false                    // an hour or more: "1:02:03 / 1:23:45" needs a wider label
    private var closeVolumeWork: DispatchWorkItem?
    private static let symbolConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: .bold)
    private static let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium)

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.5).cgColor
        layer?.cornerRadius = 5
        for (b, a) in [(backButton, #selector(backTapped)), (playButton, #selector(playTapped)),
                       (forwardButton, #selector(forwardTapped)), (muteButton, #selector(muteTapped))] {
            b.isBordered = false; b.imageScaling = .scaleProportionallyDown
            b.contentTintColor = NSColor.white.withAlphaComponent(0.9)
            b.target = self; b.action = a
            addSubview(b)
        }
        backButton.image = sym("gobackward.10").withSymbolConfiguration(Self.symbolConfig); backButton.toolTip = "Back 10 seconds"
        forwardButton.image = sym("goforward.10").withSymbolConfiguration(Self.symbolConfig); forwardButton.toolTip = "Forward 10 seconds"
        muteButton.toolTip = "Volume — click to mute, drag to change"
        muteButton.dragAxis = .vertical                 // up is louder, like the slider above it
        muteButton.onDragStart = { [weak self] in self?.beginVolumeDrag() }
        muteButton.onDrag = { [weak self] dx, finished in self?.dragVolume(by: dx, finished: finished) }
        scrubber.onChange = { [weak self] value, _ in self?.onSeek?(value) }
        scrubber.setAccessibilityLabel("Position")
        addSubview(scrubber)
        volumeSlider.onChange = { [weak self] value, finished in
            self?.onVolume?(value)
            if finished { self?.scheduleVolumeClose() }
        }
        volumeSlider.setAccessibilityLabel("Volume")
        timeLabel.font = Self.timeFont
        timeLabel.textColor = NSColor.white.withAlphaComponent(0.8)
        timeLabel.alignment = .right
        addSubview(timeLabel)
        setIcons(playing: false, volume: volumeSymbol(1))
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
        layoutParts()
        _ = volumePopup                                 // sets the slider up (vertical, relative) even before the bar has a parent
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { alphaValue < 0.05 ? nil : super.hitTest(point) }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); layoutParts() }
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if let parent = superview, volumePopup.superview !== parent { parent.addSubview(volumePopup, positioned: .above, relativeTo: self) }
    }

    // MARK: volume pop-up
    override func mouseEntered(with e: NSEvent) { pointerMoved(at: convert(e.locationInWindow, from: nil)) }
    override func mouseMoved(with e: NSEvent) { pointerMoved(at: convert(e.locationInWindow, from: nil)) }
    override func mouseExited(with e: NSEvent) { pointerMoved(at: nil) }
    // The speaker, and — once the panel is up — the panel (in this bar's coordinates; the panel is in the parent's).
    private var volumeZone: NSRect {
        let panel = volumeOpen ? superview.map { convert(volumePopup.frame, from: $0) } : nil
        return VolumeHover.zone(icon: muteButton.frame, slider: panel)
    }
    // `point` may lie outside the bar (over the panel), where its own tracking area stops; the close check below reads the real
    // pointer position anyway, so moving up onto the panel keeps it.
    func pointerMoved(at point: NSPoint?) {
        if let p = point, alphaValue >= 0.05, !muteButton.isHidden, volumeZone.contains(p) {
            closeVolumeWork?.cancel(); closeVolumeWork = nil
            if !volumeOpen { volumeOpen = true; showPopup(true, animated: true) }
        } else if volumeOpen {
            scheduleVolumeClose()
        }
    }
    private func showPopup(_ visible: Bool, animated: Bool) {
        if visible, let parent = superview {
            volumePopup.frame = VolumePopup.frame(above: convert(muteButton.frame, to: parent), in: parent.bounds.size)
        }
        let alpha: CGFloat = visible ? 1 : 0
        if animated { NSAnimationContext.runAnimationGroup { ctx in ctx.duration = 0.15; volumePopup.animator().alphaValue = alpha } }
        else { volumePopup.alphaValue = alpha }
    }
    // The panel goes at once (the bar is going, or the video is).
    func collapseVolume() {
        closeVolumeWork?.cancel(); closeVolumeWork = nil
        guard volumeOpen else { return }
        volumeOpen = false
        showPopup(false, animated: false)
    }
    // A press-and-drag on the speaker: the level moves from where it is by how far the pointer travels up or down, whether or not
    // the pointer is on the slider; a click (no movement) still mutes.
    private func beginVolumeDrag() {
        let slider = max(0, volumeSlider.bounds.height - 2 * ThinSlider.knobRadius)
        volumeGesture = VolumeGesture(start: volumeSlider.value, span: max(slider, VolumeGesture.minSpan))
    }
    private func dragVolume(by dx: CGFloat, finished: Bool) {
        guard let gesture = volumeGesture else { return }
        let level = gesture.level(afterMoving: dx)
        volumeSlider.value = level
        onVolume?(level)
        if finished { volumeGesture = nil; scheduleVolumeClose() }
    }
    private func scheduleVolumeClose() {
        guard closeVolumeWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.closeVolumeWork = nil
            // Still being dragged, or the pointer is still on the speaker or the panel (beyond this bar's own tracking area, so no
            // event will say when it leaves): look again shortly.
            if self.volumeSlider.isTracking || self.muteButton.isDragging { self.scheduleVolumeClose(); return }
            if let w = self.window, self.volumeZone.contains(self.convert(w.mouseLocationOutsideOfEventStream, from: nil)) {
                self.scheduleVolumeClose(); return
            }
            self.volumeOpen = false
            self.showPopup(false, animated: true)
        }
        closeVolumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func layoutParts() {
        let h = bounds.height, btn: CGFloat = 16, gap: CGFloat = 4, pad: CGFloat = 5, labelH: CGFloat = 12, y = (h - btn) / 2
        var frames: [(NSView, NSRect)] = []
        let skips = bounds.width >= 150
        backButton.isHidden = !skips; forwardButton.isHidden = !skips
        var x = pad
        for b in [backButton, playButton, forwardButton] where !b.isHidden {
            frames.append((b, NSRect(x: x, y: y, width: btn, height: btn))); x += btn + gap
        }
        var right = bounds.width - pad
        muteButton.isHidden = bounds.width < 46 || !showsVolume   // ⏯ and the speaker are the last to go (the slider pops up, so it needs no room)
        if !muteButton.isHidden { frames.append((muteButton, NSRect(x: right - btn, y: y, width: btn, height: btn))); right -= btn + gap }
        let left = x + 2
        if isLiveStream {
            scrubber.isHidden = true
            timeLabel.isHidden = false; timeLabel.alignment = .left; timeLabel.stringValue = "LIVE"
            frames.append((timeLabel, NSRect(x: left, y: (h - labelH) / 2, width: max(0, right - left), height: labelH)))
        } else {
            scrubber.isHidden = false; timeLabel.alignment = .right
            timeLabel.isHidden = bounds.width < 210
            if !timeLabel.isHidden {
                let w = Self.clockWidth(long: longClock)
                frames.append((timeLabel, NSRect(x: right - w, y: (h - labelH) / 2, width: w, height: labelH))); right -= w + gap
            }
            frames.append((scrubber, NSRect(x: left, y: 0, width: max(0, right - left), height: h)))
        }
        for (v, f) in frames { v.frame = f }
    }
    private static func clockWidth(long: Bool) -> CGFloat {
        let sample = long ? "0:00:00 / 0:00:00" : "00:00 / 00:00"
        return ceil((sample as NSString).size(withAttributes: [.font: timeFont]).width) + 4
    }
    private var iconState = (playing: false, volume: "")
    private func setIcons(playing: Bool, volume: String) {
        if playing != iconState.playing || iconState.volume.isEmpty {
            playButton.image = sym(playing ? "pause.fill" : "play.fill").withSymbolConfiguration(Self.symbolConfig)
        }
        if volume != iconState.volume { muteButton.image = sym(volume).withSymbolConfiguration(Self.symbolConfig) }
        iconState = (playing, volume)
    }
    func update(playing: Bool, muted: Bool, volume: Double, current: Double, duration: Double?) {
        setIcons(playing: playing, volume: volumeSymbol(volume, muted: muted))
        if !volumeSlider.isTracking && !muteButton.isDragging { volumeSlider.value = muted ? 0 : volume }
        let live = duration == nil, long = (duration ?? 0) >= 3600
        if live != isLiveStream || long != longClock { isLiveStream = live; longClock = long; layoutParts() }
        guard let d = duration, current.isFinite else { return }
        if !scrubber.isTracking { scrubber.value = min(1, max(0, current / d)) }
        timeLabel.stringValue = "\(Self.clock(current)) / \(Self.clock(d))"
    }
    private static func clock(_ s: Double) -> String {
        let t = Int(max(0, s)), hrs = t / 3600, m = (t % 3600) / 60, sec = t % 60
        return hrs > 0 ? String(format: "%d:%02d:%02d", hrs, m, sec) : String(format: "%d:%02d", m, sec)
    }
    @objc private func playTapped() { onPlayPause?() }
    @objc private func backTapped() { onSkip?(-10) }
    @objc private func forwardTapped() { onSkip?(10) }
    @objc private func muteTapped() { onMute?() }
}

// Shown in a player window when a YouTube video can't be played natively: what went wrong (yt-dlp's reason, tidied by
// PlaybackFailure) and Try Again · Open in Browser · Copy Details — inside Watch's own window, never YouTube's web
// player. Frame layout only (no Auto Layout floor on how small the window can get); parts drop out as it shrinks, and
// clicks away from the buttons fall through to the window (drag, menu).
final class PlayerFailureView: NSView {
    var onRetry: (() -> Void)?
    var onOpen: (() -> Void)?
    var onSignIn: (() -> Void)?
    private let icon = NSImageView(image: sym("exclamationmark.triangle"))
    private let title = NSTextField(labelWithString: "Couldn't play this video in Watch")
    private let reason = NSTextField(wrappingLabelWithString: "")
    private let signIn = NSButton(title: "Sign In…", target: nil, action: nil)
    private let retry = NSButton(title: "Try Again", target: nil, action: nil)
    private let open = NSButton(title: "Open in Browser", target: nil, action: nil)
    private let copy = NSButton(title: "Copy Details", target: nil, action: nil)
    private var details = ""
    private var wantsSignIn = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        icon.symbolConfiguration = .init(pointSize: 20, weight: .regular); icon.contentTintColor = NSColor.white.withAlphaComponent(0.5)
        title.font = .systemFont(ofSize: 13, weight: .semibold); title.textColor = NSColor.white.withAlphaComponent(0.9)
        reason.font = .systemFont(ofSize: 11); reason.textColor = NSColor.white.withAlphaComponent(0.6); reason.maximumNumberOfLines = 3
        for label in [title, reason] { label.alignment = .center; label.lineBreakMode = .byTruncatingTail }
        for (b, a) in [(signIn, #selector(signInTapped)), (retry, #selector(retryTapped)), (open, #selector(openTapped)), (copy, #selector(copyTapped))] {
            b.bezelStyle = .rounded; b.controlSize = .small; b.font = .systemFont(ofSize: 11)
            b.target = self; b.action = a
        }
        signIn.toolTip = "Connect your YouTube account (Preferences) so Watch can play this signed in"
        for v in [icon, title, reason, signIn, retry, open, copy] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError() }
    override func setFrameSize(_ newSize: NSSize) { super.setFrameSize(newSize); layoutParts() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, let hit = super.hitTest(point) else { return nil }
        return hit is NSButton ? hit : nil
    }
    // `offerSignIn`: YouTube wants a signed-in viewer and no account is connected — Sign In… leads the row.
    func show(reason text: String, details: String, offerSignIn: Bool = false) {
        reason.stringValue = text; reason.toolTip = text
        self.details = details
        wantsSignIn = offerSignIn
        retry.keyEquivalent = offerSignIn ? "" : "\r"; signIn.keyEquivalent = offerSignIn ? "\r" : ""
        copy.title = "Copy Details"
        isHidden = false
        layoutParts()
    }

    private func layoutParts() {
        let w = bounds.width, h = bounds.height, width = max(0, min(w - 32, 380))
        let all = [signIn, retry, open, copy]
        for b in all { b.isHidden = false; b.sizeToFit() }
        signIn.isHidden = !wantsSignIn
        func rowWidth() -> CGFloat {
            let shown = all.filter { !$0.isHidden }
            return shown.reduce(0) { $0 + $1.frame.width } + 8 * CGFloat(max(0, shown.count - 1))
        }
        for b in [copy, open, retry] where rowWidth() > width { b.isHidden = true }   // the least needed go first
        let showReason = h >= 150, showIcon = h >= 200
        reason.isHidden = !showReason; icon.isHidden = !showIcon
        reason.preferredMaxLayoutWidth = width
        let reasonHeight = showReason ? min(ceil(reason.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? 14), 44) : 0
        let total = (showIcon ? 30 : 0) + 18 + (showReason ? 6 + reasonHeight : 0) + 12 + 22
        var y = ((h + total) / 2).rounded()
        let x = ((w - width) / 2).rounded()
        if showIcon { y -= 22; icon.frame = NSRect(x: (w - 22) / 2, y: y, width: 22, height: 22); y -= 8 }
        y -= 18; title.frame = NSRect(x: x, y: y, width: width, height: 18)
        if showReason { y -= 6 + reasonHeight; reason.frame = NSRect(x: x, y: y, width: width, height: reasonHeight) }
        y -= 12 + 22
        let buttons = all.filter { !$0.isHidden }
        var bx = ((w - rowWidth()) / 2).rounded()
        for b in buttons { b.frame = NSRect(x: bx, y: y, width: b.frame.width, height: 22); bx += b.frame.width + 8 }
    }
    @objc private func signInTapped() { onSignIn?() }
    @objc private func retryTapped() { onRetry?() }
    @objc private func openTapped() { onOpen?() }
    @objc private func copyTapped() {
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(details, forType: .string)
        copy.title = "Copied"
    }
}

// ============================================================================
// MARK: - PlayerDropView — a player window's content view; accepts dropped links/files to
// REPLACE what that window is playing. The views above it don't register drag types, so the
// drop falls through to here.
// ============================================================================
final class PlayerDropView: NSView {
    var onDrop: ((String) -> Void)?
    override init(frame: NSRect) { super.init(frame: frame); registerForDraggedTypes([.fileURL, .URL, .string]) }
    required init?(coder: NSCoder) { fatalError() }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], let u = urls.first {
            onDrop?(u.isFileURL ? u.path : u.absoluteString); return true
        }
        if let s = pb.string(forType: .string), !s.isEmpty { onDrop?(s); return true }
        return false
    }
}
