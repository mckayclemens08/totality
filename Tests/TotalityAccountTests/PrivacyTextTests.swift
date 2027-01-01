import Foundation
import Testing

/// Every outside address in the code has a name in both privacy texts: Account → Privacy and
/// usetotality.com/privacy. A new host fails here until it is listed below and named in both.
struct PrivacyTextTests {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// Host endings that get something from the phone, the website or our servers, and the name both texts use.
    private static let named: [String: String] = [
        "googleapis.com": "Google", "google.com": "Google", "gmail.com": "Google", "googlemail.com": "Google",
        "push.apple.com": "Apple", "music.apple.com": "Apple", "maps.apple.com": "Apple",
        "weatherkit.apple.com": "Apple", "mail.me.com": "iCloud Mail", "icloud.com": "iCloud Mail",
        "spotify.com": "Spotify", "scdn.co": "Spotify", "youtube-nocookie.com": "YouTube", "youtube.com": "YouTube",
        "open-meteo.com": "Open-Meteo", "api.weather.gov": "National Weather Service",
        "overpass-api.de": "OpenStreetMap", "overpass.kumi.systems": "OpenStreetMap",
        "overpass.private.coffee": "OpenStreetMap", "openstreetmap.org": "OpenStreetMap",
        "wikidata.org": "Wikidata", "gdeltproject.org": "GDELT",
        "bbci.co.uk": "publishers", "bbc.com": "publishers", "npr.org": "publishers", "nytimes.com": "publishers",
        "arstechnica.com": "publishers", "theverge.com": "publishers", "theguardian.com": "publishers",
        "reuters.com": "publishers", "apnews.com": "publishers", "propublica.org": "publishers",
        "nasa.gov": "publishers", "federalreserve.gov": "publishers", "census.gov": "publishers",
        "usgs.gov": "publishers",
        "openfoodfacts.org": "Open Food Facts", "api.nal.usda.gov": "USDA",
        "bsky.app": "Bluesky", "bsky.social": "Bluesky", "plc.directory": "Bluesky",
        "huggingface.co": "Hugging Face", "duckduckgo.com": "DuckDuckGo",
        "cloudflare.com": "Cloudflare", "supabase.co": "Supabase",
    ]

    /// Our own, and addresses nothing is sent to unless the person taps a link to them: help pages, credits,
    /// starting bookmarks and the names of file formats.
    private static let quiet = [
        "usetotality.com", "www.apple.com", "account.apple.com", "support.apple.com", "developers.google.com",
        "easylist.to", "fs.usda.gov", "utahavalanchecenter.org", "thumb.wikimedia.org", "www.w3.org",
        "schemas.openxmlformats.org", "purl.org", "www.topografix.com", "swift.org", "opensource.org",
        "doi.org", "github.com",
        // Meeting links the calendar recognises, feed addresses News turns down, a mail header's name and
        // two settings keys.
        "teams.microsoft.com", "webex.com", "whereby.com", "newsapi.org", "news.google.com", "reddit.com",
        "content.guardianapis.com", "mx.cloudflare.net", "live.social", "app.totality.social",
    ]

    private static func matches(_ host: String, _ ending: String) -> Bool {
        host == ending || host.hasSuffix("." + ending)
    }

    private static func hosts() throws -> [String: String] {
        let url = /(?:https?|wss?):\/\/([A-Za-z0-9.-]+\.[A-Za-z]{2,})/
        // A host on its own in quotes, as a mail server or the push service is written.
        let bare = /["']((?:[a-z0-9-]+\.)+(?:com|net|org|gov|co|social|directory))["']/
        let kinds: Set<String> = ["swift", "mjs", "js", "ts", "tsx", "py"]
        let skipped = ["node_modules", "dist", "Resources", "test", "Tests"]
        var found: [String: String] = [:]
        for folder in ["Sources", "App", "server", "supabase/functions", "web/site/src", "web/invite",
                       "web/reader-editor/src"] {
            let base = root.appendingPathComponent(folder)
            let files = try #require(FileManager.default.enumerator(atPath: base.path), "\(folder) is missing")
            while let path = files.nextObject() as? String {
                let parts = path.split(separator: "/").map(String.init)
                guard let name = parts.last, kinds.contains((name as NSString).pathExtension),
                      !parts.contains(where: skipped.contains),
                      !["test", "Test", "Sample", "Debug", "make-web-vectors"].contains(where: name.contains)
                else { continue }
                let text = try String(contentsOf: base.appendingPathComponent(path), encoding: .utf8)
                for line in text.split(separator: "\n") {
                    if line.drop(while: \.isWhitespace).hasPrefix("//") { continue }
                    for match in line.matches(of: url) { found[match.1.lowercased()] = "\(folder)/\(path)" }
                    for match in line.matches(of: bare) { found[String(match.1)] = "\(folder)/\(path)" }
                }
            }
        }
        return found
    }

    private static func text(_ path: String, from start: String, to end: String) throws -> String {
        let file = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        let first = try #require(file.range(of: start))
        let last = try #require(file.range(of: end, range: first.upperBound..<file.endIndex))
        return String(file[first.upperBound..<last.lowerBound])
    }

    @Test func everyOutsideAddressIsNamedInBothPrivacyTexts() throws {
        let screen = try Self.text("Sources/TotalityAccount/AccountPage.swift",
                                   from: "struct AccountPrivacyPreviewScreen", to: "/// Combined weekly")
        let policy = try Self.text("server/profile/profile.mjs",
                                   from: "const privacyPage", to: "export function profilePage")
        let found = try Self.hosts()
        #expect(found["api.weather.gov"] != nil, "the search found no addresses")
        var names: Set<String> = ["Supabase", "Oracle", "Cloudflare"]
        for (host, file) in found.sorted(by: { $0.key < $1.key }) {
            if ["example", "invalid", "test"].contains(where: { host.hasSuffix("." + $0) })
                || host.contains("example.") { continue }
            if Self.quiet.contains(where: { Self.matches(host, $0) }) { continue }
            if let name = Self.named.first(where: { Self.matches(host, $0.key) })?.value {
                names.insert(name)
            } else {
                Issue.record("\(host) in \(file) has no name in the privacy texts")
            }
        }
        for name in names.sorted() {
            #expect(screen.contains(name), "Account → Privacy doesn't name \(name)")
            #expect(policy.contains(name), "The privacy policy doesn't name \(name)")
        }
    }
}
