import TarwinIPC

// Private 26.11 driver protocol. These opcodes are neither syscall numbers
// nor public object types. All fields are little endian on supported ISAs.
public enum BlockOp: UInt8 {
  case read = 1
  case write, flush, fua, discard, zero, zone, atomic
}
public enum IoQos: UInt8 {
  case deadline = 1
  case interactive, initiated, standard, utility, background
}
public enum ZoneAction: UInt32 {
  case none = 0
  case open, close, finish, reset
}
public enum BlockStatus: UInt8 {
  case ok = 0
  case media, unsupported, removed
}
public struct BlockDmaVector {
  public let address: UInt64, bytes: UInt32
  public init(address: UInt64, bytes: UInt32) {
    self.address = address
    self.bytes = bytes
  }
}
public struct BlockPayload {
  public let list: UInt64, vectors: UInt32, zone: ZoneAction
  public init(list: UInt64 = 0, vectors: UInt32 = 0, zone: ZoneAction = .none) {
    self.list = list
    self.vectors = vectors
    self.zone = zone
  }
}
func get(_ r: borrowing RingRecord, _ i: Int) -> UInt64 {
  UInt64(r.words[i]) | UInt64(r.words[i + 1]) << 32
}
func set(_ r: inout RingRecord, _ i: Int, _ n: UInt64) {
  r.words[i] = UInt32(truncatingIfNeeded: n)
  r.words[i + 1] = UInt32(n >> 32)
}
public struct BlockRequest {
  public let id: UInt64, epoch: UInt64, lba: UInt64, blocks: UInt64, queue: UInt32
  public let op: BlockOp, qos: IoQos, payload: BlockPayload
  public init?(
    id: UInt64, epoch: UInt64, lba: UInt64, blocks: UInt64, queue: UInt32, op: BlockOp, qos: IoQos,
    payload: BlockPayload
  ) {
    guard id != 0, epoch != 0, (op == .zone) == (payload.zone != .none) else { return nil }
    let data = op == .read || op == .write || op == .fua || op == .atomic
    if data {
      guard payload.vectors > 0, payload.list % 8 == 0,
        UInt64(payload.vectors) * 16 - 1 <= UInt64.max - payload.list
      else { return nil }
    } else if payload.list != 0 || payload.vectors != 0 {
      return nil
    }
    if op == .flush {
      guard blocks == 0, lba == 0 else { return nil }
    } else if blocks == 0 || blocks - 1 > UInt64.max - lba {
      return nil
    }
    self.id = id
    self.epoch = epoch
    self.lba = lba
    self.blocks = blocks
    self.queue = queue
    self.op = op
    self.qos = qos
    self.payload = payload
  }
  public func record() -> RingRecord {
    var r = RingRecord()
    r.words[0] = 1 | UInt32(op.rawValue) << 16 | UInt32(qos.rawValue) << 24
    set(&r, 2, id)
    set(&r, 4, epoch)
    set(&r, 6, lba)
    set(&r, 8, blocks)
    set(&r, 10, payload.list)
    r.words[12] = payload.vectors
    r.words[13] = queue
    r.words[14] = payload.zone.rawValue
    return r
  }
  public init?(record r: borrowing RingRecord, epoch: UInt64, queue: UInt32) {
    guard r.words[0] & 0xffff == 1, r.words[1] == 0, get(r, 4) == epoch, r.words[13] == queue,
      let op = BlockOp(rawValue: UInt8(truncatingIfNeeded: r.words[0] >> 16)),
      let qos = IoQos(rawValue: UInt8(r.words[0] >> 24)),
      let zone = ZoneAction(rawValue: r.words[14])
    else { return nil }
    for i in 15..<32 where r.words[i] != 0 { return nil }
    self.init(
      id: get(r, 2), epoch: epoch, lba: get(r, 6), blocks: get(r, 8), queue: queue, op: op,
      qos: qos,
      payload: BlockPayload(list: get(r, 10), vectors: r.words[12], zone: zone))
  }
}
public struct BlockCompletion: Equatable {
  public let id: UInt64, epoch: UInt64, queue: UInt32, status: BlockStatus
  public init(id: UInt64, epoch: UInt64, queue: UInt32, status: BlockStatus) {
    self.id = id
    self.epoch = epoch
    self.queue = queue
    self.status = status
  }
  public func record() -> RingRecord {
    var r = RingRecord()
    r.words[0] = 1 | UInt32(status.rawValue) << 16
    r.words[1] = queue
    set(&r, 2, id)
    set(&r, 4, epoch)
    return r
  }
  public init?(record r: borrowing RingRecord) {
    guard r.words[0] & 0xffff == 1, r.words[0] & 0xff00_0000 == 0, get(r, 2) != 0,
      get(r, 4) != 0,
      let status = BlockStatus(rawValue: UInt8(r.words[0] >> 16))
    else { return nil }
    for i in 6..<32 where r.words[i] != 0 { return nil }
    self.init(id: get(r, 2), epoch: get(r, 4), queue: r.words[1], status: status)
  }
}

