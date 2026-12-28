import Foundation

/// On-device check against commonly guessed passwords (ACC-01). Nothing leaves the phone.
public enum CommonPasswords {
    public static let message = "Too common. People guess this one first."

    /// Returns true if the password (lowercased, trimmed of outer whitespace) is on the common list,
    /// repeats a single character, or is a simple ascending/descending keyboard/digit run.
    public static func isCommon(_ password: String) -> Bool {
        let lower = password.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        if blocked.contains(lower) { return true }
        // Single repeated character (e.g., "aaaaaaaaaaaa", "111111111111").
        if Set(lower).count <= 1 { return true }
        // Simple stripped base (e.g., "password1234", "qwerty123456!", "letmein2026").
        let stripped = lower.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.symbols))
        if blocked.contains(stripped) { return true }
        // Base word followed only by digits or short trailing punctuation.
        if let splitIndex = stripped.firstIndex(where: \.isNumber) {
            let prefix = String(stripped[..<splitIndex])
            let suffix = String(stripped[splitIndex...])
            if blockedPrefixes.contains(prefix), suffix.allSatisfy(\.isNumber) {
                if isTrivialNumberSuffix(suffix) { return true }
            }
        }
        // Pure ascending or descending ASCII runs of digits/letters ("123456789012", "abcdefghijkl").
        if isSequentialRun(lower) { return true }
        return false
    }

    private static func isTrivialNumberSuffix(_ suffix: String) -> Bool {
        if suffix.isEmpty { return true }
        if Set(suffix).count == 1 { return true }
        if isSequentialRun(suffix) { return true }
        if ["123", "1234", "12345", "123456", "321", "4321", "01", "02", "99", "00", "2020", "2021", "2022", "2023", "2024", "2025", "2026", "2027"].contains(suffix) {
            return true
        }
        return false
    }

    private static func isSequentialRun(_ s: String) -> Bool {
        let scalars = s.unicodeScalars.map(\.value)
        guard scalars.count >= 3 else { return false }
        var asc = true
        var desc = true
        for i in 1..<scalars.count {
            let diff = Int64(scalars[i]) - Int64(scalars[i - 1])
            if !(diff == 1 || (scalars[i - 1] == 57 && scalars[i] == 48)) { asc = false }
            if !(diff == -1 || (scalars[i - 1] == 48 && scalars[i] == 57)) { desc = false }
        }
        return asc || desc
    }

    private static let blockedPrefixes: Set<String> = [
        "password", "passw0rd", "qwerty", "qwertyuiop", "letmein", "welcome", "admin",
        "administrator", "iloveyou", "sunshine", "princess", "monkey", "dragon", "baseball",
        "football", "soccer", "basketball", "hockey", "shadow", "master", "michael",
        "jennifer", "jessica", "ashley", "charlie", "jordan", "hunter", "flower", "summer",
        "winter", "spring", "autumn", "secret", "totality", "changeme", "trustno", "login",
        "hello", "freedom", "whatever", "batman", "superman", "starwars", "pokemon",
        "computer", "internet", "mountain", "purple", "orange", "yellow", "silver", "golden",
    ]

    private static let blocked: Set<String> = [
        "password1234", "password12345", "password123456", "password123!", "password!123",
        "password2024", "password2025", "password2026", "p@ssword1234", "p@ssw0rd1234",
        "123456789012", "123456789101", "123123123123", "123412341234", "098765432109",
        "987654321098", "000000000000", "111111111111", "qwertyuiop12", "qwerty123456",
        "qwerty12345!", "qwertyuiopas", "asdfghjklzxc", "zxcvbnmasdfg", "1q2w3e4r5t6y",
        "1qaz2wsx3edc", "qazwsxedcrfv", "letmein12345", "letmeinnow!!", "welcome12345",
        "welcome2025!", "welcome2026!", "iloveyou1234", "iloveyoumore", "iloveyoubaby",
        "trustno11234", "admin1234567", "administrator", "changeme1234", "totality1234",
        "totality2026", "monkey123456", "dragon123456", "football1234", "baseball1234",
        "sunshine1234", "princess1234", "superman1234", "starwars1234", "master123456",
        "secret123456", "correcthorsebatterystaple", "passphrase12", "mysecretpass",
        "abc123abc123", "abcd1234abcd", "abcdefghijkl", "aaaabbbbcccc", "a1b2c3d4e5f6",
        "testpassword", "newpassword1", "mypassword12", "yourpassword", "nopassword12",
        "pleaseletmein", "accessdenied", "openupplease", "jesuslovesyou", "goodmorning1",
        "happybirthday", "merrychristmas", "unitedstates", "saltlakecity", "utahutes1234",
        "byucougars12", "hikingtrails", "coffeeaddict", "chocolatelove", "bestfriends1",
        "familyfirst1", "neverforget1", "alwaysandforever", "liveyourlife", "behappy12345",
        "justdoit1234", "nothingisreal", "everythingok", "idontknow123", "forgotpassword",
    ]
}
