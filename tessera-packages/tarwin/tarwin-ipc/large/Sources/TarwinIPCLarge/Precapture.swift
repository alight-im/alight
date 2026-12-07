import TarwinIPCChannels

private enum LargeMessagePrecaptureResult {
  case captured(UInt64)
  case invalidUser
  case internalFailure
}

/// Shared consumption state of one capture prepared before an IPC operation
/// that may park or donate its scheduling context. The state lives in the
/// caller frame of `largeMessageWithPrecapture` for the whole operation.
private struct LargeMessagePrecaptureState {
  var armed = false
  var consumed = false
  var address: UInt64 = 0
  var byteCount = 0
  var result = LargeMessagePrecaptureResult.internalFailure

  var unconsumedToken: UInt64? {
    guard armed, !consumed, case .captured(let token) = result, token != 0 else { return nil }
    return token
  }
}

/// A transfer owner whose first exactly matching capture was prepared before
/// the operation that uses it. Copies share that one preparation through the
/// frame-owned state, so the token can be consumed exactly once even when a
/// kernel context temporarily copies its transfer owner.
///
/// Reads, releases and nonmatching captures forward to `base`. Those still
/// obey the large-message serialization discipline of the composition that
/// invokes the operation; this type's contract is only the outbound capture
/// whose preparation must happen before a park or direct-switch boundary.
///
/// The value is operation-scoped: `body` must not store it or a copy beyond
/// its return. An operation that keeps a transfer owner for the next operation
/// keeps `base` instead; `largeMessageWithPrecapture` writes that owner back.
@safe
public struct LargeMessagePrecapturedTransfers<Transfers: ChannelPageTransfers>:
  ChannelPageTransfers
{
  public var base: Transfers
  private let state: UnsafeMutablePointer<LargeMessagePrecaptureState>

  // Invariant: `state` is the live caller-frame state of
  // `largeMessageWithPrecapture` for the whole life of this value.
  fileprivate init(base: Transfers, state: UnsafeMutablePointer<LargeMessagePrecaptureState>) {
    self.base = base
    unsafe self.state = state
  }

  public var pageSize: UInt64 { base.pageSize }

  public mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    let state = unsafe self.state
    if unsafe (state.pointee.armed && !state.pointee.consumed
      && state.pointee.address == address && state.pointee.byteCount == byteCount)
    {
      unsafe state.pointee.consumed = true
      switch unsafe state.pointee.result {
      case .captured(let token): return .captured(token)
      case .invalidUser: return .invalidUser
      case .internalFailure: return .internalFailure
      }
    }
    return base.captureCopyOnWrite(address: address, byteCount: byteCount)
  }

  public mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe base.readCopyOnWrite(token, byteCount: byteCount, into: output)
  }

  public mutating func releaseCopyOnWrite(_ token: UInt64) {
    base.releaseCopyOnWrite(token)
  }
}

/// Run `body` with a transfer owner whose §16.1 capture of
/// `[address, byteCount)` was already made under memory serialization.
///
/// This is the boundary synchronous IPC needs: capture may revoke writable
/// translations, copy fallback bytes and allocate backing inside the memory
/// manager, all of which can sleep. Doing it before the operation means the
/// memory mutex is neither acquired beneath a channel/service spin lock nor
/// held while the caller parks or donates its scheduling context. If the
/// operation does not consume the prepared capture (for example because the
/// channel is full or authorization fails), it is released after `body`,
/// again outside the operation's wait.
///
/// A capture failure is not hidden: the first matching capture reports it to
/// the operation, which then applies the transport's ordinary error
/// ordering. Nonmatching captures forward to the underlying owner.
@_semantics("tarwin.context.sleepable")
public func largeMessageWithPrecapture<
  Transfers: ChannelPageTransfers, Serialization: LargeMessageSerialization, R
>(
  address: UInt64, byteCount: Int,
  transfers: inout Transfers, serialization: Serialization,
  _ body: (inout LargeMessagePrecapturedTransfers<Transfers>) -> R
) -> R {
  var state = LargeMessagePrecaptureState()
  var base = transfers
  if channelCopyOnWriteEligible(
    address: address, byteCount: byteCount, pageSize: base.pageSize)
  {
    state.armed = true
    state.address = address
    state.byteCount = byteCount
    var captureBase = base
    if let result = serialization.largeMessageSerialized({
      captureBase.captureCopyOnWrite(address: address, byteCount: byteCount)
    }) {
      base = captureBase
      switch result {
      case .captured(let token): state.result = .captured(token)
      case .invalidUser: state.result = .invalidUser
      case .internalFailure: state.result = .internalFailure
      }
    } else {
      // Nil means the serialized body did not run. Preserve the operation's
      // own failure ordering by making its matching capture fail internally.
      state.result = .internalFailure
    }
  }

  let result = unsafe withUnsafeMutablePointer(to: &state) { statePointer in
    var prepared = unsafe LargeMessagePrecapturedTransfers(base: base, state: statePointer)
    let outcome = body(&prepared)
    base = prepared.base
    return outcome
  }

  if let token = state.unconsumedToken {
    var releaseBase = base
    guard
      serialization.largeMessageSerialized({
        releaseBase.releaseCopyOnWrite(token)
      }) != nil
    else {
      preconditionFailure("large-message serialization lost before capture cleanup")
    }
    base = releaseBase
  }
  transfers = base
  return result
}
