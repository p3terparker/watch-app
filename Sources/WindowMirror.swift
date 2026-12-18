import AppKit
import ScreenCaptureKit
import CoreMedia
import CoreVideo

// 3.29 — Mirror a Window: another app's window (a YouTube tab in Safari, VLC, QuickTime, any site), live, in a Watch player
// window. The way screen-sharing and window-in-picture apps do it: ScreenCaptureKit streams that one window's pixels, frame by
// frame. Which window is chosen in Apple's own window picker (SCContentSharingPicker, macOS 14+), opened only by the user's
// click — Watch never lists or captures anything else, and the picker grants access to just that window. The sound stays with
// the app that plays it. Pure parts (finding the video in the window, layout, visibility, picker exclusions) are in
// MirrorSupport.swift; the player window side is in PlayerWindowController (main.swift, "MARK: mirror").

// The window being mirrored: its app and title, when macOS says (15.2+ names the picked window; earlier, only the app we asked for).
struct MirrorSource {
    var bundleID: String?
    var appName: String
    var windowID: CGWindowID?
    var title: String?
}

// What PlayerWindowController holds while it mirrors (MirrorController below, which needs macOS 14, behind a plain protocol so the
// player builds for macOS 13).
protocol MirrorSession: AnyObject {
    var picture: NSView { get }             // the live picture — under the click surface
    var overlay: NSView { get }             // hints, the "window closed" card, the crop editor — over it
    var source: MirrorSource { get }
    var aspect: CGFloat { get }             // width / height of what is shown
    var isCropped: Bool { get }
    var isEditingCrop: Bool { get }
    var onAspectChange: ((CGFloat) -> Void)? { get set }
    var onCropFound: (() -> Void)? { get set }
    var onSourceChange: (() -> Void)? { get set }
    var onUserStopped: (() -> Void)? { get set }
    func start()
    func stop()
    func findVideoAgain()
    func showWholeWindow()
    func editCrop()
    func chooseAnotherWindow()
}

// Apple's window picker. One shared instance; Watch keeps it active only while picking or mirroring, so Watch shows in the
// system's screen-sharing menu (the menu-bar video icon) exactly while it captures something.
@available(macOS 14.0, *)
final class MirrorPicker: NSObject, SCContentSharingPickerObserver {
    static let shared = MirrorPicker()
    private var pending: ((SCContentFilter) -> Void)?
    private var streams: [ObjectIdentifier: (SCContentFilter) -> Void] = [:]
    private var observing = false
    static let ownBundleIDs: Set<String> = [Bundle.main.bundleIdentifier ?? "com.jacob.watch", "com.jacob.watch"]

