import AppKit
import EventKit
import Observation
import SwiftUI

// MARK: - Models

// convertFromSnakeCase maps "temperature_2m" to "temperature2M", hence the odd names.
struct Weather: Decodable {
    struct Current: Decodable { let temperature2M, apparentTemperature: Double; let weatherCode, isDay: Int }
    struct Hourly: Decodable { let time: [TimeInterval]; let temperature2M: [Double]; let precipitationProbability: [Int?]; let weatherCode, isDay: [Int] }
    struct Daily: Decodable { let temperature2MMax, temperature2MMin: [Double]; let sunrise, sunset: [TimeInterval]; let precipitationProbabilityMax: [Int?] }
    let current: Current
    let hourly: Hourly
    let daily: Daily
}

struct CalEvent: Identifiable {
    let id: String
    let title: String
    let location: String?
    let start, end: Date
    let allDay: Bool
    let color: Color
}

struct Reminder: Identifiable, Equatable {
    var id: String { title + (due?.description ?? "") }
    let title: String
    let due: Date?
}

struct Headline: Identifiable, Equatable {
    var id: String { link.isEmpty ? title : link }
    var title: String
    var link: String
    var date: Date?
    var source: String
    var summary = "" // feed's description, tags stripped
}

// MARK: - Store

@MainActor @Observable
final class Store {
    var weather: Weather?
    var weatherFailed = false
    var events: [CalEvent] = []
    var calendarNote: String?
    var reminders: [Reminder]? // nil until the first shortcut run finishes
    var remindersNote: String?
    var headlines: [Headline] = []
    var tech: [Headline] = []
    var newsFailed = false
    var briefing: [String] = []
    var briefingNote: String?
    var selected: Headline?
    var outlines: [String: Outline.State] = [:] // by Headline.id
    // ponytail: never pruned; a day's worth of headlines is a few hundred small structs.
    var known: [String: Headline] = [:] // by pageID, so QR links survive a news refresh
    private var server: PageServer?

    private let eventStore = EKEventStore()
    private var lastBriefing: Date?

    init() {
        server = PageServer(port: Config.pagePort) { [weak self] path in self?.page(for: path) }
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: eventStore, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.loadCalendar() }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Timer.scheduledTimer(withTimeInterval: 600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refresh() }
        }
        Task {
            if (try? await eventStore.requestFullAccessToEvents()) != true {
                calendarNote = "No calendar access. Enable it in System Settings › Privacy › Calendars."
            }
            await refresh()
        }
    }

    func refresh() async {
        loadCalendar()
        async let w: Void = loadWeather()
        async let r: Void = loadReminders() // the shortcut is slow; don't make the briefing wait for it
        await loadNews()
        await loadBriefing()
        _ = await (w, r)
    }

    func loadCalendar() {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        let start = Calendar.current.startOfDay(for: .now)
        let end = Calendar.current.date(byAdding: .day, value: 1, to: start)!
        let all = eventStore.calendars(for: .event)
        let chosen = Config.calendars.isEmpty ? nil : all.filter { Config.calendars.contains($0.title) }
        guard chosen?.isEmpty != true else {
            events = []
            calendarNote = "No calendar matches Config.calendars. Yours: " + Set(all.map(\.title)).sorted().joined(separator: ", ")
            return
        }
        let pred = eventStore.predicateForEvents(withStart: start, end: end, calendars: chosen)
        events = eventStore.events(matching: pred)
            .sorted { $0.startDate < $1.startDate }
            .map { CalEvent(id: $0.calendarItemIdentifier + $0.startDate.description, title: $0.title ?? "",
                            location: $0.location?.isEmpty == false ? $0.location : nil,
                            start: $0.startDate, end: $0.endDate, allDay: $0.isAllDay, color: Color(nsColor: $0.calendar.color)) }
        calendarNote = nil
    }

    func loadWeather() async {
        var c = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
        c.queryItems = [
            .init(name: "latitude", value: "\(Config.latitude)"), .init(name: "longitude", value: "\(Config.longitude)"),
            .init(name: "current", value: "temperature_2m,apparent_temperature,weather_code,is_day"),
            .init(name: "hourly", value: "temperature_2m,precipitation_probability,weather_code,is_day"),
            .init(name: "daily", value: "temperature_2m_max,temperature_2m_min,sunrise,sunset,precipitation_probability_max"),
            .init(name: "temperature_unit", value: Config.temperatureUnit),
            .init(name: "timezone", value: "auto"), .init(name: "timeformat", value: "unixtime"), .init(name: "forecast_days", value: "2"),
        ]
        do {
            let (data, _) = try await URLSession.shared.data(from: c.url!)
            weather = try decodeWeather(data)
            weatherFailed = false
        } catch {
            weatherFailed = weather == nil
        }
    }

    func loadReminders() async {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("dashboard-reminders.txt")
        try? FileManager.default.removeItem(at: out)
        let (status, err) = await run("/usr/bin/shortcuts", ["run", Config.remindersShortcut, "--output-path", out.path])
        guard status == 0, let text = try? String(contentsOf: out, encoding: .utf8) else {
            remindersNote = "Couldn't run the “\(Config.remindersShortcut)” shortcut. \(err.trimmingCharacters(in: .whitespacesAndNewlines))"
            return
        }
        reminders = parseReminders(text)
        remindersNote = nil
    }

    func loadNews() async {
        async let h = fetchFeeds(Config.headlineFeeds)
        async let t = fetchFeeds(Config.techFeeds)
        let (hs, ts) = await (h, t)
        if !hs.isEmpty { headlines = hs }
        if !ts.isEmpty { tech = ts }
        for h in hs + ts { known[pageID(h)] = h }
        newsFailed = headlines.isEmpty && tech.isEmpty
    }

    func loadBriefing() async {
        // ponytail: at most hourly, free tier allows far more.
        if let last = lastBriefing, Date.now.timeIntervalSince(last) < 3600 { return }
        let titles = (headlines.prefix(15) + tech.prefix(10)).map { "- \($0.title) (\($0.source))" }
        guard !titles.isEmpty else { return }
        guard let key = await geminiKey() else { briefingNote = "no key"; return }

        let prompt = """
        These are this morning's news headlines:
        \(titles.joined(separator: "\n"))

        Write exactly 5 terse bullet points (max 20 words each) covering what I should know this morning. \
        Prioritise major world events, then notable tech. Output only the bullets, each starting with "- ".
        """
        do {
            briefing = parseBullets(try await gemini(prompt, key: key))
            briefingNote = nil
            lastBriefing = .now
        } catch {
            briefingNote = briefing.isEmpty ? "Briefing unavailable: \(error.localizedDescription)" : nil
        }
    }
}