private func dmaVectorPrecedes(
  _ vectors: UnsafeBufferPointer<BlockDmaVector>, _ lhs: UInt32, _ rhs: UInt32
) -> Bool {
  let a = vectors[Int(lhs)]
  let b = vectors[Int(rhs)]
  if a.address != b.address { return a.address < b.address }
  if a.bytes != b.bytes { return a.bytes < b.bytes }
  return lhs < rhs
}

private func siftDmaVectorOrder(
  _ vectors: UnsafeBufferPointer<BlockDmaVector>,
  _ order: UnsafeMutableBufferPointer<UInt32>, _ start: Int, _ end: Int
) {
  var root = start
  while true {
    var child = root * 2 + 1
    if child >= end { return }
    if child + 1 < end
      && dmaVectorPrecedes(vectors, order[child], order[child + 1])
    {
      child += 1
    }
    guard dmaVectorPrecedes(vectors, order[root], order[child]) else { return }
    let temporary = order[root]
    order[root] = order[child]
    order[child] = temporary
    root = child
  }
}

/// Deterministic allocation-free heap sort of vector indices. The vector
/// snapshot itself is immutable private input; caller-owned scratch receives
/// the ordering and keeps validation linearithmic even at the protocol's
/// 65,536-vector registration ceiling.
private func sortDmaVectorOrder(
  _ vectors: UnsafeBufferPointer<BlockDmaVector>,
  _ order: UnsafeMutableBufferPointer<UInt32>, count: Int
) {
  var start = count / 2
  while start != 0 {
    start -= 1
    siftDmaVectorOrder(vectors, order, start, count)
  }
  var end = count
  while end > 1 {
    end -= 1
    let temporary = order[0]
    order[0] = order[end]
    order[end] = temporary
    siftDmaVectorOrder(vectors, order, 0, end)
  }
}

/// The zoned-device model a registration declares. `hostManaged` is the
/// sequential-write-required model whose one write pointer the scheduler
/// orders; `hostAware` accepts the same zone management operations while
/// the device may also tolerate conventional writes. The model is control
/// evidence only: ordering remains conservative wherever zone geometry is
/// present.
public enum BlockZoneModel: UInt32 {
  case none = 0
  case hostManaged = 1
  case hostAware = 2
}

/// The write-cache truth a device declares. `unknown` is transitional
/// absence of evidence, never a claim that writes are durable before a
/// flush; `writeThrough` and `writeBack` both mean a cache is present, with
/// only `writeBack` needing flush or FUA for durability.
public enum BlockWriteCache: UInt32 {
  case unknown = 0
  case none = 1
  case writeThrough = 2
  case writeBack = 3
}

/// Inline encryption a controller can perform without software ever
/// reading its keys. The only form Tarwin can use for TRFS is AES-256-XTS
/// with hardware-wrapped keys; `inlineKeySlots` in `BlockLimits` is the
/// number of simultaneously programmed wrapped keys the device declares.
public enum BlockInlineEncryption: UInt32 {
  case none = 0
  case aes256XtsWrappedKeys = 1
}

