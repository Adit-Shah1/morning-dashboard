import Foundation

// Everything you're likely to change lives here. Edit, then run ./build.sh again.
enum Config {
    // Weather location (default: Melbourne). Look yours up at https://www.latlong.net
    static let latitude = -37.81
    static let longitude = 144.96
    static let temperatureUnit = "celsius" // or "fahrenheit"

    // Any RSS or Atom feed works: (name shown on screen, feed URL).
    static let headlineFeeds = [
        ("BBC", "https://feeds.bbci.co.uk/news/world/rss.xml"),
        ("NPR", "https://feeds.npr.org/1001/rss.xml"),
    ]
    static let techFeeds = [
        ("The Verge", "https://www.theverge.com/rss/index.xml"),
        ("Ars Technica", "https://feeds.arstechnica.com/arstechnica/index"),
        ("Hacker News", "https://hnrss.org/frontpage"),
    ]

    // Calendars to show, by name as they appear in the Calendar app, e.g. ["Home", "Work"]. Empty shows all of them.
    static let calendars: [String] = []

    // Name of the shortcut that lists your reminders (see README).
    static let remindersShortcut = "Dashboard Reminders"

    static let geminiModel = "gemini-3.5-flash-lite"
    // Keychain item holding the Gemini key (see README).
    static let keychainService = "morning-dashboard"

    // Where the article QR codes point. The default is this Mac's Bonjour name, which works for phones on the same Wi-Fi.
    // Replace with a fixed address (e.g. this Mac's Tailscale IP, "100.x.y.z") to read articles away from home.
    static let pageHost = localHostName()
    static let pagePort: UInt16 = 8765
}
