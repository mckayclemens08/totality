import Testing
import TotalityCore
@testable import TotalityAI

/// Walkthrough 2026-12-13: a recovery key appeared in Ask's chat, and a sign-in code in its activity log.
struct AISecretRedactorTests {
    @Test func hidesARecoveryKey() {
        let text = "Your recovery key is K7QF-2M9X-WP4T-8HZC-R3NV-6YDL. Keep it safe."
        let out = AISecretRedactor.redact(text)
        #expect(!out.contains("K7QF"))
        #expect(!out.contains("6YDL"))
        #expect(out.contains("Keep it safe."))
    }

    @Test func hidesASignInCodeInASubject() {
        let out = AISecretRedactor.redact("Your Spotify login code is 482913")
        #expect(!out.contains("482913"))
        #expect(out.contains("Spotify"))
    }

    @Test func hidesLabelledPasswords() {
        #expect(AISecretRedactor.redact("wifi password: hunter2!") == "wifi password: \(AISecretRedactor.mask)")
    }

    @Test func hidesLongTokens() {
        let out = AISecretRedactor.redact("token abcd1234efgh5678ijkl9012mnop3456qrst")
        #expect(!out.contains("abcd1234"))
    }

    @Test func leavesOrdinaryTextAlone() {
        let texts = [
            "Final exams start Monday at 9:00 in room 2041.",
            "Meet at 1600 Pennsylvania Ave in 2026",
            "Dinner with Sam on Dec 14, about $1250 for the trip",
            "Read chapter four of the Kant book",
        ]
        for text in texts { #expect(AISecretRedactor.redact(text) == text) }
    }

    @Test func keepsYearsInCodeContexts() {
        #expect(AISecretRedactor.redact("Sign in to see your 2026 recap") == "Sign in to see your 2026 recap")
    }

    @Test func activityEntriesAreRedactedWhenMade() {
        let entry = AIActivityEntry(moduleName: "Mail", kind: .read, what: "Your verification code is 771204")
        #expect(!entry.what.contains("771204"))
    }

    @Test func cleanerDropsNarration() {
        let out = AIAnswerCleaner.clean("The user is asking for a summary of their inbox. You have 3 unread emails.")
        #expect(out == "You have 3 unread emails.")
        #expect(AIAnswerCleaner.clean("You have 3 unread emails.") == "You have 3 unread emails.")
    }

    @Test func generalQuestionsReadNothing() {
        let granted: Set<ModuleID> = [.mail, .calendar, .tasks, .reader, .weather, .news]
        #expect(AIReadScope(question: "Are you functional?", focusedModule: nil, granted: granted).modules.isEmpty)
        #expect(AIReadScope(question: "What is this?", focusedModule: nil, granted: granted).modules.isEmpty)
        #expect(!AIReadScope(question: "What's on my plate today?", focusedModule: nil, granted: granted).modules.isEmpty)
        #expect(AIReadScope.pointsAtSomething("What is this?"))
    }
}

/// Review findings (Codex and Antigravity, 2026-12-13).
struct AISecretRedactorReviewTests {
    @Test func labelledRecoveryKeyHidesWholeKey() {
        let out = AISecretRedactor.redact("Recovery key: K7QF 2M9X WP4T 8HZC")
        for part in ["K7QF", "2M9X", "WP4T", "8HZC"] { #expect(!out.contains(part)) }
    }

    @Test func multiwordPasswords() {
        let out = AISecretRedactor.redact("Password: correct horse battery staple\nSee you Friday")
        #expect(!out.contains("horse"))
        #expect(!out.contains("staple"))
        #expect(out.contains("See you Friday"))
    }

    @Test func codeThatLooksLikeAYear() {
        #expect(!AISecretRedactor.redact("Your sign-in code is 2026").contains("2026"))
    }

    @Test func base64Tokens() {
        let out = AISecretRedactor.redact("token: abc then aGVsbG8gd29ybGQgdGhpcyBpcyBhIHRlc3QgdG9rZW4=")
        #expect(!out.contains("aGVsbG8"))
    }

    @Test func numbersNearUnrelatedCodeWordsStay() {
        let text = "Use the door code. Meet at 4821 Main St or call 801-555-1234. ZIP code 84101."
        #expect(AISecretRedactor.redact(text) == text)
    }

    @Test func realCodeHiddenButPhoneKept() {
        let out = AISecretRedactor.redact("Your verification code is 771204. Questions? Call 801-555-1234.")
        #expect(!out.contains("771204"))
        #expect(out.contains("801-555-1234"))
    }
}