    // The picker, for one window. `only`: offer just that app's windows (Show Live Picture for what Now Playing names).
    // `stream`: pick a different window for a running mirror. `picked` runs on the main thread.
    func present(only app: String?, for stream: SCStream? = nil, picked: @escaping (SCContentFilter) -> Void) {
        let picker = SCContentSharingPicker.shared
        if !observing { picker.add(self); observing = true }
        var config = SCContentSharingPickerConfiguration()
        config.allowedPickerModes = [.singleWindow]
        config.allowsChangingSelectedContent = true
        let running = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier }
        config.excludedBundleIDs = MirrorPick.excludedBundleIDs(running: running, only: app, own: Self.ownBundleIDs)
        if let s = stream {
            streams[ObjectIdentifier(s)] = picked
            picker.setConfiguration(config, for: s)
        } else {
            pending = picked
            picker.defaultConfiguration = config
        }
        picker.isActive = true
        NSApp.activate(ignoringOtherApps: true)
        if let s = stream { picker.present(for: s, using: .window) } else { picker.present(using: .window) }
    }
    // A running mirror: later picks for it (its menu, or the system's screen-sharing menu) arrive here.
    func register(_ stream: SCStream, changed: @escaping (SCContentFilter) -> Void) {
        streams[ObjectIdentifier(stream)] = changed
        SCContentSharingPicker.shared.isActive = true
    }
    func unregister(_ stream: SCStream) {
        streams[ObjectIdentifier(stream)] = nil
        if streams.isEmpty && pending == nil { SCContentSharingPicker.shared.isActive = false }
    }

    func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        DispatchQueue.main.async {
            if let s = stream, let changed = self.streams[ObjectIdentifier(s)] { changed(filter); return }
            let done = self.pending
            self.pending = nil
            done?(filter)
        }
    }
    func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        DispatchQueue.main.async {
            if stream == nil { self.pending = nil }
            if self.streams.isEmpty && self.pending == nil { SCContentSharingPicker.shared.isActive = false }
        }
    }
    func contentSharingPickerStartDidFailWithError(_ error: Error) {
        DispatchQueue.main.async {
            self.pending = nil
            if self.streams.isEmpty { SCContentSharingPicker.shared.isActive = false }
            PlaybackLog.shared.append("Mirror a Window: the window picker didn't open — \(error.localizedDescription)")
        }
    }

    // What macOS says about the picked window (15.2+), else the app we asked for.
    static func source(of filter: SCContentFilter, fallbackApp: String?) -> MirrorSource {
        if #available(macOS 15.2, *), let w = filter.includedWindows.first {
            let app = w.owningApplication
            let id = app?.bundleIdentifier ?? fallbackApp
            let name = app.map { $0.applicationName }.flatMap { $0.isEmpty ? nil : $0 } ?? id.map { ArtworkActions.appName($0) } ?? "the app"
            return MirrorSource(bundleID: id, appName: name, windowID: w.windowID, title: w.title.flatMap { $0.isEmpty ? nil : $0 })
        }
        return MirrorSource(bundleID: fallbackApp, appName: fallbackApp.map { ArtworkActions.appName($0) } ?? "the app", windowID: nil, title: nil)
    }
}

// One live mirror: the stream, its picture, finding the video in the window, and the hints.
@available(macOS 14.0, *)
final class MirrorController: NSObject, MirrorSession, SCStreamDelegate, SCStreamOutput {
    let picture: NSView
    let overlay: NSView
    private let pictureView: MirrorPictureView
    private let overlayView: MirrorOverlayView
    private(set) var source: MirrorSource
    var onAspectChange: ((CGFloat) -> Void)?
    var onCropFound: (() -> Void)?
    var onSourceChange: (() -> Void)?
    var onUserStopped: (() -> Void)?

    private var filter: SCContentFilter
    private var stream: SCStream?
    private let captureQueue = DispatchQueue(label: "watch.mirror.capture", qos: .userInteractive)
    // Main thread.
    private var crop: CGRect?
    private var cropIsManual = false
    private var contentPixels: CGSize
    private var lastAspect: CGFloat = 0
    private var visibilityTimer: Timer?
    private var notVisibleTicks = 0
    private var stopped = false
    // Capture queue only.
    private var configured = CGSize.zero
    private var finder = MotionRegionFinder()
    private var detecting = true
    private var lastSample: CFTimeInterval = 0
    private var reportedPixels = CGSize.zero
    private static let sampleInterval: CFTimeInterval = 0.2

    init(filter: SCContentFilter, fallbackApp: String?) {
        self.filter = filter
        source = MirrorPicker.source(of: filter, fallbackApp: fallbackApp)
        let scale = CGFloat(max(1, filter.pointPixelScale))
        contentPixels = CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
        let pv = MirrorPictureView(), ov = MirrorOverlayView()
        pictureView = pv; overlayView = ov
        picture = pv; overlay = ov
        super.init()
        overlayView.onAction = { [weak self] in self?.chooseAnotherWindow() }
    }

