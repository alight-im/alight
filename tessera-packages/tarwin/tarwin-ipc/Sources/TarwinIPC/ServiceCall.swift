/// The lifecycle of one service call transaction: waiting for a server,
/// being served, or ended — by reply, deadline, peer close or
/// cancellation. Only its winner completes the caller and releases any
/// donated scheduling context; a state that is not live answers false to
/// every later transition.
public enum ServiceState {
  case waiting
  case serving
  case replied
  case timedOut
  case peerClosed
  case cancelled
}

// Owned by the service's transaction table, never shared with users. The
// table holds the channel's lock across each transition. Only its winner
// completes the caller and releases any donated scheduling context.
/// One transaction in a service's call table, owned by the table and
/// never shared with users. The table holds the channel's lock across each
/// transition, which is what makes a reply, a deadline and a cancellation
/// exclusive: exactly one of them moves the call out of its live state.
public struct ServiceCall {
  public let transaction: UInt64
  public let deadline: UInt64
  public let context: UInt64
  public internal(set) var server: UInt64
  public internal(set) var state: ServiceState

  public func live() -> Bool { return state == .waiting || state == .serving }

  public mutating func expire(_ now: UInt64) -> Bool {
    if !live() || deadline == 0xffff_ffff_ffff_ffff || now < deadline { return false }
    state = .timedOut
    return true
  }

  public mutating func receive(_ worker: UInt64, _ now: UInt64) -> Bool {
    if state != .waiting || worker == 0 || expire(now) { return false }
    server = worker
    state = .serving
    return true
  }

  public mutating func reply(_ txid: UInt64, _ worker: UInt64, _ now: UInt64) -> Bool {
    if state != .serving || transaction != txid || server != worker || expire(now) { return false }
    state = .replied
    return true
  }

  public mutating func cancel(_ peerDied: Bool) -> Bool {
    if !live() { return false }
    if peerDied { state = .peerClosed } else { state = .cancelled }
    return true
  }

  public func donatedTo(_ worker: UInt64) -> UInt64 {
    if state == .serving && server == worker { return context }
    return 0
  }

  public init(
    transaction: UInt64, deadline: UInt64, context: UInt64, server: UInt64, state: ServiceState
  ) {
    self.transaction = transaction
    self.deadline = deadline
    self.context = context
    self.server = server
    self.state = state
  }
}

public func inlineCall(_ bytes: UInt32, _ handles: UInt32) -> Bool {
  return bytes <= 128 && handles <= 4
}

@inline(__always)
private func serviceWireWord(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= unsafe UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

@inline(__always)
private func serviceWireFlags(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
  unsafe UInt32(bytes[16]) | UInt32(bytes[17]) << 8 | UInt32(bytes[18]) << 16
    | UInt32(bytes[19]) << 24
}

/// Decode the fixed v1 service header fields the kernel needs for transport
/// routing. The body, ordinal, version and protocol-specific flag bits remain
/// user wire data; the kernel validates only the transaction/routing shape it
/// relies on. A valid request carries a nonzero transaction and none of the
/// RESPONSE, ERROR or EVENT bits. A valid reply carries the same nonzero
/// transaction, RESPONSE and not EVENT; ERROR remains meaningful on replies.
public func serviceRequestTransactionValid(
  _ bytes: UnsafeRawBufferPointer, transaction: UInt64
) -> Bool {
  guard bytes.count >= 24, transaction != 0,
    unsafe serviceWireWord(bytes, at: 0) == transaction
  else { return false }
  return unsafe serviceWireFlags(bytes) & 7 == 0
}

public func serviceReplyTransactionValid(
  _ bytes: UnsafeRawBufferPointer, transaction: UInt64
) -> Bool {
  guard bytes.count >= 24, transaction != 0,
    unsafe serviceWireWord(bytes, at: 0) == transaction
  else { return false }
  let flags = unsafe serviceWireFlags(bytes)
  return flags & 1 != 0 && flags & 4 == 0
}

public func channelMessageFits(_ bytes: UInt64, _ handles: UInt64) -> Bool {
  return bytes <= 65536 && handles <= 64
}
