import Foundation
import SwiftUI

/// What the sky outside is doing: the one picture behind Weather's page, its Home tile and an event's weather.
public struct SkyScene: Equatable, Sendable {
    public enum Weather: String, Sendable, CaseIterable {
        case clear, partlyCloudy, cloudy, fog, rain, snow, thunder
    }

    public var weather: Weather
    public var isNight: Bool
    /// Within an hour of sunrise or sunset, which warms the horizon.
    public var isDusk: Bool

    public init(_ weather: Weather, isNight: Bool = false, isDusk: Bool = false) {
        self.weather = weather
        self.isNight = isNight
        self.isDusk = isDusk
    }

    /// From the SF Symbol a forecast is drawn with, which is what another module is handed.
    public init(systemImage: String) {
        let weather: Weather =
            systemImage.contains("bolt") ? .thunder
            : systemImage.contains("snow") || systemImage.contains("sleet") ? .snow
            : systemImage.contains("rain") || systemImage.contains("drizzle") ? .rain
            : systemImage.contains("fog") ? .fog
            : systemImage.hasPrefix("cloud.sun") || systemImage.hasPrefix("cloud.moon") ? .partlyCloudy
            : systemImage.hasPrefix("cloud") ? .cloudy
            : .clear
        self.init(weather, isNight: systemImage.contains("moon"))
    }

    /// From the name a saved Home tile keeps.
    public init(skyName: String) {
        switch skyName {
        case "sky-night": self.init(.clear, isNight: true)
        case "sky-sunset": self.init(.clear, isDusk: true)
        case "sky-cloud": self.init(.cloudy)
        case "sky-fog": self.init(.fog)
        case "sky-rain": self.init(.rain)
        case "sky-snow": self.init(.snow)
        case "sky-thunder": self.init(.thunder)
        default: self.init(.clear)
        }
    }

    private var isGrey: Bool { [.cloudy, .fog, .rain, .snow, .thunder].contains(weather) }

    /// The sky from the top down.
    public var sky: [ColorToken] {
        if isNight { return isGrey ? SkyTone.greyNight : SkyTone.night }
        if isGrey { return weather == .thunder ? SkyTone.storm : SkyTone.grey }
        return isDusk ? SkyTone.dusk : SkyTone.day
    }

    /// The far, middle and near hills.
    public var hills: [ColorToken] {
        if isNight { return SkyTone.nightHills }
        return isGrey ? SkyTone.greyHills : SkyTone.dayHills
    }

    public var showsSun: Bool { !isNight && (weather == .clear || weather == .partlyCloudy) }
    public var showsMoon: Bool { isNight && (weather == .clear || weather == .partlyCloudy) }
    public var showsStars: Bool { isNight && (weather == .clear || weather == .partlyCloudy) }

    /// How many clouds drift across, and how solid each is.
    var clouds: (count: Int, opacity: Double) {
        switch weather {
        case .clear: (0, 0)
        case .partlyCloudy: (3, 0.45)
        case .cloudy: (6, 0.55)
        case .fog: (3, 0.35)
        case .rain, .snow: (6, 0.6)
        case .thunder: (7, 0.75)
        }
    }

    var cloudTone: ColorToken {
        isNight || weather == .thunder ? SkyTone.darkCloud : (isGrey ? SkyTone.greyCloud : SkyTone.cloud)
    }
}

/// A stable spread of numbers from 0 to 1, so stars and drops keep their places from frame to frame.
private func scatter(_ index: Int, _ salt: Int) -> Double {
    let value = sin(Double(index) * 127.1 + Double(salt) * 311.7) * 43758.5453
    return value - value.rounded(.down)
}

/// The sky, drawn: gradient, sun or moon, stars, clouds, three smooth hills, then rain, snow or fog. It moves
/// at 30 frames a second at most, and is still with Reduce Motion, in Low Power Mode and when off screen.
public struct WeatherSky: View {
    private let scene: SkyScene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var isShown = false
    @State private var isScrolledAway = false
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    public init(_ scene: SkyScene) {
        self.scene = scene
    }

