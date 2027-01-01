import CoreLocation
import Foundation
import MapKit

public enum TravelAccess: Sendable, Equatable {
    case allowed, ask, refused
}

/// How long it takes to drive somewhere from here. The one place that asks Apple Maps for it.
@MainActor
public protocol TravelTiming: AnyObject, Sendable {
    var access: TravelAccess { get }
    /// Only from a person's tap.
    func requestAccess() async -> TravelAccess
    /// Seconds by car, or nil when it can't be said. Never asks for permission.
    func seconds(to place: String) async -> TimeInterval?
}

/// Apple Maps. The place and where the person is go to Apple only; answers are kept in memory for a few
/// minutes and nothing is logged or saved.
@MainActor
public final class MapTravelTime: NSObject, TravelTiming, CLLocationManagerDelegate {
    public static let shared = MapTravelTime()
    static let lifetime: TimeInterval = 5 * 60

    private let manager = CLLocationManager()
    private var asking: [CheckedContinuation<Void, Never>] = []
    private var kept: [String: (seconds: TimeInterval, at: Date)] = [:]

    private override init() {
        super.init()
        manager.delegate = self
    }

    public var access: TravelAccess {
        switch manager.authorizationStatus {
        case .notDetermined: .ask
        case .denied, .restricted: .refused
        default: .allowed
        }
    }

    public func requestAccess() async -> TravelAccess {
        if access == .ask {
            await withCheckedContinuation { waiting in
                asking.append(waiting)
                manager.requestWhenInUseAuthorization()
            }
        }
        return access
    }

    /// An answer still held from the last few minutes, or nil. Nothing is asked and nothing goes anywhere.
    public func known(to place: String) -> TimeInterval? {
        guard access == .allowed, let hit = kept[place], Date().timeIntervalSince(hit.at) < Self.lifetime else { return nil }
        return hit.seconds
    }

    public func seconds(to place: String) async -> TimeInterval? {
        guard access == .allowed else { return nil }
        if let hit = kept[place], Date().timeIntervalSince(hit.at) < Self.lifetime { return hit.seconds }
        do {
            guard let found = try await CLGeocoder().geocodeAddressString(place).first else { return nil }
            let request = MKDirections.Request()
            request.source = .forCurrentLocation()
            request.destination = MKMapItem(placemark: MKPlacemark(placemark: found))
            request.transportType = .automobile
            let seconds = try await MKDirections(request: request).calculateETA().expectedTravelTime
            kept[place] = (seconds, Date())
            return seconds
        } catch {
            return nil
        }
    }

    /// Directions in Apple Maps, which gets the place and nothing else.
    public nonisolated static func directions(to place: String) -> URL? {
        var parts = URLComponents(string: "https://maps.apple.com/")
        parts?.queryItems = [URLQueryItem(name: "daddr", value: place)]
        return parts?.url
    }

    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            guard access != .ask else { return }
            asking.forEach { $0.resume() }
            asking = []
        }
    }
}