    var aspect: CGFloat { MirrorLayout.aspect(of: crop ?? MirrorLayout.whole, content: contentPixels) }
    var isCropped: Bool { crop != nil }
    var isEditingCrop: Bool { overlayView.isEditing }

    // MARK: the stream
    func start() {
        stopped = false
        let out = MirrorLayout.outputSize(windowPixels: contentPixels)
        let config = Self.configuration(size: out)
        captureQueue.sync { configured = out; finder.reset(); detecting = !cropIsManual; reportedPixels = .zero }
        let s = SCStream(filter: filter, configuration: config, delegate: self)
        do { try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue) }
        catch { ended("Watch couldn’t mirror this window (\(error.localizedDescription))."); return }
        stream = s
        MirrorPicker.shared.register(s) { [weak self] filter in self?.switchTo(filter) }
        s.startCapture { [weak self] error in
            guard let error = error else { return }
            DispatchQueue.main.async { self?.ended("Watch couldn’t mirror this window (\(error.localizedDescription)).") }
        }
        overlayView.showMessage(nil)
        lastAspect = aspect
        startVisibilityChecks()
    }
    func stop() {
        stopped = true
        visibilityTimer?.invalidate(); visibilityTimer = nil
        guard let s = stream else { return }
        stream = nil
        MirrorPicker.shared.unregister(s)
        s.stopCapture { _ in }
    }
    private static func configuration(size: CGSize) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = Int(size.width); c.height = Int(size.height)
        c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        c.queueDepth = 5
        c.showsCursor = false                       // the pointer over the original isn't part of the video
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.capturesAudio = false                     // the sound keeps coming from the app itself
        c.ignoreShadowsSingleWindow = true
        return c
    }
    // A different window, picked from the menu or the system's screen-sharing menu: same stream, new filter.
    private func switchTo(_ newFilter: SCContentFilter) {
        filter = newFilter
        source = MirrorPicker.source(of: newFilter, fallbackApp: source.bundleID)
        let scale = CGFloat(max(1, newFilter.pointPixelScale))
        contentPixels = CGSize(width: newFilter.contentRect.width * scale, height: newFilter.contentRect.height * scale)
        crop = nil; cropIsManual = false
        pictureView.crop = nil
        overlayView.showHint(nil); overlayView.showMessage(nil)
        stream?.updateContentFilter(newFilter) { _ in }
        restartDetection()
        onSourceChange?()
        reportAspect(force: true)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { [weak self] in
            guard let self = self, stream === self.stream else { return }
            if let e = error as? SCStreamError, e.code == .userStopped {    // Stop in the system's screen-sharing menu
                self.stop(); self.onUserStopped?(); return
            }
            self.ended("\(self.source.appName)’s window closed.")
        }
    }
    private func ended(_ text: String) {
        stop()
        overlayView.showHint(nil)
        overlayView.showMessage(text, button: "Choose a Window…")
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = attachments[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let buffer = CGSize(width: CVPixelBufferGetWidth(pixels), height: CVPixelBufferGetHeight(pixels))
        var region = MirrorLayout.whole
        if let dict = attachments[.contentRect], let rect = CGRect(dictionaryRepresentation: dict as! CFDictionary),
           let contentScale = attachments[.contentScale] as? CGFloat, let scaleFactor = attachments[.scaleFactor] as? CGFloat {
            region = MirrorLayout.contentRegion(contentRect: rect, scaleFactor: scaleFactor, buffer: buffer)
            let window = MirrorLayout.windowPixels(contentRect: rect, contentScale: contentScale, scaleFactor: scaleFactor)
            // The window was resized: ask for its new size (as OBS does), and look for the video again — the page moved.
            let wanted = MirrorLayout.outputSize(windowPixels: window)
            if window.width > 0, abs(wanted.width - configured.width) > 2 || abs(wanted.height - configured.height) > 2 {
                configured = wanted
                stream.updateConfiguration(Self.configuration(size: wanted)) { _ in }
            }
            if window.width > 0, abs(window.width - reportedPixels.width) > 2 || abs(window.height - reportedPixels.height) > 2 {
                let first = reportedPixels == .zero
                reportedPixels = window
                if !first { finder.reset() }
                DispatchQueue.main.async { [weak self] in self?.windowResized(to: window, first: first) }
            }
        }
        if detecting, CACurrentMediaTime() - lastSample >= Self.sampleInterval {
            lastSample = CACurrentMediaTime()
            if let luma = Self.luma(pixels, region: region), let found = finder.add(luma, at: lastSample) {
                detecting = false
                DispatchQueue.main.async { [weak self] in self?.found(found) }
            }
        }
        DispatchQueue.main.async { [weak self] in self?.pictureView.show(pixels, region: region, buffer: buffer) }
    }
    // A small grey copy of the window's part of the frame, for MotionRegionFinder.
    private static func luma(_ pb: CVPixelBuffer, region: CGRect) -> LumaFrame? {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_32BGRA, let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
        let bw = CVPixelBufferGetWidth(pb), bh = CVPixelBufferGetHeight(pb), rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let rx = Int(region.minX * CGFloat(bw)), ry = Int(region.minY * CGFloat(bh))
        let rw = min(bw - rx, Int(region.width * CGFloat(bw))), rh = min(bh - ry, Int(region.height * CGFloat(bh)))
        guard rw > 0, rh > 0 else { return nil }
        let (gw, gh) = LumaFrame.grid(for: CGSize(width: rw, height: rh))
        guard gw > 0, gh > 0 else { return nil }
        let p = base.assumingMemoryBound(to: UInt8.self)
        var out = [UInt8](repeating: 0, count: gw * gh)
        for gy in 0..<gh {
            let row = (ry + min(rh - 1, gy * rh / gh)) * rowBytes
            for gx in 0..<gw {
                let o = row + (rx + min(rw - 1, gx * rw / gw)) * 4
                out[gy * gw + gx] = UInt8((Int(p[o + 2]) * 77 + Int(p[o + 1]) * 150 + Int(p[o]) * 29) >> 8)
            }
        }
        return LumaFrame(width: gw, height: gh, pixels: out)
    }

    // MARK: the crop
    private func found(_ region: CGRect) {
        guard !stopped, !cropIsManual, let valid = MirrorLayout.valid(region) else { return }
        crop = valid
        pictureView.setCrop(valid, animated: true)
        reportAspect(force: false)
        onCropFound?()
    }
    private func windowResized(to pixels: CGSize, first: Bool) {
        let changed = abs(pixels.width - contentPixels.width) > 2 || abs(pixels.height - contentPixels.height) > 2
        contentPixels = pixels
        guard changed || first else { return }
        if !first && !cropIsManual && crop != nil {          // the video moved with the page: show it all until it's found again
            crop = nil
            pictureView.setCrop(nil, animated: true)
        }
        reportAspect(force: false)
    }
    private func restartDetection() {
        let manual = cropIsManual
        captureQueue.async { self.finder.reset(); self.detecting = !manual; self.lastSample = 0 }
    }
    private func reportAspect(force: Bool) {
        let a = aspect
        guard force || lastAspect == 0 || abs(a / lastAspect - 1) > 0.01 else { return }
        lastAspect = a
        onAspectChange?(a)
    }
    func findVideoAgain() {
        cropIsManual = false
        crop = nil
        pictureView.setCrop(nil, animated: true)
        reportAspect(force: false)
        restartDetection()
    }
    func showWholeWindow() {
        cropIsManual = true                     // a deliberate choice: don't crop again by itself
        crop = nil
        captureQueue.async { self.detecting = false }
        pictureView.setCrop(nil, animated: true)
        reportAspect(force: false)
    }
    // Adjust Crop…: the whole window shows, with the current crop drawn on it; drag a new one (or move it), then Done.
    func editCrop() {
        pictureView.setCrop(nil, animated: true)
        overlayView.beginEditing(crop: crop ?? MirrorLayout.whole, content: { [weak self] in self?.pictureView.contentFrame ?? .zero }) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .cancel: break
            case .whole: self.crop = nil; self.cropIsManual = true
            case .crop(let r): self.crop = MirrorLayout.valid(r); self.cropIsManual = true
            }
            if self.cropIsManual { self.captureQueue.async { self.detecting = false } }
            self.pictureView.setCrop(self.crop, animated: true)
            self.reportAspect(force: false)
        }
    }
    // The picker again: for this mirror's stream, or for a new one after the window closed.
    func chooseAnotherWindow() {
        if let s = stream {
            MirrorPicker.shared.present(only: nil, for: s) { [weak self] filter in self?.switchTo(filter) }
        } else {
            MirrorPicker.shared.present(only: nil) { [weak self] filter in
                guard let self = self else { return }
                self.filter = filter
                self.source = MirrorPicker.source(of: filter, fallbackApp: nil)
                let scale = CGFloat(max(1, filter.pointPixelScale))
                self.contentPixels = CGSize(width: filter.contentRect.width * scale, height: filter.contentRect.height * scale)
                self.crop = nil; self.cropIsManual = false
                self.pictureView.setCrop(nil, animated: false)
                self.start()
                self.onSourceChange?()
                self.reportAspect(force: true)
            }
        }
    }

    // MARK: can the window still draw? (browsers stop painting a covered video)
    private func startVisibilityChecks() {
        visibilityTimer?.invalidate()
        guard source.windowID != nil else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.checkVisibility() }
        RunLoop.main.add(t, forMode: .common)
        visibilityTimer = t
    }
    private func checkVisibility() {
        guard let id = source.windowID else { return }
        let state = Self.visibility(of: id)
        notVisibleTicks = state == .visible ? 0 : notVisibleTicks + 1
        overlayView.showHint(notVisibleTicks >= 2 ? state.hint(app: source.appName) : nil)
    }
    static func visibility(of id: CGWindowID) -> MirrorVisibility {
        func bounds(_ info: [String: Any]) -> CGRect? {
            (info[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0 as CFDictionary) }
        }
        guard let own = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first else { return .hidden }
        let onScreen = own[kCGWindowIsOnscreen as String] as? Bool ?? false
        let above = (CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], id) as? [[String: Any]] ?? []).compactMap { info -> CGRect? in
            let layer = info[kCGWindowLayer as String] as? Int ?? 0
            guard layer >= 0, layer < 24, (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.05 else { return nil }
            return bounds(info)
        }
        return MirrorVisibility.state(target: bounds(own), onScreen: onScreen, above: above)
    }
}

