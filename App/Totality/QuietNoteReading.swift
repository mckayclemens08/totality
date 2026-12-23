#if canImport(MatrixRustSDK)
import MatrixRustSDK
import TotalityMessages

extension MessageType {
    /// A hidden note from another Totality app, in the form sent now or the first one, which chat previews and
    /// alerts still meet in older messages.
    var quietNote: (type: String, payload: String)? {
        switch self {
        case .notice(let notice):
            guard let formatted = notice.formatted, case .unknown(let format) = formatted.format,
                  QuietNote.isOurs(format) else { return nil }
            return (format, formatted.body)
        case .other(let type, let body) where QuietNote.isOurs(type):
            return (type, body)
        default:
            return nil
        }
    }
}
#endif
