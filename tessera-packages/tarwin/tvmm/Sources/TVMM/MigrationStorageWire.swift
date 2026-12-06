// §24.4 migration of non-RAM machine storage. RAM and stopped control state
// already have their own streams; this file is the explicit storage-transfer
// composition for the writable disk images and virtio-pmem backing bytes
// whose contents are part of the same stopped machine. It is used after the
// machine-side stop evidence exists, while the objects cannot change under
// the transfer. It does not make storage look like memory: object identity,
// exact byte length, sparse extent evidence, contiguous coverage and stream
// positions are all explicit.
//
// The host control plane still owns discovery, admission, network channels
// and durable placement. Disk sizes, backing provenance and whether storage
// is local, shared or replicated are machine-creation facts and therefore
// belong in the opaque machine configuration of migration admission. This
// layer's contract begins once both ends agree they are transferring one
// exact set of backing objects.

/// Which non-RAM backing object one migration storage frame describes.
public enum MigrationStorageObjectKind: UInt16, Equatable, Sendable {
  /// One writable virtio-blk disk. `index` is the machine's disk index, the
  /// same index snapshot capture and restore use.
  case disk = 1
  /// The fixed virtio-pmem backing object. Its index is always zero because
  /// the reference machine has at most one such device.
  case persistentMemory = 2
}

/// One exact backing object in the stopped machine. `byteCount` is part of
/// the object identity: a destination object of another size is not a
/// partially compatible destination, it is a different machine shape.
public struct MigrationStorageObject: Equatable, Sendable {
  public let kind: MigrationStorageObjectKind
  public let index: UInt32
  public let byteCount: UInt64

  public init?(kind: MigrationStorageObjectKind, index: UInt32, byteCount: UInt64) {
    guard byteCount != 0 else { return nil }
    switch kind {
    case .disk:
      guard index < 64 else { return nil }
    case .persistentMemory:
      guard index == 0 else { return nil }
    }
    self.kind = kind
    self.index = index
    self.byteCount = byteCount
  }

  /// The snapshot-shape bit this object accounts for, or nil for persistent
  /// memory because that bit is in the required-device mask instead.
  public var diskBit: UInt64? {
    kind == .disk ? UInt64(1) << UInt64(index) : nil
  }
}

/// One nonzero data extent supplied by host sparse-file evidence. Extents
/// are backing-layout evidence, not guest-visible semantic content: holes
/// and zero-filled extents are both transferred as explicit zero coverage.
public struct MigrationStorageExtent: Equatable, Sendable {
  public let offset: UInt64
  public let length: UInt64

  public init?(offset: UInt64, length: UInt64) {
    guard length != 0, length <= UInt64.max - offset else { return nil }
    self.offset = offset
    self.length = length
  }

  public var end: UInt64 { offset + length }
}

/// The canonical ordered set of storage objects moved with one machine.
/// Ordering is semantic: source and receiver make exactly the same ordering,
/// coverage and retransmission decisions without consulting transfer history.
public struct MigrationStoragePlan: Equatable, Sendable {
  public static let empty = MigrationStoragePlan(uncheckedObjects: [])

  public let objects: [MigrationStorageObject]

  private init(uncheckedObjects: [MigrationStorageObject]) {
    objects = uncheckedObjects
  }

  /// Construct a plan. At most 64 disks plus one persistent-memory object
  /// exist in the reference machine shape. Duplicate object identities,
  /// overlapping disk indexes or a second persistent-memory object are not
  /// alternative spellings of a plan and are refused.
  public init?(objects input: [MigrationStorageObject]) {
    guard input.count <= 65 else { return nil }
    let sorted = input.sorted {
      ($0.kind.rawValue, $0.index) < ($1.kind.rawValue, $1.index)
    }
    for index in sorted.indices {
      if index > 0,
        sorted[index - 1].kind == sorted[index].kind,
        sorted[index - 1].index == sorted[index].index
      { return nil }
    }
    guard sorted == input else { return nil }
    objects = input
  }

