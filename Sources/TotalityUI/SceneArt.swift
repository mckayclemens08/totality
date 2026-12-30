import CoreGraphics
import Foundation
import SwiftUI

/// Renders Totality's bundled drawn scenes, weather skies and trail art (`Sources/TotalityUI/Resources/Scenes`).
/// Pure Swift vector rendering via `Canvas` + cached parsed SVG paths, so it works crisply at every scale
/// on iPhone, iPad, Mac and `swift test` with zero external libraries.
public struct SceneArt: View {
    /// Available scene names for items that have no cover/photo of their own (books, docs, music, news, groups).
    public static let allScenes: [String] = [
        "dawn1", "dawn4", "dusk1", "dusk4",
        "lake1", "lake4", "night1", "night4",
        "pine1", "pine4", "storm1", "storm4",
    ]

    public static let allSkies: [String] = [
        "sky-sun", "sky-cloud", "sky-fog", "sky-night",
        "sky-rain", "sky-snow", "sky-sunset", "sky-thunder",
    ]

    public static let trailName = "trail"

    /// Deterministic scene name for any item key (so the same book/doc/song/news/group always gets the same scene).
    public static func scene(for key: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return allScenes[Int(hash % UInt64(allScenes.count))]
    }

    /// Folder containing the bundled SVG scene files.
    public static var folder: URL? {
        Bundle.module.url(forResource: "Scenes", withExtension: nil)
    }

    private let document: SceneSVGDocument?
    private let name: String

    public init(_ name: String) {
        self.name = name
        self.document = SceneSVGCache.shared.document(named: name)
    }

    #if DEBUG
    /// Debug-only initializer for loading an external SVG (such as mockup sample faces outside the repo).
    public init(fileURL: URL) {
        self.name = fileURL.lastPathComponent
        self.document = SceneSVGCache.shared.document(at: fileURL)
    }
    #endif

    public var body: some View {
        Canvas { context, size in
            guard let document, size.width > 0, size.height > 0 else { return }
            let vb = document.viewBox
            guard vb.width > 0, vb.height > 0 else { return }
            // Aspect-fill (`preserveAspectRatio="xMidYMid slice"`).
            let scale = max(size.width / vb.width, size.height / vb.height)
            let dx = (size.width - vb.width * scale) / 2 - vb.minX * scale
            let dy = (size.height - vb.height * scale) / 2 - vb.minY * scale
            context.clip(to: Path(CGRect(origin: .zero, size: size)))
            context.translateBy(x: dx, y: dy)
            context.scaleBy(x: scale, y: scale)
            draw(nodes: document.nodes, in: &context, defs: document.defs)
        }
        .accessibilityHidden(true)
    }

    private func draw(nodes: [SceneSVGNode], in context: inout GraphicsContext, defs: SceneSVGDefs) {
        for node in nodes {
            context.drawLayer { layer in
                if node.opacity < 1 {
                    layer.opacity = node.opacity
                }
                if node.translation != .zero {
                    layer.translateBy(x: node.translation.x, y: node.translation.y)
                }
                if let filterID = node.filterID, let blur = defs.blurs[filterID], blur > 0 {
                    layer.addFilter(.blur(radius: blur))
                }
                switch node.kind {
                case .group(let children):
                    draw(nodes: children, in: &layer, defs: defs)
                case .shape(let path, let bounds):
                    if let fill = node.style.fill, fill != .none {
                        let fillOpacity = node.style.fillOpacity
                        layer.fill(path, with: shading(for: fill, bounds: bounds, defs: defs, opacity: fillOpacity))
                    }
                    if let stroke = node.style.stroke, stroke != .none, node.style.strokeWidth > 0 {
                        var style = StrokeStyle(
                            lineWidth: node.style.strokeWidth,
                            lineCap: node.style.lineCap,
                            lineJoin: node.style.lineJoin
                        )
                        if !node.style.dash.isEmpty {
                            style.dash = node.style.dash
                        }
                        layer.stroke(
                            path,
                            with: shading(for: stroke, bounds: bounds, defs: defs, opacity: node.style.strokeOpacity),
                            style: style
                        )
                    }
                }
            }
        }
    }

