// YouTube.swift — YouTube browsing (search · History · Playlists), link probing, and YouTubeUpNext.
// (Split out of main.swift; see MAP.md.)

import Cocoa

// MARK: - YouTube browsing (search · history · playlists) — adapted from Tube
// History and playlists read the signed-in browser's YouTube cookies (`--cookies-from-browser`); the account,
// browser and profile are Preferences ▸ YouTube. Everything here is flat-playlist metadata only; playback
// goes through the normal play() pipeline.
// ----------------------------------------------------------------------------
struct YTVideo { let url: String; let title: String; let thumbnail: String?; let channel: String; let views: Int?; let duration: Double?; var isLive = false }
struct YTPlaylist { let url: String; let title: String; let count: Int?; let thumbnail: String? }
struct YTFormat { let label: String; let selector: String }

enum YouTube {
    static let searchLimit = 18          // results per page; "Show More Results" asks for another page
    static let maxSearchResults = 90
    static let searchTimeout: TimeInterval = 25
    private static func int(_ v: Any?) -> Int? { (v as? Int) ?? (v as? Double).map { Int($0) } ?? (v as? String).flatMap { Int($0) } }
    private static func dbl(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map { Double($0) } }
    private static func thumb(_ d: [String: Any]) -> String? {
        let arr = (d["thumbnails"] as? [[String: Any]]) ?? []
        return arr.max(by: { (int($0["width"]) ?? 0) < (int($1["width"]) ?? 0) })?["url"] as? String ?? d["thumbnail"] as? String
    }
    static func video(_ d: [String: Any]) -> YTVideo? {
        let id = d["id"] as? String ?? ""
        let url = (d["webpage_url"] as? String) ?? (d["url"] as? String) ?? (id.isEmpty ? "" : "https://www.youtube.com/watch?v=\(id)")
        guard !url.isEmpty else { return nil }
        return YTVideo(url: url, title: d["title"] as? String ?? url, thumbnail: thumb(d) ?? VideoLinks.thumbnail(url),
                       channel: ((d["channel"] as? String) ?? (d["uploader"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                       views: int(d["view_count"]), duration: dbl(d["duration"]),
                       isLive: (d["live_status"] as? String) == "is_live")
    }
    static func playlist(_ d: [String: Any]) -> YTPlaylist? {
        let id = d["id"] as? String ?? ""
        let url = (d["url"] as? String) ?? (d["webpage_url"] as? String) ?? (id.isEmpty ? "" : "https://www.youtube.com/playlist?list=\(id)")
        guard !url.isEmpty else { return nil }
        return YTPlaylist(url: url, title: d["title"] as? String ?? "Playlist", count: int(d["playlist_count"]), thumbnail: thumb(d))
    }
    static func isPlaylistLink(_ s: String) -> Bool { VideoLinks.isYouTubePlaylist(s) }
    // YouTube's `authuser` picks which signed-in Google account a feed URL belongs to.
    static func accountURL(_ raw: String) -> String {
        let account = Prefs.youtubeAccount
        guard !account.isEmpty, var c = URLComponents(string: raw) else { return raw }
        c.queryItems = (c.queryItems ?? []).filter { $0.name != "authuser" } + [URLQueryItem(name: "authuser", value: account)]
        return c.url?.absoluteString ?? raw
    }
    // The browser(s) to read the YouTube sign-in from: the one chosen in Preferences, or ("auto") every browser here that
    // has a cookie store (4.0: any browser yt-dlp can read, not only Safari and Chrome).
    static func cookieSources() -> [String] {
        if Prefs.cookieSource != "auto" { return [Prefs.cookieSource] }
        let here = BrowserCookies.installedHere().map { $0.browser.key }
        return here.isEmpty ? ["safari", "chrome"] : here
    }
    static func cookieArgs(_ browser: String) -> [String] {
        ["--cookies-from-browser", BrowserCookies.argument(browser, profile: Prefs.browserProfile)]
    }
    // Whether the chosen browser has a sign-in to read at all — no point retrying (and hiding YouTube's reason) without one.
    static func signInAvailable() -> Bool {
        cookieSources().contains { BrowserCookies.availableHere($0, profile: Prefs.browserProfile) }
    }
    @discardableResult
    static func loadJSON(_ args: [String], timeout: TimeInterval? = nil, completion: @escaping ([String: Any]?, String) -> Void) -> YtDlpTask {
        YtDlp.captureWithError(["--dump-single-json", "--flat-playlist", "--no-warnings"] + args, timeout: timeout) { data, err in
            let j = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            completion(j, j == nil && err.isEmpty ? "yt-dlp returned unreadable output" : err)
        }
    }
    // Signed-in pages: try each configured browser's cookies in turn.
    static func loadSignedIn(_ args: [String], completion: @escaping ([String: Any]?, String) -> Void) {
        var sources = cookieSources()
        func next(_ lastErr: String) {
            guard !sources.isEmpty else { completion(nil, lastErr); return }
            loadJSON(cookieArgs(sources.removeFirst()) + args, timeout: 45) { j, err in j != nil ? completion(j, "") : next(err) }
        }
        next("No browser cookies available")
    }
    static func videos(_ j: [String: Any]) -> [YTVideo] {
        if let e = j["entries"] as? [[String: Any]] { return e.compactMap(video) }
        return video(j).map { [$0] } ?? []
    }
    // `limit` grows by a page each time "Show More Results" asks; yt-dlp re-reads from the top (cheap: flat).
    @discardableResult
    static func search(_ q: String, limit: Int = searchLimit, completion: @escaping ([YTVideo]?, String) -> Void) -> YtDlpTask {
        loadJSON(["ytsearch\(limit):\(q)"], timeout: searchTimeout) { j, e in completion(j.map(videos), e) }
    }
    static func history(completion: @escaping ([YTVideo]?, String) -> Void) {
        loadSignedIn(["--playlist-end", "50", accountURL("https://www.youtube.com/feed/history")]) { j, e in completion(j.map(videos), e) }
    }
    static func playlists(completion: @escaping ([YTPlaylist]?, String) -> Void) {
        loadSignedIn([accountURL("https://www.youtube.com/feed/playlists")]) { j, e in
            completion(j.map { ($0["entries"] as? [[String: Any]] ?? []).compactMap(playlist) }, e)
        }
    }
    static func playlistVideos(_ url: String, completion: @escaping ([YTVideo]?, String) -> Void) {
        loadPublicFirst(["--playlist-end", "80", url]) { j, e in completion(j.map(videos), e) }
    }
    // A playlist link is read without cookies first — public lists and Mixes need none, and a browser whose cookies can't be
    // read (no Chrome profile there) must not break them. Only when that fails and a YouTube Account is connected is it
    // read again signed in (a private or unlisted list of the user's own). Both failing reports the plain read's reason,
    // plus the signed-in one when it differs.
    static func loadPublicFirst(_ args: [String], completion: @escaping ([String: Any]?, String) -> Void) {
        loadJSON(args, timeout: 45) { j, plainErr in
            guard j == nil, Prefs.youtubeConnected else { completion(j, plainErr); return }
            loadSignedIn(args) { j2, signedErr in
                completion(j2, j2 != nil ? "" : PlaylistFailure.reason(plain: plainErr, signedIn: signedErr))
            }
        }
    }
    // Same list, plus the playlist's own title — what a player window's Up Next is built from.
    static func playlist(_ url: String, completion: @escaping (String?, [YTVideo]) -> Void) {
        playlistJSON(url) { j in completion(j?["title"] as? String, j.map(videos) ?? []) }
    }
    private static func playlistJSON(_ url: String, completion: @escaping ([String: Any]?) -> Void) {
        loadPublicFirst(["--playlist-end", "100", url]) { j, _ in completion(j) }
    }
    // Quick sign-in probe for Preferences: can we read the history feed with the configured cookies?
    static func checkSignIn(completion: @escaping (Bool, String) -> Void) {
        loadSignedIn(["--playlist-end", "1", accountURL("https://www.youtube.com/feed/history")]) { j, e in completion(j != nil, e) }
    }
    // Exact formats for the Advanced download submenu. Video-only formats get the best audio merged in.
    static func formats(_ url: String, completion: @escaping ([YTFormat]) -> Void) {
        YtDlp.captureWithError(["-J", "--no-playlist", "--no-warnings", url]) { data, _ in
            let j = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let fs = (j?["formats"] as? [[String: Any]] ?? []).reversed().compactMap { f -> YTFormat? in
                guard let id = f["format_id"] as? String, (f["protocol"] as? String ?? "").hasPrefix("http") else { return nil }
                let v = f["vcodec"] as? String ?? "none", a = f["acodec"] as? String ?? "none"
                guard v != "none" || a != "none" else { return nil }    // storyboards
                let res = v == "none" ? "audio" : (int(f["height"]).map { "\($0)p" } ?? "video")
                let size = int(f["filesize"]) ?? int(f["filesize_approx"])
                let parts = [res, f["ext"] as? String ?? "", v == "none" ? a : v, size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? ""]
                return YTFormat(label: parts.filter { !$0.isEmpty }.joined(separator: " · "),
                                selector: v != "none" && a == "none" ? "\(id)+ba" : id)
            }
            completion(fs)
        }
    }
}
func formatDuration(_ s: Double?) -> String {
    guard let s = s, s > 0 else { return "" }
    let t = Int(s), h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}
func formatViews(_ n: Int?) -> String {
    guard let n = n else { return "" }
    if n >= 1_000_000 { return String(format: "%.1fM views", Double(n) / 1_000_000) }
    if n >= 1_000 { return String(format: "%.1fK views", Double(n) / 1_000) }
    return "\(n) views"
}

func resolveTitle(_ link: String, completion: @escaping (String?) -> Void) {
    YtDlp.capture(["--get-title", "--no-playlist", "--no-warnings", link]) { data in
        let t = data.flatMap { String(data: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
        completion((t?.isEmpty == false) ? t : nil)
    }
}
// Title, thumbnail, duration and live flag for a Recent Links row; nil when yt-dlp finds nothing to play there.
// `-I 1` stops a channel or artist page from making yt-dlp walk every video on it (`isList` reports one).
func probeLink(_ link: String, completion: @escaping (LinkInfo?) -> Void) {
    YtDlp.captureWithError(["-J", "--flat-playlist", "--no-playlist", "-I", "1", "--no-warnings", link], timeout: 40) { data, _ in
        let j = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let info = j.map(LinkInfo.init(json:))
        completion(info?.title == nil ? nil : info)
    }
}

// Up Next — QueueItem / PlayQueue (the list Next/Previous walk through) — lives in Queue.swift (compiled by the tests too).

// ----------------------------------------------------------------------------

// MARK: - YouTubeUpNext — "what would play next on youtube.com"
// ----------------------------------------------------------------------------
// yt-dlp can't list a video's recommendations, and the RD… "Mix" playlist only exists for music videos, so
// this reads the watch page's own `ytInitialData`: the autoplay pick first (exactly what the site would
// roll into), then the sidebar list behind it. If YouTube reshapes that JSON the list just comes back
// empty — Next then has nowhere to go, and every other kind of Up Next list is unaffected.
enum YouTubeUpNext {
    static func load(id: String, completion: @escaping ([QueueItem]) -> Void) {
        guard let url = URL(string: "https://www.youtube.com/watch?v=\(id)") else { completion([]); return }
        var r = URLRequest(url: url, timeoutInterval: 20)
        r.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15",
                   forHTTPHeaderField: "User-Agent")
        r.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        r.setValue("SOCS=CAI", forHTTPHeaderField: "Cookie")     // skips the EU consent interstitial
        URLSession.shared.dataTask(with: r) { data, _, _ in
            let items = data.map(parse) ?? []
            DispatchQueue.main.async { completion(items) }
        }.resume()
    }
    static func parse(_ page: Data) -> [QueueItem] {
        guard let root = ytInitialData(page) else { return [] }
        let watchNext = dig(root["contents"], "twoColumnWatchNextResults") as? [String: Any]
        var ids: [String] = [], titles: [String: String] = [:]
        collect(watchNext?["secondaryResults"] ?? root, &ids, &titles)
        // The video the site itself would play next goes first.
        if let sets = dig(watchNext?["autoplay"], "autoplay", "sets") as? [[String: Any]],
           let vid = dig(sets.first?["autoplayVideo"], "watchEndpoint", "videoId") as? String {
            ids.removeAll { $0 == vid }
            ids.insert(vid, at: 0)
        }
        return ids.map { QueueItem(url: "https://www.youtube.com/watch?v=\($0)", title: titles[$0]) }
    }
    // Handles today's `lockupViewModel` entries and the older `compactVideoRenderer` ones.
    private static func collect(_ node: Any?, _ ids: inout [String], _ titles: inout [String: String]) {
        if let arr = node as? [Any] { for v in arr { collect(v, &ids, &titles) }; return }
        guard let d = node as? [String: Any] else { return }
        if let id = d["contentId"] as? String, (d["contentType"] as? String)?.hasSuffix("VIDEO") == true {
            keep(id, text(dig(d["metadata"], "lockupMetadataViewModel", "title")), &ids, &titles)
        } else if let id = d["videoId"] as? String, let t = text(d["title"]) {
            keep(id, t, &ids, &titles)
        }
        for v in d.values { collect(v, &ids, &titles) }
    }
    private static func keep(_ id: String, _ title: String?, _ ids: inout [String], _ titles: inout [String: String]) {
        guard id.count > 5 else { return }
        if titles[id] == nil { titles[id] = title }
        if !ids.contains(id) { ids.append(id) }
    }
    private static func dig(_ node: Any?, _ keys: String...) -> Any? {
        keys.reduce(node) { ($0 as? [String: Any])?[$1] }
    }
    private static func text(_ node: Any?) -> String? {
        if let s = node as? String { return s }
        guard let d = node as? [String: Any] else { return nil }
        if let s = (d["content"] ?? d["simpleText"]) as? String { return s }
        if let runs = d["runs"] as? [[String: Any]] { return runs.compactMap { $0["text"] as? String }.joined() }
        return nil
    }
    // `var ytInitialData = {…};` — find the marker, then take the balanced object that follows it.
    private static func ytInitialData(_ page: Data) -> [String: Any]? {
        for marker in ["var ytInitialData", "ytInitialData\"] ="] {
            guard let m = page.range(of: Data(marker.utf8)),
                  let open = page[m.upperBound...].firstIndex(of: UInt8(ascii: "{")) else { continue }
            var depth = 0, inString = false, escaped = false, i = open
            while i < page.endIndex {
                let c = page[i]
                if escaped { escaped = false }
                else if inString { if c == 0x5C { escaped = true } else if c == 0x22 { inString = false } }
                else if c == 0x22 { inString = true }
                else if c == 0x7B { depth += 1 }
                else if c == 0x7D {
                    depth -= 1
                    if depth == 0 { return (try? JSONSerialization.jsonObject(with: page[open...i])) as? [String: Any] }
                }
                i += 1
            }
        }
        return nil
    }
}

// ----------------------------------------------------------------------------
