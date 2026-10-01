import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        if CommandLine.arguments.contains("--selftest") { selfTest(); return }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true } // borderless windows can't by default
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var store: Store!

    func applicationDidFinishLaunching(_ note: Notification) {
        let screen = NSScreen.main!
        window = KeyWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        store = Store()
        let host = NSHostingView(rootView: Fitted(store: store))
        host.sizingOptions = [] // otherwise the window grows to fit content (e.g. the expanded reminders list) past the screen
        window.contentView = host
        window.setFrame(screen.frame, display: true)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.5; window.animator().alphaValue = 1 }
        NSApp.presentationOptions = [.hideDock, .hideMenuBar]
        NSApp.activate()
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [unowned self] event in
            guard event.keyCode == 53 else { return event } // Esc: close the article, else quit
            if store.selected != nil { store.select(nil) } else { NSApp.terminate(nil) }
            return nil
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.3; window.animator().alphaValue = 0 }) {
            app.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

// MARK: - Layout

let bg = Color(red: 0.05, green: 0.06, blue: 0.08)
let card = Color.white.opacity(0.05)
let dim = Color.white.opacity(0.55)

// ponytail: the layout is drawn for a 2560×1080 ultrawide and scaled to fit any other screen (letterboxed on 16:9/16:10).
// A layout that reflows per aspect ratio is the upgrade if the bars bother you.
let designSize = CGSize(width: 2560, height: 1080)

struct Fitted: View {
    let store: Store

    var body: some View {
        GeometryReader { geo in
            Dashboard(store: store)
                .frame(width: designSize.width, height: designSize.height)
                .scaleEffect(min(geo.size.width / designSize.width, geo.size.height / designSize.height))
                .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(bg)
    }
}

struct Dashboard: View {
    let store: Store

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            HStack(alignment: .top, spacing: 36) {
                ClockWeather(now: ctx.date, store: store).frame(width: 620)
                Agenda(now: ctx.date, store: store).frame(width: 620)
                RemindersPanel(now: ctx.date, store: store).frame(width: 480)
                NewsPanel(now: ctx.date, store: store).frame(maxWidth: .infinity)
            }
            .padding(48)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .animation(.smooth(duration: 0.5), value: store.reminders)
            .animation(.smooth(duration: 0.5), value: store.events.map(\.id))
            .animation(.smooth(duration: 0.5), value: store.headlines + store.tech)
            .animation(.smooth(duration: 0.5), value: store.briefing)
            .animation(.smooth(duration: 0.5), value: store.weather?.current.temperature2M)
        }
        .foregroundStyle(.white)
        .background(bg)
        .overlay(alignment: .topTrailing) {
            Button { NSApp.terminate(nil) } label: {
                Image(systemName: "xmark").font(.system(size: 20, weight: .semibold))
                    .frame(width: 48, height: 48).background(card, in: Circle())
            }
            .buttonStyle(PressStyle()).foregroundStyle(dim).padding(14)
        }
        .overlay {
            if let h = store.selected {
                ZStack {
                    Color.black.opacity(0.65).onTapGesture { store.select(nil) }
                    ArticleDetail(store: store, h: h)
                }
                .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
    }
}

struct Panel<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.system(size: 30, weight: .semibold))
                Spacer()
                if let subtitle { Text(subtitle).font(.system(size: 20)).foregroundStyle(dim) }
            }
            content
        }
        .padding(28)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(card, in: RoundedRectangle(cornerRadius: 24))
    }
}

struct Note: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 20)).foregroundStyle(dim) }
}

// MARK: - Clock + weather

