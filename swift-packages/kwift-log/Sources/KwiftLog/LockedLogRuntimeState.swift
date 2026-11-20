import Foundation

/// Lock-protected runtime state.
///
/// `NSLock` is used rather than an actor because logging is synchronous and
/// must never hop executors or suspend the call site. The object is immutable
/// after initialization except behind the lock, so it can safely be shared.
final class LockedLogRuntimeState: @unchecked Sendable {
  private let lock = NSLock()
  private var configuration = LogConfiguration()

  /// Returns a copy of the current configuration.
  func snapshot() -> LogConfiguration {
    lock.lock()
    defer { lock.unlock() }
    return configuration
  }

  /// Atomically mutates the configuration.
  func update(_ body: (inout LogConfiguration) -> Void) {
    lock.lock()
    body(&configuration)
    lock.unlock()
  }
}
