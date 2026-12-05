import KCore
import TarwinHVNested

/// The architecture-specific atomic forms needed over one direct-mapped
/// physical-memory word. The nested walkers use these for table-entry access
/// and dirty bits, so the operations must be real read-modify-write atomics:
/// a concurrent hardware or software write to the word is never lost.
public protocol NestedDirectMapAtomicOperations {
  /// Atomically OR `bits` into the aligned word at `directMapAddress`.
  @unsafe func atomicOr64(directMapAddress: UInt, bits: UInt64)
  /// Atomically replace the aligned word at `directMapAddress` with
  /// `(old | setBits) & ~clearBits` as one read-modify-write operation.
  @unsafe func atomicUpdate64(directMapAddress: UInt, setBits: UInt64, clearBits: UInt64)
}

/// Direct-map atomics built from the kernel's platform-independent atomic
/// word primitives. `KernelAtomicUInt64` is exactly one raw 64-bit cell, so
/// borrowing it at an already validated aligned direct-map address performs
/// the architecture's atomic operation on that word rather than copying the
/// cell anywhere. The seq-cst forms match the strongest architectural
/// read-modify-write ordering; nested table access/dirty publication is rare
/// beside the walk itself and must not depend on a weaker host mapping.
public struct NestedKernelAtomicOperations: NestedDirectMapAtomicOperations {
  public init() {}

  // Invariant: by `NestedDirectMapMemory`'s contract the address is the
  // aligned direct-map address of one live, writable eight-byte word.
  @unsafe public func atomicOr64(directMapAddress: UInt, bits: UInt64) {
    guard let word = unsafe UnsafeMutablePointer<KernelAtomicUInt64>(bitPattern: directMapAddress)
    else { return }
    _ = unsafe word.pointee.bitwiseOrSeqCst(bits)
  }

  /// Compare-and-exchange loop implementing the composite set/clear update
  /// as one atomic publication. A lost race retries from the word the winner
  /// published, so no concurrent bit update is discarded.
  // Invariant: same validated live aligned-word invariant as `atomicOr64`.
  @unsafe public func atomicUpdate64(directMapAddress: UInt, setBits: UInt64, clearBits: UInt64) {
    guard let word = unsafe UnsafeMutablePointer<KernelAtomicUInt64>(bitPattern: directMapAddress)
    else { return }
    var expected = unsafe word.pointee.loadSeqCst()
    while true {
      let desired = (expected | setBits) & ~clearBits
      let exchanged = unsafe word.pointee.compareExchangeSeqCst(
        expected: expected, desired: desired)
      if exchanged.exchanged { return }
      expected = exchanged.original
    }
  }
}

