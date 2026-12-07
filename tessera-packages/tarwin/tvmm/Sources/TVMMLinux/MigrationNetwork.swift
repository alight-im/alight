#if os(Linux)
import Glibc
#elseif os(macOS)
import Darwin
#endif
import TVMM

// Hosted network attachment for §24.4 live migration. The migration layer
// deliberately owns machine ownership, key provisioning and confidential
// record protection; this file owns only the host's ordered TCP byte stream.
// It has no migration grammar of its own: ciphertext produced by
// MigrationConfidentialPeer or MigrationConfidential*Endpoint is written
// whole to the stream, and arbitrary bytes read from the stream are offered
// to the receiving endpoint without reinterpretation.
//
// The stream is blocking when created. A monitor normally dedicates one
// inbound thread to a migration connection or integrates the nonblocking
// operations with its host event loop. Blocking is not migration
// backpressure evidence: output must first be committed to
// MigrationConfidentialOutputQueue, because a socket can consume a proper
// prefix of a ciphertext frame while the migration sender must not treat
// that prefix as either accepted or rejected.

/// The result of one nonblocking or blocking read of a migration socket.
/// `.wouldBlock` is exact zero progress in nonblocking mode, never an
/// operating-system failure. `.end` is the peer's clean shutdown of its
/// sending side; it is different from failure because a partial TVMS frame at
/// that point is the confidential transport's truncation evidence, not an
/// operating-system error.
public enum MigrationNetworkRead: Equatable, Sendable {
  case bytes([UInt8])
  case wouldBlock
  case end
  case failure
}

/// The result of one best-effort socket write. A partial `.bytes` answer is
/// exact: exactly that many leading bytes were consumed. Migration ciphertext
/// therefore remains in the output queue at its unaccepted prefix rather than
/// being regenerated or duplicated.
public enum MigrationNetworkWrite: Equatable, Sendable {
  case bytes(Int)
  case wouldBlock
  case failure
}

/// Socket readiness for host event-loop integration. These bits are readiness
/// evidence only; the byte-stream operations remain authoritative. `.failure`
/// covers error, hangup and invalid-descriptor conditions because migration
/// handles all of them the same way: the connection is ambiguous and must be
/// replaced at a migration position.
public struct MigrationNetworkEvents: OptionSet, Equatable, Sendable {
  public let rawValue: Int16
  public init(rawValue: Int16) { self.rawValue = rawValue }

  public static let readable = MigrationNetworkEvents(rawValue: 1)
  public static let writable = MigrationNetworkEvents(rawValue: 2)
  public static let failure = MigrationNetworkEvents(rawValue: 4)
}

private func migrationNetworkPollInterest(_ events: MigrationNetworkEvents) -> Int16 {
  var interest: Int16 = 0
  if events.contains(.readable) { interest |= Int16(POLLIN) }
  if events.contains(.writable) { interest |= Int16(POLLOUT) }
  return interest
}

private func migrationNetworkPollResult(_ revents: Int16) -> MigrationNetworkEvents {
  var events: MigrationNetworkEvents = []
  if revents & Int16(POLLIN) != 0 { events.insert(.readable) }
  if revents & Int16(POLLOUT) != 0 { events.insert(.writable) }
  if revents & Int16(POLLERR) != 0 || revents & Int16(POLLHUP) != 0
    || revents & Int16(POLLNVAL) != 0
  {
    events.insert(.failure)
  }
  return events
}

private func migrationNetworkWait(
  descriptor: Int32, events: MigrationNetworkEvents, timeoutMilliseconds: Int32
) -> MigrationNetworkEvents? {
  guard !events.isEmpty, timeoutMilliseconds >= -1 else { return nil }
  var item = pollfd(
    fd: descriptor, events: migrationNetworkPollInterest(events), revents: 0)
  while true {
    let ready = poll(&item, 1, timeoutMilliseconds)
    if ready > 0 { return migrationNetworkPollResult(item.revents) }
    if ready == 0 { return [] }
    if migrationNetworkErrno == EINTR { continue }
    return nil
  }
}

private func migrationNetworkClose(_ descriptor: Int32) {
  #if os(Linux)
  _ = Glibc.close(descriptor)
  #elseif os(macOS)
  _ = Darwin.close(descriptor)
  #endif
}

