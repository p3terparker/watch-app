// Settings.swift — Preferences window (SettingsController) and its hotkey recorder.
// (Split out of main.swift; see MAP.md.)

import Cocoa

// ============================================================================
// MARK: - HotkeyRecorderView
// ============================================================================
final class HotkeyRecorderView: NSButton {
    var onCapture: ((UInt32, UInt32, String) -> Void)?
    private var recording = false
    override init(frame: NSRect) { super.init(frame: frame); commonInit() }
    required init?(coder: NSCoder) { fatalError() }
    private func commonInit() { bezelStyle = .rounded; setButtonType(.momentaryPushIn); target = self; action = #selector(begin); title = Prefs.hotkeyDisplay }
    @objc func begin() { recording = true; title = "Press shortcut…"; window?.makeFirstResponder(self) }
    override var acceptsFirstResponder: Bool { true }
    override func resignFirstResponder() -> Bool { if recording { recording = false; title = Prefs.hotkeyDisplay }; return true }
    override func keyDown(with e: NSEvent) {
        guard recording else { super.keyDown(with: e); return }
        if e.keyCode == 53 { recording = false; title = Prefs.hotkeyDisplay; window?.makeFirstResponder(nil); return }
        let f = e.modifierFlags
        guard f.contains(.command) || f.contains(.option) || f.contains(.control) else { NSSound.beep(); return }
        let disp = shortcutDisplay(f, e.keyCode, e.charactersIgnoringModifiers)
        recording = false; title = disp; window?.makeFirstResponder(nil)
        onCapture?(UInt32(e.keyCode), carbonModifiers(from: f), disp)
    }
}

// ============================================================================
// MARK: - SettingsController (Preferences)
// ============================================================================
final class SettingsController: NSObject, NSTextFieldDelegate {
    let window: NSWindow
    weak var app: AppDelegate?
    var recorder: HotkeyRecorderView!
    private var loginCheck: NSButton!
    private var askDirCheck: NSButton!
    private var clipboardHotkeyCheck: NSButton!
    private var browserTabsCheck: NSButton!
    private var nowPlayingCheck: NSButton!
    private var tickerCheck: NSButton!
    private var pauseMusicCheck: NSButton!
    private var resumeMusicCheck: NSButton!
    private var dirField: NSTextField!
    private var updateButton: NSButton!
    private var updateLabel: NSTextField!
    private var cookiePopup: NSPopUpButton!
    private var accountField: NSTextField!
    private var profileField: NSTextField!
    private var signInLabel: NSTextField!
    private var accessLabel: NSTextField!
    private var ytStatus: NSTextField!
    private var signInButton: NSButton!
    private var signOutButton: NSButton!

