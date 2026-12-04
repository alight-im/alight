import Synchronization

// The fixed-memory, polled USB mass-storage writer used by a debug kernel
// after the user-space storage stack is gone. This target has no driver-kit
// dependency: the composition supplies register access, delay and the memory
// translation of one work area it reserved and mapped for the boot controller
// at boot. Nothing here allocates, takes a lock, sleeps or waits without a
// bound.

/// Register access and calibrated delay of the controller's composition.
/// Addresses are whatever the composition resolved for the mapped register
/// block; the writer only adds xHCI offsets to the base it is given.
public protocol PolledUSBStorageRegisters {
  func load32(_ address: UInt64) -> UInt32
  func store32(_ address: UInt64, _ value: UInt32)
  func stall(microseconds: UInt64)
}

/// Device memory of the writer's one work area. All control structures are
/// read and written through these operations so a test or a composition with
/// a translation shim sees exactly the bytes the controller will see.
public protocol PolledUSBStorageMemory {
  func load8(_ bus: UInt64) -> UInt8
  func load32(_ bus: UInt64) -> UInt32
  func load64(_ bus: UInt64) -> UInt64
  func store8(_ bus: UInt64, _ value: UInt8)
  func store32(_ bus: UInt64, _ value: UInt32)
  func store64(_ bus: UInt64, _ value: UInt64)
  func zero(_ bus: UInt64, count: Int)
  /// Make bytes the caller wrote at `cpu` visible to the device at `bus`.
  /// In the normal directly mapped work area this is a no-op; a model or a
  /// composition with a shadow copy uses it as the publication point.
  func publish(_ bus: UInt64, cpu: UnsafeRawBufferPointer)
}

/// Memory the debug image reserves at boot for the USB writer. The controller
/// reaches it at `bus`; the CPU reaches the same bytes at `base`. The writer
/// never gives the controller an address outside this area.
public struct PolledUSBStorageWorkArea: @unchecked Sendable {
  public static let pageBytes: UInt64 = 4096

  public let base: UnsafeMutableRawPointer
  public let bus: UInt64
  public let bytes: UInt64

  /// Nil unless both ends are page-aligned whole pages that do not wrap the
  /// device address space.
  public init?(base: UnsafeMutableRawPointer, bus: UInt64, bytes: UInt64) {
    let mask = PolledUSBStorageWorkArea.pageBytes - 1
    guard bytes != 0, bytes & mask == 0, bus & mask == 0,
      UInt64(UInt(bitPattern: base)) & mask == 0, bus <= UInt64.max - bytes,
      bytes <= UInt64(Int.max)
    else { return nil }
    self.base = base
    self.bus = bus
    self.bytes = bytes
  }

  public var pages: UInt64 { bytes / PolledUSBStorageWorkArea.pageBytes }
}

/// The direct-memory implementation a kernel composition uses when `base` and
/// `bus` name the same physical pages. Out-of-area accesses are ignored or
/// read as zero rather than escaping the reserved memory; the writer never
/// intentionally makes one.
public struct PolledUSBStorageDirectMemory: PolledUSBStorageMemory, Sendable {
  public let area: PolledUSBStorageWorkArea

  public init(area: PolledUSBStorageWorkArea) { self.area = area }

  @inline(__always)
  private func pointer(_ bus: UInt64, _ count: Int) -> UnsafeMutableRawPointer? {
    guard bus >= area.bus, count >= 0 else { return nil }
    let offset = bus - area.bus
    guard offset <= area.bytes, UInt64(count) <= area.bytes - offset else { return nil }
    return area.base + Int(offset)
  }

  public func load8(_ bus: UInt64) -> UInt8 {
    guard let pointer = pointer(bus, 1) else { return 0 }
    return pointer.loadUnaligned(as: UInt8.self)
  }

  public func load32(_ bus: UInt64) -> UInt32 {
    guard let pointer = pointer(bus, 4) else { return 0 }
    if UInt(bitPattern: pointer) & 3 == 0 {
      return UInt32(
        littleEndian: pointer.assumingMemoryBound(to: Atomic<UInt32>.self).pointee.load(
          ordering: .acquiring))
    }
    return UInt32(littleEndian: pointer.loadUnaligned(as: UInt32.self))
  }

  public func load64(_ bus: UInt64) -> UInt64 {
    guard let pointer = pointer(bus, 8) else { return 0 }
    if UInt(bitPattern: pointer) & 7 == 0 {
      return UInt64(
        littleEndian: pointer.assumingMemoryBound(to: Atomic<UInt64>.self).pointee.load(
          ordering: .acquiring))
    }
    return UInt64(littleEndian: pointer.loadUnaligned(as: UInt64.self))
  }

  public func store8(_ bus: UInt64, _ value: UInt8) {
    guard let pointer = pointer(bus, 1) else { return }
    pointer.storeBytes(of: value, as: UInt8.self)
  }

  public func store32(_ bus: UInt64, _ value: UInt32) {
    guard let pointer = pointer(bus, 4) else { return }
    pointer.storeBytes(of: value.littleEndian, as: UInt32.self)
  }

  public func store64(_ bus: UInt64, _ value: UInt64) {
    guard let pointer = pointer(bus, 8) else { return }
    pointer.storeBytes(of: value.littleEndian, as: UInt64.self)
  }

  public func zero(_ bus: UInt64, count: Int) {
    guard let pointer = pointer(bus, count) else { return }
    pointer.initializeMemory(as: UInt8.self, repeating: 0, count: count)
  }

  public func publish(_ bus: UInt64, cpu: UnsafeRawBufferPointer) {
    // The CPU bytes are the device bytes in this memory implementation. The
    // range check is still made so a malformed composition cannot silently
    // publish memory outside the reserved area.
    _ = pointer(bus, cpu.count)
  }
}

/// The blocks of the boot device the dump partition occupies.
public struct PolledUSBStoragePartition: Sendable {
  public let firstBlock: UInt64
  public let blockCount: UInt64

  public init(firstBlock: UInt64, blockCount: UInt64) {
    self.firstBlock = firstBlock
    self.blockCount = blockCount
  }

  func fits(deviceBlocks blocks: UInt64) -> Bool {
    blockCount != 0 && firstBlock <= blocks && blockCount <= blocks - firstBlock
  }
}

/// Bounds on a controller and a device this kernel does not trust to answer.
public struct PolledUSBStorageLimits: Sendable {
  /// Longest wait for one xHCI command, USB transfer or mass-storage phase.
  public var commandMicroseconds: UInt64
  /// Longest wait for controller or port state changes.
  public var resetMicroseconds: UInt64
  /// Completion reads made back to back before the first delay.
  public var spins: UInt64
  /// Delay between completion reads after that.
  public var pollMicroseconds: UInt64

  public init(
    commandMicroseconds: UInt64 = 30_000_000, resetMicroseconds: UInt64 = 5_000_000,
    spins: UInt64 = 256, pollMicroseconds: UInt64 = 20
  ) {
    self.commandMicroseconds = commandMicroseconds
    self.resetMicroseconds = resetMicroseconds
    self.spins = spins
    self.pollMicroseconds = pollMicroseconds == 0 ? 1 : pollMicroseconds
  }
}