  /// Construct the plan implied by one snapshot machine shape. `diskBytes`
  /// must name exactly the disk indexes in `shape.disks`; `persistentMemoryBytes`
  /// must be present exactly when the fixed virtio-pmem device bit is present.
  /// This comparison is intentionally total: omitting a nonzero object would
  /// make the migration a different machine rather than a smaller transfer.
  public init?(
    shape: TvmmSnapshotShape,
    diskBytes: [UInt32: UInt64],
    persistentMemoryBytes: UInt64?
  ) {
    var objects: [MigrationStorageObject] = []
    var diskMask: UInt64 = 0
    for index in diskBytes.keys.sorted() {
      guard let bytes = diskBytes[index],
        let object = MigrationStorageObject(
          kind: .disk, index: index, byteCount: bytes)
      else { return nil }
      diskMask |= UInt64(1) << UInt64(index)
      objects.append(object)
    }
    guard diskMask == shape.disks else { return nil }
    let hasPmem = shape.requiredDevices
      & (UInt64(1) << UInt64(VirtioPmem.fixedPCISlot)) != 0
    guard hasPmem == (persistentMemoryBytes != nil) else { return nil }
    if let persistentMemoryBytes,
      let object = MigrationStorageObject(
        kind: .persistentMemory, index: 0, byteCount: persistentMemoryBytes)
    {
      objects.append(object)
    } else if hasPmem {
      return nil
    }
    self.init(objects: objects)
  }

  /// Whether this exactly accounts for every non-RAM object of `shape`.
  public func matches(_ shape: TvmmSnapshotShape) -> Bool {
    var diskMask: UInt64 = 0
    var persistent = false
    for object in objects {
      switch object.kind {
      case .disk: diskMask |= UInt64(1) << UInt64(object.index)
      case .persistentMemory: persistent = true
      }
    }
    return diskMask == shape.disks
      && persistent
        == (shape.requiredDevices & (UInt64(1) << UInt64(VirtioPmem.fixedPCISlot)) != 0)
  }
}

public enum MigrationStorageWireError: Error, Equatable, Sendable {
  case truncated
  case malformed
  case unsupportedVersion
  case trailingBytes
  case wrongEpoch
  case wrongPlan
}

public enum MigrationStorageWireLimit {
  /// Data and zero records both cover at most one MiB. This is the same
  /// bounded emission quantum as memory migration while keeping sparse-hole
  /// commands from becoming unbounded work descriptions.
  public static let bytes: UInt64 = 1_048_576
  public static let headerBytes = 56
}

/// The content of one canonical storage frame. Data carries bytes; zero
/// carries only a length because the destination object is required to be
/// zero before the transfer. Object finish and stream finish are explicit
/// ownership boundaries rather than implications of byte count.
public enum MigrationStorageFrameContent: Equatable, Sendable {
  case data(object: MigrationStorageObject, offset: UInt64, bytes: [UInt8])
  case zero(object: MigrationStorageObject, offset: UInt64, length: UInt64)
  case objectFinish(object: MigrationStorageObject)
  case finish
}

public struct MigrationStorageFrame: Equatable, Sendable {
  public let epoch: UInt64
  public let sequence: UInt64
  public let content: MigrationStorageFrameContent

  public init(epoch: UInt64, sequence: UInt64, content: MigrationStorageFrameContent) {
    self.epoch = epoch
    self.sequence = sequence
    self.content = content
  }
}

private func migrationStorageAppend(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for index in 0..<width {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8)))
  }
}

private func migrationStorageWord(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<width { value |= UInt64(bytes[at + index]) << UInt64(index * 8) }
  return value
}

private func migrationStorageObjectValid(
  kind: UInt64, index: UInt32, byteCount: UInt64
) -> MigrationStorageObject? {
  guard let objectKind = MigrationStorageObjectKind(rawValue: UInt16(kind)) else { return nil }
  return MigrationStorageObject(kind: objectKind, index: index, byteCount: byteCount)
}

