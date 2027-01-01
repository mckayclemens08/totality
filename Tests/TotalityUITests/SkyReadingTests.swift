import Foundation
import Testing
@testable import TotalityUI

/// The sentence on Weather's sky card meets AA over every drawing. The drawings don't change with light or dark.
@Suite struct SkyReadingTests {
    private typealias RGB = [Double]

    private func rgb(_ token: ColorToken) -> RGB { [16, 8, 0].map { Double((token.hex >> $0) & 0xFF) / 255 } }

    private func over(_ top: RGB, _ opacity: Double, _ bottom: RGB) -> RGB {
        zip(top, bottom).map { $0 * opacity + $1 * (1 - opacity) }
    }

    private func onWhite(_ color: RGB) -> Double {
        let linear = color.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 1.05 / (0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2] + 0.05)
    }

    @Test("White words meet AA over every sky, hill, cloud and fog")
    func sentence() {
        let shade = SkyTone.reading.map(\.opacity).max() ?? 0
        for weather in SkyScene.Weather.allCases {
            for (night, dusk) in [(false, false), (true, false), (false, true)] {
                let scene = SkyScene(weather, isNight: night, isDusk: dusk)
                var behind = scene.sky.map(rgb) + scene.hills.map(rgb)
                if scene.clouds.count > 0 {
                    behind += behind.map { over(rgb(scene.cloudTone), scene.clouds.opacity, $0) }
                }
                if weather == .fog { behind += behind.map { over(rgb(SkyTone.ink), 0.16, $0) } }
                for color in behind {
                    #expect(onWhite(over([0, 0, 0], shade, color)) >= 4.5, "\(weather) night \(night) dusk \(dusk)")
                }
            }
        }
    }
}
