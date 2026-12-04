// §24.4 migration CPU/device-state transport. Memory frames and these state
// frames are separate streams because memory is continuously precopied while
// register and device state exists only after the Checkpoint machine has
// stopped the CPUs and drained DMA. This layer supplies canonical bytes,
// strict ordering and exact ownership coverage; each backend still validates
// and atomically installs the opaque state payload for the object it owns.

/// One state payload may never become an unbounded host operation. The bound
/// matches the migration memory transport. Logical object state that does
/// not fit one record is not representable in revision 1: migration fails
/// closed rather than truncating or splitting ownership across aliases.
public enum MigrationStateWireLimit {
  public static let payloadBytes: UInt64 = 1_048_576
}

public enum MigrationStateWireError: Error, Equatable, Sendable {
  case truncated
  case malformed
  case unsupportedVersion
  case trailingBytes
}

public enum MigrationStateFrameContent: Equatable, Sendable {
  /// `index` is the zero-based vCPU index, below Tarwin's 512-vCPU limit.
  /// Architectural state is deliberately opaque here; the hypervisor backend
  /// validates that it is complete and compatible before installing it.
  case cpu(index: UInt16, payload: [UInt8])
  /// `index` is the stable machine-device index represented by one bit in
  /// Checkpoint's required-device mask. Device state is opaque to the wire
  /// for the same reason as CPU state: only the device model can prove that
  /// it is complete and internally coherent.
  case device(index: UInt16, payload: [UInt8])
  /// All required CPU and device records have been accepted. No payload or
  /// index exists on this frame.
  case finish
}

/// One migration state-stream frame. Sequence numbers are positions in one
/// authenticated epoch. They are independent of memory-frame positions so a
/// reconnecting transport can retransmit state after the memory stream has
/// already finished without making either stream's ordering ambiguous.
public struct MigrationStateFrame: Equatable, Sendable {
  public let epoch: UInt64
  public let sequence: UInt64
  public let content: MigrationStateFrameContent

  public init(epoch: UInt64, sequence: UInt64, content: MigrationStateFrameContent) {
    self.epoch = epoch
    self.sequence = sequence
    self.content = content
  }
}

private func migrationStateAppend(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for index in 0..<width {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8)))
  }
}

private func migrationStateWord(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
  return value
}

private func migrationStatePayloadValid(_ payload: [UInt8], cpu: Bool) -> Bool {
  UInt64(payload.count) <= MigrationStateWireLimit.payloadBytes && (!cpu || !payload.isEmpty)
}

/// Canonical revision-1 frame bytes. The fixed 36-byte little-endian header
/// carries no host-layout words. Revision 1 defines no flags; reserved bytes
/// must be zero so a future incompatible spelling cannot pass as this one.
public func encodeMigrationStateFrame(_ frame: MigrationStateFrame) -> [UInt8]? {
  guard frame.sequence != .max else { return nil }
  let kind: UInt64
  let index: UInt64
  let payload: [UInt8]
  switch frame.content {
  case .cpu(let cpuIndex, let state):
    guard cpuIndex < 512, migrationStatePayloadValid(state, cpu: true) else { return nil }
    kind = 1
    index = UInt64(cpuIndex)
    payload = state
  case .device(let deviceIndex, let state):
    guard deviceIndex < 64, migrationStatePayloadValid(state, cpu: false) else { return nil }
    kind = 2
    index = UInt64(deviceIndex)
    payload = state
  case .finish:
    kind = 3
    index = 0
    payload = []
  }

  var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x53]  // "TVMS"
  migrationStateAppend(&bytes, 1, 2)
  migrationStateAppend(&bytes, kind, 2)
  migrationStateAppend(&bytes, frame.epoch, 8)
  migrationStateAppend(&bytes, frame.sequence, 8)
  migrationStateAppend(&bytes, index, 4)
  migrationStateAppend(&bytes, 0, 1)  // flags
  migrationStateAppend(&bytes, 0, 3)  // reserved
  migrationStateAppend(&bytes, UInt64(payload.count), 4)
  bytes.append(contentsOf: payload)
  return bytes
}

