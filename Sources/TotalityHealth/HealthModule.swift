import Foundation
import Foundation
import TotalityCore

/// Health's entry in the registry. The app uses it for owner-local workout references.
public struct HealthModule: ContentProvider {
    public let module = ModuleID.health
    public let kinds: Set<ContentKind> = [.healthItem]

    private let vault: HealthVault?

    public init(vault: HealthVault? = nil) { self.vault = vault }

    public func attachable() async throws -> [ContentRef] {
        guard let vault else { throw HealthVaultError.closed }
        return try await vault.attachableWorkouts().map(Self.ref)
    }

    public func current(_ ref: ContentRef) async throws -> ContentRef? {
        guard ref.module == module, ref.kind == .healthItem, ref.keyRef == .crk(objectID: ref.id) else { return nil }
        return try await attachable().first { $0.id == ref.id }
    }

    static func ref(_ workout: Workout) -> ContentRef {
        ContentRef(module: .health, kind: .healthItem, id: workout.id, keyRef: .crk(objectID: workout.id),
                   preview: .init(title: workout.title))
    }
}

extension HealthModule: ActivitySaveReporter {
    public func hasSaved(activity id: String) async -> Bool {
        (try? await vault?.everything().library.savedHikes.contains(id)) ?? false
    }
}
