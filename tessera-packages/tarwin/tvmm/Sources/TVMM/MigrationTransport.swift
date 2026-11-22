// §24.4 authenticated migration transport composition. These operations join
// the canonical memory/state emitters and receivers through revision-1 TVMA
// envelopes without changing either layer's ownership rules: authentication is
// exact, the receiver sequence is the sole retransmission position, and a
// definite false application answer leaves that position unchanged.

public enum MigrationAuthenticatedTransportError: Error, Equatable, Sendable {
  case envelope(MigrationAuthenticationError)
  /// The memory or state receiver rejected the authenticated frame before
  /// committing its effect. This may be definite backpressure or a protocol
  /// violation; both are fail-closed and the receiver's next sequence remains
  /// the only position from which a sender may retransmit.
  case receiverRejected
}

/// Emit a complete guest-memory image as authenticated memory envelopes. The
/// callback receives the frame metadata and the complete TVMA envelope, not
/// the inner TVMM bytes. False means the current frame was not transported;
/// frames already accepted remain valid independent migration records.
public func emitAuthenticatedMigrationMemoryFrames(
  epoch: UInt64,
  firstSequence: UInt64,
  firstPage: UInt64,
  pageCount: UInt64,
  pageShift: UInt8,
  key: MigrationAuthenticationKey,
  read: (UInt64) -> [UInt8]?,
  emit: (MigrationFrame, [UInt8]) -> Bool
) -> Bool {
  emitMigrationMemoryFrames(
    epoch: epoch,
    firstSequence: firstSequence,
    firstPage: firstPage,
    pageCount: pageCount,
    pageShift: pageShift,
    read: read
  ) { frame, _ in
    guard let envelope = sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame)
    else { return false }
    return emit(frame, envelope)
  }
}

/// Emit dirty-memory incremental frames as authenticated memory envelopes.
/// Sequence and retransmission semantics are exactly those of the canonical
/// memory emitter; authentication adds no second position or retry state.
public func emitAuthenticatedMigrationDirtyFrames(
  epoch: UInt64,
  firstSequence: UInt64,
  words: [UInt64],
  firstPage: UInt64,
  pageCount: UInt64,
  pageShift: UInt8,
  key: MigrationAuthenticationKey,
  read: (UInt64) -> [UInt8]?,
  emit: (MigrationFrame, [UInt8]) -> Bool
) -> Bool {
  emitMigrationDirtyFrames(
    epoch: epoch,
    firstSequence: firstSequence,
    words: words,
    firstPage: firstPage,
    pageCount: pageCount,
    pageShift: pageShift,
    read: read
  ) { frame, _ in
    guard let envelope = sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame)
    else { return false }
    return emit(frame, envelope)
  }
}

/// Emit stopped CPU/device-state records as authenticated state envelopes.
/// The callback receives the frame metadata and complete TVMA envelope. A
/// false callback terminates emission without fabricating replacement state.
public func emitAuthenticatedMigrationStateFrames(
  epoch: UInt64,
  firstSequence: UInt64,
  cpuCount: Int,
  requiredDevices: UInt64,
  key: MigrationAuthenticationKey,
  cpuState: (Int) -> [UInt8]?,
  deviceState: (Int) -> [UInt8]?,
  emit: (MigrationStateFrame, [UInt8]) -> Bool
) -> Bool {
  emitMigrationStateFrames(
    epoch: epoch,
    firstSequence: firstSequence,
    cpuCount: cpuCount,
    requiredDevices: requiredDevices,
    cpuState: cpuState,
    deviceState: deviceState
  ) { frame, _ in
    guard let envelope = sealAuthenticatedMigrationStateFrame(key: key, frame: frame)
    else { return false }
    return emit(frame, envelope)
  }
}

/// Accept one authenticated memory envelope from the front of a byte stream.
/// The complete envelope is authenticated and canonically decoded before the
/// memory receiver can see it. On success the result is the consumed byte
/// count, so callers can preserve concatenated transport bytes. A receiver
/// rejection consumes nothing logically: the same sequence remains required.
public func acceptAuthenticatedMigrationMemoryEnvelope(
  key: MigrationAuthenticationKey,
  bytes: [UInt8],
  receiver: inout MigrationMemoryReceiver,
  write: (UInt64, [UInt8]) -> Bool
) -> Result<Int, MigrationAuthenticatedTransportError> {
  switch openAuthenticatedMigrationMemoryFrame(key: key, bytes: bytes) {
  case .failure(let error):
    return .failure(.envelope(error))
  case .success(let decoded):
    guard receiver.accept(decoded.frame, write: write) else {
      return .failure(.receiverRejected)
    }
    return .success(decoded.consumed)
  }
}

/// Accept one authenticated stopped-state envelope from the front of a byte
/// stream. Validation, ordering and application ownership remain with
/// `MigrationStateReceiver`; this composition only guarantees that no
/// unauthenticated or transplanted bytes reach that receiver.
public func acceptAuthenticatedMigrationStateEnvelope(
  key: MigrationAuthenticationKey,
  bytes: [UInt8],
  receiver: inout MigrationStateReceiver,
  apply: (MigrationStateFrameContent) -> Bool
) -> Result<Int, MigrationAuthenticatedTransportError> {
  switch openAuthenticatedMigrationStateFrame(key: key, bytes: bytes) {
  case .failure(let error):
    return .failure(.envelope(error))
  case .success(let decoded):
    guard receiver.accept(decoded.frame, apply: apply) else {
      return .failure(.receiverRejected)
    }
    return .success(decoded.consumed)
  }
}