/// Decode one frame from the front of a byte stream and report its consumed
/// byte count. Malformed reserved shape is rejected before any state callback;
/// a short payload is truncation only after the declared shape itself is
/// otherwise representable.
public func decodeMigrationStateFrame(_ bytes: [UInt8])
  -> Result<(frame: MigrationStateFrame, consumed: Int), MigrationStateWireError>
{
  guard bytes.count >= 36 else { return .failure(.truncated) }
  guard bytes[0] == 0x54 && bytes[1] == 0x56 && bytes[2] == 0x4d && bytes[3] == 0x53
  else { return .failure(.malformed) }
  guard migrationStateWord(bytes, 4, 2) == 1 else { return .failure(.unsupportedVersion) }
  let kind = migrationStateWord(bytes, 6, 2)
  let epoch = migrationStateWord(bytes, 8, 8)
  let sequence = migrationStateWord(bytes, 16, 8)
  let objectIndex = migrationStateWord(bytes, 24, 4)
  guard sequence != .max, objectIndex <= UInt64(UInt16.max),
    migrationStateWord(bytes, 28, 1) == 0, migrationStateWord(bytes, 29, 3) == 0
  else { return .failure(.malformed) }
  let payloadLength = migrationStateWord(bytes, 32, 4)
  guard payloadLength <= MigrationStateWireLimit.payloadBytes,
    payloadLength <= UInt64(Int.max)
  else { return .failure(.malformed) }
  guard UInt64(bytes.count - 36) >= payloadLength else { return .failure(.truncated) }
  let payloadCount = Int(payloadLength)
  let payload = Array(bytes[36..<(36 + payloadCount)])
  let consumed = 36 + payloadCount
  let index = UInt16(objectIndex)

  switch kind {
  case 1:
    guard index < 512, payloadLength != 0 else { return .failure(.malformed) }
    return .success(
      (MigrationStateFrame(epoch: epoch, sequence: sequence, content: .cpu(index: index, payload: payload)), consumed))
  case 2:
    guard index < 64 else { return .failure(.malformed) }
    return .success(
      (MigrationStateFrame(epoch: epoch, sequence: sequence, content: .device(index: index, payload: payload)), consumed))
  case 3:
    guard index == 0, payloadLength == 0 else { return .failure(.malformed) }
    return .success(
      (MigrationStateFrame(epoch: epoch, sequence: sequence, content: .finish), consumed))
  default:
    return .failure(.malformed)
  }
}

/// Decode a frame that must occupy the complete byte array.
public func decodeExactMigrationStateFrame(_ bytes: [UInt8])
  -> Result<MigrationStateFrame, MigrationStateWireError>
{
  switch decodeMigrationStateFrame(bytes) {
  case .failure(let error): return .failure(error)
  case .success(let decoded):
    guard decoded.consumed == bytes.count else { return .failure(.trailingBytes) }
    return .success(decoded.frame)
  }
}

/// Emit one complete CPU/device state stream. CPUs are produced in index
/// order because the stopped-machine topology is fixed; devices are produced
/// in ascending required-mask order. The payload callback for a missing or
/// incoherent object returns nil, which terminates emission without inventing
/// replacement state. Frames already accepted remain valid independent
/// records, as with memory precopy; a retry starts at the receiver's
/// acknowledged next sequence.
public func emitMigrationStateFrames(
  epoch: UInt64,
  firstSequence: UInt64,
  cpuCount: Int,
  requiredDevices: UInt64,
  cpuState: (Int) -> [UInt8]?,
  deviceState: (Int) -> [UInt8]?,
  emit: (MigrationStateFrame, [UInt8]) -> Bool
) -> Bool {
  emitMigrationStateFramesResuming(
    epoch: epoch,
    firstSequence: firstSequence,
    firstObject: 0,
    cpuCount: cpuCount,
    requiredDevices: requiredDevices,
    cpuState: cpuState,
    deviceState: deviceState,
    emit: emit)
}

