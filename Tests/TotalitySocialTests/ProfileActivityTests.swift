import Foundation
import Testing
import TotalityCore
import UserNotifications
@testable import TotalitySocial

@MainActor
private final class SilentPoster: AlertPoster {
    var badge = 0
    var posted = 0
    func post(_ alert: PlannedAlert) async { posted += 1 }
    func setBadge(_ count: Int) async { badge = count }
}

@MainActor
@Suite struct ProfileActivityTests {
    @Test func lockButtonsCheckTheExactEdgeAndShareTheBellLog() async throws {
        let world = FakeSocialWorld()
        let ana = SocialModel(server: world.person("ana"))
        let eli = SocialModel(server: world.person("eli"))
        await ana.load()
        await eli.load()
        ana.accountID = "owner"
        #expect(await ana.save(SocialSettings(privateAccount: true)))
        let defaults = try #require(UserDefaults(suiteName: "test.social." + UUID().uuidString))
        let log = ActivityLog(directory: nil)
        let poster = SilentPoster()
        let hub = NotificationHub(store: .init(defaults: defaults), seen: .init(defaults: defaults),
                                  poster: poster, alertRouter: AlertRouter(), clearDelivered: {})
        hub.activity = log
        hub.activate(owner: "owner")
        let source = SocialNotifications(model: ana, owner: "owner", defaults: defaults, log: log)
        hub.register(source)
        let category = NotificationHub.category([.approve])
        #expect(category.actions.map(\.title) == ["Approve", "Decline"])
        #expect(category.actions.allSatisfy { $0.options.contains(.authenticationRequired) })
        let approve = try #require(NotificationAction(identifier: category.actions[0].identifier))
        let decline = try #require(NotificationAction(identifier: category.actions[1].identifier))

        func request() async throws -> NotificationTarget {
            #expect(await eli.setFollowing(true, "ana"))
            let id = try #require(world.requestIDs[["eli", "ana"]])
            let note = SocialNotifications.note(SocialActivity(kind: .request, id: id, username: "eli", date: Date()))
            log.record([note], owner: "owner")
            let plan = try #require(PlannedAlert.plan(note, preferences: .init(), now: Date(), owner: "owner"))
            let request = AlertRequest.make(id: plan.identifier, title: plan.title, from: plan.subtitle,
                                            body: plan.body, thread: plan.thread, target: nil,
                                            category: plan.category, at: nil, extra: plan.userInfo)
            #expect(request.content.categoryIdentifier == category.identifier)
            return try #require(NotificationTarget(userInfo: request.content.userInfo))
        }

        let old = try await request()
        #expect(source.badgeCount() == 1)
        #expect(await eli.setFollowing(false, "ana"))
        let current = try await request()
        #expect(old.event != current.event)
        await hub.respond(to: old, action: approve, text: nil)
        await hub.respond(to: old, action: decline, text: nil)
        await hub.respond(to: NotificationTarget(module: .social, kind: "request", item: "eli",
                                                owner: "other", event: current.event), action: approve, text: nil)
        #expect(try await eli.profile("ana").requested)
        await hub.respond(to: current, action: decline, text: nil)
        #expect(try await eli.profile("ana").requested == false)
        #expect(try await eli.profile("ana").iFollow == false)
        log.markAllRead(module: .social)
        let valid = try await request()
        await hub.respond(to: valid, action: approve, text: nil)
        #expect(try await eli.profile("ana").iFollow)
        await hub.respond(to: valid, action: decline, text: nil)
        #expect(try await eli.profile("ana").iFollow)
        #expect(poster.badge == 0 && source.badgeCount() == 0 && poster.posted == 0)
        let resolved = try #require(log.entries.first { $0.id == "social.request." + (valid.event ?? "").lowercased() })
        #expect(resolved.read && resolved.target.kind == "profile")
        #expect(await ana.open(resolved.target, request: UUID()) == .opened)
        #expect(ana.requestedProfile == "eli")
        #expect(await ana.removeFollower("eli"))
        await hub.respond(to: valid, action: approve, text: nil)
        #expect(try await eli.profile("ana").iFollow == false)
    }

    @Test func socialReadsLeaveOtherModulesAloneAndCommentsKeepTheirOwnID() throws {
        let log = ActivityLog(directory: nil)
        log.activate(owner: "one")
        let post = UUID(), comment = UUID()
        let items = [SocialActivity.Kind.like, .follower, .comment, .request].map {
            SocialNotifications.note(SocialActivity(kind: $0, id: UUID(), username: "ana", post: post, comment: comment, date: Date()))
        }
        log.record(items, owner: "one")
        log.recordDelivered(id: "other", title: "Snow", body: "", target: .init(module: .weather, kind: "alert", item: "snow"),
                            kind: "alert", date: Date())
        #expect(log.unreadCount(module: .social) == 4)
        #expect(items[2].target.comment == comment.uuidString && items[2].target.item == post.uuidString)
        log.markRead(items[2].id)
        #expect(log.unreadCount() == 4)
        #expect(log.markAllRead(module: .social).count == 3)
        #expect(log.unreadCount() == 1 && log.unreadCount(module: .social) == 0)
    }

    #if DEBUG
    @Test func sampleRoutesUseIsolatedMemory() async throws {
        let model = SocialModel.isolatedSample("sample", page: "profile")
        #expect(model.snapshotStore == nil && model.profiles == nil && model.privatePosts == nil && model.accountID == nil)
        #expect(try await model.profile("ana_reyes").followers == 214)
        #expect(try await model.posts(by: "ana_reyes").count == 6)
        let list = FollowList(social: model, username: try #require(model.me), showingFollowers: true)
        await list.reload(query: "Dana")
        #expect(list.people.map(\.username) == ["dana_w"])
        let mail = SocialModel.isolatedSample("sample", page: "mail")
        #expect(try mail.sampleArticleMail().count == 1)
        _ = try await mail.articleSubscription("ana_reyes", subscribe: false)
        #expect(try mail.sampleArticleMail().isEmpty)
        #expect(try SocialModel.isolatedSample("sample", page: "mail").sampleArticleMail().count == 1)
        for state in ["empty", "loading", "failed", "offline"] {
            let sample = SocialModel.isolatedSample(state, page: "follows")
            let rows = FollowList(social: sample, username: try #require(sample.me), showingFollowers: true)
            await rows.reload(query: "")
            switch state {
            case "empty": #expect(rows.phase == .ready && rows.people.isEmpty)
            case "loading": #expect(rows.phase == .loading)
            case "offline": #expect(sample.phase == .offline && !rows.people.isEmpty)
            default: if case .failed = rows.phase {} else { Issue.record("Expected failure") }
            }
        }
    }
    #endif

    @Test func releaseDoesNotIncludeProfileFixtures() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("Sources/TotalitySocial/SocialDebugSample.swift"), encoding: .utf8)
        #expect(source.hasPrefix("#if DEBUG\n") && source.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("#endif"))
        #expect(!source.contains("AccountSetup") && !source.contains("UserDefaults.standard") && !source.contains("UNUserNotificationCenter"))
    }
}