/// Registration snapshots the device's limits and declared media shape.
/// An unavailable feature must be reported as unsupported, never silently
/// downgraded (notably FUA/atomic). Geometry fields with the value zero
/// mean the driver has no evidence: they are not permission to invent the
/// logical block size or one block as the physical or optimal shape.
public struct BlockLimits: Equatable {
  public let capacity: UInt64, blockBytes: UInt32, maxVectors: UInt32
  public let flush: Bool, fua: Bool, discard: Bool, zero: Bool, readOnly: Bool
  public let atomicUnit: UInt32, zoneBlocks: UInt64
  /// Physical bytes per medium block, zero when unknown. When known it is
  /// an integral multiple of the logical block size.
  public let physicalBlockBytes: UInt32
  /// Device-declared optimal transfer length in logical blocks, zero when
  /// unknown. This is performance evidence, not an admission limit.
  public let optimalTransferBlocks: UInt64
  public let writeCache: BlockWriteCache
  public let zoneModel: BlockZoneModel
  public let inlineEncryption: BlockInlineEncryption
  public let inlineKeySlots: UInt32
  public init?(
    capacity: UInt64, blockBytes: UInt32, maxVectors: UInt32, flush: Bool, fua: Bool,
    discard: Bool, zero: Bool, readOnly: Bool, atomicUnit: UInt32 = 0, zoneBlocks: UInt64 = 0,
    physicalBlockBytes: UInt32 = 0, optimalTransferBlocks: UInt64 = 0,
    writeCache: BlockWriteCache = .unknown, zoneModel: BlockZoneModel = .none,
    inlineEncryption: BlockInlineEncryption = .none, inlineKeySlots: UInt32 = 0
  ) {
    // Registrations predating the explicit model field already used nonzero
    // zoneBlocks with host-managed sequential-write semantics. Preserve that
    // meaning rather than silently turning the device into an undeclared model.
    let model = zoneBlocks != 0 && zoneModel == .none ? BlockZoneModel.hostManaged : zoneModel
    guard capacity != 0, blockBytes >= 512, blockBytes.nonzeroBitCount == 1,
      maxVectors > 0, maxVectors <= 65536, UInt64(atomicUnit) <= capacity, zoneBlocks <= capacity,
      physicalBlockBytes == 0 || physicalBlockBytes % blockBytes == 0,
      optimalTransferBlocks == 0 || optimalTransferBlocks <= capacity,
      (zoneBlocks == 0) == (model == .none),
      (inlineEncryption == .none) == (inlineKeySlots == 0)
    else { return nil }
    self.capacity = capacity
    self.blockBytes = blockBytes
    self.maxVectors = maxVectors
    self.flush = flush
    self.fua = fua
    self.discard = discard
    self.zero = zero
    self.readOnly = readOnly
    self.atomicUnit = atomicUnit
    self.zoneBlocks = zoneBlocks
    self.physicalBlockBytes = physicalBlockBytes
    self.optimalTransferBlocks = optimalTransferBlocks
    self.writeCache = writeCache
    self.zoneModel = model
    self.inlineEncryption = inlineEncryption
    self.inlineKeySlots = inlineKeySlots
  }
  /// Feature and media-shape validation independent of a request's DMA vector
  /// list. The in-kernel scheduler uses this before vector grants exist; the
  /// driver still rechecks the complete request and exact pinned vectors below.
  public func supportsShape(
    op: BlockOp, lba: UInt64, blocks: UInt64, zone: ZoneAction = .none
  ) -> Bool {
    guard (op == .zone) == (zone != .none) else { return false }
    if op == .flush { return flush && lba == 0 && blocks == 0 }
    guard blocks != 0, lba < capacity, blocks <= capacity - lba else { return false }
    if op == .read { return true }
    if readOnly { return false }
    // Sequential-media writes may fill part of a zone but never cross its
    // boundary; reads are not part of the write-pointer machine and may cross.
    if zoneBlocks != 0, (op == .write || op == .fua || op == .zero || op == .atomic) {
      let zoneOffset = lba % zoneBlocks
      guard blocks <= zoneBlocks - zoneOffset else { return false }
    }
    switch op {
    case .write: return true
    case .fua: return fua
    case .discard: return discard
    case .zero: return zero
    case .atomic:
      return atomicUnit != 0 && blocks == UInt64(atomicUnit) && lba % UInt64(atomicUnit) == 0
    case .zone:
      return zoneBlocks != 0 && lba % zoneBlocks == 0
        && blocks == min(zoneBlocks, capacity - lba)
    default: return false
    }
  }
  public func supports(_ r: BlockRequest) -> Bool {
    r.payload.vectors <= maxVectors
      && supportsShape(op: r.op, lba: r.lba, blocks: r.blocks, zone: r.payload.zone)
  }
  /// Read the vector list ONCE from a pinned, read-only grant into private
  /// storage before calling. validate checks the exact pin, slot and access
  /// direction for both the list and data. No physical-address fallback.
  /// This is the basic shape/grant validation; it deliberately does not sort
  /// or reorder the logical vector list and therefore cannot by itself prove
  /// data ranges pairwise disjoint. A driver that may issue DMA must use
  /// checkDisjointVectors with caller-owned scratch before programming the
  /// transfer.
  public func checkVectors(
    _ r: BlockRequest, snapshot: UnsafeBufferPointer<BlockDmaVector>,
    validate: (UInt64, UInt64, Bool) -> Bool
  ) -> Bool {
    guard supports(r), snapshot.count == r.payload.vectors else { return false }
    if snapshot.isEmpty { return true }
    let (expected, overflow) = r.blocks.multipliedReportingOverflow(by: UInt64(blockBytes))
    let listBytes = UInt64(snapshot.count) * 16
    guard !overflow, validate(r.payload.list, listBytes, false) else { return false }
    var remaining = expected
    for s in snapshot {
      let n = UInt64(s.bytes)
      guard n != 0, n <= remaining, n - 1 <= UInt64.max - s.address,
        s.address >= r.payload.list
          ? s.address - r.payload.list >= listBytes : r.payload.list - s.address >= n,
        validate(s.address, n, r.op == .read)
      else { return false }
      remaining -= n
    }
    return remaining == 0
  }

