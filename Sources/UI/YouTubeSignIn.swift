// YouTubeSignIn.swift — YouTube connection assistant (Preferences ▸ YouTube Account).
// (Split out of main.swift; see MAP.md.)

import Cocoa

// MARK: - YouTube connection assistant
final class YouTubeSignInController: NSObject {
    let window: NSWindow
    private let stack = NSStackView()
    private let width: CGFloat = 470
    private var browserPicker: NSSegmentedControl!
    private var profileRow: NSView!
    private var profileField: NSTextField!
    private var accountField: NSTextField!
    private var openButton: NSButton!
    private var chromeHelp: NSView!
    private var safariHelp: NSView!
    private var connectButton: NSButton!
    private var result: NSTextField!
    private var doneRow: NSView!
    // 4.0: every browser yt-dlp can read whose app is installed (was Chrome and Safari only), named as BrowserCookies does.
    private static let all = [("Chrome", "com.google.Chrome", "chrome"), ("Safari", "com.apple.Safari", "safari"),
                              ("Brave", "com.brave.Browser", "brave"), ("Edge", "com.microsoft.edgemac", "edge"),
                              ("Firefox", "org.mozilla.firefox", "firefox"), ("Vivaldi", "com.vivaldi.Vivaldi", "vivaldi"),
                              ("Opera", "com.operasoftware.Opera", "opera")]
    private static let browsers: [(String, String, String)] = {
        let here = all.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.1) != nil }
        return here.isEmpty ? Array(all.prefix(2)) : here
    }()

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 530, height: 640), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Sign In to YouTube"; window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 530, height: 360)
        super.init()
        build()
    }
    func show() {
        browserPicker.selectedSegment = Self.browsers.firstIndex { $0.2 == Prefs.cookieSource } ?? 0
        profileField.stringValue = Prefs.browserProfile; accountField.stringValue = Prefs.youtubeAccount
        result.stringValue = ""; doneRow.isHidden = true
        browserChanged()
        window.center(); window.makeKeyAndOrderFront(nil); window.orderFrontRegardless(); NSApp.activate(ignoringOtherApps: true)
    }
    private func isInstalled(_ i: Int) -> Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.browsers[i].1) != nil }
    private var browser: (name: String, id: String, key: String) { let b = Self.browsers[max(0, browserPicker.selectedSegment)]; return (b.0, b.1, b.2) }

    private func text(_ s: String, size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.font = .systemFont(ofSize: size, weight: weight); t.textColor = color; t.isSelectable = true
        t.preferredMaxLayoutWidth = width
        return t
    }
    private func step(_ n: Int, _ title: String) {
        if let last = stack.arrangedSubviews.last { stack.setCustomSpacing(22, after: last) }
        stack.addArrangedSubview(text("\(n). \(title)", size: 14, weight: .semibold))
    }
    private func column(_ views: [NSView]) -> NSStackView {
        let v = NSStackView(views: views); v.orientation = .vertical; v.alignment = .leading; v.spacing = 8; return v
    }

    private func build() {
        let scroll = NSScrollView(frame: window.contentView!.bounds)
        scroll.autoresizingMask = [.width, .height]; scroll.hasVerticalScroller = true; scroll.drawsBackground = false
        stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor, constant: 30),
            stack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor, constant: 24),
        ])
        window.contentView!.addSubview(scroll)

        stack.addArrangedSubview(text("Sign in to YouTube", size: 20, weight: .bold))
        stack.addArrangedSubview(text("This shows your YouTube History and Playlists in Watch. Watch never asks for your Google password — it uses the YouTube sign-in that's already in your web browser.", color: .secondaryLabelColor))

        step(1, "Which browser do you use for YouTube?")
        browserPicker = NSSegmentedControl(labels: Self.browsers.map { $0.0 }, trackingMode: .selectOne, target: self, action: #selector(browserChanged))
        for i in Self.browsers.indices where !isInstalled(i) {
            browserPicker.setLabel("\(Self.browsers[i].0) (not installed)", forSegment: i); browserPicker.setEnabled(false, forSegment: i)
        }
        stack.addArrangedSubview(browserPicker)
        profileField = NSTextField(string: Prefs.browserProfile); profileField.placeholderString = "Default"
        profileField.widthAnchor.constraint(equalToConstant: 160).isActive = true
        let pl = NSTextField(labelWithString: "Browser profile:")
        let profileLine = NSStackView(views: [pl, profileField]); profileLine.spacing = 8; profileLine.alignment = .firstBaseline
        profileRow = column([profileLine, text("Most people can leave this as “Default”. Using several Chrome profiles? In that profile open chrome://version and copy the last part of “Profile Path” (for example Profile 2).", size: 11, color: .secondaryLabelColor)])
        stack.addArrangedSubview(profileRow)

        step(2, "Sign in to YouTube in that browser")
        stack.addArrangedSubview(text("Click the button, sign in with your Google account, and come back here. Already signed in to YouTube there? Skip to step 3.", color: .secondaryLabelColor))
        openButton = NSButton(title: "Open YouTube Sign-In", target: self, action: #selector(openSignInPage)); openButton.bezelStyle = .rounded
        stack.addArrangedSubview(openButton)

        step(3, "Let Watch read that sign-in")
        chromeHelp = column([text("When you click Connect below, macOS asks whether “yt-dlp” may use your “Chrome Safe Storage” keychain item. Approve access only if you want Watch to read that browser session. “Always Allow” remembers permission; a one-time approval may ask again.", color: .secondaryLabelColor)])
        let fda = NSButton(title: "Open Full Disk Access Settings", target: self, action: #selector(openFullDiskAccess)); fda.bezelStyle = .rounded
        safariHelp = column([
            text("Safari keeps its sign-in locked away, so Watch needs Full Disk Access:\n• Click the button below.\n• Turn on Watch in the list. If it isn't listed, click +, choose Applications ▸ Watch, and click Open.\n• If macOS asks to quit and reopen Watch, click “Quit & Reopen”, then come back via Preferences ▸ YouTube Account ▸ Sign In….", color: .secondaryLabelColor),
            fda])
        stack.addArrangedSubview(chromeHelp)
        stack.addArrangedSubview(safariHelp)

        step(4, "Connect")
        accountField = NSTextField(string: Prefs.youtubeAccount); accountField.placeholderString = "Optional — only if you're signed into several"
        accountField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let al = NSTextField(labelWithString: "Account email:")
        let acct = NSStackView(views: [al, accountField]); acct.spacing = 8; acct.alignment = .firstBaseline
        stack.addArrangedSubview(acct)
        connectButton = NSButton(title: "Connect", target: self, action: #selector(connect)); connectButton.bezelStyle = .rounded
        connectButton.keyEquivalent = "\r"
        stack.addArrangedSubview(connectButton)
        result = text("", weight: .medium)
        stack.addArrangedSubview(result)
        let history = NSButton(title: "Show My History", target: self, action: #selector(showHistory)); history.bezelStyle = .rounded
        let close = NSButton(title: "Done", target: self, action: #selector(closeWindow)); close.bezelStyle = .rounded
        let dr = NSStackView(views: [history, close]); dr.spacing = 8
        doneRow = dr; doneRow.isHidden = true
        stack.addArrangedSubview(dr)
        stack.addArrangedSubview(text("You can sign out, or switch browser or account, any time in Watch ▸ Preferences ▸ YouTube Account.", size: 11, color: .tertiaryLabelColor))
    }

    @objc private func browserChanged() {
        let chromium = BrowserCookies.browser(browser.key)?.chromium ?? false
        profileRow.isHidden = !chromium; chromeHelp.isHidden = !chromium; safariHelp.isHidden = browser.key != "safari"
        // The profile that actually has a sign-in: keep the typed one if it's there, else the first one found.
        if chromium, let b = BrowserCookies.browser(browser.key) {
            let found = BrowserCookies.profiles(b, home: NSHomeDirectory(), exists: { FileManager.default.fileExists(atPath: $0) },
                                                list: { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] })
            let typed = profileField.stringValue.isEmpty ? "Default" : profileField.stringValue
            if !found.isEmpty, !found.contains(typed) { profileField.stringValue = found[0] }
        }
        openButton.title = "Open YouTube Sign-In in \(browser.name)"
    }
    // Opens Google's YouTube sign-in in the chosen browser (only if installed — never names a missing app).
    @objc private func openSignInPage() {
        guard let u = URL(string: "https://accounts.google.com/ServiceLogin?service=youtube&continue=https://www.youtube.com/"),
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.id) else { return }
        NSWorkspace.shared.open([u], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
    }
    @objc private func openFullDiskAccess() {
        if let u = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(u) }
    }
    @objc private func connect() {
        Prefs.cookieSource = browser.key
        Prefs.browserProfile = profileField.stringValue.isEmpty ? "Default" : profileField.stringValue
        Prefs.youtubeAccount = accountField.stringValue
        connectButton.isEnabled = false; doneRow.isHidden = true
        result.textColor = .secondaryLabelColor; result.stringValue = "Connecting… (answer any macOS password prompt)"
        YouTube.checkSignIn { [weak self] ok, err in
            guard let self = self else { return }
            self.connectButton.isEnabled = true
            if ok {
                Prefs.youtubeConnected = true
                self.result.textColor = .systemGreen
                self.result.stringValue = "✓ Signed in. Your History and Playlists are in the ••• menu of Watch's panel."
                self.doneRow.isHidden = false
            } else {
                let why = err.replacingOccurrences(of: "ERROR: ", with: "")
                let hint = self.browser.key == "safari"
                    ? "Check that Watch is on under Full Disk Access (step 3) and that you're signed in to YouTube in Safari."
                    : "Check that you're signed in to YouTube in Chrome (step 2) and that you approved Keychain access. If you use several Chrome profiles, check the profile name."
                self.result.textColor = .systemOrange
                self.result.stringValue = "Couldn't read your YouTube sign-in from \(self.browser.name). \(hint)\n\n\(why.prefix(200))"
            }
            NotificationCenter.default.post(name: .watchYouTubeAccountChanged, object: nil)
        }
    }
    @objc private func showHistory() { window.close(); (NSApp.delegate as? AppDelegate)?.showHistory() }
    @objc private func closeWindow() { window.close() }
}

// Clipboard video-link history (B5): ClipboardLink / ClipboardLinkStore live in Links.swift.
