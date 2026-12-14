import AppKit
import CoreImage.CIFilterBuiltins
import Network
import SwiftUI
import SystemConfiguration

// Tap a headline → AI outline on screen + QR code to the same outline served from this Mac.

struct Outline: Decodable, Equatable {
    let summary: String
    let points: [String]
    let whyItMatters: String

    enum State: Equatable { case loading, done(Outline), failed }
}

extension Store {
    func select(_ h: Headline?) {
        withAnimation(.smooth(duration: 0.35)) { selected = h }
        if let h { startOutline(h) }
    }

    func startOutline(_ h: Headline) {
        guard outlines[h.id] == nil || outlines[h.id] == .failed else { return }
        outlines[h.id] = .loading
        Task { outlines[h.id] = await makeOutline(h).map(Outline.State.done) ?? .failed }
    }

    func pageURL(_ h: Headline) -> String { "http://\(Config.pageHost):\(Config.pagePort)/a/\(pageID(h))" }

    /// The phone hits / for the news list and /a/<pageID> for an article.
    func page(for path: String) -> String? {
        if path == "/" { return indexPage(briefing: briefing, sections: [("Headlines", headlines), ("Tech", tech)]) }
        guard path.hasPrefix("/a/"), let h = known[String(path.dropFirst(3))] else { return nil }
        startOutline(h)
        return articlePage(h, outlines[h.id] ?? .loading)
    }
}

/// This Mac's Bonjour name, e.g. "Someones-MacBook.local". Not ProcessInfo.hostName, which is whatever the network's DHCP handed out.
func localHostName() -> String {
    (SCDynamicStoreCopyLocalHostName(nil) as String?).map { "\($0).local" } ?? "localhost"
}

/// Stable across launches (unlike hashValue), so a QR scanned earlier still resolves.
func pageID(_ h: Headline) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325 // FNV-1a
    for b in h.id.utf8 { hash = (hash ^ UInt64(b)) &* 0x100_0000_01b3 }
    return String(hash, radix: 36)
}

func makeOutline(_ h: Headline) async -> Outline? {
    guard let key = await geminiKey() else { return nil }
    var text = ""
    if let url = URL(string: h.link), url.scheme?.hasPrefix("http") == true {
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 Safari/605.1.15", forHTTPHeaderField: "User-Agent")
        if let (data, _) = try? await URLSession.shared.data(for: req) { text = articleText(String(decoding: data, as: UTF8.self)) }
    }
    let prompt = """
    Headline: \(h.title) (\(h.source))
    Feed summary: \(h.summary)
    Article text (may be empty, partial or include page clutter):
    \(text)

    Write a news outline as JSON with keys "summary" (2-3 sentence overview), "points" (3-5 key facts, each one short sentence) \
    and "why_it_matters" (one sentence). Use only facts from the text above; if it is thin, keep the outline short rather than guessing.
    """
    guard let json = try? await gemini(prompt, key: key, json: true) else { return nil }
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    return try? d.decode(Outline.self, from: Data(json.utf8))
}

// MARK: - HTML