/// Encode one storage frame in canonical revision-1 form. Header layout:
///
/// - bytes 0...3: magic `TVMT`
/// - bytes 4...5: format revision 1
/// - bytes 6...7: object kind, zero only on the stream finish frame
/// - bytes 8...15: migration epoch
/// - bytes 16...23: exact storage-stream sequence
/// - bytes 24...27: object index
/// - bytes 28...31: content kind: 1 data, 2 zero, 3 object finish, 4 finish
/// - bytes 32...39: object byte offset
/// - bytes 40...47: exact object byte count
/// - bytes 48...55: covered byte count (the data payload length or zero length)
///
/// Data payload bytes follow the header. No other content kind has payload.
public func encodeMigrationStorageFrame(_ frame: MigrationStorageFrame) -> [UInt8]? {
  guard frame.epoch != 0, frame.epoch != .max, frame.sequence != .max else { return nil }
  var kind: UInt64 = 0
  var index: UInt32 = 0
  var type: UInt64
  var offset: UInt64 = 0
  var objectBytes: UInt64 = 0
  var length: UInt64 = 0
  var payload: [UInt8] = []

  func putObject(_ object: MigrationStorageObject) {
    kind = UInt64(object.kind.rawValue)
    index = object.index
    objectBytes = object.byteCount
  }

  switch frame.content {
  case .data(let object, let dataOffset, let bytes):
    guard !bytes.isEmpty, UInt64(bytes.count) <= MigrationStorageWireLimit.bytes,
      UInt64(bytes.count) <= object.byteCount, dataOffset <= object.byteCount - UInt64(bytes.count)
    else { return nil }
    putObject(object)
    type = 1
    offset = dataOffset
    length = UInt64(bytes.count)
    payload = bytes
  case .zero(let object, let zeroOffset, let zeroLength):
    guard zeroLength != 0, zeroLength <= MigrationStorageWireLimit.bytes,
      zeroLength <= object.byteCount, zeroOffset <= object.byteCount - zeroLength
    else { return nil }
    putObject(object)
    type = 2
    offset = zeroOffset
    length = zeroLength
  case .objectFinish(let object):
    putObject(object)
    type = 3
    offset = object.byteCount
  case .finish:
    type = 4
  }

  var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x54]  // "TVMT"
  migrationStorageAppend(&bytes, 1, 2)
  migrationStorageAppend(&bytes, kind, 2)
  migrationStorageAppend(&bytes, frame.epoch, 8)
  migrationStorageAppend(&bytes, frame.sequence, 8)
  migrationStorageAppend(&bytes, UInt64(index), 4)
  migrationStorageAppend(&bytes, type, 4)
  migrationStorageAppend(&bytes, offset, 8)
  migrationStorageAppend(&bytes, objectBytes, 8)
  migrationStorageAppend(&bytes, length, 8)
  bytes.append(contentsOf: payload)
  return bytes
}

/// Decode one canonical frame from the front of `bytes`, returning the frame
/// and exact consumed byte count. Payload allocation is bounded by the one
/// MiB wire quantum before any copy is made.
public func decodeMigrationStorageFrame(
  _ bytes: [UInt8]
) -> Result<(frame: MigrationStorageFrame, consumed: Int), MigrationStorageWireError> {
  guard bytes.count >= MigrationStorageWireLimit.headerBytes else { return .failure(.truncated) }
  guard bytes[0] == 0x54, bytes[1] == 0x56, bytes[2] == 0x4d, bytes[3] == 0x54
  else { return .failure(.malformed) }
  guard migrationStorageWord(bytes, 4, 2) == 1 else { return .failure(.unsupportedVersion) }
  let kind = migrationStorageWord(bytes, 6, 2)
  let epoch = migrationStorageWord(bytes, 8, 8)
  let sequence = migrationStorageWord(bytes, 16, 8)
  let index = UInt32(migrationStorageWord(bytes, 24, 4))
  let type = migrationStorageWord(bytes, 28, 4)
  let offset = migrationStorageWord(bytes, 32, 8)
  let objectBytes = migrationStorageWord(bytes, 40, 8)
  let length = migrationStorageWord(bytes, 48, 8)
  guard epoch != 0, epoch != .max, sequence != .max,
    length <= MigrationStorageWireLimit.bytes
  else { return .failure(.malformed) }

  let object = migrationStorageObjectValid(kind: kind, index: index, byteCount: objectBytes)
  let content: MigrationStorageFrameContent
  let consumed: Int
  switch type {
  case 1:
    guard let object, length != 0, length <= object.byteCount,
      offset <= object.byteCount - length, length <= UInt64(Int.max),
      bytes.count >= MigrationStorageWireLimit.headerBytes + Int(length)
    else {
      if length != 0, length <= UInt64(Int.max),
        bytes.count < MigrationStorageWireLimit.headerBytes + Int(length)
      { return .failure(.truncated) }
      return .failure(.malformed)
    }
    let payload = Array(bytes[MigrationStorageWireLimit.headerBytes..<(MigrationStorageWireLimit.headerBytes + Int(length))])
    content = .data(object: object, offset: offset, bytes: payload)
    consumed = MigrationStorageWireLimit.headerBytes + Int(length)
  case 2:
    guard let object, length != 0, length <= object.byteCount,
      offset <= object.byteCount - length
    else { return .failure(.malformed) }
    content = .zero(object: object, offset: offset, length: length)
    consumed = MigrationStorageWireLimit.headerBytes
  case 3:
    guard let object, length == 0, offset == object.byteCount
    else { return .failure(.malformed) }
    content = .objectFinish(object: object)
    consumed = MigrationStorageWireLimit.headerBytes
  case 4:
    guard kind == 0, index == 0, offset == 0, objectBytes == 0, length == 0
    else { return .failure(.malformed) }
    content = .finish
    consumed = MigrationStorageWireLimit.headerBytes
  default:
    return .failure(.malformed)
  }
  return .success((MigrationStorageFrame(epoch: epoch, sequence: sequence, content: content), consumed))
}