  /// Complete vector validation for issuing DMA: every checkVectors rule plus
  /// pairwise disjoint data ranges. `scratch` is caller-owned writable memory
  /// with at least one u32 per vector; its first vector-count entries are
  /// overwritten. Keeping the scratch outside this API preserves the kernel
  /// profile's no-implicit-allocation rule while making overlap detection
  /// linearithmic rather than quadratic in the vector count.
  public func checkDisjointVectors(
    _ r: BlockRequest, snapshot: UnsafeBufferPointer<BlockDmaVector>,
    scratch: UnsafeMutableBufferPointer<UInt32>,
    validate: (UInt64, UInt64, Bool) -> Bool
  ) -> Bool {
    guard scratch.count >= snapshot.count,
      checkVectors(r, snapshot: snapshot, validate: validate)
    else { return false }
    for index in 0..<snapshot.count { scratch[index] = UInt32(index) }
    sortDmaVectorOrder(snapshot, scratch, count: snapshot.count)
    var previous: BlockDmaVector?
    for position in 0..<snapshot.count {
      let vector = snapshot[Int(scratch[position])]
      // Sorted addresses make the immediate predecessor the nearest possible
      // overlapping range. Comparing the distance with its length needs no
      // end address, which cannot represent the exclusive end of a range
      // that validly reaches the last byte of the u64 IOVA space.
      if let previous, vector.address - previous.address < UInt64(previous.bytes) { return false }
      previous = vector
    }
    return true
  }
}