// ponytail: regex text extraction, not a real readability parser. Gemini copes with the leftover clutter.
func articleText(_ html: String) -> String {
    var s = html.replacingOccurrences(of: #"(?is)<(script|style|noscript|svg|figure|nav|footer|header|aside|form)\b.*?</\1>"#, with: " ", options: .regularExpression)
    if let r = s.range(of: #"(?is)<article\b.*?</article>"#, options: .regularExpression), stripHTML(String(s[r])).count > 500 {
        s = String(s[r])
    }
    return String(stripHTML(s).prefix(15000))
}

func stripHTML(_ s: String) -> String {
    var t = s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
    // &amp; last so "&amp;lt;" doesn't decode twice.
    for (e, c) in [("&quot;", "\""), ("&#39;", "'"), ("&#039;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"), ("&nbsp;", " "),
                   ("&#8216;", "‘"), ("&#8217;", "’"), ("&#8220;", "“"), ("&#8221;", "”"), ("&#8211;", "–"), ("&#8212;", "—"), ("&amp;", "&")] {
        t = t.replacingOccurrences(of: e, with: c)
    }
    return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
}

func htmlEscape(_ s: String) -> String {
    s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
}

func articlePage(_ h: Headline, _ state: Outline.State) -> String {
    let e = htmlEscape
    let body = switch state {
    case .loading: "<p class=muted>Generating outline…</p>"
    case .failed: "<p>\(e(h.summary.isEmpty ? "Couldn't generate an outline for this one." : h.summary))</p>"
    case .done(let o): """
        <p class=lead>\(e(o.summary))</p><h2>Key points</h2><ul>\(o.points.map { "<li>\(e($0))</li>" }.joined())</ul>
        <h2>Why it matters</h2><p>\(e(o.whyItMatters))</p>
        """
    }
    let date = h.date.map { " · " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""
    // Only http(s) links, so a feed can't smuggle in a javascript: URL.
    let link = h.link.hasPrefix("http") ? #"<a class=btn href="\#(e(h.link))">Read the full article at \#(e(h.source)) →</a>"# : ""
    return htmlPage(h.title, refresh: state == .loading, """
    <a class=back href="/">← All news</a>
    <div class=src>\(e(h.source))\(e(date))</div><h1>\(e(h.title))</h1>\(body)\(link)
    <p class=ai>Outline written by Gemini from the article. It can make mistakes.</p>
    """)
}

func indexPage(briefing: [String], sections: [(String, [Headline])]) -> String {
    let e = htmlEscape
    let brief = briefing.isEmpty ? "" : "<h2>Briefing</h2><ul>\(briefing.map { "<li>\(e($0))</li>" }.joined())</ul>"
    let lists = sections.filter { !$0.1.isEmpty }.map { name, hs in
        "<h2>\(e(name))</h2><ul class=news>" + hs.map { h in
            let date = h.date.map { " · " + $0.formatted(.relative(presentation: .named)) } ?? ""
            return #"<li><a href="/a/\#(pageID(h))">\#(e(h.title))<small>\#(e(h.source + date))</small></a></li>"#
        }.joined() + "</ul>"
    }.joined()
    return htmlPage("Morning news", "<h1>Morning news</h1>\(brief)\(lists.isEmpty ? "<p class=muted>No news yet.</p>" : lists)")
}

func htmlPage(_ title: String, refresh: Bool = false, _ body: String) -> String {
    """
    <!doctype html><html lang=en><head><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
    \(refresh ? #"<meta http-equiv=refresh content=3>"# : "")<title>\(htmlEscape(title))</title><style>
    :root{color-scheme:light dark;--bg:#fff;--fg:#111827;--muted:#6b7280;--accent:#0891b2}
    @media (prefers-color-scheme:dark){:root{--bg:#0d0f14;--fg:#f3f4f6;--muted:#9ca3af;--accent:#22d3ee}}
    body{margin:0;background:var(--bg);color:var(--fg);font:17px/1.55 -apple-system,system-ui,sans-serif}
    main{max-width:680px;margin:0 auto;padding:28px 16px 48px}
    .src{color:var(--muted);font-size:13px;text-transform:uppercase;letter-spacing:.05em}
    h1{font-size:27px;line-height:1.2;margin:8px 0 18px}
    h2{font-size:13px;text-transform:uppercase;letter-spacing:.06em;color:var(--muted);margin:28px 0 6px}
    .lead{font-size:19px}.muted{color:var(--muted)}ul{padding-left:20px}li{margin:8px 0}
    .btn{display:block;text-align:center;margin-top:32px;padding:14px;border-radius:12px;background:var(--accent);color:#000;font-weight:600;text-decoration:none}
    .ai{margin-top:16px;font-size:13px;color:var(--muted)}
    .back{color:var(--accent);text-decoration:none;font-size:15px}
    .news{list-style:none;padding:0;margin:0}.news li{margin:0}
    .news a{display:block;padding:12px 0;border-bottom:1px solid #8884;color:inherit;text-decoration:none}
    .news small{display:block;margin-top:2px;color:var(--muted);font-size:13px}
    </style></head><body><main>\(body)</main></body></html>
    """
}

// MARK: - Server

/// Minimal HTTP/1.1 server: GET only, one response per connection. Lives as long as the app.
final class PageServer {
    private let listener: NWListener

    init?(port: UInt16, page: @escaping @MainActor (String) -> String?) {
        guard let l = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!) else { return nil }
        listener = l
        l.newConnectionHandler = { conn in
            conn.start(queue: .main)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
                let requestLine = data.map { String(decoding: $0, as: UTF8.self) }?.prefix { $0 != "\r" && $0 != "\n" } ?? ""
                let parts = requestLine.split(separator: " ")
                let path = parts.count > 1 && parts[0] == "GET" ? String(parts[1]) : ""
                MainActor.assumeIsolated {
                    let html = page(path)
                    let body = html ?? "<h1>Not found</h1>"
                    let head = "HTTP/1.1 \(html == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\n"
                        + "Content-Length: \(body.utf8.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                    conn.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in conn.cancel() })
                }
            }
        }
        l.start(queue: .main)
    }
}

// MARK: - QR

