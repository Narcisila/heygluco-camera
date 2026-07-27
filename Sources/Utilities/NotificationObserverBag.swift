import Foundation

/// Retains block-based `NotificationCenter` observer tokens and unregisters them
/// when it is released.
///
/// Two problems make this small type worth having. Block-based observers are not
/// removed automatically when the observing object dies — the token has to be
/// handed back. And a nonisolated `deinit` may not touch an actor-isolated
/// stored property, so a `@MainActor` observer cannot simply keep its tokens in
/// an array and clean them up itself.
///
/// The token list is fixed at initialization and never mutated afterwards, which
/// is what makes the `@unchecked` conformance sound: the only reason it is
/// needed at all is that `any NSObjectProtocol` is not `Sendable`.
final class NotificationObserverBag: @unchecked Sendable {

    private let tokens: [any NSObjectProtocol]

    init(tokens: [any NSObjectProtocol]) {
        self.tokens = tokens
    }

    /// Registers a main-queue observer for each name and bags every token.
    ///
    /// - Parameter handler: invoked on the main queue, so it may safely enter
    ///   `MainActor.assumeIsolated`.
    convenience init(
        observing names: [Notification.Name],
        handler: @escaping @Sendable (Notification) -> Void
    ) {
        let center = NotificationCenter.default
        self.init(tokens: names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main, using: handler)
        })
    }

    deinit {
        let center = NotificationCenter.default
        for token in tokens {
            center.removeObserver(token)
        }
    }
}
