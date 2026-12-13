import TRFS
import TarwinBlock
import TarwinBlockWire

/// One view's channel cell: channel memory a view was handed at
/// initialization, pinned and initialized by the channel's owner, who keeps
/// it alive until the last view is gone and serializes every access. Tarwin
/// section 8.1 rule 1: the unsafe pointer enters here once, so the views
/// built on it contain no unsafe channel access of their own.
@safe
private struct ChannelCell<Link: TrfsBlockLink & ~Copyable> {
  private let base: UnsafeMutablePointer<TrfsBlockChannel<Link>>

  // Invariant: The caller's promise, taken once: the channel memory is
  // initialized, outlives every copy of this value and is reached only
  // under the channel's serialization.
  @_semantics("tarwin.context.any")
  init(_ base: UnsafeMutablePointer<TrfsBlockChannel<Link>>) { unsafe self.base = base }

  var pointee: TrfsBlockChannel<Link> {
    // Invariant: The cell is initialized and alive by the initializer's
    // contract, and the access runs under the channel's serialization.
    @_semantics("tarwin.context.any")
    @inline(__always)
    unsafeAddress { unsafe UnsafePointer(base) }
    // Invariant: As for the read accessor.
    @_semantics("tarwin.context.any")
    @inline(__always)
    nonmutating unsafeMutableAddress { unsafe base }
  }
}

/// One partition of a block device as TRFS sees it: 4,096-byte sectors
/// numbered from the partition start, confined to the partition, on one
/// hardware queue. Each command is issued at the class of the thread it is
/// made on (section 20.2), which the link reports; `qos` is the class used
/// where the link reports none. The partition identity and extent
/// come from the trusted partition table, never from the volume's bytes.
///
/// Serialize every view of a channel together; the channel memory stays
/// pinned and initialized until the last view is gone.
@safe
public struct TrfsBlockIO<Link: TrfsBlockLink & ~Copyable>: TrfsRetiredBlockIO {
  private let channel: ChannelCell<Link>
  private let first: UInt64, ratio: UInt64, durableWrites: Bool
  public let blocks: UInt64
  public let partition: TrfsPartitionIdentity
  public let qos: IoQos
  public let queue: UInt32

  /// `firstLBA`/`lbaCount` are in device logical blocks. A trailing fraction
  /// of a sector is not part of the volume. `durableWrites` is the composing
  /// system's transitional statement, used only when registration evidence is
  /// `unknown`, that completed writes are already stable; affirmative
  /// registration truth wins over it. The registration carries that evidence
  /// when it is `none` or `writeThrough`. Without one of those statements a
  /// device that cannot flush cannot carry a writable TRFS volume.
  public init?(
    channel: UnsafeMutablePointer<TrfsBlockChannel<Link>>, partition: TrfsPartitionIdentity,
    firstLBA: UInt64, lbaCount: UInt64, qos: IoQos, queue: UInt32, durableWrites: Bool = false
  ) {
    // Invariant: the channel memory is pinned and initialized until the
    // last view is gone and every access is serialized, as the type
    // contracts of the view and the cell state; the pointer is only ever
    // followed under that promise, inside the cell.
    let cell = unsafe ChannelCell(channel)
    let limits = cell.pointee.limits
    // TRFS rewrites its two anchor sectors in place for the volume's whole
    // life. A host-managed zoned device cannot represent that anchor pair
    // (or reserved-extent reuse) as sequential zone writes. Host-aware zones
    // admit conventional writes beside their zone-management operations, so
    // they carry the same overwrite pattern without weakening the volume's
    // durability ordering. The block scheduler still never issues a zoned
    // write across a zone boundary, so a host-aware partition is admitted
    // only when every 4 KiB sector starts on a transfer multiple and whole
    // zones are multiples of that transfer size.
    guard limits.blockBytes <= 4096, 4096 % Int(limits.blockBytes) == 0 else { return nil }
    let ratio = UInt64(4096 / limits.blockBytes)
    guard limits.zoneBlocks == 0
      || (limits.zoneModel == .hostAware && limits.zoneBlocks % ratio == 0
        && firstLBA % ratio == 0),
      queue < cell.pointee.scheduler.queueCount,
      firstLBA < limits.capacity, lbaCount <= limits.capacity - firstLBA
    else { return nil }
    guard lbaCount / ratio >= 4 else { return nil }
    self.channel = cell
    self.partition = partition
    self.first = firstLBA
    self.ratio = ratio
    self.blocks = lbaCount / ratio
    self.qos = qos
    self.queue = queue
    self.durableWrites = durableWrites
  }

  /// The same partition with another class for commands made where the
  /// link reports no issuing thread.
  public func at(_ qos: IoQos) -> TrfsBlockIO {
    TrfsBlockIO(self, qos)
  }
  private init(_ other: TrfsBlockIO, _ qos: IoQos) {
    channel = other.channel
    first = other.first
    ratio = other.ratio
    durableWrites = other.durableWrites
    blocks = other.blocks
    partition = other.partition
    queue = other.queue
    self.qos = qos
  }

