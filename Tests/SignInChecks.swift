import Foundation

// 4.0: which browser sign-in the one signed-in YouTube retry may use, and what the failure card says after it.
func checkSignIn() {
    // A fixture home folder: Chrome with only "Profile 1" (no Default, as on Jacob's Mac), Brave with Default, Safari's store.
    let home = "/Users/fixture"
    let files: Set<String> = [
        "/Users/fixture/Library/Application Support/Google/Chrome/Profile 1/Cookies",
        "/Users/fixture/Library/Application Support/Google/Chrome/Profile 12/Network/Cookies",
        "/Users/fixture/Library/Application Support/Google/Chrome/Profile 2/Preferences",
        "/Users/fixture/Library/Application Support/BraveSoftware/Brave-Browser/Default/Network/Cookies",
        "/Users/fixture/Library/Containers/com.apple.Safari/Data/Library/Cookies/Cookies.binarycookies",
    ]
    let folders: [String: [String]] = [
        "/Users/fixture/Library/Application Support/Google/Chrome": ["Profile 12", "System Profile", "Profile 2", "Profile 1", "Guest Profile"],
        "/Users/fixture/Library/Application Support/BraveSoftware/Brave-Browser": ["Default"],
    ]
    let exists: (String) -> Bool = { files.contains($0) }
    let list: (String) -> [String] = { folders[$0] ?? [] }
    let chrome = BrowserCookies.browser("chrome")!
    expect(BrowserCookies.profiles(chrome, home: home, exists: exists, list: list) == ["Profile 1", "Profile 12"],
           "Chrome's profiles with cookies, in number order; folders without cookies left out")
    expect(!BrowserCookies.available("chrome", profile: "", home: home, exists: exists, list: list),
           "Chrome's Default profile isn't there: no sign-in (the 3.28 'could not find chrome cookies database' case)")
    expect(BrowserCookies.available("chrome", profile: "Profile 1", home: home, exists: exists, list: list), "Chrome Profile 1 is")
    expect(BrowserCookies.available("brave", profile: "Default", home: home, exists: exists, list: list)
           && BrowserCookies.available("safari", profile: "", home: home, exists: exists, list: list), "Brave and Safari")
    expect(!BrowserCookies.available("firefox", profile: "", home: home, exists: exists, list: list)
           && !BrowserCookies.available("netscape", profile: "", home: home, exists: exists, list: list), "missing or unknown browsers")
    expect(BrowserCookies.installed(home: home, exists: exists, list: list).map(\.browser.key) == ["safari", "chrome", "brave"],
           "installed browsers in Preferences order")
    expect(BrowserCookies.argument("chrome", profile: "Profile 1") == "chrome:Profile 1" && BrowserCookies.argument("chrome", profile: "Default") == "chrome"
           && BrowserCookies.argument("safari", profile: "Profile 1") == "safari" && BrowserCookies.argument("brave", profile: "") == "brave",
           "yt-dlp's --cookies-from-browser argument")

    // The card: YouTube's reason always leads; the sign-in's outcome follows.
    let bot = "ERROR: [youtube] tL8XpxpxDEw: Sign in to confirm you’re not a bot. Use --cookies-from-browser or --cookies for the authentication."
    let cookieError = "ERROR: could not find chrome cookies database in \"/Users/fixture/Library/Application Support/Google/Chrome/Default\""
    let youtube = PlaybackFailure.reason(bot)
    expect(PlaybackFailure.afterSignIn(first: bot, retry: cookieError, browser: "Chrome").hasPrefix(youtube)
           && PlaybackFailure.afterSignIn(first: bot, retry: cookieError, browser: "Chrome").contains("couldn't read your Chrome sign-in"),
           "a cookie error never replaces YouTube's reason")
    expect(PlaybackFailure.afterSignIn(first: bot, retry: nil, browser: "Safari").contains("couldn't find a YouTube sign-in in Safari"),
           "no sign-in to try: said so, with where to choose one")
    expect(PlaybackFailure.afterSignIn(first: bot, retry: bot, browser: "Chrome").hasSuffix("Your Chrome sign-in didn't change YouTube's answer."),
           "same answer signed in")
    expect(PlaybackFailure.afterSignIn(first: bot, retry: "ERROR: [youtube] x: Video unavailable", browser: "Brave")
           .hasSuffix("With your Brave sign-in: Video unavailable"), "a different answer signed in")
}