// MARK: - Helpers (free functions so --selftest can hit them)

func decodeWeather(_ data: Data) throws -> Weather {
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return try d.decode(Weather.self, from: data)
}

func weatherInfo(_ code: Int, day: Bool = true) -> (symbol: String, label: String) {
    switch code {
    case 0: (day ? "sun.max.fill" : "moon.stars.fill", "Clear")
    case 1, 2: (day ? "cloud.sun.fill" : "cloud.moon.fill", code == 1 ? "Mostly clear" : "Partly cloudy")
    case 3: ("cloud.fill", "Overcast")
    case 45, 48: ("cloud.fog.fill", "Fog")
    case 51...57: ("cloud.drizzle.fill", "Drizzle")
    case 61...67, 80...82: ("cloud.rain.fill", "Rain")
    case 71...77, 85, 86: ("cloud.snow.fill", "Snow")
    case 95...99: ("cloud.bolt.rain.fill", "Thunderstorm")
    default: ("cloud.fill", "—")
    }
}

/// Shortcut output: one reminder per line, `Title || due date` (date part optional).
/// Due date is ISO 8601 or Shortcuts' default en-AU text, e.g. "29/9/2026, 12:00 am".
func parseReminders(_ text: String) -> [Reminder] {
    let iso = ISO8601DateFormatter()
    let au = DateFormatter()
    au.locale = Locale(identifier: "en_AU")
    au.dateFormat = "d/M/yyyy, h:mm a"
    var seen = Set<String>()
    return text.split(whereSeparator: \.isNewline).compactMap { line in
        let parts = line.components(separatedBy: "||")
        let title = parts[0].trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return nil }
        // Shortcuts puts a narrow no-break space before am/pm.
        let raw = parts.count > 1 ? parts[1].replacingOccurrences(of: "\u{202F}", with: " ").trimmingCharacters(in: .whitespaces) : ""
        let r = Reminder(title: title, due: iso.date(from: raw) ?? au.date(from: raw))
        return seen.insert(r.id).inserted ? r : nil // same title + same due = duplicate
    }
    .sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
}

func parseBullets(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { $0.hasPrefix("-") || $0.hasPrefix("*") || $0.hasPrefix("•") }
        .map { String($0.dropFirst()).trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "") }
}

func geminiKey() async -> String? {
    let (status, key) = await run("/usr/bin/security", ["find-generic-password", "-s", Config.keychainService, "-a", "gemini", "-w"])
    let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
    return status == 0 && !k.isEmpty ? k : nil
}

func gemini(_ prompt: String, key: String, json: Bool = false) async throws -> String {
    var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(Config.geminiModel):generateContent")!)
    req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
    var body: [String: Any] = ["contents": [["parts": [["text": prompt]]]]]
    if json { body["generationConfig"] = ["responseMimeType": "application/json"] }
    req.httpBody = try JSONSerialization.data(withJSONObject: body)
    let (data, resp) = try await URLSession.shared.data(for: req)
    guard (resp as? HTTPURLResponse)?.statusCode == 200, let text = geminiText(data) else {
        throw NSError(domain: "Gemini", code: 0, userInfo: [NSLocalizedDescriptionKey: String(decoding: data.prefix(200), as: UTF8.self)])
    }
    return text
}

