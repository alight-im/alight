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

/// One complete TVMA envelope framed from a byte stream, with the stream it
/// belongs to. The bytes are unaltered and still unauthenticated: framing only
/// finds the envelope boundary; the authenticated acceptance operations remain
/// the only path to memory or machine-state effects.
public struct MigrationAuthenticatedFramedEnvelope: Equatable, Sendable {
  public let stream: MigrationAuthenticatedStream
  public let bytes: [UInt8]

  public init(stream: MigrationAuthenticatedStream, bytes: [UInt8]) {
    self.stream = stream
    self.bytes = bytes
  }
}

/// Shared byte-stream framer. `expectedStream` is nil when one confidential
/// connection carries both migration streams and the envelopes are being
/// demultiplexed rather than selectively reassembled.
private struct MigrationAuthenticatedEnvelopeFramer: Sendable {
  let expectedStream: MigrationAuthenticatedStream?
  let direction: MigrationAuthenticationDirection
  private var pending: [UInt8] = []
  private var position = 0
  private var failure: MigrationAuthenticationError?

  var bufferedBytes: Int { pending.count - position }
  private(set) var completedEnvelopes: UInt64 = 0

  init(
    expectedStream: MigrationAuthenticatedStream?,
    direction: MigrationAuthenticationDirection
  ) {
    self.expectedStream = expectedStream
    self.direction = direction
  }

  private static func word(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
    return value
  }


  /// Validate the fixed header grammar once and compute the complete envelope
  /// size. Streaming assembly calls this only when the whole fixed header is
  /// present; exact-record framing uses the same facts without copying the
  /// migration payload.
  static func inspectHeader(
    _ header: [UInt8],
    direction: MigrationAuthenticationDirection,
    expectedStream: MigrationAuthenticatedStream?
  ) -> Result<(stream: MigrationAuthenticatedStream, envelopeBytes: Int), MigrationAuthenticationError> {
    guard header.count == MigrationAuthentication.headerBytes,
      header[0] == 0x54 && header[1] == 0x56 && header[2] == 0x4d && header[3] == 0x41
    else { return .failure(.malformed) }
    guard word(header, 4, 2) == 1 else { return .failure(.unsupportedVersion) }
    let streamBits = word(header, 6, 2)
    guard streamBits <= UInt64(UInt16.max),
      let stream = MigrationAuthenticatedStream(rawValue: UInt16(streamBits))
    else { return .failure(.wrongStream) }
    if let expectedStream, stream != expectedStream { return .failure(.wrongStream) }
    guard word(header, 8, 2) == UInt64(direction.rawValue) else { return .failure(.wrongDirection) }
    let payloadLength = word(header, 28, 4)
    guard word(header, 10, 2) == 0, word(header, 20, 8) != .max,
      payloadLength <= UInt64(MigrationAuthenticationLimit.frameBytes),
      payloadLength <= UInt64(Int.max)
    else { return .failure(.malformed) }
    return .success(
      (stream, MigrationAuthentication.envelopeOverhead + Int(payloadLength)))
  }

  private mutating func reject(_ error: MigrationAuthenticationError) {
    if failure == nil { failure = error }
  }

  mutating func append(
    _ chunk: [UInt8]
  ) -> Result<[MigrationAuthenticatedFramedEnvelope], MigrationAuthenticationError> {
    if let failure { return .failure(failure) }

    if position == pending.count {
      pending.removeAll(keepingCapacity: false)
      position = 0
    }
    pending.append(contentsOf: chunk)

    var complete: [MigrationAuthenticatedFramedEnvelope] = []
    while pending.count - position >= MigrationAuthentication.headerBytes {
      let base = position
      let header = Array(pending[base..<(base + MigrationAuthentication.headerBytes)])
      let facts: (stream: MigrationAuthenticatedStream, envelopeBytes: Int)
      switch Self.inspectHeader(
        header, direction: direction, expectedStream: expectedStream)
      {
      case .failure(let error):
        reject(error)
        return .failure(error)
      case .success(let valid): facts = valid
      }
      let stream = facts.stream
      let envelopeBytes = facts.envelopeBytes
      guard pending.count - position >= envelopeBytes else { break }
      complete.append(
        MigrationAuthenticatedFramedEnvelope(
          stream: stream, bytes: Array(pending[position..<(position + envelopeBytes)])))
      position += envelopeBytes
      completedEnvelopes += 1
    }

    if position == pending.count {
      // Do not retain the allocation of one unusually large transport chunk
      // after every byte in it has been framed. The next append can rebuild a
      // bounded envelope buffer without a cost that depends on past traffic.
      pending.removeAll(keepingCapacity: false)
      position = 0
    } else if position >= 65_536 {
      // Compaction is occasional and proportional to the bounded incomplete
      // suffix; copying it also releases the allocation of the large consumed
      // prefix rather than letting one transport chunk size the assembler for
      // the rest of the migration.
      pending = Array(pending[position...])
      position = 0
    }
    return .success(complete)
  }

  mutating func finish() -> Result<Void, MigrationAuthenticationError> {
    if let failure { return .failure(failure) }
    guard bufferedBytes == 0 else {
      reject(.truncated)
      return .failure(.truncated)
    }
    return .success(())
  }
}