/// Decode a frame that must occupy the entire byte array.
public func decodeExactMigrationStorageFrame(
  _ bytes: [UInt8]
) -> Result<MigrationStorageFrame, MigrationStorageWireError> {
  switch decodeMigrationStorageFrame(bytes) {
  case .failure(let error): return .failure(error)
  case .success(let decoded):
    guard decoded.consumed == bytes.count else { return .failure(.trailingBytes) }
    return .success(decoded.frame)
  }
}

/// The exact retransmission frontier of one storage stream. `sequence` is
/// the next frame sequence; `objectOrdinal` and `objectOffset` are the next
/// uncovered byte position in canonical plan order. When `objectOrdinal` is
/// the plan count every object-finish record has been accepted and only the
/// stream finish may remain. Positions are small fixed evidence however many
/// frames or bytes preceded them.
public struct MigrationStoragePosition: Equatable, Sendable {
  public let sequence: UInt64
  public let objectOrdinal: Int
  public let objectOffset: UInt64
  public let streamFinished: Bool

  public init(sequence: UInt64, objectOrdinal: Int, objectOffset: UInt64, streamFinished: Bool) {
    self.sequence = sequence
    self.objectOrdinal = objectOrdinal
    self.objectOffset = objectOffset
    self.streamFinished = streamFinished
  }

  static func initial() -> MigrationStoragePosition {
    MigrationStoragePosition(sequence: 0, objectOrdinal: 0, objectOffset: 0, streamFinished: false)
  }

  func valid(for plan: MigrationStoragePlan) -> Bool {
    guard sequence != .max, objectOrdinal >= 0, objectOrdinal <= plan.objects.count else { return false }
    if objectOrdinal == plan.objects.count { return objectOffset == 0 }
    guard !streamFinished else { return false }
    return objectOffset <= plan.objects[objectOrdinal].byteCount
  }
}

/// Validate host sparse-extent evidence for one object. The result is the
/// canonical sorted list; overlaps, out-of-object extents and malformed zero
/// lengths are failure evidence, never silently merged storage semantics.
public func canonicalMigrationStorageExtents(
  _ input: [MigrationStorageExtent], object: MigrationStorageObject
) -> [MigrationStorageExtent]? {
  guard input.count <= 65_536 else { return nil }
  let sorted = input.sorted { ($0.offset, $0.length) < ($1.offset, $1.length) }
  guard sorted == input else { return nil }
  var previousEnd: UInt64 = 0
  for extent in sorted {
    guard extent.end <= object.byteCount, extent.offset >= previousEnd else { return nil }
    previousEnd = extent.end
  }
  return sorted
}

/// Source side of one exact storage transfer. It is stateful because frame
/// acceptance is the ownership edge: a sequence or byte position advances
/// only after the transport accepted the complete frame. Retrying after
/// backpressure therefore resumes the same canonical byte, never rereads an
/// accepted suffix and never invents a gap.
public struct MigrationStorageSource: Sendable {
  public let epoch: UInt64
  public let plan: MigrationStoragePlan
  public private(set) var position: MigrationStoragePosition
  public private(set) var cancelled = false

  public init?(epoch: UInt64, plan: MigrationStoragePlan) {
    guard epoch != 0, epoch != .max else { return nil }
    self.epoch = epoch
    self.plan = plan
    position = .initial()
  }