func geminiText(_ data: Data) -> String? {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let parts = ((json["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]]
    else { return nil }
    return parts.compactMap { $0["text"] as? String }.joined()
}

func run(_ path: String, _ args: [String]) async -> (Int32, String) {
    await Task.detached {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return (-1, "\(error)") }
        // A hung shortcut would otherwise block every later refresh.
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) { if p.isRunning { p.terminate() } }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: p.terminationStatus == 0 ? data : errData, as: UTF8.self))
    }.value
}

func fetchFeeds(_ feeds: [(String, String)]) async -> [Headline] {
    await withTaskGroup(of: [Headline].self) { group in
        for (source, url) in feeds {
            group.addTask {
                guard let (data, _) = try? await URLSession.shared.data(from: URL(string: url)!) else { return [] }
                return parseFeed(data, source: source)
            }
        }
        var all: [Headline] = []
        for await items in group { all += items }
        var seen = Set<String>()
        return all
            .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            .filter { seen.insert($0.title.lowercased()).inserted }
    }
}

/// Parses RSS 2.0 (`item`) and Atom (`entry`) feeds.
func parseFeed(_ data: Data, source: String) -> [Headline] {
    final class Delegate: NSObject, XMLParserDelegate {
        var items: [Headline] = []
        var current: Headline?
        var text = ""
        let source: String
        init(source: String) { self.source = source }

        func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
            if name == "item" || name == "entry" { current = Headline(title: "", link: "", date: nil, source: source) }
            if name == "link", let href = attributes["href"], current?.link.isEmpty == true { current?.link = href }
            text = ""
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ p: XMLParser, foundCDATA d: Data) { text += String(decoding: d, as: UTF8.self) }
        func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard current != nil else { return }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "title": current?.title = t
            case "link" where !t.isEmpty: current?.link = t
            case "pubDate", "published", "updated", "dc:date": if current?.date == nil { current?.date = parseDate(t) }
            case "description", "summary": if current?.summary.isEmpty == true { current?.summary = stripHTML(t) }
            case "item", "entry": if let c = current, !c.title.isEmpty { items.append(c) }; current = nil
            default: break
            }
        }
    }
    let d = Delegate(source: source)
    let p = XMLParser(data: data)
    p.delegate = d
    p.parse()
    return d.items
}

func parseDate(_ s: String) -> Date? {
    if let d = ISO8601DateFormatter().date(from: s) { return d }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    for fmt in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz"] {
        f.dateFormat = fmt
        if let d = f.date(from: s) { return d }
    }
    return nil
}

func selfTest() {
    let rss = #"<rss><channel><title>Feed</title><item><title>Hello</title><link>https://a</link><description><![CDATA[<p>Big &amp; news</p>]]></description><pubDate>Tue, 29 Sep 2026 10:00:00 GMT</pubDate></item></channel></rss>"#
    let atom = #"<feed xmlns="http://www.w3.org/2005/Atom"><title>F</title><entry><title><![CDATA[World]]></title><link rel="alternate" href="https://b"/><updated>2026-09-29T11:00:00Z</updated></entry></feed>"#
    let r = parseFeed(Data(rss.utf8), source: "X")
    precondition(r.count == 1 && r[0].title == "Hello" && r[0].link == "https://a" && r[0].date != nil && r[0].summary == "Big & news", "rss: \(r)")
    let a = parseFeed(Data(atom.utf8), source: "Y")
    precondition(a.count == 1 && a[0].title == "World" && a[0].link == "https://b" && a[0].date != nil, "atom: \(a)")

    let rem = parseReminders("Pay rent||2026-09-30T09:00:00+10:00\nCall mum\nBins || 29/9/2026, 12:00\u{202F}am\nQuiz || \nBins || 29/9/2026, 12:00\u{202F}am\nBins || 30/9/2026, 12:00\u{202F}am\n\n")
    precondition(rem.map(\.title) == ["Bins", "Bins", "Pay rent", "Call mum", "Quiz"] && rem[0].due != nil && rem[3].due == nil, "reminders: \(rem)")

    precondition(parseBullets("Intro\n- One\n* **Two**\n• Three") == ["One", "Two", "Three"])
    precondition(geminiText(Data(#"{"candidates":[{"content":{"parts":[{"text":"- a"}]}}]}"#.utf8)) == "- a")
    precondition(weatherInfo(0).symbol == "sun.max.fill" && weatherInfo(0, day: false).symbol == "moon.stars.fill" && weatherInfo(63).label == "Rain")

    let w = try? decodeWeather(Data(#"{"current":{"temperature_2m":15.6,"apparent_temperature":13.9,"weather_code":0,"is_day":1},"hourly":{"time":[0],"temperature_2m":[1],"precipitation_probability":[null],"weather_code":[3],"is_day":[0]},"daily":{"temperature_2m_max":[20],"temperature_2m_min":[10],"sunrise":[0],"sunset":[0],"precipitation_probability_max":[5]}}"#.utf8))
    precondition(w?.current.temperature2M == 15.6 && w?.hourly.precipitationProbability.first == .some(nil), "weather")
    articleSelfTest()
    print("selftest ok")
}
