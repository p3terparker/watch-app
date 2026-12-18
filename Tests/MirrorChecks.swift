import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// 3.29 — Mirror a Window: finding the video in a mirrored window, the layout, visibility and the picker's app list.
func checkMirror() {
    // A synthetic "page": 160×100 samples, still white, with a "video" at x 40..<120, y 20..<65 (80×45 = 16:9) whose content
    // changes every frame, plus a small blinking "ad" in a corner.
    let w = 160, h = 100
    let video = CGRect(x: 40, y: 20, width: 80, height: 45)
    func page(_ n: Int, video moving: Bool = true, ad: Bool = true, scroll: Int = 0, cut: Bool = false) -> LumaFrame {
        var px = [UInt8](repeating: 235, count: w * h)
        for y in 0..<h { for x in 0..<w {
            // the page has some still structure (text lines) that only moves when it scrolls
            if (y + scroll) % 9 == 0 && x % 7 != 0 { px[y * w + x] = 40 }
        } }
        for y in Int(video.minY)..<Int(video.maxY) { for x in Int(video.minX)..<Int(video.maxX) {
            // a moving gradient: every sample changes a lot between frames; a cut makes the whole picture jump at once
            let base = moving ? (x * 3 + y * 5 + n * 37) % 256 : (x * 3 + y * 5) % 256
            px[y * w + x] = UInt8(cut ? (base + 128) % 256 : base)
        } }
        if ad && n % 2 == 0 { for y in 85..<92 { for x in 4..<12 { px[y * w + x] = 0 } } }
        return LumaFrame(width: w, height: h, pixels: px)
    }

    var finder = MotionRegionFinder()
    var found: CGRect?
    for n in 0..<20 where found == nil { found = finder.add(page(n), at: Double(n) * 0.2) }
    let expected = MotionRegionFinder.inset(MotionRegionFinder.normalised(video, width: w, height: h), width: w, height: h)
    expect(found != nil, "the moving 16:9 area settles")
    if let f = found {
        expect(abs(f.minX - expected.minX) < 0.01 && abs(f.maxX - expected.maxX) < 0.01 && abs(f.minY - expected.minY) < 0.02
               && abs(f.maxY - expected.maxY) < 0.02, "the crop is the video, one sample in (\(f) vs \(expected))")
        expect(f.minX > 0.25 && f.maxX < 0.75, "the blinking ad and the page are left out (\(f))")
    }
    expect(finder.add(page(30), at: 30) == nil && finder.settled == found, "once settled it stays until reset")

    // Not before it has held still for settleSeconds.
    var early = MotionRegionFinder()
    var earlyFound: CGRect?
    for n in 0..<5 where earlyFound == nil { earlyFound = early.add(page(n), at: Double(n) * 0.2) }
    expect(earlyFound == nil, "no crop in the first second")

    // Paused: nothing moves, no crop (the whole window keeps showing).
    var paused = MotionRegionFinder()
    var pausedFound: CGRect?
    for n in 0..<30 where pausedFound == nil { pausedFound = paused.add(page(n, video: false, ad: false), at: Double(n) * 0.2) }
    expect(pausedFound == nil && paused.pairs == 0, "a paused video gives no crop")

    // Scrolling: the whole page moves — bigger than maxArea, no crop.
    var scrolling = MotionRegionFinder()
    var scrollFound: CGRect?
    for n in 0..<30 where scrollFound == nil { scrollFound = scrolling.add(page(n, scroll: n * 3), at: Double(n) * 0.2) }
    expect(scrollFound == nil, "a scrolling page gives no crop")

    // A size change starts over.
    var resized = MotionRegionFinder()
    _ = resized.add(page(0), at: 0); _ = resized.add(page(1), at: 0.2)
    _ = resized.add(LumaFrame(width: 10, height: 10, pixels: [UInt8](repeating: 0, count: 100)), at: 0.4)
    expect(resized.pairs == 0 && resized.width == 10, "a different frame size resets the finder")

    // An odd shape (a square-ish moving area, like a talking head) only settles after a cut fills it at once.
    let head = CGRect(x: 60, y: 30, width: 30, height: 34)
    func headPage(_ n: Int, cut: Bool) -> LumaFrame {
        var px = [UInt8](repeating: 235, count: w * h)
        for y in Int(head.minY)..<Int(head.maxY) { for x in Int(head.minX)..<Int(head.maxX) {
            let moving = cut || (x + y) % 3 == 0          // only part of the area changes, except on the cut
            px[y * w + x] = UInt8(moving ? (x * 7 + y * 3 + n * 51) % 256 : 128)
        } }
        return LumaFrame(width: w, height: h, pixels: px)
    }
    expect(!MotionRegionFinder.isVideoShape(MotionRegionFinder.normalised(head, width: w, height: h), aspect: Double(w) / Double(h)),
           "the test's head area isn't a video shape")
    var talking = MotionRegionFinder()
    var talkFound: CGRect?
    for n in 0..<20 where talkFound == nil { talkFound = talking.add(headPage(n, cut: false), at: Double(n) * 0.2) }
    expect(talkFound == nil, "an odd-shaped moving area alone doesn't crop")
    var withCut = MotionRegionFinder()
    var cutFound: CGRect?
    for n in 0..<20 where cutFound == nil { cutFound = withCut.add(headPage(n, cut: n == 3), at: Double(n) * 0.2) }
    expect(cutFound != nil, "the same area settles once a cut changed all of it")

    // Biggest region: two areas, the bigger wins; a gap of one still sample inside an area doesn't split it.
    var counts = [UInt16](repeating: 0, count: 20 * 10)
    for y in 1..<4 { for x in 1..<4 { counts[y * 20 + x] = 3 } }
    for y in 2..<9 { for x in 10..<19 where x != 14 { counts[y * 20 + x] = 3 } }
    let big = MotionRegionFinder.biggestRegion(counts: counts, width: 20, height: 10, minCount: 2)
    expect(big == CGRect(x: 10, y: 2, width: 9, height: 7), "the bigger area, joined across its still column (\(String(describing: big)))")
    expect(MotionRegionFinder.biggestRegion(counts: [UInt16](repeating: 0, count: 200), width: 20, height: 10, minCount: 1) == nil, "nothing moved")
    let edge = MotionRegionFinder.biggestRegion(counts: [UInt16](repeating: 5, count: 200), width: 20, height: 10, minCount: 1)
    expect(edge == CGRect(x: 0, y: 0, width: 20, height: 10), "an area touching the edges keeps them")

    // Shapes.
    expect(MotionRegionFinder.isVideoShape(CGRect(x: 0, y: 0, width: 0.5, height: 0.5), aspect: 16.0 / 9), "half of a 16:9 window is 16:9")
    expect(MotionRegionFinder.isVideoShape(CGRect(x: 0, y: 0, width: 0.75, height: 1), aspect: 16.0 / 9), "4:3 inside 16:9")
    expect(!MotionRegionFinder.isVideoShape(CGRect(x: 0, y: 0, width: 0.2, height: 0.9), aspect: 16.0 / 9), "a thin strip isn't")

    // Grid size.
    let g = LumaFrame.grid(for: CGSize(width: 2880, height: 1800))
    expect(g.width == MotionRegionFinder.sampleWidth && g.height == 200, "320 × 200 samples for a 16:10 window (\(g))")
    let small = LumaFrame.grid(for: CGSize(width: 100, height: 50)), none = LumaFrame.grid(for: .zero)
    expect(small.width == 100 && small.height == 50, "small windows sample every pixel")
    expect(none.width == 0 && none.height == 0, "no pixels, no grid")

    // ScreenCaptureKit's frame details → the window's pixels and where they sit in the buffer (OBS's reading).
    expect(MirrorLayout.windowPixels(contentRect: CGRect(x: 0, y: 0, width: 800, height: 450), contentScale: 1, scaleFactor: 2)
           == CGSize(width: 1600, height: 900), "points × pixel density")
    expect(MirrorLayout.windowPixels(contentRect: CGRect(x: 0, y: 0, width: 400, height: 225), contentScale: 0.5, scaleFactor: 2)
           == CGSize(width: 1600, height: 900), "a window scaled down to fit the output is still its real size")
    expect(MirrorLayout.contentRegion(contentRect: CGRect(x: 0, y: 0, width: 800, height: 450), scaleFactor: 2, buffer: CGSize(width: 1600, height: 900))
           == MirrorLayout.whole, "a matching buffer is all content")
    expect(MirrorLayout.contentRegion(contentRect: CGRect(x: 0, y: 0, width: 400, height: 450), scaleFactor: 2, buffer: CGSize(width: 1600, height: 900))
           == CGRect(x: 0, y: 0, width: 0.5, height: 1), "a narrower window fills part of the buffer")
    expect(MirrorLayout.outputSize(windowPixels: CGSize(width: 1601, height: 901)) == CGSize(width: 1602, height: 902), "even sizes")
    expect(MirrorLayout.outputSize(windowPixels: CGSize(width: 7680, height: 4320)) == CGSize(width: 3840, height: 2160), "capped at 3840")

    // Layout: the crop fills the view; the content frame and the editor's conversions round-trip.
    let bounds = CGRect(x: 0, y: 0, width: 400, height: 225)
    let crop = CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.5)
    let buffer = CGSize(width: 1600, height: 900)
    let f = MirrorLayout.bufferFrame(crop: crop, region: MirrorLayout.whole, buffer: buffer, in: bounds)
    expect(f == CGRect(x: -200, y: -135, width: 800, height: 450), "the cropped part fills the view (\(f))")
    let content = MirrorLayout.contentFrame(bufferFrame: f, region: MirrorLayout.whole)
    let shown = MirrorLayout.viewRect(for: crop, content: content)
    expect(abs(shown.minX - bounds.minX) < 0.001 && abs(shown.maxY - bounds.maxY) < 0.001 && abs(shown.width - bounds.width) < 0.001,
           "the crop lands exactly on the view (\(shown))")
    let back = MirrorLayout.crop(fromView: shown, content: content)
    expect(back.map { abs($0.minX - crop.minX) < 0.0001 && abs($0.minY - crop.minY) < 0.0001 && abs($0.width - crop.width) < 0.0001 } == true,
           "view rect → crop round-trips")
    let whole = MirrorLayout.bufferFrame(crop: MirrorLayout.whole, region: MirrorLayout.whole, buffer: CGSize(width: 1600, height: 1200), in: bounds)
    expect(abs(whole.height - 225) < 0.001 && abs(whole.width - 300) < 0.001 && abs(whole.midX - 200) < 0.001, "a 4:3 window is centred in a 16:9 view")
    let part = MirrorLayout.bufferFrame(crop: MirrorLayout.whole, region: CGRect(x: 0, y: 0, width: 0.5, height: 1), buffer: buffer, in: bounds)
    let partContent = MirrorLayout.contentFrame(bufferFrame: part, region: CGRect(x: 0, y: 0, width: 0.5, height: 1))
    expect(abs(partContent.midX - 200) < 0.001 && abs(partContent.height - 225) < 0.001, "only the content part of the buffer is shown (\(partContent))")
    expect(MirrorLayout.valid(CGRect(x: 0.98, y: 0.98, width: 0.5, height: 0.5)) == nil, "a crop that leaves only a sliver inside is refused")
    expect(MirrorLayout.valid(CGRect(x: 0.5, y: 0.5, width: -0.2, height: -0.2)) == CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.2), "a reversed drag is fine")
    expect(MirrorLayout.crop(fromView: CGRect(x: 0, y: 0, width: 4, height: 4), content: bounds) == nil, "a tiny drag isn't a crop")
    expect(abs(MirrorLayout.aspect(of: CGRect(x: 0, y: 0, width: 0.5, height: 1), content: CGSize(width: 1600, height: 900)) - 8.0 / 9) < 0.0001,
           "aspect of a crop")

    // The window's frame follows the picture's shape.
    let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let current = CGRect(x: 100, y: 500, width: 440, height: 247)
    let square = MirrorLayout.windowFrame(aspect: 1, current: current, visible: visible)
    expect(square == CGRect(x: 100, y: 307, width: 440, height: 440), "same width and top-left corner (\(square))")
    let tall = MirrorLayout.windowFrame(aspect: 9.0 / 16, current: current, visible: visible)
    expect(abs(tall.height - 720) < 0.5 && abs(tall.width - 405) < 0.5 && tall.minY >= 0, "a portrait picture is held to 80% of the screen height (\(tall))")
    let low = MirrorLayout.windowFrame(aspect: 16.0 / 9, current: CGRect(x: 1300, y: 20, width: 440, height: 440), visible: visible)
    expect(visible.contains(low), "kept on screen (\(low))")

    // Visibility.
    let win = CGRect(x: 100, y: 100, width: 400, height: 300)
    expect(MirrorVisibility.state(target: win, onScreen: true, above: []) == .visible, "nothing in front")
    expect(MirrorVisibility.state(target: win, onScreen: true, above: [CGRect(x: 0, y: 0, width: 300, height: 1000)]) == .visible, "partly covered")
    expect(MirrorVisibility.state(target: win, onScreen: true, above: [CGRect(x: 0, y: 0, width: 300, height: 1000), CGRect(x: 290, y: 0, width: 400, height: 1000)])
           == .covered, "covered by two windows together")
    expect(MirrorVisibility.state(target: win, onScreen: false, above: []) == .hidden, "minimised or another Space")
    expect(MirrorVisibility.state(target: nil, onScreen: true, above: []) == .hidden, "gone")
    expect(MirrorVisibility.visible.hint(app: "Safari") == nil && MirrorVisibility.covered.hint(app: "Safari")?.contains("Safari") == true, "hints name the app")

    // The picker: only the app asked about (plus never Watch), or everything but Watch.
    let running = ["com.apple.Safari", "com.google.Chrome", "com.jacob.watch", "org.videolan.vlc"]
    expect(MirrorPick.excludedBundleIDs(running: running, only: "com.apple.Safari", own: ["com.jacob.watch"])
           == ["com.google.Chrome", "com.jacob.watch", "org.videolan.vlc"], "only Safari offered")
    expect(MirrorPick.excludedBundleIDs(running: running, only: nil, own: ["com.jacob.watch"]) == ["com.jacob.watch"], "everything but Watch")
    expect(!MirrorPick.offersLivePicture(app: "com.apple.Music", own: []) && MirrorPick.offersLivePicture(app: "com.apple.Safari", own: [])
           && !MirrorPick.offersLivePicture(app: "com.jacob.watch", own: ["com.jacob.watch"]), "no live picture for music apps or Watch")

    // Clicks through Now Playing.
    let playing = MirrorRemoteState(controllable: true, playing: true, position: 30, duration: 100)
    expect(playing.toggleCommand == .command(.pause) && MirrorRemoteState(controllable: true, playing: false, position: nil, duration: nil).toggleCommand == .command(.play),
           "a click pauses what plays and plays what's paused")
    expect(playing.skipTarget(-40) == 0 && playing.skipTarget(10) == 40 && playing.skipTarget(90) == 100, "skips stay inside the video")
    expect(MirrorRemoteState.unavailable.skipTarget(10) == nil && MirrorRemoteState(controllable: true, playing: true, position: nil, duration: nil).skipTarget(10) == nil,
           "no skip without control or a position")
}