    private func shading(for paint: SceneSVGPaint, bounds: CGRect, defs: SceneSVGDefs, opacity: Double) -> GraphicsContext.Shading {
        switch paint {
        case .none:
            return .color(.clear)
        case .color(let token):
            return .color(token.color.opacity(token.opacity * opacity))
        case .url(let id):
            guard let gradient = defs.gradients[id] else { return .color(.clear) }
            let stops = gradient.stops.map { stop in
                Gradient.Stop(color: stop.color.color.opacity(stop.color.opacity * stop.opacity * opacity), location: stop.offset)
            }
            let swiftGradient = Gradient(stops: stops)
            switch gradient.kind {
            case .linear(let start, let end):
                let p0 = CGPoint(x: bounds.minX + start.x * bounds.width, y: bounds.minY + start.y * bounds.height)
                let p1 = CGPoint(x: bounds.minX + end.x * bounds.width, y: bounds.minY + end.y * bounds.height)
                return .linearGradient(swiftGradient, startPoint: p0, endPoint: p1)
            case .radial(let center, let radius):
                let c = CGPoint(x: bounds.minX + center.x * bounds.width, y: bounds.minY + center.y * bounds.height)
                let endRadius = max(bounds.width, bounds.height) * radius
                return .radialGradient(swiftGradient, center: c, startRadius: 0, endRadius: max(1, endRadius))
            }
        }
    }
}

// MARK: - Debug sample helper (never in Release)

#if DEBUG
/// Holds Debug-only mockup sample assets (`-as sample` and `-faces <path>`).
/// Never compiled into Release builds and never holds bundled face assets.
@MainActor
public enum DebugSampleAssets {
    public static var homeDate: Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(
            year: 2026, month: 12, day: 25, hour: 9, minute: 41
        )) ?? Date()
    }
    public static var isSample = false
    public static var facesFolder: URL?
    public static var sceneOverrides: [String: String] = [:]
    public static var readerHeroBackground: String?
    public static var readerCoverScene: String?
    public static var photoScenes: [String] = []
    public static var activityUnreadOverride: Int?
    /// The page or sheet a module opens on in sample pictures, from `-at`, such as `chat` or `settings`.
    public static var page: String?

    public static func faceURL(initials: String) -> URL? {
        guard let facesFolder else { return nil }
        let url = facesFolder.appendingPathComponent("face-\(initials).svg")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// A drawn scene as picture data, for a sample photo.
    public static func picture(_ scene: String, side: CGFloat = 480) -> Data? {
        let renderer = ImageRenderer(content: SceneArt(scene).frame(width: side, height: side * 0.7))
        #if canImport(UIKit)
        return renderer.uiImage?.pngData()
        #else
        return nil
        #endif
    }

    public static func sceneOverride(for key: String) -> String? {
        sceneOverrides[key]
    }
}
#endif

// MARK: - Internal SVG Document & Parser

enum SceneSVGPaint: Equatable, Sendable {
    case none
    case color(ColorToken)
    case url(String)
}

struct SceneSVGStyle: Sendable {
    var fill: SceneSVGPaint? = .color(.init(0x000000))
    var stroke: SceneSVGPaint? = .none
    var strokeWidth: CGFloat = 1
    var strokeOpacity: Double = 1
    var fillOpacity: Double = 1
    var lineCap: CGLineCap = .butt
    var lineJoin: CGLineJoin = .miter
    var dash: [CGFloat] = []

    func merged(with attrs: [String: String]) -> SceneSVGStyle {
        var next = self
        if let raw = attrs["fill"] { next.fill = SceneSVGParser.parsePaint(raw) }
        if let raw = attrs["stroke"] { next.stroke = SceneSVGParser.parsePaint(raw) }
        if let raw = attrs["stroke-width"], let v = Double(raw) { next.strokeWidth = CGFloat(v) }
        if let raw = attrs["stroke-opacity"], let v = Double(raw) { next.strokeOpacity = v }
        if let raw = attrs["fill-opacity"], let v = Double(raw) { next.fillOpacity = v }
        if let raw = attrs["stroke-linecap"] {
            switch raw {
            case "round": next.lineCap = .round
            case "square": next.lineCap = .square
            default: next.lineCap = .butt
            }
        }
        if let raw = attrs["stroke-linejoin"] {
            switch raw {
            case "round": next.lineJoin = .round
            case "bevel": next.lineJoin = .bevel
            default: next.lineJoin = .miter
            }
        }
        if let raw = attrs["stroke-dasharray"] {
            let parts = raw.split { $0 == "," || $0.isWhitespace }.compactMap { Double($0).map { CGFloat($0) } }
            next.dash = parts
        }
        return next
    }
}

