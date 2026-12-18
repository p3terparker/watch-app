import Foundation
#if canImport(CoreGraphics)
import CoreGraphics   // CGRect members (see GOTCHAS); Linux Foundation has its own
#endif

// 3.29 — Mirror a Window: the pure parts (test.sh covers them). The live picture itself is ScreenCaptureKit
// (WindowMirror.swift); here are the decisions around it: where the video sits in the mirrored window (MotionRegionFinder),
// how the picture is laid out in a Watch window (MirrorLayout), whether the source window can still draw (MirrorVisibility),
// and which apps Apple's window picker offers (MirrorPick).
//
// Coordinates: a crop is a rectangle in the mirrored window's content, normalised to 0…1 with the origin at the TOP-LEFT
// (as the captured pixels are stored). AppKit frames (MirrorLayout's results) are bottom-left, in points.

// A small grey copy of one captured frame: `width × height` luma samples, rows top to bottom.
struct LumaFrame: Equatable {
    let width: Int
    let height: Int
    var pixels: [UInt8]
    init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(pixels.count == width * height, "LumaFrame size")
        self.width = width; self.height = height; self.pixels = pixels
    }
    // Sample grid for a content area of `pixels` pixels: `maxWidth` samples across at most, the same spacing down.
    static func grid(for pixels: CGSize, maxWidth: Int = MotionRegionFinder.sampleWidth) -> (width: Int, height: Int) {
        guard pixels.width >= 1, pixels.height >= 1 else { return (0, 0) }
        let w = max(1, min(maxWidth, Int(pixels.width)))
        let h = max(1, Int((pixels.height * CGFloat(w) / pixels.width).rounded()))
        return (w, h)
    }
}

// Where the video is in a mirrored window (a YouTube page, a VLC window with its toolbar…): the part of the picture that moves
// while the rest stays still. Frames go in a few times a second; changes add up per sample, so a scene that leaves parts of the
// picture still for a while still fills in as it goes on. The answer is the bounding box of the biggest moving area, trusted
// ("settled") only once it has held still for a while AND either has a usual video shape or was filled in one go by a cut —
// a talking head alone never crops the window to the head. A page that scrolls (everything moves) gives no answer.
struct MotionRegionFinder {
    static let sampleWidth = 320            // ≈ 4.5 pt per sample in a 1440 pt window
    static let changeThreshold = 14         // luma steps (of 255) that count as a change, above compression and cursor noise
    static let minArea = 0.04               // a region smaller than this share of the window is noise (a spinner, an ad)
    static let maxArea = 0.92               // bigger: the whole window moves (scrolling) — or the video already fills it
    static let settleSeconds = 1.5          // the box must hold this long
    static let settleTolerance = 0.02       // …within this share of the window on each edge
    static let cutFill = 0.6                // one frame-to-frame change that fills this much of the box is a cut
    static let shapes: [Double] = [16.0 / 9, 4.0 / 3, 21.0 / 9, 2.39, 1.85, 3.0 / 2, 1, 9.0 / 16, 3.0 / 4]
    static let shapeTolerance = 0.05

    private(set) var width = 0
    private(set) var height = 0
    private var previous: [UInt8] = []
    private var counts: [UInt16] = []
    private(set) var pairs = 0
    private var candidate: CGRect?
    private var candidateSince: Double = 0
    private var sawCut = false
    private(set) var settled: CGRect?

    // Start over (the source window changed size, or "Find the Video Again").
    mutating func reset() { self = MotionRegionFinder() }

