#if DEBUG
import Foundation
import TotalityUI

extension NewsModel {
    /// Seeds the approved mockup's sample News in memory only; `page` is the -at route.
    public func applyDebugSample(at page: String? = nil) {
        isSample = true
        func story(_ slug: String, _ title: String, _ source: String, _ hours: Double, _ scene: String,
                   _ summary: String = "") -> NewsArticle {
            let url = URL(string: "https://example.com/" + slug)!
            DebugSampleAssets.sceneOverrides[url.absoluteString] = scene
            return NewsArticle(title: title, summary: summary, source: source, url: url,
                               date: Date().addingTimeInterval(-hours * 3600))
        }
        let storm = story("storm", "First big storm of the season reaches the Wasatch", "Canyon Post", 1, "storm1",
                          "Plows were out before the first flake. Forecasters expect up to a foot in the canyons by morning, "
                            + "and the state asks drivers to stay home after four.")
        topStories = [storm]
        record.latest = [
            story("lake", "Great Salt Lake rises for a second winter", "High Desert News", 2, "lake4"),
            story("train", "The quiet comeback of the night train", "Slow Travel", 4, "night4"),
            story("forest", "A forest planted by birds", "Field Notes", 6, "pine4"),
            story("slide", "Avalanche danger is high above 9,000 feet", "Utah Avalanche Center", 3, "storm1"),
        ]
        record.saved = [
            story("dawn", "Why we wake before dawn", "Field Notes", 30, "dawn4"),
            story("ferry", "The last ferry", "Slow Travel", 50, "lake1"),
        ]
        record.sources = ["Canyon Post", "High Desert News", "Slow Travel", "Field Notes", "Night Sky Weekly", "Utah Avalanche Center"].map {
            NewsSource(name: $0, url: URL(string: "https://example.com/" + $0.replacingOccurrences(of: " ", with: "-"))!)
        }
        record.toldSearch = true
        reading = nil
        switch page {
        case "newssearch": (self.page, debugQuery) = (.search, "avalanche")
        case "sources": self.page = .sources
        case "newssaved": self.page = .saved
        case "story-read": self.page = .today; read(storm)
        default: self.page = .today
        }
    }
}
#endif