struct SceneSVGStop: Sendable {
    let offset: Double
    let color: ColorToken
    let opacity: Double
}

struct SceneSVGGradient: Sendable {
    enum Kind: Sendable {
        case linear(start: CGPoint, end: CGPoint)
        case radial(center: CGPoint, radius: CGFloat)
    }

    let kind: Kind
    var stops: [SceneSVGStop]
}

struct SceneSVGDefs: Sendable {
    var gradients: [String: SceneSVGGradient] = [:]
    var blurs: [String: CGFloat] = [:]
}

struct SceneSVGNode: Sendable {
    enum Kind: Sendable {
        case group([SceneSVGNode])
        case shape(Path, CGRect)
    }

    let kind: Kind
    let style: SceneSVGStyle
    let opacity: Double
    let translation: CGPoint
    let filterID: String?
}

struct SceneSVGDocument: Sendable {
    let viewBox: CGRect
    let defs: SceneSVGDefs
    let nodes: [SceneSVGNode]
}

private final class SceneSVGCache: @unchecked Sendable {
    static let shared = SceneSVGCache()
    private let lock = NSLock()
    private var byName: [String: SceneSVGDocument] = [:]
    private var byURL: [URL: SceneSVGDocument] = [:]

    func document(named name: String) -> SceneSVGDocument? {
        lock.lock()
        if let cached = byName[name] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let base = name.hasSuffix(".svg") ? String(name.dropLast(4)) : name
        guard let url = SceneArt.folder?.appendingPathComponent("\(base).svg"),
              let data = try? Data(contentsOf: url),
              let parsed = SceneSVGParser.parse(data: data) else {
            return nil
        }

        lock.lock()
        byName[name] = parsed
        lock.unlock()
        return parsed
    }

    func document(at url: URL) -> SceneSVGDocument? {
        lock.lock()
        if let cached = byURL[url] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        guard let data = try? Data(contentsOf: url),
              let parsed = SceneSVGParser.parse(data: data) else {
            return nil
        }

        lock.lock()
        byURL[url] = parsed
        lock.unlock()
        return parsed
    }
}

final class SceneSVGParser: NSObject, XMLParserDelegate {
    private var viewBox = CGRect(x: 0, y: 0, width: 360, height: 270)
    private var defs = SceneSVGDefs()
    private var rootNodes: [SceneSVGNode] = []

    private var inDefs = false
    private var inStyle = false
    private var activeGradientID: String?
    private var activeGradient: SceneSVGGradient?
    private var activeFilterID: String?

    private struct GroupFrame {
        var style: SceneSVGStyle
        var opacity: Double
        var translation: CGPoint
        var filterID: String?
        var children: [SceneSVGNode]
    }
    private var groupStack: [GroupFrame] = []