    // One more frame, taken at `time` seconds. Returns the settled crop the first time it settles, else nil.
    @discardableResult
    mutating func add(_ frame: LumaFrame, at time: Double) -> CGRect? {
        guard settled == nil else { return nil }
        if frame.width != width || frame.height != height || previous.count != frame.pixels.count {
            self = MotionRegionFinder()
            width = frame.width; height = frame.height
            previous = frame.pixels; counts = Array(repeating: 0, count: frame.pixels.count)
            return nil
        }
        // What changed since the previous frame: added up per sample, and this pair's own changed box (for the cut test).
        var minX = width, minY = height, maxX = -1, maxY = -1, changed = 0
        var tally = counts
        let now = frame.pixels, before = previous, w = width, threshold = Self.changeThreshold
        for i in 0..<now.count where abs(Int(now[i]) - Int(before[i])) > threshold {
            if tally[i] < UInt16.max { tally[i] += 1 }
            changed += 1
            let x = i % w, y = i / w
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
        counts = tally
        previous = now
        guard changed > 0 else { return nil }          // nothing moved (paused): no new evidence
        pairs += 1
        guard let box = Self.biggestRegion(counts: counts, width: width, height: height, minCount: pairs >= 4 ? 2 : 1) else {
            candidate = nil; return nil
        }
        // A cut: this one change fills most of the box (the whole picture changed at once).
        if maxX >= minX {
            let pair = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
            let fill = Double(changed) / Double(box.width * box.height)
            if Self.close(pair, box, width: width, height: height, tolerance: 0.04), fill >= Self.cutFill { sawCut = true }
        }
        if let c = candidate, Self.close(c, box, width: width, height: height, tolerance: Self.settleTolerance) {
            let crop = Self.normalised(box, width: width, height: height)
            let area = Double(crop.width * crop.height)
            if time - candidateSince >= Self.settleSeconds, area >= Self.minArea, area <= Self.maxArea,
               sawCut || Self.isVideoShape(crop, aspect: Double(width) / Double(height)) {
                settled = Self.inset(crop, width: width, height: height)
                return settled
            }
            candidate = box                              // small drift: follow it without restarting the clock
        } else {
            candidate = box; candidateSince = time; sawCut = false
        }
        return nil
    }

    // The bounding box (in samples) of the biggest connected area of samples that changed at least `minCount` times, after
    // joining samples less than `join` apart (a still patch inside the video — a dark corner — doesn't split it).
    static func biggestRegion(counts: [UInt16], width: Int, height: Int, minCount: UInt16, join: Int = 2) -> CGRect? {
        guard width > 0, height > 0, counts.count == width * height else { return nil }
        // Dilate the moving samples by `join` (separable: rows, then columns).
        var rows = [Bool](repeating: false, count: counts.count)
        for y in 0..<height {
            var lastOn = -Int.max / 2
            for x in 0..<width { if counts[y * width + x] >= minCount { lastOn = x }; if x - lastOn <= join { rows[y * width + x] = true } }
            lastOn = Int.max / 2
            for x in stride(from: width - 1, through: 0, by: -1) {
                if counts[y * width + x] >= minCount { lastOn = x }; if lastOn - x <= join { rows[y * width + x] = true }
            }
        }
        var mask = [Bool](repeating: false, count: counts.count)
        for x in 0..<width {
            var lastOn = -Int.max / 2
            for y in 0..<height { if rows[y * width + x] { lastOn = y }; if y - lastOn <= join { mask[y * width + x] = true } }
            lastOn = Int.max / 2
            for y in stride(from: height - 1, through: 0, by: -1) { if rows[y * width + x] { lastOn = y }; if lastOn - y <= join { mask[y * width + x] = true } }
        }
        // Connected areas (4-neighbours), keeping the biggest by sample count; its box is drawn round the samples that really
        // moved (not the joined ones), so it neither grows past the video nor loses an edge that touches the window's.
        var seen = [Bool](repeating: false, count: counts.count)
        var best: (size: Int, box: (Int, Int, Int, Int))?
        var stack: [Int] = []
        for start in 0..<mask.count where mask[start] && !seen[start] {
            var size = 0, x0 = width, y0 = height, x1 = -1, y1 = -1
            stack.append(start); seen[start] = true
            while let i = stack.popLast() {
                let x = i % width, y = i / width
                if counts[i] >= minCount { size += 1; x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) }
                if x > 0, mask[i - 1], !seen[i - 1] { seen[i - 1] = true; stack.append(i - 1) }
                if x < width - 1, mask[i + 1], !seen[i + 1] { seen[i + 1] = true; stack.append(i + 1) }
                if y > 0, mask[i - width], !seen[i - width] { seen[i - width] = true; stack.append(i - width) }
                if y < height - 1, mask[i + width], !seen[i + width] { seen[i + width] = true; stack.append(i + width) }
            }
            if size > (best?.size ?? 0) { best = (size, (x0, y0, x1, y1)) }
        }
        guard let found = best else { return nil }
        let (x0, y0, x1, y1) = found.box
        return CGRect(x: x0, y: y0, width: x1 - x0 + 1, height: y1 - y0 + 1)
    }
    static func normalised(_ box: CGRect, width: Int, height: Int) -> CGRect {
        CGRect(x: box.minX / CGFloat(width), y: box.minY / CGFloat(height), width: box.width / CGFloat(width), height: box.height / CGFloat(height))
    }
    // One sample in on each side that doesn't touch the window's edge: the edge samples straddle the video's border, and a
    // sliver of the page beside the video shows far more than a sliver of the video lost.
    static func inset(_ crop: CGRect, width: Int, height: Int) -> CGRect {
        let dx = 1 / CGFloat(width), dy = 1 / CGFloat(height)
        var r = crop
        if r.minX > 0.0001 { r.origin.x += dx; r.size.width -= dx }
        if r.maxX < 0.9999 { r.size.width -= dx }
        if r.minY > 0.0001 { r.origin.y += dy; r.size.height -= dy }
        if r.maxY < 0.9999 { r.size.height -= dy }
        return r.width > 0 && r.height > 0 ? r : crop
    }
    static func close(_ a: CGRect, _ b: CGRect, width: Int, height: Int, tolerance: Double) -> Bool {
        let tx = CGFloat(tolerance) * CGFloat(width), ty = CGFloat(tolerance) * CGFloat(height)
        return abs(a.minX - b.minX) <= tx && abs(a.maxX - b.maxX) <= tx && abs(a.minY - b.minY) <= ty && abs(a.maxY - b.maxY) <= ty
    }
    // Whether a crop of a window whose content is `aspect` (width / height) wide has one of the usual video shapes.
    static func isVideoShape(_ crop: CGRect, aspect: Double) -> Bool {
        guard crop.height > 0 else { return false }
        let shape = Double(crop.width / crop.height) * aspect
        return shapes.contains { abs(shape / $0 - 1) <= shapeTolerance }
    }
}

