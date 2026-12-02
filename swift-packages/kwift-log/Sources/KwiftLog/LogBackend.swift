/// Destination for fully formed structured events.
///
/// Backends are synchronous because emission happens on the caller's thread.
/// A backend that writes to a slow or asynchronous system should enqueue the
/// event itself rather than blocking unrelated logging callers. Implementations
/// must be sendable and are invoked outside the runtime's configuration lock.
public protocol LogBackend: Sendable {
  /// Writes one immutable event.
  func write(_ event: LogEvent)
}