/// Host-physical memory for the architecture-neutral nested engine, backed
/// by the kernel direct map. `NestedStageTwoSpace` supplies the outer
/// machine's physical addresses; this value is the small second half of that
/// composition which turns those addresses into exact word and byte accesses.
///
/// The direct-map window is a mapping contract, not ownership of memory. The
/// creator vouches that `directMapBase + (p - physicalBase)` is the readable
/// and writable address of every physical address `p` in
/// `physicalBase ..< physicalEnd` for as long as this value may be used, and
/// that every frame a nested translation can name is pinned for that period.
/// Requests outside the window fail closed as missing memory rather than
/// forming an unmapped pointer.
public struct NestedDirectMapMemory<Atomics: NestedDirectMapAtomicOperations>:
  NestedPhysicalMemory, NestedByteMemory
{
  public var atomics: Atomics
  private let directMapBase: UInt
  private let physicalBase: UInt64
  private let physicalEnd: UInt64

  /// Create a window over one contiguous direct-mapped physical range. The
  /// ends are page-aligned because the architectures' stage-two builders pin
  /// and publish memory in whole pages. Nil is a malformed mapping contract;
  /// no partial or wrapping window exists.
  // Invariant: the caller of this `@unsafe` initializer passes the kernel's
  // direct map exactly as the type documentation states, and keeps both that
  // mapping and every translated frame alive while the memory is used.
  @unsafe public init?(
    directMapBase: UInt, physicalBase: UInt64, physicalEnd: UInt64, atomics: Atomics
  ) {
    guard physicalBase < physicalEnd,
      physicalBase & 4095 == 0, physicalEnd & 4095 == 0,
      UInt64(directMapBase) & 4095 == 0,
      physicalEnd - physicalBase <= UInt64(UInt.max - directMapBase)
    else { return nil }
    self.directMapBase = directMapBase
    self.physicalBase = physicalBase
    self.physicalEnd = physicalEnd
    self.atomics = atomics
  }

  /// The checked direct-map address of a byte range wholly inside the
  /// physical window. Arithmetic here cannot wrap because initialization
  /// proved that the window length fits after `directMapBase` in `UInt`.
  private func directMapAddress(_ hostAddress: UInt64, width: Int) -> UInt? {
    guard width > 0, hostAddress >= physicalBase, hostAddress <= physicalEnd else { return nil }
    guard UInt64(width) <= physicalEnd - hostAddress else { return nil }
    return directMapBase + UInt(hostAddress - physicalBase)
  }

  private func alignedWord(_ hostAddress: UInt64) -> UnsafeMutablePointer<UInt64>? {
    guard hostAddress & 7 == 0, let address = directMapAddress(hostAddress, width: 8),
      let pointer = unsafe UnsafeMutablePointer<UInt64>(bitPattern: address)
    else { return nil }
    return unsafe pointer
  }

  /// One naturally aligned word load. Every Tarwin target performs this as a
  /// single little-endian memory access, which is the atomicity the page-table
  /// walker contract requires for a published entry.
  // Invariant: `alignedWord` answers only inside the direct map the creator
  // keeps mapped, at an address whose alignment follows the page-aligned
  // mapping bases and the checked naturally aligned physical address.
  public func load64(_ hostAddress: UInt64) -> UInt64? {
    guard let word = unsafe alignedWord(hostAddress) else { return nil }
    return unsafe word.pointee
  }

  /// One naturally aligned word store. A false answer means the address is
  /// outside the mapping contract or misaligned; nothing was written.
  // Invariant: same direct-map lifetime and alignment invariant as `load64`.
  public func store64(_ hostAddress: UInt64, _ value: UInt64) -> Bool {
    guard let word = unsafe alignedWord(hostAddress) else { return false }
    unsafe word.pointee = value
    return true
  }

  /// Atomically set table-entry bits in the direct-mapped word. The address
  /// is validated here; the architecture operation itself is total over a
  /// valid mapped word and therefore the result is exactly whether the memory
  /// was in the window.
  public func atomicOr64(_ hostAddress: UInt64, _ bits: UInt64) -> Bool {
    guard hostAddress & 7 == 0, let address = directMapAddress(hostAddress, width: 8)
    else { return false }
    unsafe atomics.atomicOr64(directMapAddress: address, bits: bits)
    return true
  }

  /// Atomically combine set and clear masks in one update, used where a
  /// walker must publish or clear disjoint table-entry fields without losing
  /// a concurrent access/dirty-bit update.
  public func atomicUpdate64(
    _ hostAddress: UInt64, setBits: UInt64, clearBits: UInt64
  ) -> Bool {
    guard hostAddress & 7 == 0, let address = directMapAddress(hostAddress, width: 8)
    else { return false }
    unsafe atomics.atomicUpdate64(
      directMapAddress: address, setBits: setBits, clearBits: clearBits)
    return true
  }

  /// Load a little-endian byte string of one through eight bytes. Byte
  /// accesses may be unaligned; the all-or-nothing page-spanning behavior is
  /// supplied by `NestedTranslatedMemoryBus` before this memory is called.
  // Invariant: the byte range was proven inside the direct map the creator
  // keeps mapped before any byte is read.
  public func loadBytes(_ hostAddress: UInt64, width: Int) -> UInt64? {
    guard width >= 1, width <= 8, let address = directMapAddress(hostAddress, width: width),
      let bytes = unsafe UnsafePointer<UInt8>(bitPattern: address)
    else { return nil }
    var value = UInt64(0)
    for index in 0..<width {
      value |= UInt64(unsafe bytes[index]) << UInt64(index * 8)
    }
    return value
  }

  /// Store the low `width` bytes of `value` in little-endian order. A false
  /// answer means the whole access was outside the mapping contract; no byte
  /// of a false access is written.
  // Invariant: the whole byte range was proven inside the direct map before
  // the first byte is written.
  public func storeBytes(_ hostAddress: UInt64, width: Int, value: UInt64) -> Bool {
    guard width >= 1, width <= 8, let address = directMapAddress(hostAddress, width: width),
      let bytes = unsafe UnsafeMutablePointer<UInt8>(bitPattern: address)
    else { return false }
    for index in 0..<width {
      unsafe bytes[index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
    return true
  }
}