// How the mirror is drawn and sized. All results are AppKit frames (bottom-left origin, points).
enum MirrorLayout {
    static let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
    static let minCrop: CGFloat = 0.05                  // a crop narrower or shorter than this share of the window is refused

    // The window's pixels from a frame's ScreenCaptureKit details (as OBS reads them): the content rectangle is in the output's
    // points, `contentScale` is how much the window was scaled to fit the output, `scaleFactor` the display's pixel density.
    static func windowPixels(contentRect: CGRect, contentScale: CGFloat, scaleFactor: CGFloat) -> CGSize {
        guard contentScale > 0, scaleFactor > 0 else { return .zero }
        return CGSize(width: (contentRect.width / contentScale * scaleFactor).rounded(), height: (contentRect.height / contentScale * scaleFactor).rounded())
    }
    // Where the window's content sits in a captured buffer of `buffer` pixels, normalised, top-left origin.
    static func contentRegion(contentRect: CGRect, scaleFactor: CGFloat, buffer: CGSize) -> CGRect {
        guard buffer.width > 0, buffer.height > 0, scaleFactor > 0, contentRect.width > 0, contentRect.height > 0 else { return whole }
        let r = CGRect(x: contentRect.minX * scaleFactor / buffer.width, y: contentRect.minY * scaleFactor / buffer.height,
                       width: contentRect.width * scaleFactor / buffer.width, height: contentRect.height * scaleFactor / buffer.height)
        return r.intersection(whole).isNull ? whole : r.intersection(whole)
    }
    // The output size to ask for: the window's own pixels, at most `maxSide` on the long side (keeping the shape), even numbers.
    static func outputSize(windowPixels p: CGSize, maxSide: CGFloat = 3840) -> CGSize {
        guard p.width >= 2, p.height >= 2 else { return CGSize(width: 2, height: 2) }
        let scale = min(1, maxSide / max(p.width, p.height))
        func even(_ v: CGFloat) -> CGFloat { max(2, (v * scale / 2).rounded() * 2) }
        return CGSize(width: even(p.width), height: even(p.height))
    }
    // A crop that can be used: inside the window, not too small. nil (show the whole window) otherwise.
    static func valid(_ crop: CGRect) -> CGRect? {
        let r = crop.standardized.intersection(whole)
        guard !r.isNull, r.width >= minCrop, r.height >= minCrop else { return nil }
        return r
    }
    // Width / height of `crop` of a window whose content is `content` pixels.
    static func aspect(of crop: CGRect, content: CGSize) -> CGFloat {
        guard content.width > 0, content.height > 0, crop.height > 0 else { return 16.0 / 9 }
        return (crop.width * content.width) / (crop.height * content.height)
    }
    // The largest rectangle of `aspect` centred in `bounds`.
    static func fit(aspect: CGFloat, in bounds: CGRect) -> CGRect {
        guard aspect > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        var w = bounds.width, h = w / aspect
        if h > bounds.height { h = bounds.height; w = h * aspect }
        return CGRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }
    // Frame for the whole captured buffer, so that `crop` of the window content (which is `region` of the buffer) fills as much
    // of `bounds` as its shape allows, centred. The layer showing the buffer gets this frame; the view clips the rest.
    static func bufferFrame(crop: CGRect, region: CGRect, buffer: CGSize, in bounds: CGRect) -> CGRect {
        let c = valid(crop) ?? whole
        let b = CGRect(x: region.minX + c.minX * region.width, y: region.minY + c.minY * region.height,
                       width: c.width * region.width, height: c.height * region.height)
        guard b.width > 0, b.height > 0, buffer.width > 0, buffer.height > 0 else { return bounds }
        let shown = fit(aspect: (b.width * buffer.width) / (b.height * buffer.height), in: bounds)
        let w = shown.width / b.width, h = shown.height / b.height
        let x = shown.minX - b.minX * w
        let topDown = (bounds.maxY - shown.maxY) - b.minY * h           // distance from the top of bounds to the buffer's top
        return CGRect(x: x, y: bounds.maxY - topDown - h, width: w, height: h)
    }
    // Where the window content (all of it) lands for a buffer frame from bufferFrame.
    static func contentFrame(bufferFrame f: CGRect, region: CGRect) -> CGRect {
        CGRect(x: f.minX + region.minX * f.width, y: f.maxY - (region.minY + region.height) * f.height,
               width: region.width * f.width, height: region.height * f.height)
    }
    // A rectangle drawn in the view over the shown content (`content`, from contentFrame) → a crop.
    static func crop(fromView r: CGRect, content: CGRect) -> CGRect? {
        guard content.width > 0, content.height > 0 else { return nil }
        let s = r.standardized
        return valid(CGRect(x: (s.minX - content.minX) / content.width, y: (content.maxY - s.maxY) / content.height,
                            width: s.width / content.width, height: s.height / content.height))
    }
    // …and back: where `crop` sits in the view over `content`.
    static func viewRect(for crop: CGRect, content: CGRect) -> CGRect {
        CGRect(x: content.minX + crop.minX * content.width, y: content.maxY - (crop.minY + crop.height) * content.height,
               width: crop.width * content.width, height: crop.height * content.height)
    }
    // The Watch window for a picture of `aspect`: the frame `current` keeps its top-left corner and its width — or its height
    // when the width would make it taller than `maxHeight` (a portrait video) — and stays inside `visible`.
    static func windowFrame(aspect: CGFloat, current: CGRect, visible: CGRect, minSize: CGSize = CGSize(width: 68, height: 38)) -> CGRect {
        guard aspect > 0 else { return current }
        let maxHeight = visible.height * 0.8
        var w = max(minSize.width, current.width), h = w / aspect
        if h > maxHeight { h = maxHeight; w = h * aspect }
        if w > visible.width { w = visible.width; h = w / aspect }
        if h < minSize.height { h = minSize.height; w = h * aspect }
        var f = CGRect(x: current.minX, y: current.maxY - h, width: w, height: h)
        f.origin.x = min(max(f.minX, visible.minX), visible.maxX - f.width)
        f.origin.y = min(max(f.minY, visible.minY), visible.maxY - f.height)
        return f
    }
}

