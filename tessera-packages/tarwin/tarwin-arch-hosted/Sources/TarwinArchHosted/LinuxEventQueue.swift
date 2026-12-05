#if os(Linux)
import CHostLinux
import Foundation
import Glibc

/// An opaque registration identity, unique within its event queue.
public struct HostEventToken: Hashable, Sendable {
  public let rawValue: UInt64
}

/// A readiness notification; descriptor bytes remain unread.
public struct HostEvent: Sendable {
  /// The host mechanism which became ready.
  public enum Kind: Sendable { case machPort, read, write, processExit, timer, user }
  public let token: HostEventToken
  public let kind: Kind
  public let data: Int64
}

/// A concurrent epoll queue with serialized registration and independent waiters.
public final class HostEventQueue: @unchecked Sendable {
  private struct Registration {
    let fd: Int32
    let events: UInt32
    let kind: HostEvent.Kind
    let once: Bool
    let ownedFD: Bool
  }
  private let descriptor: Int32
  private let lock = NSLock()
  private var next: UInt64 = 1
  private var registrations: [HostEventToken: Registration] = [:]
  /// The registrations of one descriptor, in registration order. A descriptor
  /// has at most one read and one write public registration, so event
  /// dispatch and cancellation inspect only those instead of every
  /// registration in the queue.
  private var tokensByFD: [Int32: [HostEventToken]] = [:]
  private var masks: [Int32: UInt32] = [:]

  /// Creates an empty queue; descriptor exhaustion is reported to the caller.
  public init() throws {
    descriptor = thl_epoll_create()
    guard descriptor >= 0 else { throw HostError("epoll_create", code: errno) }
  }
  deinit {
    for entry in registrations.values where entry.ownedFD { close(entry.fd) }
    close(descriptor)
  }

  /// Mach ports do not exist on Linux; registration fails closed.
  public func registerMachPort(_ port: borrowing HostPort) throws -> HostEventToken {
    throw HostError("mach port registration unsupported", code: ENOSYS)
  }

  /// Borrows a descriptor until cancellation; duplicate direction registrations are rejected.
  public func registerFileDescriptor(_ fd: Int32, write: Bool = false) throws -> HostEventToken {
    guard fd >= 0 else { throw HostError("descriptor", code: EBADF) }
    let events = UInt32(write ? THL_EPOLL_OUT : THL_EPOLL_IN) | UInt32(THL_EPOLL_RDHUP)
    return try addFD(fd, events: events, kind: write ? .write : .read, once: false, ownedFD: false)
  }

  /// Watches an existing process once through pidfd; register before allowing it to exit.
  public func registerProcessExit(_ pid: Int32) throws -> HostEventToken {
    guard pid > 0 else { throw HostError("pid", code: EINVAL) }
    let fd = thl_pidfd_open(pid)
    guard fd >= 0 else { throw HostError("pidfd_open", code: errno) }
    do {
      return try addFD(fd, events: UInt32(THL_EPOLL_IN), kind: .processExit, once: true, ownedFD: true)
    } catch {
      close(fd)
      throw error
    }
  }

  /// Registers a manual completion edge. Signalling one wakes a waiter without
  /// carrying a message or consuming kernel memory per signal; signals made
  /// before delivery coalesce because the waiter is expected to drain every
  /// completion that became ready. Delivery resets the edge, and cancellation
  /// is the end of its lifetime.
  public func registerUserEvent() throws -> HostEventToken {
    let fd = thl_eventfd_create()
    guard fd >= 0 else { throw HostError("eventfd", code: errno) }
    do {
      return try addFD(fd, events: UInt32(THL_EPOLL_IN), kind: .user, once: false, ownedFD: true)
    } catch {
      close(fd)
      throw error
    }
  }

  /// Signals a registered manual completion edge. Concurrent callers race
  /// with cancellation in the queue's serialization: the signal either lands
  /// before cancellation or is refused after it. A token of another kind is
  /// never signalled as a user event.
  public func signalUserEvent(_ token: HostEventToken) throws {
    lock.lock()
    defer { lock.unlock() }
    guard let entry = registrations[token] else { throw HostError("user event", code: ENOENT) }
    guard entry.kind == .user else { throw HostError("user event", code: EINVAL) }
    guard thl_eventfd_signal(entry.fd) == 0 else { throw HostError("user event signal", code: errno) }
  }

  /// Schedules an absolute monotonic deadline; an optional positive interval repeats thereafter.
  public func registerTimer(deadlineNanos: UInt64, repeatingNanos: UInt64? = nil) throws -> HostEventToken {
    if let interval = repeatingNanos, interval == 0 || interval > UInt64(Int.max) {
      throw HostError("timer interval", code: EINVAL)
    }
    let fd = thl_timerfd_create()
    guard fd >= 0 else { throw HostError("timerfd_create", code: errno) }
    guard thl_timerfd_set_absolute(fd, deadlineNanos, repeatingNanos ?? 0) == 0 else {
      let code = errno
      close(fd)
      throw HostError("timerfd_settime", code: code)
    }
    do {
      return try addFD(fd, events: UInt32(THL_EPOLL_IN), kind: .timer, once: repeatingNanos == nil, ownedFD: true)
    } catch {
      close(fd)
      throw error
    }
  }