// The live picture: the captured frame in a layer, positioned so the crop fills the view (MirrorLayout.bufferFrame).
final class MirrorPictureView: NSView {
    private let frameLayer = CALayer()
    private var current: CVPixelBuffer?          // held until the next frame, so the capture pool doesn't reuse what's on screen
    private var region = MirrorLayout.whole
    private var buffer = CGSize.zero
    var crop: CGRect?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        frameLayer.contentsGravity = .resize
        frameLayer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(frameLayer)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() { super.layout(); place(animated: false) }

    func show(_ pixels: CVPixelBuffer, region: CGRect, buffer: CGSize) {
        guard let surface = CVPixelBufferGetIOSurface(pixels)?.takeUnretainedValue() else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        frameLayer.contents = surface
        current = pixels
        if region != self.region || buffer != self.buffer { self.region = region; self.buffer = buffer; place(animated: false) }
        CATransaction.commit()
    }
    func setCrop(_ crop: CGRect?, animated: Bool) { self.crop = crop; place(animated: animated) }
    // Where the window's whole content is in this view right now (the crop editor draws over it).
    var contentFrame: CGRect { MirrorLayout.contentFrame(bufferFrame: frameLayer.frame, region: region) }

    private func place(animated: Bool) {
        guard buffer.width > 0 else { return }
        let target = MirrorLayout.bufferFrame(crop: crop ?? MirrorLayout.whole, region: region, buffer: buffer, in: bounds)
        CATransaction.begin()
        if animated {
            CATransaction.setAnimationDuration(0.3)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
            let from = frameLayer.presentation()?.frame ?? frameLayer.frame
            frameLayer.frame = target
            for (key, a, b) in [("bounds", NSValue(rect: CGRect(origin: .zero, size: from.size)), NSValue(rect: CGRect(origin: .zero, size: target.size))),
                                ("position", NSValue(point: CGPoint(x: from.midX, y: from.midY)), NSValue(point: CGPoint(x: target.midX, y: target.midY)))] {
                let anim = CABasicAnimation(keyPath: key); anim.fromValue = a; anim.toValue = b
                frameLayer.add(anim, forKey: key)
            }
        } else {
            CATransaction.setDisableActions(true)
            frameLayer.frame = target
        }
        CATransaction.commit()
    }
}

