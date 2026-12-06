import TarwinProbe
import TarwinProbeEntries

/// One checked boot-memory layout for native probe dispatcher state.
///
/// `ProbeDispatcher` needs pointer-sized helper-frame and running-image
/// slots for exactly the CPUs of the kernel policy. Hand-sizing that storage
/// beside the probe object space can compile while truncating the per-CPU
/// tables, misaligning them, or placing the dispatcher object inside bytes the
/// dispatcher later treats as exclusive dispatcher state. This layout computes
/// the complete backing extent in one place and proves the dispatcher object's
/// location disjoint before initialization. It owns no memory; the caller
/// pins the extent and object location for the kernel's life.
@safe
public struct ProbeDispatcherStorageLayout: Sendable {
  /// The number of CPUs whose simultaneous probe hits this layout supports.
  public let cpus: UInt64
  /// Exact bytes the dispatcher initializes. They are pointer-aligned slots,
  /// not necessarily a whole number of pages.
  public let backingBytes: Int
  /// Page-rounded bytes the boot composition must pin for the backing extent.
  /// Bytes after `backingBytes` are padding owned by this layout, not storage
  /// for unrelated objects.
  public let totalBytes: Int

  private static func aligned(_ value: UInt64, to alignment: UInt64) -> UInt64? {
    guard alignment != 0, alignment & (alignment - 1) == 0,
      value <= UInt64.max - (alignment - 1)
    else { return nil }
    return (value + alignment - 1) & ~(alignment - 1)
  }

  private static func rangesDisjoint(
    _ first: UInt, _ firstBytes: Int, _ second: UInt, _ secondBytes: Int
  ) -> Bool {
    guard firstBytes > 0, secondBytes > 0,
      first <= UInt.max - UInt(firstBytes), second <= UInt.max - UInt(secondBytes)
    else { return false }
    return first + UInt(firstBytes) <= second || second + UInt(secondBytes) <= first
  }

  /// Compute the fixed dispatcher backing for `cpus`, or nil when the CPU
  /// population or machine-memory arithmetic cannot be represented. The CPU
  /// count is part of the composition contract: a smaller dispatcher cannot
  /// enter hits on every processor for which the probe policy requires an
  /// instruction meter.
  public init?(cpus: UInt64) {
    guard let backing = ProbeDispatcher.storageBytes(cpus: cpus),
      backing <= UInt64(Int.max),
      let total = Self.aligned(backing, to: 4096), total <= UInt64(Int.max)
    else { return nil }
    self.cpus = cpus
    self.backingBytes = Int(backing)
    self.totalBytes = Int(total)
  }

  /// Whether `storage` is naturally aligned for the dispatcher's pointer
  /// slots and at least as large as this layout's page-rounded extent. Boot
  /// page alignment satisfies this rule, as does any larger alignment.
  public func valid(storage: UnsafeMutableRawBufferPointer) -> Bool {
    guard let base = storage.baseAddress else { return false }
    // Dispatcher slots are pointer-sized; `UInt` has the same alignment on
    // every Tarwin target without naming an unsafe pointer type here.
    let alignment = MemoryLayout<UInt>.alignment
    return UInt(bitPattern: base) % UInt(alignment) == 0 && storage.count >= totalBytes
  }

  /// The exact dispatcher backing bytes at offset zero. The
  /// padding through `totalBytes` remains part of the pinned extent but is
  /// not dispatcher state.
  public func backing(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    return unsafe UnsafeMutableRawBufferPointer(start: base, count: backingBytes)
  }

  /// The page-padding bytes after the dispatcher tables through the end of
  /// this layout. They are uninitialized padding owned by the boot extent:
  /// install refuses to place the dispatcher object there, and compositions
  /// must not reuse them for unrelated state because future dispatcher
  /// storage growth within the same page-rounded contract may consume them.
  public func padding(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    return unsafe UnsafeMutableRawBufferPointer(
      start: base.advanced(by: backingBytes), count: totalBytes - backingBytes)
  }

  private func dispatcherLocationValid(
    storage: UnsafeMutableRawBufferPointer,
    dispatcher: UnsafeMutablePointer<ProbeDispatcher>
  ) -> Bool {
    guard let base = storage.baseAddress else { return false }
    let storageStart = UInt(bitPattern: base)
    let dispatcherStart = UInt(bitPattern: dispatcher)
    guard dispatcherStart % UInt(MemoryLayout<ProbeDispatcher>.alignment) == 0
    else { return false }
    return Self.rangesDisjoint(
      storageStart, totalBytes, dispatcherStart,
      MemoryLayout<ProbeDispatcher>.size)
  }

  /// Initialize one dispatcher over this layout's backing storage.
  /// `dispatcher` must be aligned, disjoint from every backing byte and pinned
  /// uninitialized object storage. False initializes nothing. On success the
  /// returned pointer is initialized and owns neither allocation; both memory
  /// extents remain caller-pinned exactly as they must for the kernel's life.
  // Invariant: The caller's pin and initialization promises, taken once.
  @_semantics("tarwin.context.any")
  public func install(
    storage: UnsafeMutableRawBufferPointer,
    dispatcherAt dispatcherStorage: UnsafeMutablePointer<ProbeDispatcher>,
    shadowStack: Bool = false
  ) -> UnsafeMutablePointer<ProbeDispatcher>? {
    guard unsafe valid(storage: storage),
      unsafe dispatcherLocationValid(storage: storage, dispatcher: dispatcherStorage),
      let backing = unsafe backing(in: storage),
      let dispatcher = unsafe ProbeDispatcher(
        storage: backing, cpus: cpus, shadowStack: shadowStack)
    else { return nil }
    unsafe dispatcherStorage.initialize(to: dispatcher)
    return unsafe dispatcherStorage
  }
}
