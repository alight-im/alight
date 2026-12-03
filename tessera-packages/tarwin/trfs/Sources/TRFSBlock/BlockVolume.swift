import TRFS
import TarwinBlock
import TarwinBlockWire

/// One partition of a block device as TRFS sees it: 4,096-byte sectors
/// numbered from the partition start, confined to the partition, on one
/// hardware queue. Each command is issued at the class of the thread it is
/// made on (section 20.2), which the link reports; `qos` is the class used
/// where the link reports none. The partition identity and extent
/// come from the trusted partition table, never from the volume's bytes.
///
/// Serialize every view of a channel together; the channel memory stays
/// pinned and initialized until the last view is gone.
public struct TrfsBlockIO<Link: TrfsBlockLink & ~Copyable>: TrfsRetiredBlockIO {
  private let channel: UnsafeMutablePointer<TrfsBlockChannel<Link>>
  private let first: UInt64, ratio: UInt64, durableWrites: Bool
  public let blocks: UInt64
  public let partition: TrfsPartitionIdentity
  public let qos: IoQos
  public let queue: UInt32

  /// `firstLBA`/`lbaCount` are in device logical blocks. A trailing fraction
  /// of a sector is not part of the volume. `durableWrites` is the device
  /// registration's statement that it has no volatile write cache, so a
  /// completed write is already stable; without it a device that cannot
  /// flush cannot carry a writable TRFS volume.
  public init?(
    channel: UnsafeMutablePointer<TrfsBlockChannel<Link>>, partition: TrfsPartitionIdentity,
    firstLBA: UInt64, lbaCount: UInt64, qos: IoQos, queue: UInt32, durableWrites: Bool = false
  ) {
    let limits = channel.pointee.limits
    guard limits.blockBytes <= 4096, queue < channel.pointee.scheduler.queueCount,
      firstLBA < limits.capacity, lbaCount <= limits.capacity - firstLBA
    else { return nil }
    let ratio = UInt64(4096 / limits.blockBytes)
    guard lbaCount / ratio >= 4 else { return nil }
    self.channel = channel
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

  public func flush() -> Bool {
    if channel.pointee.removed { return false }
    guard channel.pointee.limits.flush else { return durableWrites }
    let command = BlockCommand(
      op: .flush, lba: 0, blocks: 0, qos: channel.pointee.link.issuer() ?? qos, queue: queue)
    return channel.pointee.run(command) == .ok
  }

  /// One forced-unit-access write where the device has the command; a write
  /// and a flush where it does not.
  public func transferDurable(_ block: UInt64, physical: UInt64, count: Int) -> Int? {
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
    for index in 0..<bytes.count { bytes[index] = 0 }
  }
}

/// TRFS media for a volume stored in the clear, such as the measured system
/// volume, whose every sector is authenticated by its reference. The driver
/// is still given only the one pinned staging sector, never client memory.
public struct TrfsPlainBlockMedia<IO: TrfsRetiredBlockIO>: TrfsMedia {
  private let io: IO, stage: SectorPin
  public var blocks: UInt64 { io.blocks }

  public init?(io: IO, staging: SectorPin) {
    guard staging.bytes.count == 4096 else { return nil }
    self.io = io
    self.stage = staging
  }

  private func apart(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard bytes.count == 4096, let a = bytes.baseAddress, let b = stage.bytes.baseAddress
    else { return false }
    let x = UInt(bitPattern: a), y = UInt(bitPattern: b)
    return (x > y ? x - y : y - x) >= 4096
  }

  public func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, apart(.init(dst)) else { return false }
    guard io.transfer(block, physical: stage.physical, count: 4096, read: true) == 4096
    else { return false }
    dst.copyMemory(from: .init(stage.bytes))
    return true
  }

  public func write(_ block: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, apart(bytes) else { return false }
    stage.bytes.copyMemory(from: bytes)
    return io.transfer(block, physical: stage.physical, count: 4096, read: false) == 4096
  }

  public func flush() -> Bool { io.flush() }

  public func writeDurable(_ block: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, apart(bytes) else { return false }
    stage.bytes.copyMemory(from: bytes)
    return io.transferDurable(block, physical: stage.physical, count: 4096) == 4096
  }
  @discardableResult public func discard(_ first: UInt64, count: UInt64) -> Bool {
    io.discard(first, count: count)
  }
}