// Whether the mirrored window can still draw its video. Browsers stop painting a video whose window is fully covered or on
// another Space (macOS tells them the window is "occluded"), and nothing draws in a minimised window — the mirror then shows
// black or a still picture. Window bounds come from CGWindowList (no permission needed for bounds).
enum MirrorVisibility: Equatable {
    case visible
    case covered            // other windows hide all of it
    case hidden             // minimised, on another Space, or closed

    // `target` and `above` (the windows in front of it) in the same coordinates. Sampled on a grid: covered when every
    // sample point of the window lies under some window in front.
    static func state(target: CGRect?, onScreen: Bool, above: [CGRect], samples: Int = 12) -> MirrorVisibility {
        guard let t = target, onScreen, t.width > 0, t.height > 0 else { return .hidden }
        let fronts = above.filter { $0.intersects(t) }
        guard !fronts.isEmpty else { return .visible }
        for i in 0..<samples {
            for j in 0..<samples {
                let p = CGPoint(x: t.minX + (CGFloat(i) + 0.5) / CGFloat(samples) * t.width,
                                y: t.minY + (CGFloat(j) + 0.5) / CGFloat(samples) * t.height)
                if !fronts.contains(where: { $0.contains(p) }) { return .visible }
            }
        }
        return .covered
    }
    // What the mirror says about it, or nil when all is well.
    func hint(app: String) -> String? {
        switch self {
        case .visible: return nil
        case .covered: return "\(app)’s window is covered, so it may stop drawing. Leave a little of it showing."
        case .hidden:  return "\(app)’s window is minimised or on another desktop, so it isn’t drawing."
        }
    }
}

