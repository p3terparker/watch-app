// StreamResolver.swift — Playback pipeline, step 1: a link → ordered native AVPlayer plans (resolveStream).
// (Split out of main.swift; see MAP.md.)

import Cocoa
import AVFoundation

// MARK: - Stream resolution: link → ordered list of native AVPlayer plans
// ----------------------------------------------------------------------------
struct StreamRef {
    let url: URL, proto: String, ext: String
    let vcodec: String?, acodec: String?
    let width: Int?, height: Int?, bitrate: Int?
    let headers: [String: String]
    // yt-dlp's `available_at` (Unix time): YouTube's TV clients hand out links that answer 403 until the pre-roll ad
    // they'd have shown is over. yt-dlp's own downloader sleeps until then; so does Watch (StreamWait).
    let availableAt: Double?
    init?(_ f: [String: Any], urlKey: String = "url", headers fallbackHeaders: Any? = nil) {
        guard let s = f[urlKey] as? String, let u = URL(string: s) else { return nil }
        url = u
        proto = f["protocol"] as? String ?? ""; ext = f["ext"] as? String ?? ""
        vcodec = f["vcodec"] as? String; acodec = f["acodec"] as? String
        width = f["width"] as? Int; height = f["height"] as? Int
        bitrate = (f["tbr"] as? Double).map { Int($0 * 1000) }
        let all = (f["http_headers"] as? [String: String]) ?? (fallbackHeaders as? [String: String]) ?? [:]
        headers = all.filter { ["User-Agent", "Referer", "Origin"].contains($0.key) }
        availableAt = (f["available_at"] as? NSNumber)?.doubleValue
    }
    var isHLS: Bool { proto.hasPrefix("m3u8") }
    var isVideo: Bool { vcodec != nil && vcodec != "none" }
    // Header injection for AVURLAsset (widely used key; applies to playlist + segment requests).
    var assetOptions: [String: Any] { headers.isEmpty ? [:] : ["AVURLAssetHTTPHeaderFieldsKey": headers] }
}
enum StreamPlan {
    case single(StreamRef)                              // one muxed URL: progressive file or HLS playlist
    case split(videos: [StreamRef], audio: StreamRef)   // video rendition(s), best first, + separate audio → DashHLSBridge
}
struct ResolvedStream { let title: String?; let isLive: Bool; let plans: [StreamPlan]; var thumbnail: String? = nil; var duration: Double? = nil }

// Can AVPlayer open this yt-dlp format on its own, with sound? (No VP9/AV1: no hardware decode on most Macs.)
func avPlayableMuxed(_ f: [String: Any]) -> Bool {
    let proto = f["protocol"] as? String ?? "", ext = f["ext"] as? String ?? ""
    let v = f["vcodec"] as? String, a = f["acodec"] as? String
    guard v != "none", a != "none", f["url"] is String else { return false }
    if let v = v, v.hasPrefix("vp") || v.hasPrefix("av01") { return false }
    return proto.hasPrefix("m3u8") || (proto.hasPrefix("http") && ["mp4", "m4v", "mov"].contains(ext))
}

// One yt-dlp call (`-j`) gives the title, live flag and every format, so we build a primary plan plus
// fallbacks without re-running it. Completes on main with the stream, or nil and yt-dlp's last ERROR line.
// `cookies` (the connected browser's) is only passed for a retry after YouTube asked for a signed-in viewer.
@discardableResult
func resolveStream(_ link: String, cookies: [String] = [], extra: [String] = [], completion: @escaping (ResolvedStream?, String) -> Void) -> YtDlpTask {
    let fmt = parseYouTube(link) != nil
        // YouTube: H.264 HD video + AAC audio (bridged to HLS); live/other → best HLS; last resort muxed mp4.
        ? "bv*[vcodec^=avc1][height<=1080][protocol=https]+ba[ext=m4a][protocol=https]/b[protocol^=m3u8]/b[ext=mp4]/bv*+ba/b"
        : "b[protocol^=m3u8]/b[ext=mp4]/bv*[vcodec^=avc1]+ba[ext=m4a]/bv*[protocol^=m3u8]+ba[protocol^=m3u8]/b/bv*+ba"
    return YtDlp.captureWithError(cookies + extra + ["-j", "--no-playlist", "--no-warnings", "-f", fmt, link], timeout: 60) { data, error in
        guard let data = data,
              let firstLine = String(data: data, encoding: .utf8)?.split(separator: "\n").first,
              let d = (try? JSONSerialization.jsonObject(with: Data(firstLine.utf8))) as? [String: Any] else {
            completion(nil, error.isEmpty ? "yt-dlp returned unreadable output" : error); return
        }
        let formats = (d["formats"] as? [[String: Any]]) ?? []
        let isLive = (d["is_live"] as? Bool) == true
        var plans: [StreamPlan] = []
        // Live: the master HLS manifest carries every quality + audio, so AVPlayer adapts on its own.
        if isLive {
            if let m = d["manifest_url"] as? String, let u = URL(string: m), m.contains("m3u8") || m.contains("manifest") {
                var f = d; f["url"] = u.absoluteString; f["protocol"] = "m3u8_native"
                if let s = StreamRef(f) { plans.append(.single(s)) }
            } else if let f = formats.first(where: { ($0["manifest_url"] as? String)?.contains("m3u8") == true }),
                      let s = StreamRef(f, urlKey: "manifest_url", headers: d["http_headers"]) {
                plans.append(.single(s))
            }
        }
        // Split video + audio: the chosen rendition plus the lower H.264 ones (StreamLadder), so AVPlayer can follow
        // the window's size; then the chosen one alone (the bridge as it was) in case the ladder won't play.
        if let req = d["requested_formats"] as? [[String: Any]], req.count == 2 {
            let v = StreamRef(req[0])?.isVideo == true ? 0 : 1
            if let audio = StreamRef(req[1 - v]) {
                let ladder = StreamLadder.renditions(chosen: req[v], formats: formats).compactMap { StreamRef($0, headers: d["http_headers"]) }
                if ladder.count > 1 { plans.append(.split(videos: ladder, audio: audio)) }
                if let top = ladder.first { plans.append(.split(videos: [top], audio: audio)) }
            }
        } else if let s = StreamRef(d) {
            plans.append(.single(s))
        }
        // Safety net: the best muxed format AVPlayer can play by itself (e.g. YouTube's 360p "18").
        let taken = Set(plans.compactMap { if case .single(let s) = $0 { return s.url } else { return nil } })
        if let best = formats.filter(avPlayableMuxed).max(by: { ($0["height"] as? Int ?? 0) < ($1["height"] as? Int ?? 0) }),
           let s = StreamRef(best), !taken.contains(s.url) {
            plans.append(.single(s))
        }
        let info = LinkInfo(json: d)   // also fills in the video's Recent Links row (WindowManager.onInfo)
        completion(ResolvedStream(title: d["title"] as? String, isLive: isLive, plans: plans, thumbnail: info.thumbnail, duration: info.duration),
                   plans.isEmpty ? "yt-dlp found no format Watch can play" : "")
    }
}

// ----------------------------------------------------------------------------
