import Foundation

// Which browsers on this Mac hold a YouTube sign-in Watch can use (4.0). yt-dlp reads a browser's cookies by name
// (`--cookies-from-browser chrome:Profile 1`); before 4.0 Watch assumed Chrome's "Default" profile, so a Mac without
// Chrome — or with only "Profile 1" — failed the signed-in retry with "could not find chrome cookies database" and the
// failure card hid YouTube's own reason. Pure apart from the file checks it is handed, so test.sh covers it with a
// fixture home folder.
enum BrowserCookies {
    struct Browser: Equatable {
        let key: String        // yt-dlp's name for it
        let name: String       // what Preferences shows
        let root: String       // its data folder, relative to the home folder
        let chromium: Bool     // profiles are folders ("Default", "Profile 1", …) holding a Cookies database
    }
    // The browsers yt-dlp can read on macOS, in the order Preferences lists them.
    static let browsers: [Browser] = [
        Browser(key: "safari", name: "Safari", root: "Library/Containers/com.apple.Safari/Data/Library/Cookies", chromium: false),
        Browser(key: "chrome", name: "Chrome", root: "Library/Application Support/Google/Chrome", chromium: true),
        Browser(key: "brave", name: "Brave", root: "Library/Application Support/BraveSoftware/Brave-Browser", chromium: true),
        Browser(key: "edge", name: "Microsoft Edge", root: "Library/Application Support/Microsoft Edge", chromium: true),
        Browser(key: "firefox", name: "Firefox", root: "Library/Application Support/Firefox/Profiles", chromium: false),
        Browser(key: "vivaldi", name: "Vivaldi", root: "Library/Application Support/Vivaldi", chromium: true),
        Browser(key: "opera", name: "Opera", root: "Library/Application Support/com.operasoftware.Opera", chromium: true),
        Browser(key: "chromium", name: "Chromium", root: "Library/Application Support/Chromium", chromium: true),
    ]
    static func browser(_ key: String) -> Browser? { browsers.first { $0.key == key } }
    // Where a Chromium profile keeps its cookies (newer versions moved it under Network/).
    static let chromiumCookieFiles = ["Network/Cookies", "Cookies"]

    // A browser's profiles that hold cookies, "Default" first. Safari has one store, Firefox picks its own default
    // profile, so both answer [""] when their store is there.
    static func profiles(_ b: Browser, home: String, exists: (String) -> Bool, list: (String) -> [String]) -> [String] {
        let root = (home as NSString).appendingPathComponent(b.root)
        guard b.chromium else {
            if b.key == "safari" {
                let modern = (root as NSString).appendingPathComponent("Cookies.binarycookies")
                let legacy = (home as NSString).appendingPathComponent("Library/Cookies/Cookies.binarycookies")
                return exists(modern) || exists(legacy) ? [""] : []
            }
            return list(root).contains { exists(((root as NSString).appendingPathComponent($0) as NSString).appendingPathComponent("cookies.sqlite")) } ? [""] : []
        }
        let found = list(root).filter { name in
            (name == "Default" || name.hasPrefix("Profile ")) &&
                chromiumCookieFiles.contains { exists(((root as NSString).appendingPathComponent(name) as NSString).appendingPathComponent($0)) }
        }
        return found.sorted { a, b in
            if a == "Default" || b == "Default" { return a == "Default" && b != "Default" }
            return (Int(a.dropFirst(8)) ?? .max, a) < (Int(b.dropFirst(8)) ?? .max, b)
        }
    }
    // Every browser here with a cookie store, and its profiles.
    static func installed(home: String, exists: (String) -> Bool, list: (String) -> [String]) -> [(browser: Browser, profiles: [String])] {
        browsers.compactMap { (b: Browser) -> (browser: Browser, profiles: [String])? in
            let p = profiles(b, home: home, exists: exists, list: list)
            return p.isEmpty ? nil : (browser: b, profiles: p)
        }
    }
    // Whether the chosen browser (and, for Chromium browsers, profile — empty means "Default") has a store to read.
    static func available(_ key: String, profile: String, home: String, exists: (String) -> Bool, list: (String) -> [String]) -> Bool {
        guard let b = browser(key) else { return false }
        let p = profiles(b, home: home, exists: exists, list: list)
        guard b.chromium else { return !p.isEmpty }
        return p.contains(profile.isEmpty ? "Default" : profile)
    }
    // yt-dlp's argument: "chrome:Profile 1", or the bare name for Default, Safari and Firefox.
    static func argument(_ key: String, profile: String) -> String {
        guard let b = browser(key), b.chromium, !profile.isEmpty, profile != "Default" else { return key }
        return "\(key):\(profile)"
    }
    // The real file system, for the app.
    static func installedHere() -> [(browser: Browser, profiles: [String])] {
        installed(home: NSHomeDirectory(), exists: { FileManager.default.fileExists(atPath: $0) },
                  list: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] })
    }
    static func availableHere(_ key: String, profile: String) -> Bool {
        available(key, profile: profile, home: NSHomeDirectory(), exists: { FileManager.default.fileExists(atPath: $0) },
                  list: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] })
    }
}