// Apple's window picker (SCContentSharingPicker) offers every app's windows; "Show Live Picture" for what Now Playing names
// offers only that app's, by leaving every other running app out. Watch's own windows are never offered.
enum MirrorPick {
    static func excludedBundleIDs(running: [String], only app: String?, own: Set<String>) -> [String] {
        var out = own
        if let app = app { running.forEach { if $0 != app { out.insert($0) } } }
        return out.sorted()
    }
    // Apps whose Now Playing report is music, not a picture: no "Show Live Picture" for them.
    static let audioOnly: Set<String> = ["com.apple.Music", "com.spotify.client", "com.apple.podcasts", "com.apple.iBooksX"]
    static func offersLivePicture(app: String, own: Set<String>) -> Bool { !audioOnly.contains(app) && !own.contains(app) }
}

// What a click on the mirror can do to the app playing in it: through Now Playing, and only while that app is the one macOS
// calls now playing (otherwise the command would land on some other app). Seeking needs the app to report a position.
struct MirrorRemoteState: Equatable {
    var controllable: Bool
    var playing: Bool
    var position: Double?
    var duration: Double?
    static let unavailable = MirrorRemoteState(controllable: false, playing: false, position: nil, duration: nil)

    // The click's command: pause while it plays, play otherwise.
    var toggleCommand: NowPlayingRequest { .command(playing ? .pause : .play) }
    // A skip of `seconds` from where it is, kept inside the video; nil when the app gives no position.
    func skipTarget(_ seconds: Double) -> Double? {
        guard controllable, let p = position else { return nil }
        var t = max(0, p + seconds)
        if let d = duration, d > 0 { t = min(t, d) }
        return t
    }
}