struct ClockWeather: View {
    let now: Date
    let store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 0) {
                Text(greeting).font(.system(size: 30)).foregroundStyle(dim)
                Text(now, format: .dateTime.hour().minute())
                    .font(.system(size: 190, weight: .thin)).monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.smooth, value: Calendar.current.component(.minute, from: now))
                    .minimumScaleFactor(0.5).lineLimit(1)
                Text(now, format: .dateTime.weekday(.wide).day().month(.wide))
                    .font(.system(size: 40, weight: .medium))
            }
            if let w = store.weather { weather(w) }
            else { Panel(title: "Weather") { Note(text: store.weatherFailed ? "Weather unavailable" : "Loading…") } }
        }
    }

    var greeting: String {
        switch Calendar.current.component(.hour, from: now) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        default: "Good evening"
        }
    }

    @ViewBuilder func weather(_ w: Weather) -> some View {
        let info = weatherInfo(w.current.weatherCode, day: w.current.isDay == 1)
        let upcoming = w.hourly.time.indices.filter { w.hourly.time[$0] > now.timeIntervalSince1970 - 3600 }.prefix(8)
        Panel(title: info.label) {
            HStack(spacing: 28) {
                Image(systemName: info.symbol).symbolRenderingMode(.multicolor).font(.system(size: 96))
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(Int(w.current.temperature2M.rounded()))°").font(.system(size: 88, weight: .light))
                        .contentTransition(.numericText())
                    Text("Feels like \(Int(w.current.apparentTemperature.rounded()))°").font(.system(size: 22)).foregroundStyle(dim)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 8) {
                    Text("H \(Int(w.daily.temperature2MMax[0].rounded()))°  L \(Int(w.daily.temperature2MMin[0].rounded()))°")
                    Label("\(w.daily.precipitationProbabilityMax[0] ?? 0)% rain", systemImage: "umbrella.fill")
                    Label(Date(timeIntervalSince1970: w.daily.sunrise[0]).formatted(date: .omitted, time: .shortened), systemImage: "sunrise.fill")
                    Label(Date(timeIntervalSince1970: w.daily.sunset[0]).formatted(date: .omitted, time: .shortened), systemImage: "sunset.fill")
                }
                .font(.system(size: 22)).foregroundStyle(dim)
            }
            Divider().overlay(Color.white.opacity(0.1))
            HStack(spacing: 0) {
                ForEach(Array(upcoming), id: \.self) { i in
                    VStack(spacing: 10) {
                        Text(Date(timeIntervalSince1970: w.hourly.time[i]), format: .dateTime.hour())
                            .font(.system(size: 18)).foregroundStyle(dim)
                        Image(systemName: weatherInfo(w.hourly.weatherCode[i], day: w.hourly.isDay[i] == 1).symbol)
                            .symbolRenderingMode(.multicolor).font(.system(size: 28)).frame(height: 34)
                        Text("\(Int(w.hourly.temperature2M[i].rounded()))°").font(.system(size: 22, weight: .medium))
                        Text("\(w.hourly.precipitationProbability[i] ?? 0)%").font(.system(size: 15)).foregroundStyle(.cyan.opacity(0.8))
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }
}

// MARK: - Calendar

struct Agenda: View {
    let now: Date
    let store: Store

    var body: some View {
        let allDay = store.events.filter(\.allDay)
        let timed = store.events.filter { !$0.allDay }
        let next = timed.first { $0.start > now }
        Panel(title: "Today", subtitle: next.map { "Next in \(until($0.start))" }) {
            if let note = store.calendarNote { Note(text: note) }
            else if store.events.isEmpty { Note(text: "Nothing on the calendar today") }
            if !allDay.isEmpty {
                FlowChips(events: allDay)
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(timed.prefix(11)) { e in
                    let live = e.start <= now && e.end > now
                    HStack(alignment: .top, spacing: 16) {
                        RoundedRectangle(cornerRadius: 3).fill(e.color).frame(width: 6)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(e.start.formatted(date: .omitted, time: .shortened)) – \(e.end.formatted(date: .omitted, time: .shortened))")
                                .font(.system(size: 18)).foregroundStyle(dim)
                            Text(e.title).font(.system(size: 26, weight: .medium)).lineLimit(1)
                            if let loc = e.location {
                                Text(loc).font(.system(size: 17)).foregroundStyle(dim).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                        if live { Text("NOW").font(.system(size: 15, weight: .bold)).padding(.horizontal, 10).padding(.vertical, 4).background(e.color, in: Capsule()) }
                    }
                    .fixedSize(horizontal: false, vertical: true) // keeps the colour bar from stretching the row
                    .padding(12)
                    .background(live ? e.color.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 14))
                    .opacity(e.end <= now ? 0.4 : 1)
                }
                if timed.count > 11 { Note(text: "+\(timed.count - 11) more") }
            }
        }
    }

    func until(_ date: Date) -> String {
        let mins = Int(date.timeIntervalSince(now) / 60)
        return mins < 60 ? "\(mins) min" : "\(mins / 60) h \(mins % 60) min"
    }
}

struct FlowChips: View {
    let events: [CalEvent]
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(events) { e in
                Label(e.title, systemImage: "calendar").font(.system(size: 20, weight: .medium)).lineLimit(1)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(e.color.opacity(0.25), in: Capsule())
            }
        }
    }
}

