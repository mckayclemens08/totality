import Foundation
import Network
import TotalityCore

/// SOC-18: the next video is fetched before it's scrolled to.
public enum VideoPreload {
    /// The switch in Social's settings. On until the person turns it off.
    public static let mobileDataKey = "social.preloadOnMobileData"

    /// Never in Low Data Mode; on mobile data or a hotspot only with the switch on.
    public static func allowed(expensive: Bool, constrained: Bool, onMobileData: Bool) -> Bool {
        !constrained && (onMobileData || !expensive)
    }

    /// The first video after this post, in the order on screen.
    static func next(after id: UUID, in posts: [SocialPost]) -> PostMedia? {
        guard let i = posts.firstIndex(where: { $0.id == id }) else { return nil }
        return posts.dropFirst(i + 1).lazy.compactMap(\.video).first
    }

    private static let monitor: NWPathMonitor = {
        let monitor = NWPathMonitor()
        monitor.start(queue: DispatchQueue(label: "social.preload.path"))
        return monitor
    }()

    static func mobileDataEnabled(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: mobileDataKey) as? Bool ?? true
    }

    static var allowedNow: Bool {
        let path = monitor.currentPath
        let onMobileData = mobileDataEnabled(in: .standard)
        return path.status == .satisfied
            && allowed(expensive: path.isExpensive, constrained: path.isConstrained, onMobileData: onMobileData)
    }
}

extension SocialModel {
    /// A miss is silent: the video loads as before when it comes on screen.
    func preloadVideo(after id: UUID, in posts: [SocialPost]) async {
        guard VideoPreload.allowedNow, let video = VideoPreload.next(after: id, in: posts) else { return }
        _ = try? await videoFile(video)
    }
}
