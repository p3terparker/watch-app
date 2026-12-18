// MediaMonitor.swift — Videos open in browser tabs (Safari + Chromium via AppleScript + in-page JS).
// (Split out of main.swift; see MAP.md.)

import Cocoa
import Carbon

// ============================================================================
// MARK: - MediaMonitor (B3) — videos open in browser tabs.
// Polls only while the control panel is open; off-main, cancellable. Never triggers a system prompt on
// its own: only browsers that are RUNNING are touched (AppleScript naming an app that isn't installed pops a
// "Where is …?" chooser), and only once Automation access is already granted. Browsers still awaiting
// access are reported so the panel can offer a single, user-initiated "Allow" button.
// ============================================================================
struct MediaItem { let app: String; let title: String; let url: String?; let isPlaying: Bool }
struct Browser { let name: String; let bundleID: String; let chromium: Bool }

// Automation (TCC) status for sending Apple Events to a running app. ask=false never shows UI.
func automationPermission(_ bundleID: String, ask: Bool) -> OSStatus {
    let target = NSAppleEventDescriptor(bundleIdentifier: bundleID)
    return AEDeterminePermissionToAutomateTarget(target.aeDesc, AEEventClass(kCoreEventClass), AEEventID(kAEGetData), ask)
}
let errAEWouldRequireUserConsent: OSStatus = -1744

final class MediaMonitor {
    static let browsers = [
        Browser(name: "Safari", bundleID: "com.apple.Safari", chromium: false),
        Browser(name: "Google Chrome", bundleID: "com.google.Chrome", chromium: true),
        Browser(name: "Brave Browser", bundleID: "com.brave.Browser", chromium: true),
        Browser(name: "Microsoft Edge", bundleID: "com.microsoft.edgemac", chromium: true),
        Browser(name: "Arc", bundleID: "company.thebrowser.Browser", chromium: true),
    ]
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "watch.mediamonitor")
    var onUpdate: (([MediaItem], [Browser]) -> Void)?     // (items, running browsers awaiting Automation access)
    private var running = false

    func start() {
        guard !running else { return }
        running = true
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 1.8)
        t.setEventHandler { [weak self] in self?.poll() }
        t.resume()
        timer = t
    }
    func stop() { timer?.cancel(); timer = nil; running = false }

    // Preferences ▸ "Allow Browser Access…": prompts only running browsers that haven't decided yet.
    func requestAccessForRunningBrowsers(completion: @escaping (Int) -> Void) {
        let runningIDs = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        let candidates = Self.browsers.filter { runningIDs.contains($0.bundleID) }
        queue.async { [weak self] in
            let waiting = candidates.filter { automationPermission($0.bundleID, ask: false) == errAEWouldRequireUserConsent }
            waiting.forEach { _ = automationPermission($0.bundleID, ask: true) }
            self?.poll(force: true)
            DispatchQueue.main.async { completion(waiting.count) }
        }
    }

    private func poll(force: Bool = false) {
        guard running || force else { return }
        guard Prefs.showBrowserTabs else { DispatchQueue.main.async { self.onUpdate?([], []) }; return }
        let runningIDs = Set(DispatchQueue.main.sync { NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier } })
        var items: [MediaItem] = [], waiting: [Browser] = []
        for b in Self.browsers where runningIDs.contains(b.bundleID) {
            let status = automationPermission(b.bundleID, ask: false)
            if status == noErr { items += Self.browserTabs(b) }
            else if status == errAEWouldRequireUserConsent { waiting.append(b) }
            // denied → stay silent; the user can re-enable in System Settings ▸ Privacy ▸ Automation
        }
        DispatchQueue.main.async { self.onUpdate?(items, waiting) }
    }

    // Needs "Allow JavaScript from Apple Events" enabled in the browser's Develop/View menu.
    // Without it the JS probe throws and the tab is silently skipped (best-effort, by design).
    private static func browserTabs(_ b: Browser) -> [MediaItem] {
        let jsCall = b.chromium ? "execute javascript jsSrc in t" : "do JavaScript jsSrc in t"
        let script = """
        set jsSrc to "(function(){var v=document.querySelector('video,audio');if(!v)return 'none';return v.paused?'paused':'playing';})();"
        tell application id "\(b.bundleID)"
            set out to ""
            try
                repeat with w in windows
                    repeat with t in tabs of w
                        set u to ""
                        set nm to ""
                        set st to "none"
                        try
                            set u to URL of t
                        end try
                        try
                            set nm to name of t
                        end try
                        try
                            set st to \(jsCall)
                        end try
                        if st is "playing" or st is "paused" then
                            set out to out & u & "|||" & nm & "|||" & st & "@@@"
                        end if
                    end repeat
                end repeat
            end try
            return out
        end tell
        """
        var err: NSDictionary?
        guard let r = NSAppleScript(source: script)?.executeAndReturnError(&err), err == nil else { return [] }
        let raw = r.stringValue ?? ""
        guard !raw.isEmpty else { return [] }
        return raw.components(separatedBy: "@@@").filter { !$0.isEmpty }.compactMap { rec -> MediaItem? in
            let parts = rec.components(separatedBy: "|||")
            guard parts.count == 3, !parts[0].isEmpty else { return nil }
            return MediaItem(app: b.name, title: parts[1].isEmpty ? parts[0] : parts[1], url: parts[0], isPlaying: parts[2] == "playing")
        }
    }
}