/// Frame exactly one complete TVMA envelope occupying a whole plaintext
/// record. Unlike stream assembly, this has no carry-over position: a record
/// that is short, holds more than one envelope or carries trailing bytes is
/// refused before any of it reaches migration state. The confidential
/// endpoint composition uses this because TVMS records preserve the envelope
/// boundaries that an arbitrary byte stream does not.
func frameExactMigrationEnvelope(
  _ bytes: [UInt8],
  direction: MigrationAuthenticationDirection,
  expectedStream: MigrationAuthenticatedStream?
) -> Result<MigrationAuthenticatedFramedEnvelope, MigrationAuthenticationError> {
  guard bytes.count >= MigrationAuthentication.headerBytes else { return .failure(.truncated) }
  let header = Array(bytes[..<MigrationAuthentication.headerBytes])
  let facts: (stream: MigrationAuthenticatedStream, envelopeBytes: Int)
  switch MigrationAuthenticatedEnvelopeFramer.inspectHeader(
    header, direction: direction, expectedStream: expectedStream)
  {
  case .failure(let error): return .failure(error)
  case .success(let valid): facts = valid
  }
  guard facts.envelopeBytes == bytes.count else {
    return .failure(bytes.count < facts.envelopeBytes ? .truncated : .malformed)
  }
  return .success(MigrationAuthenticatedFramedEnvelope(stream: facts.stream, bytes: bytes))
}

/// Reassemble one direction of one authenticated migration stream from the
/// arbitrary byte chunks a confidential host-to-host transport delivers.
///
/// TVMA envelopes are self-delimiting, but a stream transport is not required
/// to preserve write boundaries. This assembler owns only that framing
/// problem: it buffers at most one bounded incomplete envelope, validates the
/// fixed header's stream grammar as soon as it is present, and returns each
/// complete envelope unchanged. The returned bytes are still handed to the
/// authenticated memory/state acceptance operation before any migration
/// effect; framing never authenticates or decodes the inner frame itself.
/// Once the fixed grammar is violated there is no resynchronization position
/// in a byte stream, so the failure is sticky. A truncated `finish` is a
/// failure too: silence is not permission to discard bytes that may be the
/// beginning of the next sequence.
public struct MigrationAuthenticatedEnvelopeAssembler: Sendable {
  public let stream: MigrationAuthenticatedStream
  public let direction: MigrationAuthenticationDirection
  private var framer: MigrationAuthenticatedEnvelopeFramer

  /// Bytes currently held because they do not yet form one complete envelope.
  public var bufferedBytes: Int { framer.bufferedBytes }
  /// Complete envelopes framed by this assembler. The count is diagnostic
  /// only; no framing decision depends on migration history.
  public var completedEnvelopes: UInt64 { framer.completedEnvelopes }

  public init(
    stream: MigrationAuthenticatedStream,
    direction: MigrationAuthenticationDirection = .sourceToDestination
  ) {
    self.stream = stream
    self.direction = direction
    framer = MigrationAuthenticatedEnvelopeFramer(
      expectedStream: stream, direction: direction)
  }

  /// Append transport bytes and return every envelope completed by them.
  /// Concatenated envelopes, envelope fragments split at any byte boundary
  /// and several envelopes in one chunk are all ordinary input. An empty
  /// chunk only frames bytes already buffered.
  public mutating func append(
    _ chunk: [UInt8]
  ) -> Result<[[UInt8]], MigrationAuthenticationError> {
    switch framer.append(chunk) {
    case .failure(let error): return .failure(error)
    case .success(let envelopes): return .success(envelopes.map(\.bytes))
    }
  }

  /// End the transport stream. Exactly zero buffered bytes means every byte
  /// belonged to a complete envelope; any suffix is a truncated envelope and
  /// makes the stream fail closed.
  public mutating func finish() -> Result<Void, MigrationAuthenticationError> {
    framer.finish()
  }
}

/// Demultiplex one direction of a confidential byte stream that carries both
/// authenticated migration streams. Live migration may use separate memory and
/// stopped-state connections, but it does not have to: the TVMA header already
/// binds each envelope's stream, so this framer returns the unchanged envelope
/// with its stream kind. Ordering between the two streams is transport order
/// only; each receiver's own sequence remains the authority for migration
/// correctness. No byte here is authenticated until the corresponding
/// acceptance operation opens it.
public struct MigrationAuthenticatedEnvelopeDemultiplexer: Sendable {
  public let direction: MigrationAuthenticationDirection
  private var framer: MigrationAuthenticatedEnvelopeFramer

  public var bufferedBytes: Int { framer.bufferedBytes }
  public var completedEnvelopes: UInt64 { framer.completedEnvelopes }

  public init(direction: MigrationAuthenticationDirection = .sourceToDestination) {
    self.direction = direction
    framer = MigrationAuthenticatedEnvelopeFramer(expectedStream: nil, direction: direction)
  }

  public mutating func append(
    _ chunk: [UInt8]
  ) -> Result<[MigrationAuthenticatedFramedEnvelope], MigrationAuthenticationError> {
    framer.append(chunk)
  }

  public mutating func finish() -> Result<Void, MigrationAuthenticationError> {
    framer.finish()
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