/// Exact descriptor lifetime underneath a stream or listener. Operations
/// pin the descriptor while they are inside the kernel; close first excludes
/// new operations, shutdown/poll timeout then makes pinned operations leave,
/// and only the last pinned operation lets the descriptor number be closed.
/// This prevents the POSIX descriptor-reuse race in which a concurrent close
/// makes a blocked read or write operate on an unrelated reused descriptor.
private final class MigrationNetworkIOState {
  private var mutex = pthread_mutex_t()
  private var condition = pthread_cond_t()
  private var active = 0
  private var closing = false

  init() {
    pthread_mutex_init(&mutex, nil)
    pthread_cond_init(&condition, nil)
  }

  deinit {
    pthread_cond_destroy(&condition)
    pthread_mutex_destroy(&mutex)
  }

  var isClosing: Bool {
    pthread_mutex_lock(&mutex)
    let answer = closing
    pthread_mutex_unlock(&mutex)
    return answer
  }

  func begin() -> Bool {
    pthread_mutex_lock(&mutex)
    if closing {
      pthread_mutex_unlock(&mutex)
      return false
    }
    active += 1
    pthread_mutex_unlock(&mutex)
    return true
  }

  func end() {
    pthread_mutex_lock(&mutex)
    active -= 1
    if active == 0 { pthread_cond_broadcast(&condition) }
    pthread_mutex_unlock(&mutex)
  }

  /// Close exactly once. `wake` runs after new operations have been excluded
  /// but before waiting, so a blocking stream operation leaves its kernel
  /// operation rather than pinning the descriptor forever. The first caller
  /// owns the close; later callers cannot close a potentially reused number.
  func close(descriptor: Int32, wake: () -> Void) -> Bool {
    pthread_mutex_lock(&mutex)
    if closing {
      pthread_mutex_unlock(&mutex)
      return false
    }
    closing = true
    pthread_mutex_unlock(&mutex)

    wake()

    pthread_mutex_lock(&mutex)
    while active != 0 { pthread_cond_wait(&condition, &mutex) }
    pthread_mutex_unlock(&mutex)
    migrationNetworkClose(descriptor)
    return true
  }
}

private var migrationNetworkErrno: Int32 { errno }

private var migrationNetworkStreamSocketType: Int32 {
  #if os(Linux)
  return Int32(SOCK_STREAM.rawValue)
  #elseif os(macOS)
  return SOCK_STREAM
  #endif
}

private var migrationNetworkNoSignalFlags: Int32 {
  #if os(Linux)
  return Int32(MSG_NOSIGNAL)
  #elseif os(macOS)
  return 0
  #endif
}

