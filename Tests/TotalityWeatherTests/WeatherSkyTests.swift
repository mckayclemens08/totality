import Foundation
import Testing
import TotalityCore
import TotalityUI
@testable import TotalityWeather

struct WeatherSkyTests {
    private func wet(_ forecast: Forecast, from start: Date, minutes offset: Double) -> Forecast {
        var forecast = forecast
        forecast.now.condition = .cloudy
        forecast.minutes = (0..<8).map { quarter in
            let time = start.addingTimeInterval(Double(quarter) * 900)
            return Forecast.Minutes(start: time, precipitation: Double(quarter) * 15 >= offset ? 1 : 0)
        }
        return forecast
    }

    @Test func rainBarsAreTwentyFourFiveMinuteSteps() {
        let forecast = wet(sampleForecast(), from: friday, minutes: 30)
        let bars = forecast.rainBars(at: friday)
        #expect(bars.count == 24)
        #expect(bars[0] == 0)
        #expect(bars[6] == 4)
        var bare = sampleForecast()
        bare.minutes = []
        bare.hours = []
        #expect(bare.rainBars(at: friday).isEmpty, "no card without data")
    }

    @Test func rainStartsSoonOnlyWhenItIsDryNow() {
        var forecast = wet(sampleForecast(), from: friday, minutes: 30)
        #expect(forecast.rainStartsSoon(at: friday))
        forecast.now.condition = .rain
        #expect(!forecast.rainStartsSoon(at: friday))
        #expect(!wet(sampleForecast(), from: friday, minutes: 90).rainStartsSoon(at: friday))
    }

    @Test func theSkyFollowsTheWeather() {
        #expect(SkyScene(systemImage: "cloud.bolt.rain").weather == .thunder)
        #expect(SkyScene(systemImage: "cloud.heavyrain").weather == .rain)
        #expect(SkyScene(systemImage: "cloud.snow").weather == .snow)
        #expect(SkyScene(systemImage: "cloud.fog").weather == .fog)
        #expect(SkyScene(systemImage: "cloud.moon") == SkyScene(.partlyCloudy, isNight: true))
        #expect(SkyScene(systemImage: "moon.stars").showsStars)
        var forecast = sampleForecast()
        forecast.now.isDaylight = false
        #expect(forecast.sky(at: friday).isNight)
        #expect(SkyScene(skyName: "sky-thunder").weather == .thunder)
    }

    @Test func theSavedTileKeepsThePartlyCloudyNight() {
        #expect(SkyScene(skyName: WeatherHomeTile.skyName(for: .partlyCloudy, isDaylight: false)) == SkyScene(.partlyCloudy, isNight: true))
        #expect(SkyScene(skyName: WeatherHomeTile.skyName(for: .cloudy, isDaylight: false)) == SkyScene(.cloudy, isNight: true))
        #expect(SkyScene(skyName: WeatherHomeTile.skyName(for: .partlyCloudy, isDaylight: true)) == SkyScene(.partlyCloudy))
    }

    /// Air and pollen open a line for each coming day the source gave, and don't open without one.
    @Test func airOpensOnlyWithComingDays() throws {
        let noon = Int(friday.timeIntervalSince1970)
        let json = #"{"timezone":"GMT","current":{"us_aqi":42},"hourly":{"time":[\#(noon),\#(noon + 86_400),\#(noon + 90_000),\#(noon + 172_800)],"us_aqi":[40,55,120,null],"grass_pollen":[1,null,61,null]}}"#
        var forecast = sampleForecast()
        forecast.timeZone = "GMT"
        forecast.air = try AirQualitySource.parse(Data(json.utf8))
        let units = WeatherUnits(temperature: .fahrenheit, speed: .mph)
        #expect(forecast.air?.days?.count == 2)
        #expect(WeatherMetric.air.opens(forecast, at: friday))
        #expect(WeatherMetric.air.lines(forecast, units: units, at: friday).last?.value == "120 · Unhealthy for some")
        #expect(WeatherMetric.pollen.lines(forecast, units: units, at: friday).last?.value == "Grass · High")
        forecast.air?.days = nil
        #expect(!WeatherMetric.air.opens(forecast, at: friday))
        #expect(!WeatherMetric.pollen.opens(forecast, at: friday))
        #expect(WeatherMetric.wind.opens(forecast, at: friday))
    }

    /// White words sit on the upper sky, under the shade, and the hours on the near hill.
    @Test func whiteTextReadsOverEverySky() {
        func luminance(_ hex: UInt32, under shade: Double) -> Double {
            func channel(_ shift: UInt32) -> Double {
                let value = Double((hex >> shift) & 0xFF) / 255 * (1 - shade)
                return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        for weather in SkyScene.Weather.allCases {
            for (night, dusk) in [(false, false), (true, false), (false, true)] {
                let scene = SkyScene(weather, isNight: night, isDusk: dusk)
                for tone in scene.sky.prefix(2) {
                    #expect(1.05 / (luminance(tone.hex, under: SkyTone.shade.opacity / 2) + 0.05) >= 4.5, "\(weather) \(night) \(dusk)")
                }
                #expect(1.05 / (luminance(scene.hills[2].hex, under: 0) + 0.05) >= 4.5)
            }
        }
    }

    @Test func metricCardsOpenADayEachAndHideWhatIsUnknown() throws {
        var forecast = sampleForecast()
        forecast.air = nil
        let units = WeatherUnits(temperature: .fahrenheit, speed: .mph)
        #expect(WeatherMetric.air.reading(forecast, today: nil, units: units, at: friday) == nil)
        forecast.days[0].windMax = 16.09344
        let lines = WeatherMetric.wind.lines(forecast, units: units, at: friday)
        #expect(lines.first?.label == "Now")
        #expect(lines.contains { $0.value == "Up to 10 mph" })
        #expect(WeatherMetric.windFrom(315) == "northwest")
    }

    @MainActor @Test func anOldForecastSaysItsTime() {
        let forecast = sampleForecast()
        #expect(WeatherHomeView.oldLine(forecast, at: forecast.fetchedAt.addingTimeInterval(60)) == nil)
        #expect(WeatherHomeView.oldLine(forecast, at: forecast.fetchedAt.addingTimeInterval(7200))?.hasPrefix("From ") == true)
    }
}

struct WeatherChangeTests {
    @Test func theFirstChangeOfTheDayIsNamed() {
        // Snow from five hours after 9 AM, for six hours.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = denver
        let nine = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: friday)!
        let change = WeatherModule.firstChange(sampleForecast(at: nine), on: nine)
        #expect(change == "Snow after \(WeatherClock.hour(nine.addingTimeInterval(5 * 3600), in: denver))")
        #expect(WeatherModule.firstChange(sampleForecast(at: nine, chance: 20), on: nine) == nil)
    }
}