  /// Construct a source resumed from authenticated destination positions
  /// evidence after reconnect. The position is validated against this exact
  /// plan; it is never interpreted as permission to alter object ordering.
  public init?(epoch: UInt64, plan: MigrationStoragePlan, resumingAt position: MigrationStoragePosition) {
    guard epoch != 0, epoch != .max, position.valid(for: plan) else { return nil }
    self.epoch = epoch
    self.plan = plan
    self.position = position
  }

  public var finished: Bool { position.streamFinished }

  private mutating func advance() {
    position = MigrationStoragePosition(
      sequence: position.sequence + 1,
      objectOrdinal: position.objectOrdinal,
      objectOffset: position.objectOffset,
      streamFinished: position.streamFinished)
  }

  private mutating func acceptFrame(
    _ frame: MigrationStorageFrame, wire: [UInt8], emit: (MigrationStorageFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard emit(frame, wire) else { return false }
    switch frame.content {
    case .data(_, let offset, let bytes):
      position = MigrationStoragePosition(
        sequence: position.sequence + 1, objectOrdinal: position.objectOrdinal,
        objectOffset: offset + UInt64(bytes.count), streamFinished: false)
    case .zero(_, let offset, let length):
      position = MigrationStoragePosition(
        sequence: position.sequence + 1, objectOrdinal: position.objectOrdinal,
        objectOffset: offset + length, streamFinished: false)
    case .objectFinish:
      position = MigrationStoragePosition(
        sequence: position.sequence + 1, objectOrdinal: position.objectOrdinal + 1,
        objectOffset: 0, streamFinished: false)
    case .finish:
      position = MigrationStoragePosition(
        sequence: position.sequence + 1, objectOrdinal: position.objectOrdinal,
        objectOffset: 0, streamFinished: true)
    }
    return true
  }

  /// Emit storage from the current position until the stream finish frame or
  /// the first definite emission failure. `extents` is called once for each
  /// object entered by this invocation and must describe nonzero host data in
  /// canonical order. `read` must return exactly the requested bytes. Because
  /// the machine is stopped, both pieces of evidence are stable; retried
  /// emission therefore produces the same canonical frontier. Cancellation is
  /// terminal for this source, matching the memory transfer's ownership rule.
  public mutating func emit(
    extents: (MigrationStorageObject) -> [MigrationStorageExtent]?,
    read: (MigrationStorageObject, UInt64, Int) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emitFrame: (MigrationStorageFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard !cancelled, !position.streamFinished else { return false }
    guard !cancellation() else {
      cancelled = true
      return false
    }
    var cancelHit = false
    defer { if cancelHit { cancelled = true } }

    while position.objectOrdinal < plan.objects.count {
      let object = plan.objects[position.objectOrdinal]
      guard let rawExtents = extents(object),
        let dataExtents = canonicalMigrationStorageExtents(rawExtents, object: object)
      else { return false }

      while position.objectOffset < object.byteCount {
        if cancellation() { cancelHit = true }
        guard !cancelHit else { return false }
        let cursor = position.objectOffset
        var dataExtent: MigrationStorageExtent?
        var nextDataStart = object.byteCount
        for extent in dataExtents {
          if cursor < extent.offset {
            nextDataStart = extent.offset
            break
          }
          if cursor >= extent.offset && cursor < extent.end {
            dataExtent = extent
            break
          }
        }

        let content: MigrationStorageFrameContent
        if let extent = dataExtent {
          let count = min(MigrationStorageWireLimit.bytes, extent.end - cursor)
          guard count <= UInt64(Int.max),
            let bytes = read(object, cursor, Int(count)), UInt64(bytes.count) == count
          else { return false }
          content = .data(object: object, offset: cursor, bytes: bytes)
        } else {
          let count = min(MigrationStorageWireLimit.bytes, nextDataStart - cursor)
          guard count != 0 else { return false }
          content = .zero(object: object, offset: cursor, length: count)
        }
        let frame = MigrationStorageFrame(
          epoch: epoch, sequence: position.sequence, content: content)
        guard let wire = encodeMigrationStorageFrame(frame),
          acceptFrame(frame, wire: wire, emit: emitFrame)
        else { return false }
      }

      if cancellation() { cancelHit = true }
      guard !cancelHit else { return false }
      let finish = MigrationStorageFrame(
        epoch: epoch, sequence: position.sequence, content: .objectFinish(object: object))
      guard let wire = encodeMigrationStorageFrame(finish),
        acceptFrame(finish, wire: wire, emit: emitFrame)
      else { return false }
    }

    if cancellation() { cancelHit = true }
    guard !cancelHit else { return false }
    let finish = MigrationStorageFrame(
      epoch: epoch, sequence: position.sequence, content: .finish)
    guard let wire = encodeMigrationStorageFrame(finish),
      acceptFrame(finish, wire: wire, emit: emitFrame)
    else { return false }
    return true
  }
}

/// Destination receiver for one exact storage plan. The receiver enforces
/// epoch, sequence, object order and contiguous complete coverage. Data writes
/// are atomic whole-frame operations: if the backing writer returns false no
/// position moves and the frame remains the exact retransmission frontier.
/// Zero coverage normally needs no write because the destination object is
/// created zero-filled; the optional zero closure lets a host punch holes or
/// explicitly validate the same coverage without changing ownership semantics.
public struct MigrationStorageReceiver: Sendable {
  public let epoch: UInt64
  public let plan: MigrationStoragePlan
  public private(set) var position: MigrationStoragePosition

  public init?(epoch: UInt64, plan: MigrationStoragePlan) {
    guard epoch != 0, epoch != .max else { return nil }
    self.epoch = epoch
    self.plan = plan
    position = .initial()
  }

  public var finished: Bool { position.streamFinished }
  public var nextSequence: UInt64 { position.sequence }

  private mutating func advanceSequence() {
    position = MigrationStoragePosition(
      sequence: position.sequence + 1,
      objectOrdinal: position.objectOrdinal,
      objectOffset: position.objectOffset,
      streamFinished: position.streamFinished)
  }

  /// Accept one canonical frame. False is definite non-acceptance: no write
  /// half-commits, no sequence advances and a retransmitted correct frame is
  /// still required. The receiver deliberately has no implicit catch-up or
  /// overlap forgiveness because positions evidence is how reconnection makes
  /// uncertainty exact.
  public mutating func accept(
    _ frame: MigrationStorageFrame,
    write: (MigrationStorageObject, UInt64, [UInt8]) -> Bool,
    zero: (MigrationStorageObject, UInt64, UInt64) -> Bool = { _, _, _ in true }
  ) -> Bool {
    guard frame.epoch == epoch, frame.sequence == position.sequence,
      !position.streamFinished
    else { return false }

    func objectFrame(_ object: MigrationStorageObject, offset: UInt64, length: UInt64) -> Bool {
      guard position.objectOrdinal < plan.objects.count else { return false }
      let expected = plan.objects[position.objectOrdinal]
      return object == expected && offset == position.objectOffset
        && length <= expected.byteCount - offset
    }

    switch frame.content {
    case .data(let object, let offset, let bytes):
      guard objectFrame(object, offset: offset, length: UInt64(bytes.count)),
        write(object, offset, bytes)
      else { return false }
      position = MigrationStoragePosition(
        sequence: position.sequence + 1, objectOrdinal: position.objectOrdinal,
        objectOffset: offset + UInt64(bytes.count), streamFinished: false)
      return true
    case .zero(let object, let offset, let length):
      guard objectFrame(object, offset: offset, length: length),
        zero(object, offset, length)
      else { return false }
      position = MigrationStoragePosition(
        sequence: position.sequence + 1, objectOrdinal: position.objectOrdinal,
        objectOffset: offset + length, streamFinished: false)
      return true
    case .objectFinish(let object):
      guard position.objectOrdinal < plan.objects.count,
        object == plan.objects[position.objectOrdinal],
        position.objectOffset == object.byteCount
      else { return false }
      position = MigrationStoragePosition(
        sequence: position.sequence + 1, objectOrdinal: position.objectOrdinal + 1,
        objectOffset: 0, streamFinished: false)
      return true
    case .finish:
      guard position.objectOrdinal == plan.objects.count else { return false }
      position = MigrationStoragePosition(
        sequence: position.sequence + 1, objectOrdinal: position.objectOrdinal,
        objectOffset: 0, streamFinished: true)
      return true
    }
  }
}