/// Set close-on-exec and, where the platform needs it, the no-SIGPIPE socket
/// option. Migration transport must report an end or failure on the byte
/// stream; it must never kill the hosting monitor process as a side effect.
private func migrationNetworkPrepareSocket(_ descriptor: Int32) -> Bool {
  let flags = fcntl(descriptor, F_GETFD)
  guard flags >= 0, fcntl(descriptor, F_SETFD, flags | FD_CLOEXEC) == 0 else { return false }
  #if os(macOS)
  var one: Int32 = 1
  guard setsockopt(
    descriptor, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0
  else { return false }
  #endif
  return true
}

private func migrationNetworkSetNonblocking(_ descriptor: Int32, _ enabled: Bool) -> Bool {
  let flags = fcntl(descriptor, F_GETFL)
  guard flags >= 0 else { return false }
  let updated = enabled ? flags | O_NONBLOCK : flags & ~O_NONBLOCK
  return fcntl(descriptor, F_SETFL, updated) == 0
}

/// One owned TCP connection used as a migration byte stream. The object is
/// deliberately small and synchronous: one thread may read while another
/// writes, but ordering multiple concurrent writers is the caller's lane.
/// Closing is idempotent at the object boundary and uses `shutdown` first so
/// a reader blocked in `readSome` observes stream end rather than leaking the
/// connection in the kernel.
public final class MigrationNetworkStream: @unchecked Sendable {
  private let descriptor: Int32
  private let ioState = MigrationNetworkIOState()

  init(descriptor: Int32) { self.descriptor = descriptor }

  deinit { close() }

  /// Connect to `service` at `host`. `host` and `service` are ordinary
  /// numeric or resolver names accepted by `getaddrinfo`; no TVMM-owned
  /// addressing or discovery is hidden in this transport. Nil means no
  /// address could be connected, while a resolver or machine failure is not
  /// distinguished because neither is migration evidence.
  public static func connect(host: String, service: String) -> MigrationNetworkStream? {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = migrationNetworkStreamSocketType
    var answer: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, service, &hints, &answer) == 0, let first = answer else { return nil }
    defer { freeaddrinfo(first) }

    var current: UnsafeMutablePointer<addrinfo>? = first
    while let info = current?.pointee {
      defer { current = info.ai_next }
      let descriptor = socket(info.ai_family, info.ai_socktype, info.ai_protocol)
      guard descriptor >= 0, migrationNetworkPrepareSocket(descriptor) else {
        if descriptor >= 0 { migrationNetworkClose(descriptor) }
        continue
      }
      #if os(Linux)
      let connected = Glibc.connect(descriptor, info.ai_addr, info.ai_addrlen) == 0
      #elseif os(macOS)
      let connected = Darwin.connect(descriptor, info.ai_addr, info.ai_addrlen) == 0
      #endif
      guard connected else {
        migrationNetworkClose(descriptor)
        continue
      }
      return MigrationNetworkStream(descriptor: descriptor)
    }
    return nil
  }

  /// The numeric local service name, normally the bound TCP port in decimal.
  /// For an ephemeral listener this is the address the control plane publishes
  /// to the migration peer; no port-scanning or guessing is needed.
  public var localService: String? {
    guard ioState.begin() else { return nil }
    defer { ioState.end() }
    var address = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    return withUnsafeMutablePointer(to: &address) { storage in
      storage.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
        guard getsockname(descriptor, socketAddress, &length) == 0 else { return nil }
        return migrationNetworkServiceName(socketAddress, length: length)
      }
    }
  }

  /// Close the stream. The first call transfers ownership out of the object;
  /// later calls are false rather than accidentally closing a descriptor
  /// number the kernel may have reused. A concurrent reader or writer is
  /// woken by shutdown and finishes with failure/end before the descriptor is
  /// closed, so the POSIX descriptor number can never be reused beneath it.
  @discardableResult public func close() -> Bool {
    ioState.close(descriptor: descriptor) { _ = shutdown(descriptor, SHUT_RDWR) }
  }

  /// Put the descriptor in or out of nonblocking mode. The initial mode is
  /// blocking. Mode changes are host scheduling policy, never migration data.
  @discardableResult public func setNonblocking(_ enabled: Bool) -> Bool {
    guard ioState.begin() else { return false }
    defer { ioState.end() }
    return migrationNetworkSetNonblocking(descriptor, enabled)
  }

  /// Wait for socket readiness. A zero timeout is a poll, a positive timeout
  /// is milliseconds and minus one waits indefinitely. The result is a hint
  /// for scheduling the exact `readSome`/`writeSome` operation; TCP readiness
  /// never creates a migration record boundary or output acceptance by itself.
  public func wait(
    for events: MigrationNetworkEvents, timeoutMilliseconds: Int32
  ) -> MigrationNetworkEvents? {
    guard ioState.begin() else { return nil }
    defer { ioState.end() }
    return migrationNetworkWait(
      descriptor: descriptor, events: events, timeoutMilliseconds: timeoutMilliseconds)
  }

  /// Write as much of `bytes` as one socket operation accepts. This method
  /// honours the descriptor's current blocking mode. A partial answer consumes
  /// exactly that leading byte count; callers inspect it and retry the suffix.
  public func writeSome(_ bytes: [UInt8]) -> MigrationNetworkWrite {
    writeSome(bytes[...])
  }

  /// Write as much of one contiguous slice as one socket operation accepts.
  /// This is the form network output draining uses because copying the slice
  /// back into an array would make every large migration frame cost another
  /// host memory copy.
  public func writeSome(_ bytes: ArraySlice<UInt8>) -> MigrationNetworkWrite {
    guard ioState.begin() else { return .failure }
    defer { ioState.end() }
    guard !bytes.isEmpty else { return .bytes(0) }
    return bytes.withUnsafeBytes { buffer in
      guard let base = buffer.baseAddress else { return .bytes(0) }
      while true {
        let written = send(descriptor, base, bytes.count, migrationNetworkNoSignalFlags)
        if written > 0 { return .bytes(written) }
        if written == 0 { return .bytes(0) }
        if migrationNetworkErrno == EINTR { continue }
        if migrationNetworkErrno == EAGAIN || migrationNetworkErrno == EWOULDBLOCK {
          return .wouldBlock
        }
        return .failure
      }
    }
  }

  /// Drain a confidential output queue into this stream. The queue owns the
  /// atomic complete-frame boundary; this adapter contributes only exact TCP
  /// prefix consumption. `.wouldBlock` is zero progress, never an error or a
  /// migration retry decision.
  public func drainConfidentialOutput(
    _ queue: inout MigrationConfidentialOutputQueue
  ) -> MigrationConfidentialOutputDrain {
    queue.drain { slice in
      switch writeSome(slice) {
      case .bytes(let count): return count
      case .wouldBlock: return 0
      case .failure: return nil
      }
    }
  }

  /// Write the complete byte array on a blocking stream. False means the
  /// stream failed before completion; because TCP does not expose how much of
  /// the final failing operation the peer received, migration code must treat
  /// the connection as ambiguous and replace it rather than resynchronizing in
  /// the middle of ciphertext.
  public func writeAll(_ bytes: [UInt8]) -> Bool {
    guard ioState.begin() else { return false }
    defer { ioState.end() }
    var offset = 0
    while offset < bytes.count {
      let written: Int = bytes.withUnsafeBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return 0 }
        return send(
          descriptor, base.advanced(by: offset), bytes.count - offset,
          migrationNetworkNoSignalFlags)
      }
      if written > 0 {
        offset += written
        continue
      }
      if written < 0, migrationNetworkErrno == EINTR { continue }
      return false
    }
    return true
  }

  /// Read up to `maximum` bytes. Chunk boundaries are explicitly meaningless:
  /// TCP is the ordered byte stream the confidential endpoint requires, while
  /// TVMS/TVMA framing inside the ciphertext supplies every record boundary.
  /// In nonblocking mode `.wouldBlock` is exact zero progress; no bytes are
  /// consumed and the same read may be retried when readiness changes.
  public func readSome(maximum: Int = 65536) -> MigrationNetworkRead {
    guard maximum > 0 else { return .failure }
    guard ioState.begin() else { return .failure }
    defer { ioState.end() }
    var bytes = [UInt8](repeating: 0, count: maximum)
    while true {
      let count = bytes.withUnsafeMutableBytes { buffer -> Int in
        guard let base = buffer.baseAddress else { return -1 }
        return recv(descriptor, base, maximum, 0)
      }
      if count > 0 {
        bytes.removeLast(bytes.count - count)
        return .bytes(bytes)
      }
      if count == 0 { return .end }
      if migrationNetworkErrno == EINTR { continue }
      if migrationNetworkErrno == EAGAIN || migrationNetworkErrno == EWOULDBLOCK {
        return .wouldBlock
      }
      return .failure
    }
  }
}