// MARK: - Reminders

struct RemindersPanel: View {
    let now: Date
    let store: Store

    var body: some View {
        let reminders = store.reminders ?? []
        Panel(title: "Reminders", subtitle: reminders.isEmpty ? nil : "\(reminders.count)") {
            if let note = store.remindersNote { Note(text: note) }
            else if store.reminders == nil { Note(text: "Loading…") }
            else if reminders.isEmpty { Note(text: "All clear") }
            ScrollView { list(expanded ? reminders[...] : reminders.prefix(maxRows)) }
                .scrollDisabled(!expanded)
                .scrollIndicators(.hidden)
                .fixedSize(horizontal: false, vertical: !expanded) // collapsed: hug content; expanded: fill the column
            if reminders.count > maxRows {
                Button(expanded ? "Show less" : "+\(reminders.count - maxRows) more") {
                    withAnimation(.snappy(duration: 0.4)) { expanded.toggle() }
                }
                .buttonStyle(MoreButton())
            }
        }
    }

    @State private var expanded = false
    private let maxRows = 12

    func list(_ items: some RandomAccessCollection<Reminder>) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(items)) { r in
                let overdue = r.due.map { isDateOnly($0) ? $0 < Calendar.current.startOfDay(for: now) : $0 < now } ?? false
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "circle").font(.system(size: 22)).foregroundStyle(overdue ? .red : dim)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.title).font(.system(size: 23)).lineLimit(expanded ? 2 : 1)
                        if let due = r.due {
                            Text(dueText(due, overdue: overdue)).font(.system(size: 17)).foregroundStyle(overdue ? .red : dim)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    // ponytail: a 12:00 am due time is treated as "no time set", which is how Shortcuts prints date-only reminders.
    func isDateOnly(_ due: Date) -> Bool { due == Calendar.current.startOfDay(for: due) }

    func dueText(_ due: Date, overdue: Bool) -> String {
        let time = !Calendar.current.isDateInToday(due) ? due.formatted(.dateTime.weekday().day().month())
            : isDateOnly(due) ? "Today" : due.formatted(date: .omitted, time: .shortened)
        return overdue ? "Overdue · \(time)" : time
    }
}

struct MoreButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 20, weight: .medium)).foregroundStyle(.white.opacity(0.8))
            .contentTransition(.interpolate)
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(Color.white.opacity(0.1), in: Capsule())
            .contentShape(Capsule())
            .modifier(PressFeedback(pressed: configuration.isPressed))
    }
}

/// Plain button with press/hover feedback.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(PressFeedback(pressed: configuration.isPressed))
    }
}

struct PressFeedback: ViewModifier {
    let pressed: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .brightness(hovering ? 0.12 : 0)
            .scaleEffect(pressed ? 0.94 : hovering ? 1.03 : 1)
            .animation(.snappy(duration: 0.2), value: pressed)
            .animation(.snappy(duration: 0.2), value: hovering)
            .onHover { hovering = $0 }
    }
}

// MARK: - News

struct NewsPanel: View {
    let now: Date
    let store: Store

    var body: some View {
        VStack(spacing: 20) {
            if store.briefingNote != "no key" {
                Panel(title: "Briefing", subtitle: "Gemini") {
                    if store.briefing.isEmpty { Note(text: store.briefingNote ?? "Summarising…") }
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(store.briefing, id: \.self) { b in
                            HStack(alignment: .firstTextBaseline, spacing: 12) {
                                Circle().fill(.cyan).frame(width: 8, height: 8)
                                Text(b).font(.system(size: 21)).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
            HStack(alignment: .top, spacing: 20) {
                headlines("Headlines", store.headlines)
                headlines("Tech", store.tech)
            }
        }
    }

    func headlines(_ title: String, _ items: [Headline]) -> some View {
        Panel(title: title) {
            if items.isEmpty { Note(text: store.newsFailed ? "News unavailable" : "Loading…") }
            VStack(alignment: .leading, spacing: 14) {
                ForEach(items.prefix(store.briefing.isEmpty ? 7 : 4)) { h in
                    Button { store.select(h) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(h.title).font(.system(size: 20, weight: .medium)).lineLimit(3)
                                .multilineTextAlignment(.leading)
                            Text([h.source, h.date.map { $0.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)) }]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.system(size: 15)).foregroundStyle(dim)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                }
            }
        }
    }
}