    private var isStill: Bool { reduceMotion || lowPower }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: isStill || !isShown || isScrolledAway || scenePhase != .active)) { timeline in
            Canvas { context, size in
                let time = isStill ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 86_400)
                draw(in: &context, size: size, time: time)
            }
        }
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
        .modifier(SkyVisibility(isScrolledAway: $isScrolledAway))
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange).receive(on: RunLoop.main)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .accessibilityHidden(true)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize, time: Double) {
        guard size.width > 0, size.height > 0 else { return }
        let w = size.width, h = size.height
        let all = Path(CGRect(origin: .zero, size: size))
        context.fill(all, with: .linearGradient(
            Gradient(colors: scene.sky.map(\.color)), startPoint: .zero, endPoint: CGPoint(x: 0, y: h * 0.8)
        ))
        if scene.showsStars { stars(&context, size: size, time: time) }
        if scene.showsSun || scene.showsMoon { disc(&context, size: size, time: time) }
        // Lightning is light inside the cloud, drawn before the clouds so it comes from behind them.
        if scene.weather == .thunder, time > 0 {
            let phase = time.truncatingRemainder(dividingBy: 7)
            let strength = phase < 0.5 ? sin(phase / 0.5 * .pi) : 0
            if strength > 0 {
                let strike = Int(time / 7)
                glow(&context, at: CGPoint(x: w * (0.45 + 0.45 * scatter(strike, 3)), y: h * 0.14), radius: w * 0.5,
                     SkyTone.lightning.color.opacity(0.7 * strength))
            }
        }
        clouds(&context, size: size, time: time)
        for (layer, tone) in scene.hills.enumerated() {
            context.fill(Self.hill(layer, in: size), with: .color(tone.color))
        }
        switch scene.weather {
        case .rain: rain(&context, size: size, time: time, count: 70)
        case .thunder: rain(&context, size: size, time: time, count: 90)
        case .snow: snow(&context, size: size, time: time)
        case .fog: fog(&context, size: size, time: time)
        default: break
        }
    }

    /// Rolling ground: the far one carries one broad peak, and every line is a smooth curve.
    static func hill(_ layer: Int, in size: CGSize) -> Path {
        let base = [0.66, 0.74, 0.84][layer]
        let swell = [0.035, 0.03, 0.022][layer]
        var path = Path()
        path.move(to: CGPoint(x: 0, y: size.height))
        for step in 0...48 {
            let x = Double(step) / 48
            let roll = sin(x * (5.2 + Double(layer) * 1.7) + Double(layer) * 2.1) + 0.5 * sin(x * 11.3 + Double(layer))
            let peak = layer == 0 ? 0.16 * exp(-pow((x - 0.68) / 0.16, 2)) : 0
            path.addLine(to: CGPoint(x: x * size.width, y: size.height * (base - swell * roll - peak)))
        }
        path.addLine(to: CGPoint(x: size.width, y: size.height))
        path.closeSubpath()
        return path
    }

    private func glow(_ context: inout GraphicsContext, at point: CGPoint, radius: CGFloat, _ color: Color) {
        context.fill(
            Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)),
            with: .radialGradient(Gradient(colors: [color, color.opacity(0)]), center: point, startRadius: 0, endRadius: radius)
        )
    }

    private func disc(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        let tone = scene.showsMoon ? SkyTone.moon : SkyTone.sun
        let centre = CGPoint(x: size.width * 0.66, y: size.height * (scene.isDusk ? 0.55 : 0.42))
        let radius = min(size.width, size.height) * (scene.showsMoon ? 0.09 : 0.12)
        glow(&context, at: centre, radius: radius * (3 + 0.15 * sin(time / 3)), tone.color.opacity(0.45))
        context.fill(Path(ellipseIn: CGRect(x: centre.x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2)),
                     with: .color(tone.color))
    }

    private func stars(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        for i in 0..<60 {
            let radius = 0.5 + scatter(i, 2)
            let twinkle = 0.55 + 0.35 * sin(time * (0.4 + scatter(i, 4)) + Double(i))
            context.fill(
                Path(ellipseIn: CGRect(x: scatter(i, 0) * size.width, y: scatter(i, 1) * size.height * 0.62, width: radius * 2, height: radius * 2)),
                with: .color(SkyTone.ink.color.opacity(twinkle))
            )
        }
    }

    private func clouds(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        let (count, opacity) = scene.clouds
        let color = scene.cloudTone.color
        for i in 0..<count {
            let width = size.width * (0.45 + 0.35 * scatter(i, 5))
            let span = size.width + width * 2
            let speed = 3 + 5 * scatter(i, 6)
            let x = (scatter(i, 7) * span + time * speed).truncatingRemainder(dividingBy: span) - width
            let y = size.height * (0.04 + 0.34 * scatter(i, 8))
            // Soft puffs that fade out at their edges, so no cloud has a cut line.
            for (dx, dy, scale) in [(0.0, 0.0, 0.42), (-0.28, 0.05, 0.3), (0.28, 0.04, 0.32), (0.1, -0.07, 0.3)] {
                glow(&context, at: CGPoint(x: x + width * dx, y: y + width * dy), radius: width * scale, color.opacity(opacity))
            }
        }
    }

    private func rain(_ context: inout GraphicsContext, size: CGSize, time: Double, count: Int) {
        for i in 0..<count {
            let near = i % 3 == 0
            let speed = near ? 1.3 : 0.9
            let fall = (scatter(i, 9) + time * speed * (0.85 + 0.3 * scatter(i, 10))).truncatingRemainder(dividingBy: 1)
            let x = scatter(i, 11) * size.width * 1.2 - fall * size.width * 0.08
            let y = fall * size.height * 1.1 - size.height * 0.05
            let length: CGFloat = near ? 18 : 11
            var drop = Path()
            drop.move(to: CGPoint(x: x, y: y))
            drop.addLine(to: CGPoint(x: x - length * 0.25, y: y + length))
            context.stroke(drop, with: .color(SkyTone.ink.color.opacity(near ? 0.38 : 0.22)), style: StrokeStyle(lineWidth: near ? 1.4 : 1, lineCap: .round))
        }
    }

    private func snow(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        for i in 0..<80 {
            let near = i % 4 == 0
            let fall = (scatter(i, 12) + time * (near ? 0.09 : 0.055) * (0.8 + 0.4 * scatter(i, 13))).truncatingRemainder(dividingBy: 1)
            let x = scatter(i, 14) * size.width + sin(time * 0.8 + Double(i)) * 8
            let radius: CGFloat = near ? 2.4 : 1.3
            context.fill(Path(ellipseIn: CGRect(x: x, y: fall * size.height, width: radius * 2, height: radius * 2)),
                         with: .color(SkyTone.ink.color.opacity(near ? 0.85 : 0.55)))
        }
    }

    private func fog(_ context: inout GraphicsContext, size: CGSize, time: Double) {
        for i in 0..<4 {
            let y = size.height * (0.4 + 0.13 * Double(i))
            let drift = sin(time / (9 + Double(i) * 3) + Double(i)) * size.width * 0.12
            let band = CGRect(x: -size.width * 0.25 + drift, y: y, width: size.width * 1.5, height: size.height * 0.11)
            let colors = [SkyTone.ink.color.opacity(0), SkyTone.ink.color.opacity(0.16), SkyTone.ink.color.opacity(0)]
            context.fill(Path(band), with: .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: 0, y: band.minY), endPoint: CGPoint(x: 0, y: band.maxY)))
        }
    }
}

/// Stops the sky once it's scrolled out of sight, where the system can say so.
private struct SkyVisibility: ViewModifier {
    @Binding var isScrolledAway: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18.0, macOS 15.0, *) {
            content.onScrollVisibilityChange(threshold: 0.05) { isScrolledAway = !$0 }
        } else {
            content
        }
    }
}