/// Emit the unaccepted suffix of one state stream after transport
/// backpressure or reconnection. Object order remains CPUs in index order,
/// required devices in ascending bit order, then finish. `firstObject` is the
/// count of object frames in that order already accepted by the destination —
/// not a byte count and not the last accepted sequence — so the object carried
/// by `firstSequence` is unambiguous. A finished stream has no suffix and is
/// accepted as already complete. Skipping uses only the fixed CPU bound and
/// the 64-bit device mask; no migration-history collection is materialized.
public func emitMigrationStateFramesResuming(
  epoch: UInt64,
  firstSequence: UInt64,
  firstObject: Int,
  cpuCount: Int,
  requiredDevices: UInt64,
  cpuState: (Int) -> [UInt8]?,
  deviceState: (Int) -> [UInt8]?,
  emit: (MigrationStateFrame, [UInt8]) -> Bool
) -> Bool {
  guard cpuCount > 0, cpuCount <= 512, firstSequence != .max, firstObject >= 0
  else { return false }
  let deviceFrames = requiredDevices.nonzeroBitCount
  let objectFrames = cpuCount + deviceFrames + 1
  guard firstObject <= objectFrames else { return false }
  if firstObject == objectFrames { return true }

  var sequence = firstSequence
  func send(_ content: MigrationStateFrameContent) -> Bool {
    let frame = MigrationStateFrame(epoch: epoch, sequence: sequence, content: content)
    guard let encoded = encodeMigrationStateFrame(frame), emit(frame, encoded),
      sequence != .max
    else { return false }
    sequence += 1
    return true
  }

  if firstObject < cpuCount {
    for index in firstObject..<cpuCount {
      guard let payload = cpuState(index), send(.cpu(index: UInt16(index), payload: payload))
      else { return false }
    }
  }

  var devices = requiredDevices
  if firstObject > cpuCount {
    let skippedDevices = firstObject - cpuCount
    guard skippedDevices <= deviceFrames else { return false }
    for _ in 0..<skippedDevices { devices &= devices - 1 }
  }
  while devices != 0 {
    let bit = devices.trailingZeroBitCount
    devices &= devices - 1
    guard let payload = deviceState(bit), send(.device(index: UInt16(bit), payload: payload))
    else { return false }
  }
  return send(.finish)
}

/// The receiving half of the migration state stream. The canonical object
/// order is enforced as well as stream order: every CPU index once in
/// ascending order, then every required device bit once in ascending order,
/// then finish. Validation of the complete frame happens before its one
/// application callback. A false answer is required to be definite
/// pre-application backpressure; the sequence position is retained for
/// retransmission. A duplicate, reordered or unrequired object record is a
/// protocol violation even when its bytes are otherwise valid, because
/// snapshots and migrations have exactly one owner for each stopped object.
public struct MigrationStateReceiver: Sendable {
  public let epoch: UInt64
  public let cpuCount: Int
  public let requiredDevices: UInt64
  public private(set) var nextSequence: UInt64 = 0
  public private(set) var acceptedCpus: Int = 0
  public private(set) var acceptedDevices: UInt64 = 0
  public private(set) var finished = false

  /// Count of canonical object frames accepted, including the terminal frame.
  /// With `nextSequence` this is the retransmission frontier passed to
  /// `emitMigrationStateFramesResuming` after a reconnect.
  public var acceptedObjectCount: Int {
    acceptedCpus + acceptedDevices.nonzeroBitCount + (finished ? 1 : 0)
  }

  public init?(epoch: UInt64, cpuCount: Int, requiredDevices: UInt64) {
    guard cpuCount > 0, cpuCount <= 512 else { return nil }
    self.epoch = epoch
    self.cpuCount = cpuCount
    self.requiredDevices = requiredDevices
  }

  public mutating func accept(
    _ frame: MigrationStateFrame, apply: (MigrationStateFrameContent) -> Bool
  ) -> Bool {
    guard !finished, frame.epoch == epoch, frame.sequence == nextSequence,
      frame.sequence != .max
    else { return false }

    switch frame.content {
    case .cpu(let index, let payload):
      let cpu = Int(index)
      guard cpu == acceptedCpus, acceptedDevices == 0,
        migrationStatePayloadValid(payload, cpu: true)
      else { return false }
      guard apply(frame.content) else { return false }
      acceptedCpus += 1
    case .device(let index, let payload):
      guard index < 64, acceptedCpus == cpuCount,
        migrationStatePayloadValid(payload, cpu: false)
      else { return false }
      let remaining = requiredDevices & ~acceptedDevices
      guard remaining != 0, Int(index) == remaining.trailingZeroBitCount else { return false }
      guard apply(frame.content) else { return false }
      acceptedDevices |= UInt64(1) << UInt64(index)
    case .finish:
      guard acceptedCpus == cpuCount, acceptedDevices == requiredDevices else { return false }
      guard apply(frame.content) else { return false }
      finished = true
    }
    nextSequence += 1
    return true
  }
}