func qrCode(_ s: String) -> NSImage? {
    let f = CIFilter.qrCodeGenerator()
    f.message = Data(s.utf8)
    f.correctionLevel = "M"
    guard let ci = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)) else { return nil }
    let rep = NSCIImageRep(ciImage: ci)
    let img = NSImage(size: rep.size)
    img.addRepresentation(rep)
    return img
}

// MARK: - Detail view

struct ArticleDetail: View {
    let store: Store
    let h: Headline

    var body: some View {
        HStack(alignment: .top, spacing: 64) {
            VStack(alignment: .leading, spacing: 20) {
                Text(([h.source] + [h.date?.formatted(.relative(presentation: .named))].compactMap { $0 }).joined(separator: " · "))
                    .font(.system(size: 20, weight: .medium)).foregroundStyle(dim).textCase(.uppercase)
                Text(h.title).font(.system(size: 44, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                outline.transition(.opacity)
            }
            .animation(.smooth(duration: 0.4), value: store.outlines[h.id])
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 18) {
                if let img = qrCode(store.pageURL(h)) {
                    Image(nsImage: img).interpolation(.none).resizable()
                        .frame(width: 300, height: 300).padding(20)
                        .background(.white, in: RoundedRectangle(cornerRadius: 24))
                }
                Text("Scan to read on your phone").font(.system(size: 22, weight: .medium))
                Text("Your phone needs to be able to reach \(Config.pageHost)").font(.system(size: 17)).foregroundStyle(dim)
            }
        }
        .padding(56)
        .frame(width: 1640, alignment: .topLeading)
        .frame(maxHeight: 940)
        .background(Color(red: 0.09, green: 0.1, blue: 0.13), in: RoundedRectangle(cornerRadius: 32))
        .overlay(alignment: .topTrailing) {
            Button { store.select(nil) } label: {
                Image(systemName: "xmark").font(.system(size: 20, weight: .semibold))
                    .frame(width: 48, height: 48).background(card, in: Circle())
            }
            .buttonStyle(PressStyle()).foregroundStyle(dim).padding(20)
        }
    }

    @ViewBuilder var outline: some View {
        switch store.outlines[h.id] ?? .loading {
        case .loading:
            HStack(spacing: 14) {
                ProgressView().controlSize(.regular)
                Text("Reading the article…").font(.system(size: 24)).foregroundStyle(dim)
            }
        case .failed:
            Text(h.summary.isEmpty ? "Couldn't generate an outline for this one." : h.summary)
                .font(.system(size: 24)).foregroundStyle(dim)
        case .done(let o):
            VStack(alignment: .leading, spacing: 22) {
                Text(o.summary).font(.system(size: 26)).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(o.points, id: \.self) { p in
                        HStack(alignment: .firstTextBaseline, spacing: 14) {
                            Circle().fill(.cyan).frame(width: 9, height: 9)
                            Text(p).font(.system(size: 22)).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("WHY IT MATTERS").font(.system(size: 16, weight: .semibold)).foregroundStyle(dim)
                    Text(o.whyItMatters).font(.system(size: 22)).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

func articleSelfTest() {
    precondition(stripHTML("<p>A &amp;lt; b</p>\n <b>c</b>") == "A &lt; b c")
    precondition(htmlEscape(#"<a href="x">&'"#) == "&lt;a href=&quot;x&quot;&gt;&amp;&#39;")
    let long = String(repeating: "word ", count: 200)
    let text = articleText("<html><script>var x=1</script><nav>menu</nav><article><p>\(long)</p></article><footer>foot</footer></html>")
    precondition(!text.contains("var x") && !text.contains("menu") && !text.contains("foot") && text.hasPrefix("word"), text)
    let h = Headline(title: "<script>alert(1)</script>", link: "javascript:alert(1)", date: nil, source: "X")
    precondition(pageID(h) == pageID(h) && !pageID(h).isEmpty)
    let page = articlePage(h, .done(Outline(summary: "S", points: ["P"], whyItMatters: "W")))
    precondition(!page.contains("<script>alert") && !page.contains("javascript:") && page.contains("<li>P</li>"), "page escaping")
    let index = indexPage(briefing: ["B"], sections: [("News", [h]), ("Empty", [])])
    precondition(!index.contains("<script>alert") && index.contains(#"href="/a/\#(pageID(h))""#) && !index.contains("Empty"), "index")
    let d = JSONDecoder()
    d.keyDecodingStrategy = .convertFromSnakeCase
    let o = try? d.decode(Outline.self, from: Data(#"{"summary":"s","points":["a"],"why_it_matters":"w"}"#.utf8))
    precondition(o?.whyItMatters == "w")
}