// Over the click surface: a hint at the bottom (the window can't draw), a card when the window has gone, and the crop editor.
// Clicks pass through everything but the card's button and the editor.
final class MirrorOverlayView: NSView {
    enum CropResult { case cancel, whole, crop(CGRect) }
    var onAction: (() -> Void)?
    private let hint = NSTextField(labelWithString: "")
    private let card = NSView()
    private let cardLabel = NSTextField(wrappingLabelWithString: "")
    private let cardButton = NSButton(title: "", target: nil, action: nil)
    private var editor: MirrorCropEditor?
    var isEditing: Bool { editor != nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        appearance = NSAppearance(named: .darkAqua)
        hint.font = .systemFont(ofSize: 11); hint.textColor = NSColor.white.withAlphaComponent(0.9)
        hint.alignment = .center; hint.lineBreakMode = .byTruncatingTail; hint.maximumNumberOfLines = 2
        hint.wantsLayer = true; hint.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor; hint.layer?.cornerRadius = 8
        hint.isHidden = true
        addSubview(hint)
        card.wantsLayer = true; card.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.8).cgColor
        cardLabel.font = .systemFont(ofSize: 12); cardLabel.textColor = NSColor.white.withAlphaComponent(0.9); cardLabel.alignment = .center
        cardButton.bezelStyle = .rounded; cardButton.target = self; cardButton.action = #selector(actionTapped)
        card.addSubview(cardLabel); card.addSubview(cardButton)
        card.isHidden = true
        addSubview(card)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let e = editor { return e.hitTest(convert(point, from: superview)) ?? e }
        if !card.isHidden, let hit = super.hitTest(point), hit === cardButton { return hit }
        return nil
    }
    override func layout() { super.layout(); arrange() }
    private func arrange() {
        let b = bounds
        let w = min(b.width - 24, 360)
        let size = hint.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w - 16, height: 40)) ?? .zero
        let hw = min(w, ceil(size.width) + 16), hh = ceil(min(size.height, 32)) + 6
        hint.frame = NSRect(x: b.midX - hw / 2, y: 34, width: hw, height: hh)
        card.frame = b
        cardLabel.frame = NSRect(x: 16, y: b.midY + 2, width: max(0, b.width - 32), height: 34)
        cardButton.sizeToFit()
        cardButton.frame.origin = NSPoint(x: b.midX - cardButton.frame.width / 2, y: b.midY - cardButton.frame.height - 6)
        editor?.frame = b
    }
    func showHint(_ text: String?) {
        hint.stringValue = text ?? ""
        let show = text != nil && bounds.height >= 90 && bounds.width >= 180
        guard show != !hint.isHidden || show else { return }
        hint.isHidden = !show
        arrange()
    }
    func showMessage(_ text: String?, button: String = "") {
        card.isHidden = text == nil
        cardLabel.stringValue = text ?? ""
        cardButton.title = button
        cardButton.isHidden = button.isEmpty || bounds.height < 80
        arrange()
    }
    @objc private func actionTapped() { onAction?() }

    func beginEditing(crop: CGRect, content: @escaping () -> CGRect, done: @escaping (CropResult) -> Void) {
        editor?.removeFromSuperview()
        let e = MirrorCropEditor(crop: crop, content: content)
        e.frame = bounds; e.autoresizingMask = [.width, .height]
        e.onDone = { [weak self] result in
            self?.editor?.removeFromSuperview(); self?.editor = nil
            done(result)
        }
        addSubview(e)
        editor = e
        window?.makeFirstResponder(e)
    }
}