  public func transfer(_ block: UInt64, physical: UInt64, count: Int, read: Bool) -> Int? {
    guard count == 4096, block < blocks else { return nil }
    let command = BlockCommand(
      op: read ? .read : .write, lba: first + block * ratio, blocks: ratio,
      qos: channel.pointee.link.issuer() ?? qos, queue: queue)
    return channel.pointee.run(command, data: physical, bytes: count) == .ok ? count : nil
  }

  /// Whether command retirement is itself durability evidence. `unknown`
  /// is precisely the absence of that evidence; it is never optimism.
  private var writesStableAtCompletion: Bool {
    switch channel.pointee.limits.writeCache {
    case .none, .writeThrough: return true
    case .writeBack: return false
    case .unknown: return durableWrites
    }
  }

  public func flush() -> Bool {
    if channel.pointee.removed { return false }
    if writesStableAtCompletion { return true }
    guard channel.pointee.limits.flush else { return false }
    let command = BlockCommand(
      op: .flush, lba: 0, blocks: 0, qos: channel.pointee.link.issuer() ?? qos, queue: queue)
    return channel.pointee.run(command) == .ok
  }

  /// One ordinary write when command retirement is already stable media,
  /// one forced-unit-access write where the device has the command and one
  /// is needed, and a write followed by a flush otherwise.
  public func transferDurable(_ block: UInt64, physical: UInt64, count: Int) -> Int? {
    if writesStableAtCompletion {
      return transfer(block, physical: physical, count: count, read: false)
    }
    guard channel.pointee.limits.fua else {
      guard let done = transfer(block, physical: physical, count: count, read: false), flush()
      else { return nil }
      return done
    }
    guard count == 4096, block < blocks else { return nil }
    let command = BlockCommand(
      op: .fua, lba: first + block * ratio, blocks: ratio,
      qos: channel.pointee.link.issuer() ?? qos, queue: queue)
    return channel.pointee.run(command, data: physical, bytes: count) == .ok ? count : nil
  }

  /// One discard of whole sectors inside the partition. Nothing is granted
  /// to the driver. A device without the command is not asked.
  public func discard(_ block: UInt64, count: UInt64) -> Bool {
    guard count != 0, block < blocks, count <= blocks - block, channel.pointee.limits.discard,
      !channel.pointee.removed
    else { return false }
    let command = BlockCommand(
      op: .discard, lba: first + block * ratio, blocks: count * ratio,
      qos: channel.pointee.link.issuer() ?? qos, queue: queue)
    return channel.pointee.run(command) == .ok
  }

  public func erase(_ bytes: UnsafeMutableRawBufferPointer) {
    // Invariant: the loop's indexes are exactly the buffer's own, so every
    // write is inside it.
    for index in 0..<bytes.count { unsafe bytes[index] = 0 }
  }
}

/// TRFS media for a volume stored in the clear, such as the measured system
/// volume, whose every sector is authenticated by its reference. The driver
/// is still given only the one pinned staging sector, never client memory.
public struct TrfsPlainBlockMedia<IO: TrfsRetiredBlockIO>: TrfsMedia {
  private let io: IO, stage: SectorPin
  public var blocks: UInt64 { io.blocks }

  public init?(io: IO, staging: SectorPin) {
    guard unsafe staging.bytes.count == 4096 else { return nil }
    self.io = io
    self.stage = staging
  }

  private func apart(_ bytes: UnsafeRawBufferPointer) -> Bool {
    // Invariant: both addresses are only ever compared, never followed, so
    // no memory of either buffer is accessed here.
    guard bytes.count == 4096, let a = bytes.baseAddress,
      let b = unsafe stage.bytes.baseAddress
    else { return false }
    let x = UInt(bitPattern: a), y = UInt(bitPattern: b)
    return (x > y ? x - y : y - x) >= 4096
  }

  public func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, unsafe apart(.init(dst)) else { return false }
    guard io.transfer(block, physical: stage.physical, count: 4096, read: true) == 4096
    else { return false }
    // Invariant: both spans are exactly 4,096 bytes and `apart` proved them
    // disjoint; the stage is pinned for the media's whole life.
    unsafe dst.copyMemory(from: .init(stage.bytes))
    return true
  }

  public func write(_ block: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, unsafe apart(bytes) else { return false }
    // Invariant: both spans are exactly 4,096 bytes and `apart` proved them
    // disjoint; the stage is pinned for the media's whole life.
    unsafe stage.bytes.copyMemory(from: bytes)
    return io.transfer(block, physical: stage.physical, count: 4096, read: false) == 4096
  }

  public func flush() -> Bool { io.flush() }

  public func writeDurable(_ block: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, unsafe apart(bytes) else { return false }
    // Invariant: both spans are exactly 4,096 bytes and `apart` proved them
    // disjoint; the stage is pinned for the media's whole life.
    unsafe stage.bytes.copyMemory(from: bytes)
    return io.transferDurable(block, physical: stage.physical, count: 4096) == 4096
  }
  @discardableResult public func discard(_ first: UInt64, count: UInt64) -> Bool {
    io.discard(first, count: count)
  }
}
