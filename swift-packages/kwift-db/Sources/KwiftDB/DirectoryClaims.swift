import Foundation

/// The database directories this process has open through ``Replica/open(directory:functions:retention:)``.
///
/// A directory's store numbers its write batches from its own manifest, so
/// two stores open on one directory both write batches under the same
/// sequence numbers and corrupt the sorted tables they flush. A claim keeps
/// one opener per directory: a second opener waits until the first closes.
actor DirectoryClaims {
  static let shared = DirectoryClaims()

  /// One waiting opener. Cancellation and the holder's release race freely,
  /// so the waiter itself decides exactly once which one won.
  private final class Waiter: @unchecked Sendable {
    private enum State {
      case waiting
      case granted
      case cancelled
    }

    private let lock = NSLock()
    private var state = State.waiting
    private var continuation: CheckedContinuation<Void, any Error>?

    /// Attaches the continuation that enqueueing is about to suspend.
    /// Returns false when cancellation arrived first, after resuming it.
    func attach(_ continuation: CheckedContinuation<Void, any Error>) -> Bool {
      lock.lock()
      guard state != .cancelled else {
        lock.unlock()
        continuation.resume(throwing: CancellationError())
        return false
      }
      self.continuation = continuation
      lock.unlock()
      return true
    }

    /// Cancels the wait when it has not already been granted.
    func cancel() {
      lock.lock()
      guard state != .granted else {
        lock.unlock()
        return
      }
      state = .cancelled
      let continuation = self.continuation
      self.continuation = nil
      lock.unlock()
      continuation?.resume(throwing: CancellationError())
    }

    /// Grants the claim when cancellation has not already won. The caller
    /// resumes the returned continuation after updating its queue.
    func grant() -> CheckedContinuation<Void, any Error>? {
      lock.lock()
      guard state == .waiting else {
        lock.unlock()
        return nil
      }
      state = .granted
      let continuation = self.continuation
      self.continuation = nil
      lock.unlock()
      return continuation
    }
  }

  private var claimed: Set<String> = []
  private var waiters: [String: [Waiter]] = [:]

  /// Waits until no one holds `directory`, then holds it. Cancellation while
  /// waiting abandons the wait rather than keeping a dead opener in line.
  func claim(_ directory: URL) async throws {
    let path = Self.path(directory)
    if claimed.insert(path).inserted {
      if Task.isCancelled {
        releaseClaim(path)
        throw CancellationError()
      }
      return
    }

    let waiter = Waiter()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        if waiter.attach(continuation) {
          waiters[path, default: []].append(waiter)
        }
      }
    } onCancel: {
      waiter.cancel()
    }

    if Task.isCancelled {
      releaseClaim(path)
      throw CancellationError()
    }
  }

  /// Hands `directory` to the longest waiter still waiting, or frees it.
  func release(_ directory: URL) {
    releaseClaim(Self.path(directory))
  }

  private func releaseClaim(_ path: String) {
    guard var queue = waiters[path] else {
      claimed.remove(path)
      return
    }
    while !queue.isEmpty {
      let next = queue.removeFirst()
      if let continuation = next.grant() {
        waiters[path] = queue.isEmpty ? nil : queue
        continuation.resume()
        return
      }
    }
    waiters[path] = nil
    claimed.remove(path)
  }

  private static func path(_ directory: URL) -> String {
    directory.standardizedFileURL.resolvingSymlinksInPath().path
  }
}
