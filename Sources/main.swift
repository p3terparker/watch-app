// ============================================================================
// Watch — "plays any video" menu-bar player  (v3, reworked from the YouTube-only mini-player)
// ----------------------------------------------------------------------------
// Click the menu-bar icon (or ⌥⌘Y) for a small control panel with one field: type to search YouTube,
// or paste any video link (YouTube, live streams, or anything yt-dlp can resolve) and press Return.
// Below it: Recent Links (copied and played videos, with resume bars), downloads, and the videos
// open in your browser tabs. Drop a link or file onto the menu-bar icon to play it; copy a video
// link and press the hotkey to play it immediately; download any video or its audio.
// Everything plays natively in AVKit: yt-dlp resolves the stream, YouTube's split HD video+audio
// is bridged into an HLS playlist, live streams use their HLS manifest. The YouTube IFrame embed
// is only a fallback for when yt-dlp can't resolve a link.
// Standalone native macOS app; built with swiftc and locally ad-hoc signed.
// ============================================================================

import Cocoa
import WebKit
import Carbon
import ServiceManagement
import AVKit
import AVFoundation

// The code lives in topic files beside this one (see MAP.md); this file only starts the app.

// MARK: - Entry point
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