  /// Removes a registration; cancellation is idempotent, including after a one-shot fires.
  public func cancel(_ token: HostEventToken) throws {
    lock.lock()
    defer { lock.unlock() }
    guard let entry = registrations[token] else { return }
    try unregisterLocked(token, entry)
  }

  /// Waits for up to 64 events; nil blocks, zero polls, and interruptions return an empty batch.
  public func wait(timeoutNanos: UInt64? = nil) throws -> [HostEvent] {
    var events = [thl_event](repeating: thl_event(), count: 64)
    let timeoutMS: Int32
    if let timeoutNanos {
      timeoutMS = timeoutNanos == 0 ? 0 : timeoutNanos > UInt64(Int32.max) * 1_000_000
        ? Int32.max : Int32((timeoutNanos + 999_999) / 1_000_000)
    } else {
      timeoutMS = -1
    }
    let count = thl_epoll_wait(descriptor, &events, Int32(events.count), timeoutMS)
    if count < 0 {
      if errno == EINTR { return [] }
      throw HostError("epoll wait", code: errno)
    }

    lock.lock()
    defer { lock.unlock() }
    var output: [HostEvent] = []
    for event in events.prefix(Int(count)) {
      let fd = Int32(event.user)
      for token in tokensByFD[fd] ?? [] {
        guard let entry = registrations[token] else { continue }
        let hangup = event.events & UInt32(THL_EPOLL_ERR | THL_EPOLL_HUP | THL_EPOLL_RDHUP) != 0
        guard event.events & entry.events != 0 || hangup else { continue }
        var data: Int64 = 0
        switch entry.kind {
        case .read:
          var bytes: Int32 = 0
          if thl_fionread(fd, &bytes) == 0 { data = Int64(bytes) }
        case .write:
          data = 1
        case .processExit, .machPort:
          data = 0
        case .user:
          var signals: UInt64 = 0
          _ = withUnsafeMutablePointer(to: &signals) {
            read(fd, $0, MemoryLayout<UInt64>.size)
          }
          data = 0
        case .timer:
          var expirations: UInt64 = 0
          _ = withUnsafeMutablePointer(to: &expirations) {
            read(fd, $0, MemoryLayout<UInt64>.size)
          }
          data = Int64(min(expirations, UInt64(Int64.max)))
        }
        if entry.once { try unregisterLocked(token, entry) }
        output.append(HostEvent(token: token, kind: entry.kind, data: data))
      }
    }
    return output
  }

  private func addFD(
    _ fd: Int32, events: UInt32, kind: HostEvent.Kind, once: Bool, ownedFD: Bool
  ) throws -> HostEventToken {
    lock.lock()
    defer { lock.unlock() }
    guard !(tokensByFD[fd] ?? []).contains(where: { registrations[$0]?.kind == kind }) else {
      throw HostError("duplicate registration", code: EEXIST)
    }
    let token = HostEventToken(rawValue: next)
    next += 1
    let key = UInt64(UInt(bitPattern: Int(fd)))
    if let existing = masks[fd] {
      let combined = existing | events
      guard thl_epoll_modify(descriptor, fd, combined, key) == 0 else {
        throw HostError("epoll modify", code: errno)
      }
      masks[fd] = combined
    } else {
      guard thl_epoll_add(descriptor, fd, events, key) == 0 else {
        throw HostError("epoll add", code: errno)
      }
      masks[fd] = events
    }
    registrations[token] = Registration(fd: fd, events: events, kind: kind, once: once, ownedFD: ownedFD)
    tokensByFD[fd, default: []].append(token)
    return token
  }

  private func unregisterLocked(_ token: HostEventToken, _ entry: Registration) throws {
    guard masks[entry.fd] != nil else {
      registrations.removeValue(forKey: token)
      removeToken(token, fd: entry.fd)
      if entry.ownedFD { close(entry.fd) }
      return
    }
    let remainingTokens = (tokensByFD[entry.fd] ?? []).filter { $0 != token }
    let remaining = remainingTokens.reduce(UInt32(0)) { partial, other in
      guard let events = registrations[other]?.events else { return partial }
      return partial | events
    }
    // Keep the registration tables unchanged unless the kernel interest was
    // updated successfully; a failed cancellation may be retried.
    if remaining == 0 {
      if thl_epoll_delete(descriptor, entry.fd) < 0 && errno != ENOENT && errno != EBADF {
        throw HostError("epoll delete", code: errno)
      }
      masks.removeValue(forKey: entry.fd)
    } else {
      let key = UInt64(UInt(bitPattern: Int(entry.fd)))
      guard thl_epoll_modify(descriptor, entry.fd, remaining, key) == 0 else {
        throw HostError("epoll modify", code: errno)
      }
      masks[entry.fd] = remaining
    }
    registrations.removeValue(forKey: token)
    removeToken(token, fd: entry.fd)
    if entry.ownedFD { close(entry.fd) }
  }

  private func removeToken(_ token: HostEventToken, fd: Int32) {
    guard var tokens = tokensByFD[fd] else { return }
    tokens.removeAll { $0 == token }
    if tokens.isEmpty { tokensByFD.removeValue(forKey: fd) } else { tokensByFD[fd] = tokens }
  }
}
#endif
