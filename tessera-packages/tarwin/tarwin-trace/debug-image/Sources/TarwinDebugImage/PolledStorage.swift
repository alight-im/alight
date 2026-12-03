import Synchronization

// §28.4 rule 3: "Debug images include a polled storage writer for the boot
// device that writes full kernel memory dumps to a dump partition."
//
// The storage drivers of a running system are user processes (section 19).
// A panicked kernel cannot ask them for anything, so a debug image carries
// its own writers for the boot device's controller: they take the controller
// over, run it with interrupts unused and one command at a time, and wait for
// each completion by reading the completion memory. Nothing here allocates,
// takes a lock, sleeps or waits without a bound.

/// What the composition supplies for the boot device's controller: its
/// registers and a calibrated delay. An address is whatever the composition
/// resolved at boot (a mapped register, a port); the writers only add
/// offsets to the bases they were given.
public protocol PolledDeviceAccess {
  /// Read `width` (1, 2 or 4) bytes at `address`, little-endian.
  func load(_ address: UInt64, width: UInt8) -> UInt32
  func store(_ address: UInt64, width: UInt8, _ value: UInt32)
  func stall(microseconds: UInt64)
}

/// Memory the debug image reserves at boot for the dump writer: the queues
/// and the buffer every block is copied through. The controller reaches it
/// at `bus`; the composition maps exactly this area for the boot device when
/// it sets the device's address translation up, so a dump needs no change to
/// translation at panic time and the controller is never given the address
/// of anything else.
public struct PolledWorkArea: @unchecked Sendable {
  public static let pageBytes: UInt64 = 4096

  public let base: UnsafeMutableRawPointer
  public let bus: UInt64
  public let bytes: UInt64

  /// Nil unless both addresses are page-aligned and the area is whole pages
  /// that do not wrap the bus address space.
  public init?(base: UnsafeMutableRawPointer, bus: UInt64, bytes: UInt64) {
    let mask = PolledWorkArea.pageBytes - 1
    guard bytes != 0, bytes & mask == 0, bus & mask == 0,
      UInt64(UInt(bitPattern: base)) & mask == 0, bus <= UInt64.max - bytes,
      bytes <= UInt64(Int.max)
    else { return nil }
    self.base = base
    self.bus = bus
    self.bytes = bytes
  }

  public var pages: UInt64 { bytes / PolledWorkArea.pageBytes }

  func pointer(page: UInt64) -> UnsafeMutableRawPointer {
    base + Int(page * PolledWorkArea.pageBytes)
  }

  func busAddress(page: UInt64) -> UInt64 { bus + page * PolledWorkArea.pageBytes }

  func zero(page: UInt64, count: UInt64) {
    pointer(page: page).initializeMemory(
      as: UInt8.self, repeating: 0, count: Int(count * PolledWorkArea.pageBytes))
  }
}

/// The blocks of the boot device the dump partition occupies.
public struct DumpPartition: Sendable {
  public let firstBlock: UInt64
  public let blockCount: UInt64

  public init(firstBlock: UInt64, blockCount: UInt64) {
    self.firstBlock = firstBlock
    self.blockCount = blockCount
  }

  /// Whether the partition is a nonempty range inside a device of `blocks`.
  func fits(deviceBlocks blocks: UInt64) -> Bool {
    blockCount != 0 && firstBlock <= blocks && blockCount <= blocks - firstBlock
  }
}

/// Bounds on a controller this kernel does not trust to answer.
public struct PolledLimits: Sendable {
  /// Longest wait for one command.
  public var commandMicroseconds: UInt64
  /// Longest wait for the controller to change state when it states none.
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

/// The dump partition as the dump writer sees it: whole blocks written from
/// one transfer buffer, in the order asked, each call complete when it
/// returns.
public protocol PolledBlockDevice: ~Copyable {
  /// Bytes in a block: a power of two from 512 to 65,536.
  var blockBytes: UInt64 { get }
  /// Blocks in the dump partition.
  var blockCount: UInt64 { get }
  /// The buffer blocks are written from: a whole number of blocks.
  var transfer: UnsafeMutableRawBufferPointer { get }
  /// Write the first `blocks` blocks of `transfer` at `block` of the
  /// partition. False when the controller refused, failed or did not answer.
  mutating func write(block: UInt64, blocks: UInt64) -> Bool
  /// Make everything written durable.
  mutating func flush() -> Bool
}

/// Memory the controller writes while the kernel reads it: every read is a
/// load the compiler cannot fold into an earlier one.
@inline(__always)
func deviceWord32(_ base: UnsafeMutableRawPointer, _ offset: UInt64) -> UInt32 {
  UInt32(
    littleEndian: (base + Int(offset)).assumingMemoryBound(to: Atomic<UInt32>.self).pointee.load(
      ordering: .acquiring))
}

@inline(__always)
func deviceWord16(_ base: UnsafeMutableRawPointer, _ offset: UInt64) -> UInt16 {
  UInt16(
    littleEndian: (base + Int(offset)).assumingMemoryBound(to: Atomic<UInt16>.self).pointee.load(
      ordering: .acquiring))
}

@inline(__always)
func storeWord16(_ base: UnsafeMutableRawPointer, _ offset: UInt64, _ value: UInt16) {
  (base + Int(offset)).storeBytes(of: value.littleEndian, as: UInt16.self)
}

@inline(__always)
func storeWord32(_ base: UnsafeMutableRawPointer, _ offset: UInt64, _ value: UInt32) {
  (base + Int(offset)).storeBytes(of: value.littleEndian, as: UInt32.self)
}

@inline(__always)
func storeWord64(_ base: UnsafeMutableRawPointer, _ offset: UInt64, _ value: UInt64) {
  (base + Int(offset)).storeBytes(of: value.littleEndian, as: UInt64.self)
}

@inline(__always)
func loadWord32(_ base: UnsafeRawPointer, _ offset: UInt64) -> UInt32 {
  UInt32(littleEndian: (base + Int(offset)).loadUnaligned(as: UInt32.self))
}

@inline(__always)
func loadWord64(_ base: UnsafeRawPointer, _ offset: UInt64) -> UInt64 {
  UInt64(littleEndian: (base + Int(offset)).loadUnaligned(as: UInt64.self))
}

/// Whether `bytes` is a block size the dump format accepts.
func validBlockBytes(_ bytes: UInt64) -> Bool {
  bytes >= 512 && bytes <= 65_536 && bytes & (bytes - 1) == 0
}
