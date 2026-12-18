// Prefs.swift — Settings (UserDefaults) and small shared helpers: hotkey display, SF Symbols, the glass background.
// (Split out of main.swift; see MAP.md.)

import Cocoa
import Carbon

// MARK: - Settings
// ----------------------------------------------------------------------------
enum Prefs {
    static let d = UserDefaults.standard
    static var hotkeyKeyCode: UInt32 { get { UInt32((d.object(forKey: "hotkeyKeyCode") as? Int) ?? Int(kVK_ANSI_Y)) } set { d.set(Int(newValue), forKey: "hotkeyKeyCode") } }
    static var hotkeyCarbon: UInt32 { get { UInt32((d.object(forKey: "hotkeyCarbon") as? Int) ?? Int(cmdKey | optionKey)) } set { d.set(Int(newValue), forKey: "hotkeyCarbon") } }
    static var hotkeyDisplay: String { get { d.string(forKey: "hotkeyDisplay") ?? "⌥⌘Y" } set { d.set(newValue, forKey: "hotkeyDisplay") } }
    static var detached: Bool { get { d.bool(forKey: "detached") } set { d.set(newValue, forKey: "detached") } }
    static var pinned: Bool { get { d.bool(forKey: "pinned") } set { d.set(newValue, forKey: "pinned") } }
    static var downloadDir: String { get { d.string(forKey: "downloadDir") ?? (NSHomeDirectory() + "/Downloads") } set { d.set(newValue, forKey: "downloadDir") } }
    static var askDownloadDir: Bool { get { d.bool(forKey: "askDownloadDir") } set { d.set(newValue, forKey: "askDownloadDir") } }
    static var autoUpdate: Bool { get { d.object(forKey: "autoUpdate") as? Bool ?? false } set { d.set(newValue, forKey: "autoUpdate") } }
    static var hotkeyPlaysClipboard: Bool { get { d.object(forKey: "hotkeyPlaysClipboard") as? Bool ?? true } set { d.set(newValue, forKey: "hotkeyPlaysClipboard") } }
    static var launchAtLogin: Bool { get { d.object(forKey: "launchAtLogin") as? Bool ?? true } set { d.set(newValue, forKey: "launchAtLogin") } }
    static var hasSeenWelcome: Bool { get { d.bool(forKey: "hasSeenWelcome") } set { d.set(newValue, forKey: "hasSeenWelcome") } }
    static var showBrowserTabs: Bool { get { d.object(forKey: "showBrowserTabs") as? Bool ?? true } set { d.set(newValue, forKey: "showBrowserTabs") } }
    static var showFavourites: Bool { get { d.bool(forKey: "showFavourites") } set { d.set(newValue, forKey: "showFavourites") } }  // the panel's list tab
    // The panel's Now Playing row (what other apps are playing, with its artwork — NowPlaying.swift).
    static var showNowPlaying: Bool { get { d.object(forKey: "showNowPlaying") as? Bool ?? true } set { d.set(newValue, forKey: "showNowPlaying") } }
    // 3.26: the playing song's name and artist as a one-line ticker in the menu bar, always (off by default).
    static var showTicker: Bool { get { d.bool(forKey: "showMenuBarTicker") } set { d.set(newValue, forKey: "showMenuBarTicker") } }
    // Full-screen artwork backdrop: a gradient of the artwork's colours (default) or black.
    static var playerVolume: Double { get { d.object(forKey: "playerVolume") as? Double ?? 1 } set { d.set(newValue, forKey: "playerVolume") } }  // what a new player starts at
    // 3.24: pause Music/Spotify while Watch plays (asked once, on your own click), and play it again when Watch is done.
    static var pauseMusicWhilePlaying: Bool { get { d.object(forKey: "pauseMusicWhilePlaying") as? Bool ?? true } set { d.set(newValue, forKey: "pauseMusicWhilePlaying") } }
    static var resumeMusicAfter: Bool { get { d.object(forKey: "resumeMusicAfter") as? Bool ?? true } set { d.set(newValue, forKey: "resumeMusicAfter") } }
    static var artworkFullScreenScale: Double { get { d.object(forKey: "artworkFullScreenScale") as? Double ?? 1 } set { d.set(newValue, forKey: "artworkFullScreenScale") } }  // 3.26: the full-screen picture's size factor
    static var artworkColourBackground: Bool { get { d.object(forKey: "artworkColourBackground") as? Bool ?? true } set { d.set(newValue, forKey: "artworkColourBackground") } }
    // Playback modes. Each player window keeps its own (its "…" menu toggles them); these are what a NEW
    // window starts with, i.e. the last choice made anywhere.
    static var autoplay: Bool { get { d.object(forKey: "autoplay") as? Bool ?? true } set { d.set(newValue, forKey: "autoplay") } }
    static var repeatMode: String { get { d.string(forKey: "repeatMode") ?? "off" } set { d.set(newValue, forKey: "repeatMode") } }  // off | all | one
    static var shuffle: Bool { get { d.bool(forKey: "shuffle") } set { d.set(newValue, forKey: "shuffle") } }
    // YouTube sign-in (History / Playlists read the browser's YouTube cookies).
    static var cookieSource: String { get { d.string(forKey: "cookieSource") ?? "chrome" } set { d.set(newValue, forKey: "cookieSource") } } // auto | safari | chrome
    static var youtubeAccount: String { get { d.string(forKey: "youtubeAccount") ?? "" } set { d.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "youtubeAccount") } }
    // "Signed in" = Watch may read the browser's YouTube session. Sign Out just turns this off (the browser stays
    // signed in).
    static var youtubeConnected: Bool { get { d.object(forKey: "youtubeConnected") as? Bool ?? false } set { d.set(newValue, forKey: "youtubeConnected") } }
    static var cookieBrowserName: String { cookieSource == "safari" ? "Safari" : (cookieSource == "chrome" ? "Chrome" : "Safari or Chrome") }
    static var browserProfile: String { get { d.string(forKey: "browserProfile") ?? "Default" } set { d.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "browserProfile") } }
}