/// One owned TCP listener for migration connections. It accepts only the
/// byte-stream transport; peer authentication remains the provisioned
/// migration transcript and keys, so an arbitrary network peer that reaches
/// this listener still cannot make migration plaintext valid.
public final class MigrationNetworkListener: @unchecked Sendable {
  private let descriptor: Int32
  private let ioState = MigrationNetworkIOState()

  deinit { close() }

  private init?(descriptor: Int32) {
    guard migrationNetworkPrepareSocket(descriptor) else {
      migrationNetworkClose(descriptor)
      return nil
    }
    self.descriptor = descriptor
  }

  /// Bind and listen at `service` on `host`. Pass nil for the host to use the
  /// resolver's passive wildcard addresses. The backlog is bounded by the
  /// caller; migration normally has very few outstanding inbound connections,
  /// but the kernel remains free to apply its smaller limit.
  public static func listen(
    host: String?, service: String, backlog: Int32 = 16
  ) -> MigrationNetworkListener? {
    guard backlog > 0 else { return nil }
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = migrationNetworkStreamSocketType
    hints.ai_flags = AI_PASSIVE
    var answer: UnsafeMutablePointer<addrinfo>?
    let lookup: Int32
    if let host {
      lookup = getaddrinfo(host, service, &hints, &answer)
    } else {
      lookup = getaddrinfo(nil, service, &hints, &answer)
    }
    guard lookup == 0, let first = answer else { return nil }
    defer { freeaddrinfo(first) }

    var current: UnsafeMutablePointer<addrinfo>? = first
    while let info = current?.pointee {
      defer { current = info.ai_next }
      let descriptor = socket(info.ai_family, info.ai_socktype, info.ai_protocol)
      guard descriptor >= 0 else { continue }
      var one: Int32 = 1
      _ = setsockopt(
        descriptor, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
      guard bind(descriptor, info.ai_addr, info.ai_addrlen) == 0 else {
        migrationNetworkClose(descriptor)
        continue
      }
      #if os(Linux)
      let listening = Glibc.listen(descriptor, backlog) == 0
      #elseif os(macOS)
      let listening = Darwin.listen(descriptor, backlog) == 0
      #endif
      guard listening else {
        migrationNetworkClose(descriptor)
        continue
      }
      guard migrationNetworkSetNonblocking(descriptor, true) else {
        migrationNetworkClose(descriptor)
        continue
      }
      return MigrationNetworkListener(descriptor: descriptor)
    }
    return nil
  }

  /// Wait until the listener is readable, which means at least one inbound
  /// connection is normally ready for `accept`. As with streams, readiness is
  /// scheduling evidence only: `accept` remains the authoritative operation.
  public func wait(
    for events: MigrationNetworkEvents = .readable, timeoutMilliseconds: Int32
  ) -> MigrationNetworkEvents? {
    var remaining = timeoutMilliseconds
    while true {
      guard ioState.begin() else { return nil }
      let slice = timeoutMilliseconds < 0 ? 20 : min(20, max(remaining, 0))
      let ready = migrationNetworkWait(
        descriptor: descriptor, events: events, timeoutMilliseconds: slice)
      ioState.end()
      guard let ready else { return nil }
      if !ready.isEmpty || timeoutMilliseconds == 0 { return ready }
      guard timeoutMilliseconds < 0 || remaining > 0 else { return ready }
      if timeoutMilliseconds > 0 { remaining -= slice }
    }
  }

  /// Accept one connection, retrying interrupted waits. Nil is an operating
  /// system or listener failure, or close racing the wait; there is no
  /// timeout policy visible inside the object. The listening descriptor is
  /// nonblocking internally and this method polls in short bounded waits so
  /// close can always finish without leaving `accept` pinned in the kernel.
  public func accept() -> MigrationNetworkStream? {
    while true {
      guard ioState.begin() else { return nil }
      let ready = migrationNetworkWait(
        descriptor: descriptor, events: .readable, timeoutMilliseconds: 20)
      guard let ready, !ready.contains(.failure), ready.contains(.readable) else {
        ioState.end()
        if ready == nil || ready?.contains(.failure) == true { return nil }
        continue
      }
      #if os(Linux)
      let accepted = Glibc.accept(descriptor, nil, nil)
      #elseif os(macOS)
      let accepted = Darwin.accept(descriptor, nil, nil)
      #endif
      ioState.end()
      if accepted >= 0 {
        // The listener is nonblocking only so close can retire its accept
        // loop. That internal scheduling mode is not the stream contract: an
        // accepted migration stream starts blocking exactly like an outbound
        // one, whichever flag-inheritance behavior the host kernel has.
        guard migrationNetworkPrepareSocket(accepted),
          migrationNetworkSetNonblocking(accepted, false)
        else {
          migrationNetworkClose(accepted)
          return nil
        }
        return MigrationNetworkStream(descriptor: accepted)
      }
      if migrationNetworkErrno == EINTR || migrationNetworkErrno == EAGAIN
        || migrationNetworkErrno == EWOULDBLOCK
      { continue }
      return nil
    }
  }

  /// The numeric service the listener is bound to. This is how an ephemeral
  /// test or host control-plane allocation learns the port it must publish.
  public var localService: String? {
    guard ioState.begin() else { return nil }
    defer { ioState.end() }
    var address = sockaddr_storage()
    var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
    return withUnsafeMutablePointer(to: &address) { storage in
      storage.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
        guard getsockname(descriptor, socketAddress, &length) == 0 else { return nil }
        return migrationNetworkServiceName(socketAddress, length: length)
      }
    }
  }

  /// Close the listener. Accepted streams are independently owned and are
  /// deliberately not closed with it. A racing `accept` leaves its bounded
  /// wait before the descriptor is closed; only the first close succeeds.
  @discardableResult public func close() -> Bool {
    ioState.close(descriptor: descriptor) { _ = shutdown(descriptor, SHUT_RDWR) }
  }
}

private func migrationNetworkServiceName(_ address: UnsafePointer<sockaddr>, length: socklen_t)
  -> String?
{
  var host = [CChar](repeating: 0, count: 128)
  var service = [CChar](repeating: 0, count: 32)
  #if os(Linux)
  let numericService = Int32(NI_NUMERICSERV)
  #elseif os(macOS)
  let numericService = NI_NUMERICSERV
  #endif
  let result = getnameinfo(
    address, length, &host, socklen_t(host.count), &service, socklen_t(service.count),
    numericService)
  guard result == 0 else { return nil }
  let bytes = service.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
  guard !bytes.isEmpty else { return nil }
  return String(decoding: bytes, as: UTF8.self)
}
