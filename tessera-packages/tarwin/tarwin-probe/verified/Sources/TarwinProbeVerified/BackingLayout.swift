/// One checked boot-memory layout for the fixed tables of a verified-probe
/// backing store.
///
/// A probe attachment can hold two executable-protection ranges (its helper
/// vector and text) and up to 64 pinned maps. A kernel that sizes those tables
/// by hand can therefore compile a composition which cannot represent the
/// probe population its object space admits, or can place the backing-store
/// object inside memory later treated as exclusive table storage. This layout
/// makes the capacity relation exact: `probeSlots` resident probes require
/// `2 * probeSlots` range slots and `64 * probeSlots` pin slots. It computes
/// both typed regions in one pinned extent and proves the store object's
/// location disjoint before initialization. The layout owns no memory; the
/// caller pins the extent and object location for the kernel's life.
@safe
public struct ProbeVerifiedBackingStorageLayout<Ports: ProbeVerifiedBackingPorts>: Sendable {
  public let probeSlots: Int
  public let rangeCapacity: Int
  public let pinCapacity: Int
  public let totalBytes: Int
  public let rangesOffset: Int
  public let pinsOffset: Int

  private static func aligned(_ value: UInt64, to alignment: UInt64) -> UInt64? {
    guard alignment != 0, alignment & (alignment - 1) == 0,
      value <= UInt64.max - (alignment - 1)
    else { return nil }
    return (value + alignment - 1) & ~(alignment - 1)
  }

  private static func section<Element>(
    at offset: inout UInt64, count: Int, of type: Element.Type
  ) -> (offset: UInt64, bytes: UInt64)? {
    guard count > 0 else { return nil }
    let stride = UInt64(MemoryLayout<Element>.stride)
    let alignment = UInt64(MemoryLayout<Element>.alignment)
    guard let start = aligned(offset, to: alignment) else { return nil }
    let (bytes, overflow) = UInt64(count).multipliedReportingOverflow(by: stride)
    guard !overflow, start <= UInt64.max - bytes else { return nil }
    offset = start + bytes
    return (start, bytes)
  }

  /// Compute exact backing-table capacity for `probeSlots` simultaneous
  /// Probe objects, or nil when the population or machine-memory arithmetic
  /// cannot be represented. The total is page-rounded so the extent can come
  /// directly from boot page allocation.
  public init?(probeSlots: Int) {
    guard probeSlots > 0, probeSlots <= Int.max / 64 else { return nil }
    let rangeCapacity = probeSlots * 2
    let pinCapacity = probeSlots * 64
    var at: UInt64 = 0
    guard let ranges = Self.section(at: &at, count: rangeCapacity, of: ProbeVerifiedRangeSlot.self),
      let pins = Self.section(at: &at, count: pinCapacity, of: ProbeVerifiedPinSlot.self),
      let total = Self.aligned(at, to: 4096), total <= UInt64(Int.max),
      ranges.offset <= UInt64(Int.max), pins.offset <= UInt64(Int.max)
    else { return nil }

    self.probeSlots = probeSlots
    self.rangeCapacity = rangeCapacity
    self.pinCapacity = pinCapacity
    self.totalBytes = Int(total)
    self.rangesOffset = Int(ranges.offset)
    self.pinsOffset = Int(pins.offset)
  }

  /// Whether `storage` is naturally aligned for the table sections and at
  /// least as large as this layout. Larger alignment, including ordinary boot
  /// page alignment, also satisfies the rule.
  public func valid(storage: UnsafeMutableRawBufferPointer) -> Bool {
    guard let base = storage.baseAddress else { return false }
    let alignment = max(
      MemoryLayout<ProbeVerifiedRangeSlot>.alignment,
      MemoryLayout<ProbeVerifiedPinSlot>.alignment)
    return UInt(bitPattern: base) % UInt(alignment) == 0 && storage.count >= totalBytes
  }

  private func typed<Element>(
    _ type: Element.Type, storage: UnsafeMutableRawBufferPointer, offset: Int, count: Int
  ) -> UnsafeMutableBufferPointer<Element>? {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    let address = unsafe base.advanced(by: offset)
    guard UInt(bitPattern: address) % UInt(MemoryLayout<Element>.alignment) == 0
    else { return nil }
    let start = unsafe address.assumingMemoryBound(to: Element.self)
    return unsafe UnsafeMutableBufferPointer(start: start, count: count)
  }

  /// The uninitialized executable-range table, exactly two entries for every
  /// simultaneous Probe object: one helper-vector page and one text span.
  public func ranges(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableBufferPointer<ProbeVerifiedRangeSlot>?
  {
    unsafe typed(
      ProbeVerifiedRangeSlot.self, storage: storage, offset: rangesOffset,
      count: rangeCapacity)
  }

  /// The uninitialized map-pin table, exactly 64 entries for every
  /// simultaneous Probe object.
  public func pins(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableBufferPointer<ProbeVerifiedPinSlot>?
  {
    unsafe typed(
      ProbeVerifiedPinSlot.self, storage: storage, offset: pinsOffset,
      count: pinCapacity)
  }

  private static func rangesDisjoint(
    _ first: UInt, _ firstBytes: Int, _ second: UInt, _ secondBytes: Int
  ) -> Bool {
    guard firstBytes > 0, secondBytes > 0,
      first <= UInt.max - UInt(firstBytes), second <= UInt.max - UInt(secondBytes)
    else { return false }
    return first + UInt(firstBytes) <= second || second + UInt(secondBytes) <= first
  }

  private func backingLocationValid(
    storage: UnsafeMutableRawBufferPointer,
    backingStore: UnsafeMutablePointer<ProbeVerifiedBackingStore<Ports>>
  ) -> Bool {
    guard let base = storage.baseAddress else { return false }
    let storageStart = UInt(bitPattern: base)
    let backingStart = UInt(bitPattern: backingStore)
    guard backingStart % UInt(MemoryLayout<ProbeVerifiedBackingStore<Ports>>.alignment) == 0
    else { return false }
    return Self.rangesDisjoint(
      storageStart, storage.count, backingStart,
      MemoryLayout<ProbeVerifiedBackingStore<Ports>>.size)
  }

  /// Initialize one backing store over this layout's tables. `backingStore`
  /// must be aligned, disjoint from every backing byte, uninitialized object
  /// storage pinned for the kernel's life. False initializes nothing. On
  /// success the returned pointer is the initialized noncopyable store;
  /// ownership of both memory extents remains with the boot composition.
  // Invariant: The caller's pin and initialization promises, taken once.
  @_semantics("tarwin.context.any")
  public func install(
    storage: UnsafeMutableRawBufferPointer,
    backingStoreAt backingStore: UnsafeMutablePointer<ProbeVerifiedBackingStore<Ports>>,
    ports: Ports
  ) -> UnsafeMutablePointer<ProbeVerifiedBackingStore<Ports>>? {
    guard unsafe backingLocationValid(storage: storage, backingStore: backingStore),
      let ranges = unsafe ranges(in: storage),
      let pins = unsafe pins(in: storage),
      let store = unsafe ProbeVerifiedBackingStore(
        ports: ports, rangeStorage: ranges, pinStorage: pins)
    else { return nil }
    unsafe backingStore.initialize(to: store)
    return unsafe backingStore
  }
}