// Adjust Crop: the whole window is shown; the crop is a bright rectangle over a dimmed rest. Drag inside it to move it, anywhere
// else to draw a new one. Done (Return) · Whole Window · Cancel (Esc).
final class MirrorCropEditor: NSView {
    var onDone: ((MirrorOverlayView.CropResult) -> Void)?
    private var crop: CGRect                         // normalised, top-left origin
    private let content: () -> CGRect
    private let bar = NSStackView()

    init(crop: CGRect, content: @escaping () -> CGRect) {
        self.crop = crop; self.content = content
        super.init(frame: .zero)
        let buttons: [(String, Selector)] = [("Cancel", #selector(cancel)), ("Whole Window", #selector(whole)), ("Done", #selector(done))]
        for (title, action) in buttons {
            let b = NSButton(title: title, target: self, action: action)
            b.bezelStyle = .rounded; b.controlSize = .small; b.font = .systemFont(ofSize: 11)
            if title == "Done" { b.keyEquivalent = "\r" }
            bar.addArrangedSubview(b)
        }
        bar.spacing = 6
        addSubview(bar)
    }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func layout() {
        super.layout()
        let size = bar.fittingSize
        bar.frame = NSRect(x: bounds.midX - size.width / 2, y: bounds.maxY - size.height - 8, width: size.width, height: size.height)
    }
    override func draw(_ dirtyRect: NSRect) {
        let c = content()
        let r = MirrorLayout.viewRect(for: crop, content: c)
        NSColor.black.withAlphaComponent(0.55).setFill()
        let dim = NSBezierPath(rect: bounds); dim.append(NSBezierPath(rect: r)); dim.windingRule = .evenOdd; dim.fill()
        NSColor.white.setStroke()
        let edge = NSBezierPath(rect: r.insetBy(dx: 0.5, dy: 0.5)); edge.lineWidth = 1.5; edge.stroke()
    }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 53: cancel()                 // Esc
        case 36, 76: done()               // Return, Enter
        default: super.keyDown(with: e)
        }
    }
    override func mouseDown(with e: NSEvent) {
        let c = content()
        let start = convert(e.locationInWindow, from: nil)
        let startRect = MirrorLayout.viewRect(for: crop, content: c)
        let moving = startRect.contains(start)
        while let next = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let p = convert(next.locationInWindow, from: nil)
            if moving {
                var r = startRect.offsetBy(dx: p.x - start.x, dy: p.y - start.y)
                r.origin.x = min(max(r.minX, c.minX), c.maxX - r.width)
                r.origin.y = min(max(r.minY, c.minY), c.maxY - r.height)
                if let new = MirrorLayout.crop(fromView: r, content: c) { crop = new }
            } else {
                let r = NSRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y)).intersection(c)
                if let new = MirrorLayout.crop(fromView: r, content: c) { crop = new }
            }
            needsDisplay = true
            if next.type == .leftMouseUp { break }
        }
    }
    @objc private func cancel() { onDone?(.cancel) }
    @objc private func whole() { onDone?(.whole) }
    @objc private func done() { onDone?(.crop(crop)) }
}
