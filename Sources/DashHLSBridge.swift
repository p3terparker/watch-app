// DashHLSBridge.swift — Playback pipeline, step 2: YouTube's split fMP4 video + audio → an in-memory HLS playlist.
// (Split out of main.swift; see MAP.md.)

import Cocoa
import AVFoundation

// MARK: - DashHLSBridge — play split video+audio natively
// ----------------------------------------------------------------------------
// YouTube serves HD as separate fragmented-MP4 video and audio files. AVFoundation walks every fragment of
// a remote fMP4 before it will play (≈45 s for a 20-min 1080p file), so instead we read each file's `sidx`
// index and describe its fragments to AVPlayer as an HLS playlist with byte ranges. AVPlayer then starts in
// a couple of seconds, seeks instantly, and every segment fetch is a small bounded range request.
// Split HLS (video playlist + audio playlist) just gets a master playlist that points at both.
final class DashHLSBridge: NSObject, AVAssetResourceLoaderDelegate {
    static let scheme = "glasskit-hls"
    private let queue = DispatchQueue(label: "watch.hlsbridge")
    private var playlists: [String: Data] = [:]

    struct Index { let initLength: Int; let segments: [(offset: Int, length: Int, duration: Double)] }

    // Completes on main with a ready-to-play asset (the bridge must be retained as long as the asset), or nil.
    // Every video rendition (best first) becomes a variant of one master playlist sharing the audio, so AVPlayer can
    // switch resolution with the window (preferredMaximumResolution) and the bandwidth; one whose index can't be
    // read is left out.
    static func make(videos: [StreamRef], audio: StreamRef, completion: @escaping (DashHLSBridge?, AVURLAsset?) -> Void) {
        let base = "\(scheme)://p"
        func finish(_ variants: [(StreamRef, String)], _ audioURI: String, _ extra: [String: Data]) {
            let b = DashHLSBridge()
            var master = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n"
                + "#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a\",NAME=\"Audio\",DEFAULT=YES,AUTOSELECT=YES,URI=\"\(audioURI)\"\n"
            for (video, uri) in variants {
                let codecs = [video.vcodec, audio.acodec].compactMap { $0 }.filter { $0 != "none" }.joined(separator: ",")
                var inf = "#EXT-X-STREAM-INF:BANDWIDTH=\((video.bitrate ?? 4_000_000) + (audio.bitrate ?? 128_000)),AUDIO=\"a\""
                if !codecs.isEmpty { inf += ",CODECS=\"\(codecs)\"" }
                if let w = video.width, let h = video.height { inf += ",RESOLUTION=\(w)x\(h)" }
                master += "\(inf)\n\(uri)\n"
            }
            b.playlists = extra.merging(["/master.m3u8": Data(master.utf8)]) { $1 }
            let asset = AVURLAsset(url: URL(string: "\(base)/master.m3u8")!, options: variants[0].0.assetOptions)
            asset.resourceLoader.setDelegate(b, queue: b.queue)
            completion(b, asset)
        }
        guard let first = videos.first else { DispatchQueue.main.async { completion(nil, nil) }; return }
        if first.isHLS && audio.isHLS {
            DispatchQueue.main.async { finish([(first, first.url.absoluteString)], audio.url.absoluteString, [:]) }
            return
        }
        let files = videos.filter { !$0.isHLS }
        guard !files.isEmpty, !audio.isHLS else { DispatchQueue.main.async { completion(nil, nil) }; return }
        let g = DispatchGroup(), lock = NSLock()
        var indexes = [Index?](repeating: nil, count: files.count), ai: Index?
        for (i, video) in files.enumerated() {
            g.enter(); fetchIndex(video) { idx in lock.lock(); indexes[i] = idx; lock.unlock(); g.leave() }
        }
        g.enter(); fetchIndex(audio) { ai = $0; g.leave() }
        g.notify(queue: .main) {
            guard let ai = ai else { completion(nil, nil); return }
            var variants: [(StreamRef, String)] = [], extra = ["/audio.m3u8": mediaPlaylist(audio, ai)]
            for (i, video) in files.enumerated() {
                guard let idx = indexes[i] else { continue }
                extra["/video\(i).m3u8"] = mediaPlaylist(video, idx)
                variants.append((video, "\(base)/video\(i).m3u8"))
            }
            guard !variants.isEmpty else { completion(nil, nil); return }
            finish(variants, "\(base)/audio.m3u8", extra)
        }
    }