    init(app: AppDelegate) {
        self.app = app
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 640),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Watch Preferences"; window.isReleasedWhenClosed = false
        super.init()
        buildUI()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshYouTube), name: .watchYouTubeAccountChanged, object: nil)
    }
    @objc func refreshYouTube() {
        let on = Prefs.youtubeConnected
        ytStatus.stringValue = on ? "Signed in — using your YouTube session from \(Prefs.cookieBrowserName)" : "Not signed in"
        ytStatus.textColor = on ? .systemGreen : .secondaryLabelColor
        signInButton.title = on ? "Sign In Again…" : "Sign In…"
        signOutButton.isEnabled = on
        cookiePopup.selectItem(at: Self.cookieKeys.firstIndex(of: Prefs.cookieSource) ?? 0)
        accountField.stringValue = Prefs.youtubeAccount; profileField.stringValue = Prefs.browserProfile
    }
    func show() {
        loginCheck.state = currentLogin() ? .on : .off; dirField.stringValue = Prefs.downloadDir
        refreshYouTube()
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
    }
    private func section(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s); l.font = .boldSystemFont(ofSize: 12); return l
    }
    private func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s); l.font = .systemFont(ofSize: 11); l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = 400; return l
    }
    private func currentLogin() -> Bool { Prefs.launchAtLogin }
    private func label(_ s: String) -> NSTextField { let t = NSTextField(labelWithString: s); t.alignment = .right; t.widthAnchor.constraint(equalToConstant: 120).isActive = true; return t }
    private func row(_ t: String, _ c: NSView) -> NSStackView { let r = NSStackView(views: [label(t), c]); r.spacing = 10; r.alignment = .firstBaseline; return r }
    private func buildUI() {
        let stack = NSStackView(); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 20),
        ])
        recorder = HotkeyRecorderView(frame: NSRect(x: 0, y: 0, width: 150, height: 24))
        recorder.onCapture = { [weak self] kc, carbon, disp in
            Prefs.hotkeyKeyCode = kc; Prefs.hotkeyCarbon = carbon; Prefs.hotkeyDisplay = disp
            self?.app?.applyHotkey(keyCode: kc, carbonModifiers: carbon)
        }
        stack.addArrangedSubview(section("General"))
        stack.addArrangedSubview(row("Open hotkey:", recorder))

        clipboardHotkeyCheck = NSButton(checkboxWithTitle: "Hotkey plays a copied video link instead of toggling the panel", target: self, action: #selector(clipboardHotkeyChanged))
        clipboardHotkeyCheck.state = Prefs.hotkeyPlaysClipboard ? .on : .off
        stack.addArrangedSubview(clipboardHotkeyCheck)

        browserTabsCheck = NSButton(checkboxWithTitle: "Show videos open in browser tabs (Safari, Chrome, Brave, Edge, Arc)", target: self, action: #selector(browserTabsChanged))
        browserTabsCheck.state = Prefs.showBrowserTabs ? .on : .off
        stack.addArrangedSubview(browserTabsCheck)
        let access = NSButton(title: "Allow Browser Access…", target: self, action: #selector(allowBrowserAccess)); access.bezelStyle = .rounded
        accessLabel = note("macOS asks once per running browser to let Watch see its video tabs.")
        let accessRow = NSStackView(views: [access, accessLabel]); accessRow.spacing = 8; accessRow.alignment = .centerY
        stack.addArrangedSubview(accessRow)

        nowPlayingCheck = NSButton(checkboxWithTitle: "Show what's playing in other apps (Music, Spotify, browsers…) with its artwork", target: self, action: #selector(nowPlayingChanged))
        nowPlayingCheck.state = Prefs.showNowPlaying ? .on : .off
        stack.addArrangedSubview(nowPlayingCheck)
        tickerCheck = NSButton(checkboxWithTitle: "Show the playing song and artist in the menu bar (one small scrolling line)", target: self, action: #selector(tickerChanged))
        tickerCheck.state = Prefs.showTicker ? .on : .off
        stack.addArrangedSubview(tickerCheck)
        pauseMusicCheck = NSButton(checkboxWithTitle: "Pause Music or Spotify while Watch plays", target: self, action: #selector(pauseMusicChanged))
        pauseMusicCheck.state = Prefs.pauseMusicWhilePlaying ? .on : .off
        stack.addArrangedSubview(pauseMusicCheck)
        resumeMusicCheck = NSButton(checkboxWithTitle: "…and play it again when Watch's videos are closed", target: self, action: #selector(resumeMusicChanged))
        resumeMusicCheck.state = Prefs.resumeMusicAfter ? .on : .off
        resumeMusicCheck.isEnabled = Prefs.pauseMusicWhilePlaying
        let resumeRow = NSStackView(views: [resumeMusicCheck]); resumeRow.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 0)
        stack.addArrangedSubview(resumeRow)

        dirField = NSTextField(string: Prefs.downloadDir); dirField.isEditable = false
        dirField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseDir)); choose.bezelStyle = .rounded
        let dirRow = NSStackView(views: [label("Download to:"), dirField, choose]); dirRow.spacing = 8; dirRow.alignment = .firstBaseline
        stack.addArrangedSubview(dirRow)
        askDirCheck = NSButton(checkboxWithTitle: "Ask where to save each download", target: self, action: #selector(askDirChanged))
        askDirCheck.state = Prefs.askDownloadDir ? .on : .off
        stack.addArrangedSubview(askDirCheck)

        loginCheck = NSButton(checkboxWithTitle: "Launch at login", target: self, action: #selector(loginChanged))
        loginCheck.state = currentLogin() ? .on : .off
        stack.addArrangedSubview(loginCheck)
        updateButton = NSButton(title: "Media Tool Updates…", target: self, action: #selector(updateNow)); updateButton.bezelStyle = .rounded
        updateLabel = NSTextField(labelWithString: "Media tools are included. Install a newer Watch to update them.")
        updateLabel.font = .systemFont(ofSize: 11); updateLabel.textColor = .secondaryLabelColor
        let updRow = NSStackView(views: [updateButton, updateLabel]); updRow.spacing = 8; updRow.alignment = .firstBaseline
        stack.addArrangedSubview(updRow)

        // YouTube sign-in — History and Playlists (••• menu) use this browser's signed-in YouTube session.
        stack.setCustomSpacing(20, after: updRow)
        stack.addArrangedSubview(section("YouTube Account"))
        ytStatus = NSTextField(labelWithString: ""); ytStatus.font = .systemFont(ofSize: 12, weight: .medium)
        stack.addArrangedSubview(row("Status:", ytStatus))
        signInButton = NSButton(title: "Sign In…", target: self, action: #selector(openSignIn)); signInButton.bezelStyle = .rounded
        signOutButton = NSButton(title: "Sign Out", target: self, action: #selector(signOut)); signOutButton.bezelStyle = .rounded
        let check = NSButton(title: "Check", target: self, action: #selector(checkSignIn)); check.bezelStyle = .rounded
        let spacer = NSView(); spacer.widthAnchor.constraint(equalToConstant: 120).isActive = true
        let acctButtons = NSStackView(views: [spacer, signInButton, signOutButton, check]); acctButtons.spacing = 8
        stack.addArrangedSubview(acctButtons)
        cookiePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        // 4.0: every browser yt-dlp can read; the ones with a sign-in store on this Mac say so.
        let here = Set(BrowserCookies.installedHere().map { $0.browser.key })
        cookiePopup.addItems(withTitles: ["Automatic: any browser with a sign-in"] + BrowserCookies.browsers.map { here.contains($0.key) ? $0.name : "\($0.name) (no sign-in found)" })
        cookiePopup.target = self; cookiePopup.action = #selector(cookieChanged)
        stack.addArrangedSubview(row("Signed in via:", cookiePopup))
        accountField = NSTextField(string: Prefs.youtubeAccount)
        accountField.placeholderString = "Optional: account email (if signed into several)"
        accountField.delegate = self; accountField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        stack.addArrangedSubview(row("Account:", accountField))
        profileField = NSTextField(string: Prefs.browserProfile)
        profileField.placeholderString = "Default, Profile 1, … (Chrome, Brave, Edge…)"
        profileField.delegate = self; profileField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        stack.addArrangedSubview(row("Browser profile:", profileField))
        signInLabel = note("Watch never sees your password — it uses the YouTube sign-in from that browser for History and Playlists. Sign Out only disconnects Watch; your browser stays signed in.")
        let signRow = NSStackView(views: [label(""), signInLabel]); signRow.spacing = 10
        stack.addArrangedSubview(signRow)

        stack.setCustomSpacing(20, after: signRow)
        let guide = NSButton(title: "Setup Guide…", target: self, action: #selector(openGuide)); guide.bezelStyle = .rounded
        let guideRow = NSStackView(views: [guide, note("Start watching, connect YouTube, and check the included media tools.")])
        guideRow.spacing = 8; guideRow.alignment = .centerY
        stack.addArrangedSubview(guideRow)
    }
    @objc private func openGuide() { app?.openWelcome() }
    private static let cookieKeys = ["auto"] + BrowserCookies.browsers.map { $0.key }
    @objc private func cookieChanged() { Prefs.cookieSource = Self.cookieKeys[max(0, cookiePopup.indexOfSelectedItem)]; refreshYouTube() }
    func controlTextDidChange(_ n: Notification) {
        guard let f = n.object as? NSTextField else { return }
        if f === accountField { Prefs.youtubeAccount = f.stringValue }
        if f === profileField { Prefs.browserProfile = f.stringValue }
    }
    @objc private func openSignIn() { app?.openYouTubeSignIn() }
    @objc private func signOut() {
        Prefs.youtubeConnected = false
        NotificationCenter.default.post(name: .watchYouTubeAccountChanged, object: nil)
    }
    @objc private func checkSignIn() {
        ytStatus.stringValue = "Checking…"; ytStatus.textColor = .secondaryLabelColor
        YouTube.checkSignIn { [weak self] ok, err in
            guard let self = self else { return }
            if ok {
                Prefs.youtubeConnected = true
                NotificationCenter.default.post(name: .watchYouTubeAccountChanged, object: nil)
            } else {
                self.ytStatus.stringValue = "Couldn't read YouTube from \(Prefs.cookieBrowserName) — try Sign In…"
                self.ytStatus.textColor = .systemOrange
                self.signInLabel.stringValue = String(err.replacingOccurrences(of: "ERROR: ", with: "").prefix(160))
            }
        }
    }
    @objc private func allowBrowserAccess() {
        app?.mediaMonitor.requestAccessForRunningBrowsers { [weak self] asked in
            self?.accessLabel.stringValue = asked == 0 ? "No running browser is waiting for access." : "Asked \(asked) browser(s)."
        }
    }
    @objc private func chooseDir() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        p.directoryURL = URL(fileURLWithPath: Prefs.downloadDir)
        if p.runModal() == .OK, let u = p.url { Prefs.downloadDir = u.path; dirField.stringValue = u.path }
    }
    @objc private func askDirChanged() { Prefs.askDownloadDir = (askDirCheck.state == .on) }
    @objc private func clipboardHotkeyChanged() { Prefs.hotkeyPlaysClipboard = (clipboardHotkeyCheck.state == .on) }
    @objc private func browserTabsChanged() { Prefs.showBrowserTabs = (browserTabsCheck.state == .on); app?.mediaSettingsChanged() }
    @objc private func nowPlayingChanged() { Prefs.showNowPlaying = (nowPlayingCheck.state == .on); app?.nowPlayingSettingsChanged() }
    @objc private func tickerChanged() { Prefs.showTicker = (tickerCheck.state == .on); app?.tickerSettingChanged() }
    @objc private func pauseMusicChanged() {
        Prefs.pauseMusicWhilePlaying = (pauseMusicCheck.state == .on)
        resumeMusicCheck.isEnabled = Prefs.pauseMusicWhilePlaying
    }
    @objc private func resumeMusicChanged() { Prefs.resumeMusicAfter = (resumeMusicCheck.state == .on) }
    @objc private func loginChanged() { app?.toggleLoginItem(); loginCheck.state = currentLogin() ? .on : .off }
    @objc private func updateNow() { showMediaToolUpdateHelp() }
}

extension Notification.Name { static let watchYouTubeAccountChanged = Notification.Name("watchYouTubeAccountChanged") }