func carbonModifiers(from f: NSEvent.ModifierFlags) -> UInt32 {
    var m: UInt32 = 0
    if f.contains(.command) { m |= UInt32(cmdKey) }
    if f.contains(.option)  { m |= UInt32(optionKey) }
    if f.contains(.control) { m |= UInt32(controlKey) }
    if f.contains(.shift)   { m |= UInt32(shiftKey) }
    return m
}
func keyName(_ keyCode: UInt16, _ chars: String?) -> String {
    let map: [UInt16: String] = [49: "Space", 36: "↩", 48: "⇥", 51: "⌫", 53: "⎋", 123: "←", 124: "→", 125: "↓", 126: "↑"]
    if let n = map[keyCode] { return n }
    if let c = chars, !c.isEmpty, c != " " { return c.uppercased() }
    return "Key\(keyCode)"
}
func shortcutDisplay(_ f: NSEvent.ModifierFlags, _ keyCode: UInt16, _ chars: String?) -> String {
    var s = ""
    if f.contains(.control) { s += "⌃" }; if f.contains(.option) { s += "⌥" }
    if f.contains(.shift) { s += "⇧" }; if f.contains(.command) { s += "⌘" }
    return s + keyName(keyCode, chars)
}
func sym(_ name: String) -> NSImage { NSImage(systemSymbolName: name, accessibilityDescription: nil) ?? NSImage() }
func makeGlassContentView() -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = .sidebar
    v.blendingMode = .behindWindow
    v.state = .active
    v.appearance = NSAppearance(named: .vibrantDark)
    return v
}

// parseYouTube / parseSeconds / looksLikeURL / isLocalMedia live in Links.swift (compiled by the tests too).

// ----------------------------------------------------------------------------