    private static func fetchIndex(_ s: StreamRef, completion: @escaping (Index?) -> Void) {
        func get(_ length: Int, _ done: @escaping (Data?) -> Void) {
            var r = URLRequest(url: s.url, timeoutInterval: 15)
            r.setValue("bytes=0-\(length - 1)", forHTTPHeaderField: "Range")
            s.headers.forEach { r.setValue($1, forHTTPHeaderField: $0) }
            URLSession.shared.dataTask(with: r) { d, resp, _ in
                let ok = ((resp as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) }) ?? false
                done(ok ? d : nil)
            }.resume()
        }
        get(65536) { d in
            guard let d = d else { completion(nil); return }
            if let idx = parse(d) { completion(idx); return }
            // On very long videos the sidx runs past the first 64 KB — fetch exactly as much as it needs.
            guard let sidx = boxes(d).first(where: { $0.type == "sidx" }), sidx.offset + sidx.size > d.count,
                  sidx.offset + sidx.size < 8 << 20 else { completion(nil); return }
            get(sidx.offset + sidx.size) { d2 in completion(d2.flatMap(parse)) }
        }
    }
    private static func u32(_ d: Data, _ o: Int) -> Int {
        guard o >= 0, o + 4 <= d.count else { return 0 }
        return d[d.startIndex + o ..< d.startIndex + o + 4].reduce(0) { $0 << 8 | Int($1) }
    }
    private static func boxes(_ d: Data) -> [(type: String, offset: Int, size: Int)] {
        var out: [(type: String, offset: Int, size: Int)] = []; var o = 0
        while o + 8 <= d.count {
            let size = u32(d, o)
            guard size >= 8 else { break }
            let type = String(bytes: d[d.startIndex + o + 4 ..< d.startIndex + o + 8], encoding: .ascii) ?? ""
            out.append((type, o, size)); o += size
        }
        return out
    }
    private static func parse(_ d: Data) -> Index? {
        let all = boxes(d)
        guard let moov = all.first(where: { $0.type == "moov" }),
              let sidx = all.first(where: { $0.type == "sidx" }), sidx.offset + sidx.size <= d.count else { return nil }
        var p = sidx.offset + 8
        let version = Int(d[d.startIndex + p]); p += 4          // version + flags
        p += 4                                                   // reference_ID
        let timescale = Double(u32(d, p)); p += 4
        guard timescale > 0 else { return nil }
        let firstOffset: Int
        if version == 0 { p += 4; firstOffset = u32(d, p); p += 4 }
        else { p += 8; firstOffset = u32(d, p) << 32 | u32(d, p + 4); p += 8 }
        p += 2                                                   // reserved
        let count = u32(d, p - 2) & 0xFFFF; p += 2
        guard p + count * 12 <= sidx.offset + sidx.size else { return nil }
        var offset = sidx.offset + sidx.size + firstOffset
        var segments: [(offset: Int, length: Int, duration: Double)] = []
        for _ in 0..<count {
            let ref = u32(d, p), duration = u32(d, p + 4); p += 12
            guard ref >> 31 == 0 else { return nil }             // hierarchical sidx — not used by YouTube
            let length = ref & 0x7FFF_FFFF
            segments.append((offset, length, Double(duration) / timescale)); offset += length
        }
        return segments.isEmpty ? nil : Index(initLength: moov.offset + moov.size, segments: segments)
    }
    private static func mediaPlaylist(_ s: StreamRef, _ idx: Index) -> Data {
        let target = Int((idx.segments.map { $0.duration }.max() ?? 5).rounded(.up))
        let url = s.url.absoluteString
        var m = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(target)\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-INDEPENDENT-SEGMENTS\n"
        m += "#EXT-X-MAP:URI=\"\(url)\",BYTERANGE=\"\(idx.initLength)@0\"\n"
        for seg in idx.segments {
            m += String(format: "#EXTINF:%.3f,\n", seg.duration) + "#EXT-X-BYTERANGE:\(seg.length)@\(seg.offset)\n\(url)\n"
        }
        return Data((m + "#EXT-X-ENDLIST\n").utf8)
    }
    func resourceLoader(_ rl: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource req: AVAssetResourceLoadingRequest) -> Bool {
        guard let path = req.request.url?.path, let data = playlists[path] else { return false }
        req.contentInformationRequest?.contentType = "public.m3u-playlist"
        req.contentInformationRequest?.contentLength = Int64(data.count)
        req.contentInformationRequest?.isByteRangeAccessSupported = false
        req.dataRequest?.respond(with: data)
        req.finishLoading()
        return true
    }
}