    static func parse(data: Data) -> SceneSVGDocument? {
        let delegate = SceneSVGParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else { return nil }
        return SceneSVGDocument(viewBox: delegate.viewBox, defs: delegate.defs, nodes: delegate.rootNodes)
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attrs: [String: String] = [:]
    ) {
        switch elementName {
        case "svg":
            if let vb = attrs["viewBox"] {
                let parts = vb.split { $0 == "," || $0.isWhitespace }.compactMap(Double.init)
                if parts.count == 4 {
                    viewBox = CGRect(x: parts[0], y: parts[1], width: parts[2], height: parts[3])
                }
            } else if let w = attrs["width"].flatMap(Double.init), let h = attrs["height"].flatMap(Double.init) {
                viewBox = CGRect(x: 0, y: 0, width: w, height: h)
            }
        case "style":
            inStyle = true
        case "defs":
            inDefs = true
        case "linearGradient":
            guard let id = attrs["id"] else { return }
            let x1 = Self.parseCoord(attrs["x1"], defaultValue: 0)
            let y1 = Self.parseCoord(attrs["y1"], defaultValue: 0)
            let x2 = Self.parseCoord(attrs["x2"], defaultValue: 1)
            let y2 = Self.parseCoord(attrs["y2"], defaultValue: 0)
            activeGradientID = id
            activeGradient = SceneSVGGradient(kind: .linear(start: CGPoint(x: x1, y: y1), end: CGPoint(x: x2, y: y2)), stops: [])
        case "radialGradient":
            guard let id = attrs["id"] else { return }
            let cx = Self.parseCoord(attrs["cx"], defaultValue: 0.5)
            let cy = Self.parseCoord(attrs["cy"], defaultValue: 0.5)
            let r = Self.parseCoord(attrs["r"], defaultValue: 0.5)
            activeGradientID = id
            activeGradient = SceneSVGGradient(kind: .radial(center: CGPoint(x: cx, y: cy), radius: r), stops: [])
        case "stop":
            guard activeGradient != nil else { return }
            let offset = Self.parseCoord(attrs["offset"], defaultValue: 0)
            let color = Self.parseHexColor(attrs["stop-color"] ?? "#000000") ?? .init(0x000000)
            let opacity = attrs["stop-opacity"].flatMap(Double.init) ?? 1
            activeGradient?.stops.append(SceneSVGStop(offset: min(max(Double(offset), 0), 1), color: color, opacity: opacity))
        case "filter":
            activeFilterID = attrs["id"]
        case "feGaussianBlur":
            if let id = activeFilterID, let raw = attrs["stdDeviation"] {
                let values = raw.split { $0 == "," || $0.isWhitespace }.compactMap(Double.init)
                if let first = values.first {
                    let avg = values.count >= 2 ? (first + values[1]) / 2 : first
                    defs.blurs[id] = CGFloat(avg)
                }
            }
        case "g":
            guard !inDefs, !inStyle else { return }
            let parentStyle = groupStack.last?.style ?? SceneSVGStyle()
            let style = parentStyle.merged(with: attrs)
            let opacity = attrs["opacity"].flatMap(Double.init) ?? 1
            let translation = Self.parseTranslation(attrs["transform"])
            let filterID = Self.parseURLID(attrs["filter"])
            groupStack.append(GroupFrame(style: style, opacity: opacity, translation: translation, filterID: filterID, children: []))
        case "rect":
            guard !inDefs, !inStyle else { return }
            let x = attrs["x"].flatMap(Double.init) ?? 0
            let y = attrs["y"].flatMap(Double.init) ?? 0
            let w = attrs["width"].flatMap(Double.init) ?? Double(viewBox.width)
            let h = attrs["height"].flatMap(Double.init) ?? Double(viewBox.height)
            let rx = attrs["rx"].flatMap(Double.init) ?? 0
            let ry = attrs["ry"].flatMap(Double.init) ?? rx
            let rect = CGRect(x: x, y: y, width: w, height: h)
            let path = (rx > 0 || ry > 0)
                ? Path(roundedRect: rect, cornerSize: CGSize(width: rx, height: ry))
                : Path(rect)
            appendShape(path: path, attrs: attrs)
        case "circle":
            guard !inDefs, !inStyle else { return }
            let cx = attrs["cx"].flatMap(Double.init) ?? 0
            let cy = attrs["cy"].flatMap(Double.init) ?? 0
            let r = attrs["r"].flatMap(Double.init) ?? 0
            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            appendShape(path: Path(ellipseIn: rect), attrs: attrs)
        case "ellipse":
            guard !inDefs, !inStyle else { return }
            let cx = attrs["cx"].flatMap(Double.init) ?? 0
            let cy = attrs["cy"].flatMap(Double.init) ?? 0
            let rx = attrs["rx"].flatMap(Double.init) ?? 0
            let ry = attrs["ry"].flatMap(Double.init) ?? 0
            let rect = CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2)
            appendShape(path: Path(ellipseIn: rect), attrs: attrs)
        case "path":
            guard !inDefs, !inStyle, let d = attrs["d"] else { return }
            let path = Self.parsePath(d)
            appendShape(path: path, attrs: attrs)
        default:
            break
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "style":
            inStyle = false
        case "defs":
            inDefs = false
        case "linearGradient", "radialGradient":
            if let id = activeGradientID, let gradient = activeGradient {
                defs.gradients[id] = gradient
            }
            activeGradientID = nil
            activeGradient = nil
        case "filter":
            activeFilterID = nil
        case "g":
            guard !inDefs, !inStyle, let frame = groupStack.popLast() else { return }
            let node = SceneSVGNode(
                kind: .group(frame.children),
                style: frame.style,
                opacity: frame.opacity,
                translation: frame.translation,
                filterID: frame.filterID
            )
            if groupStack.isEmpty {
                rootNodes.append(node)
            } else {
                groupStack[groupStack.count - 1].children.append(node)
            }
        default:
            break
        }
    }

    private func appendShape(path: Path, attrs: [String: String]) {
        let baseStyle = groupStack.last?.style ?? SceneSVGStyle()
        let style = baseStyle.merged(with: attrs)
        let opacity = attrs["opacity"].flatMap(Double.init) ?? 1
        let translation = Self.parseTranslation(attrs["transform"])
        let filterID = Self.parseURLID(attrs["filter"])
        let node = SceneSVGNode(
            kind: .shape(path, path.boundingRect),
            style: style,
            opacity: opacity,
            translation: translation,
            filterID: filterID
        )
        if groupStack.isEmpty {
            rootNodes.append(node)
        } else {
            groupStack[groupStack.count - 1].children.append(node)
        }
    }

    static func parsePaint(_ raw: String) -> SceneSVGPaint {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "none" { return .none }
        if let id = parseURLID(trimmed) { return .url(id) }
        if let color = parseHexColor(trimmed) { return .color(color) }
        return .none
    }

    static func parseURLID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        guard let start = raw.range(of: "url(#")?.upperBound,
              let end = raw[start...].firstIndex(of: ")") else { return nil }
        return String(raw[start..<end])
    }

    static func parseTranslation(_ raw: String?) -> CGPoint {
        guard let raw, let start = raw.range(of: "translate(")?.upperBound,
              let end = raw[start...].firstIndex(of: ")") else { return .zero }
        let parts = raw[start..<end].split { $0 == "," || $0.isWhitespace }.compactMap(Double.init)
        guard let dx = parts.first else { return .zero }
        let dy = parts.count > 1 ? parts[1] : 0
        return CGPoint(x: dx, y: dy)
    }

    static func parseCoord(_ raw: String?, defaultValue: CGFloat) -> CGFloat {
        guard let raw else { return defaultValue }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("%"), let val = Double(trimmed.dropLast()) {
            return CGFloat(val / 100)
        }
        return Double(trimmed).map { CGFloat($0) } ?? defaultValue
    }

    static func parseHexColor(_ raw: String) -> ColorToken? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch trimmed {
        case "white": return .init(0xFFFFFF)
        case "black": return .init(0x000000)
        default: break
        }
        guard trimmed.hasPrefix("#") else { return nil }
        let hex = String(trimmed.dropFirst())
        if hex.count == 3 {
            let expanded = hex.map { "\($0)\($0)" }.joined()
            guard let value = UInt32(expanded, radix: 16) else { return nil }
            return .init(value)
        }
        if hex.count == 6, let value = UInt32(hex, radix: 16) {
            return .init(value)
        }
        return nil
    }

    /// Parses SVG path commands (`M/m`, `L/l`, `H/h`, `V/v`, `C/c`, `S/s`, `Q/q`, `Z/z`).
    static func parsePath(_ d: String) -> Path {
        var path = Path()
        let bytes = Array(d.utf8)
        var i = 0
        var command: UInt8 = 0
        var current = CGPoint.zero
        var start = CGPoint.zero
        var lastControl: CGPoint?

        func skipSeparators() {
            while i < bytes.count {
                let b = bytes[i]
                if b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D || b == 0x2C {
                    i += 1
                } else {
                    break
                }
            }
        }

        func isCommand(_ b: UInt8) -> Bool {
            (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A)
        }

        func readNumber() -> CGFloat? {
            skipSeparators()
            guard i < bytes.count else { return nil }
            let startIdx = i
            if bytes[i] == 0x2D || bytes[i] == 0x2B { i += 1 }
            var hasDot = false
            var hasDigits = false
            while i < bytes.count {
                let b = bytes[i]
                if b >= 0x30 && b <= 0x39 {
                    hasDigits = true
                    i += 1
                } else if b == 0x2E && !hasDot {
                    hasDot = true
                    i += 1
                } else {
                    break
                }
            }
            if !hasDigits {
                i = startIdx
                return nil
            }
            if i < bytes.count && (bytes[i] == 0x65 || bytes[i] == 0x45) {
                let expStart = i
                i += 1
                if i < bytes.count && (bytes[i] == 0x2D || bytes[i] == 0x2B) { i += 1 }
                var expDigits = false
                while i < bytes.count && bytes[i] >= 0x30 && bytes[i] <= 0x39 {
                    expDigits = true
                    i += 1
                }
                if !expDigits { i = expStart }
            }
            guard let slice = String(bytes: bytes[startIdx..<i], encoding: .utf8),
                  let value = Double(slice) else {
                i = startIdx
                return nil
            }
            return CGFloat(value)
        }

        while i < bytes.count {
            skipSeparators()
            guard i < bytes.count else { break }
            if isCommand(bytes[i]) {
                command = bytes[i]
                i += 1
            } else if command == 0 {
                break
            }

            switch command {
            case 0x4D, 0x6D: // M, m
                guard let x = readNumber(), let y = readNumber() else { return path }
                let pt = command == 0x6D ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.move(to: pt)
                current = pt
                start = pt
                lastControl = nil
                command = command == 0x6D ? 0x6C : 0x4C // implicit L/l after M/m
            case 0x4C, 0x6C: // L, l
                guard let x = readNumber(), let y = readNumber() else { return path }
                let pt = command == 0x6C ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addLine(to: pt)
                current = pt
                lastControl = nil
            case 0x48, 0x68: // H, h
                guard let x = readNumber() else { return path }
                let pt = CGPoint(x: command == 0x68 ? current.x + x : x, y: current.y)
                path.addLine(to: pt)
                current = pt
                lastControl = nil
            case 0x56, 0x76: // V, v
                guard let y = readNumber() else { return path }
                let pt = CGPoint(x: current.x, y: command == 0x76 ? current.y + y : y)
                path.addLine(to: pt)
                current = pt
                lastControl = nil
            case 0x43, 0x63: // C, c
                guard let x1 = readNumber(), let y1 = readNumber(),
                      let x2 = readNumber(), let y2 = readNumber(),
                      let x = readNumber(), let y = readNumber() else { return path }
                let rel = command == 0x63
                let c1 = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: pt, control1: c1, control2: c2)
                lastControl = c2
                current = pt
            case 0x53, 0x73: // S, s
                guard let x2 = readNumber(), let y2 = readNumber(),
                      let x = readNumber(), let y = readNumber() else { return path }
                let rel = command == 0x73
                let c1: CGPoint
                if let prev = lastControl {
                    c1 = CGPoint(x: current.x * 2 - prev.x, y: current.y * 2 - prev.y)
                } else {
                    c1 = current
                }
                let c2 = rel ? CGPoint(x: current.x + x2, y: current.y + y2) : CGPoint(x: x2, y: y2)
                let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addCurve(to: pt, control1: c1, control2: c2)
                lastControl = c2
                current = pt
            case 0x51, 0x71: // Q, q
                guard let x1 = readNumber(), let y1 = readNumber(),
                      let x = readNumber(), let y = readNumber() else { return path }
                let rel = command == 0x71
                let c1 = rel ? CGPoint(x: current.x + x1, y: current.y + y1) : CGPoint(x: x1, y: y1)
                let pt = rel ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.addQuadCurve(to: pt, control: c1)
                lastControl = c1
                current = pt
            case 0x5A, 0x7A: // Z, z
                path.closeSubpath()
                current = start
                lastControl = nil
                command = 0
            default:
                return path
            }
        }
        return path
    }
}
