import Foundation

extension Error {
    /// The work was stopped, because its screen closed or something newer took its place. Nothing went
    /// wrong, so nobody is told.
    public var isStop: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled || Task.isCancelled
    }
}
