import TarwinCallKernel
import TarwinObject
import TarwinProbe
import TarwinProbeEntries

/// One checked boot-memory layout for the probe hook directory and probe
/// object space.
///
/// Kernel composition used to require seven independently hand-sized slabs.
/// Those slabs have hidden ordering facts: every image slot is page aligned,
/// map cells are eight-byte aligned, every typed slab has exactly the probe or
/// owner count, and all memory is pinned uninitialized storage. This layout
/// computes those regions in one contiguous boot extent so composition code
/// cannot make one slab too short, misalign the helper-vector image slots, or
/// disagree with itself about the fixed owner count. The layout does not own
/// memory; the caller pins the extent and the two object locations for the
/// kernel's life.
@safe
public struct ProbeKernelStorageLayout: Sendable {
  public let probeSlots: Int
  public let hookPointCapacity: Int
  public let imageSlotBytes: Int
  public let totalBytes: Int

  public let recordsOffset: Int
  public let headersOffset: Int
  public let loadedOffset: Int
  public let bindingsOffset: Int
  public let locksOffset: Int
  public let cellsOffset: Int
  public let imagesOffset: Int
  public let hookPointsOffset: Int

  private static func aligned(_ value: UInt64, to alignment: UInt64) -> UInt64? {
    guard alignment != 0, alignment & (alignment - 1) == 0,
      value <= UInt64.max - (alignment - 1)
    else { return nil }
    return (value + alignment - 1) & ~(alignment - 1)
  }

  private static func section<Element: ~Copyable>(
    at offset: inout UInt64, count: Int, of type: Element.Type,
    minimumAlignment: UInt64 = 0
  ) -> (offset: UInt64, bytes: UInt64)? {
    guard count > 0 else { return nil }
    let stride = UInt64(MemoryLayout<Element>.stride)
    let alignment = max(UInt64(MemoryLayout<Element>.alignment), minimumAlignment)
    guard let start = aligned(offset, to: alignment) else { return nil }
    let (bytes, overflow) = UInt64(count).multipliedReportingOverflow(by: stride)
    guard !overflow, start <= UInt64.max - bytes else { return nil }
    offset = start + bytes
    return (start, bytes)
  }

  private static func rawSection(
    at offset: inout UInt64, bytes: UInt64, alignment: UInt64
  ) -> (offset: UInt64, bytes: UInt64)? {
    guard bytes != 0, let start = aligned(offset, to: alignment),
      start <= UInt64.max - bytes
    else { return nil }
    offset = start + bytes
    return (start, bytes)
  }

  /// Compute the layout, or nil when a capacity is zero, an image slot is not
  /// a page-multiple large enough for the canonical text offset, or the
  /// arithmetic cannot be represented in machine memory. `imageSlotBytes` is
  /// the bytes reserved for one resident image including its detached
  /// signature. The returned total is page-rounded so the extent can come
  /// directly from boot page allocation.
  public init?(probeSlots: Int, imageSlotBytes: Int, hookPointCapacity: Int) {
    guard probeSlots > 0, hookPointCapacity > 0, probeSlots <= Int.max / 64,
      imageSlotBytes > KernelProbeSpace.textOffset, imageSlotBytes % 4096 == 0
    else { return nil }
    let ownerCount = probeSlots * 64
    let (cellBytes, cellOverflow) = UInt64(ownerCount).multipliedReportingOverflow(
      by: UInt64(KernelProbeSpace.cellBytes))
    let (imageBytes, imageOverflow) = UInt64(probeSlots).multipliedReportingOverflow(
      by: UInt64(imageSlotBytes))
    guard !cellOverflow, !imageOverflow else { return nil }
    var at: UInt64 = 0
    guard let records = Self.section(at: &at, count: probeSlots, of: ProbeRecord.self),
      let headers = Self.section(at: &at, count: probeSlots, of: ObjectHeader.self),
      let loaded = Self.section(at: &at, count: probeSlots, of: ProbeLoadedImage.self),
      let bindings = Self.section(at: &at, count: ownerCount, of: ProbeMapBinding.self),
      let locks = Self.section(at: &at, count: ownerCount, of: ProbeMapLock.self),
      let cells = Self.rawSection(at: &at, bytes: cellBytes, alignment: 8),
      let images = Self.rawSection(at: &at, bytes: imageBytes, alignment: 4096),
      let hookBytes = ProbeHookDirectory.storageBytes(capacity: UInt64(hookPointCapacity)),
      let hooks = Self.rawSection(
        at: &at, bytes: hookBytes, alignment: UInt64(MemoryLayout<ProbeHookPoint>.alignment)),
      let total = Self.aligned(at, to: 4096), total <= UInt64(Int.max)
    else { return nil }

    self.probeSlots = probeSlots
    self.hookPointCapacity = hookPointCapacity
    self.imageSlotBytes = imageSlotBytes
    self.totalBytes = Int(total)
    self.recordsOffset = Int(records.offset)
    self.headersOffset = Int(headers.offset)
    self.loadedOffset = Int(loaded.offset)
    self.bindingsOffset = Int(bindings.offset)
    self.locksOffset = Int(locks.offset)
    self.cellsOffset = Int(cells.offset)
    self.imagesOffset = Int(images.offset)
    self.hookPointsOffset = Int(hooks.offset)
  }

  /// Whether `storage` is a page-aligned extent at least as large as this
  /// layout. The layout requires a page-aligned base because the image slots
  /// are offsets inside it and each must remain page aligned.
  public func valid(storage: UnsafeMutableRawBufferPointer) -> Bool {
    guard let base = storage.baseAddress else { return false }
    return UInt(bitPattern: base) % 4096 == 0 && storage.count >= totalBytes
  }

  private func typed<Element: ~Copyable>(
    _ type: Element.Type, storage: UnsafeMutableRawBufferPointer, offset: Int, count: Int
  ) -> UnsafeMutableBufferPointer<Element>? {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    let address = unsafe base.advanced(by: offset)
    guard UInt(bitPattern: address) % UInt(MemoryLayout<Element>.alignment) == 0
    else { return nil }
    let start = unsafe address.assumingMemoryBound(to: Element.self)
    return unsafe UnsafeMutableBufferPointer(start: start, count: count)
  }

  private func raw(
    storage: UnsafeMutableRawBufferPointer, offset: Int, bytes: Int, alignment: Int
  ) -> UnsafeMutableRawBufferPointer? {
    guard unsafe valid(storage: storage), let base = storage.baseAddress else { return nil }
    let address = unsafe base.advanced(by: offset)
    guard UInt(bitPattern: address) % UInt(alignment) == 0 else { return nil }
    return unsafe UnsafeMutableRawBufferPointer(start: address, count: bytes)
  }

  /// The uninitialized attachment-record slab, exactly `probeSlots` long.
  public func records(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableBufferPointer<ProbeRecord>?
  {
    unsafe typed(ProbeRecord.self, storage: storage, offset: recordsOffset, count: probeSlots)
  }

  /// The uninitialized Probe object-header slab, exactly `probeSlots` long.
  public func headers(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableBufferPointer<ObjectHeader>?
  {
    unsafe typed(ObjectHeader.self, storage: storage, offset: headersOffset, count: probeSlots)
  }

  /// The dispatcher-loaded-image slab, exactly `probeSlots` long.
  public func loaded(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableBufferPointer<ProbeLoadedImage>?
  {
    unsafe typed(ProbeLoadedImage.self, storage: storage, offset: loadedOffset, count: probeSlots)
  }

  /// The map-owner binding slab, exactly 64 entries per probe slot.
  public func bindings(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableBufferPointer<ProbeMapBinding>?
  {
    unsafe typed(ProbeMapBinding.self, storage: storage, offset: bindingsOffset, count: probeSlots * 64)
  }

  /// The map-owner lock slab, exactly 64 entries per probe slot.
  public func locks(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableBufferPointer<ProbeMapLock>?
  {
    unsafe typed(ProbeMapLock.self, storage: storage, offset: locksOffset, count: probeSlots * 64)
  }

  /// The eight-byte-aligned owner-cell bytes, 64 cells per probe slot.
  public func cells(in storage: UnsafeMutableRawBufferPointer) -> UnsafeMutableRawBufferPointer? {
    unsafe raw(
      storage: storage, offset: cellsOffset, bytes: probeSlots * 64 * KernelProbeSpace.cellBytes,
      alignment: 8)
  }

  /// The page-aligned image slab. It has exactly `probeSlots` runs of
  /// `imageSlotBytes`, satisfying `KernelProbeSpace.validImageStorage`.
  public func images(in storage: UnsafeMutableRawBufferPointer) -> UnsafeMutableRawBufferPointer? {
    unsafe raw(storage: storage, offset: imagesOffset, bytes: probeSlots * imageSlotBytes, alignment: 4096)
  }

  /// The correctly aligned storage backing exactly `hookPointCapacity`
  /// boot-registered hook points.
  public func hookPointStorage(in storage: UnsafeMutableRawBufferPointer)
    -> UnsafeMutableRawBufferPointer?
  {
    guard let bytes = ProbeHookDirectory.storageBytes(capacity: UInt64(hookPointCapacity)),
      bytes <= UInt64(Int.max)
    else { return nil }
    return unsafe raw(
      storage: storage, offset: hookPointsOffset, bytes: Int(bytes),
      alignment: MemoryLayout<ProbeHookPoint>.alignment)
  }

  private static func rangesDisjoint(
    _ first: UInt, _ firstBytes: Int, _ second: UInt, _ secondBytes: Int
  ) -> Bool {
    guard firstBytes > 0, secondBytes > 0,
      first <= UInt.max - UInt(firstBytes), second <= UInt.max - UInt(secondBytes)
    else { return false }
    return first + UInt(firstBytes) <= second || second + UInt(secondBytes) <= first
  }

  /// Whether the two object locations are naturally aligned and disjoint
  /// from each other and every backing byte. Object locations may be static
  /// boot storage, but they may not alias the slabs they own.
  private func objectLocationsValid(
    storage: UnsafeMutableRawBufferPointer,
    hookDirectory: UnsafeMutablePointer<ProbeHookDirectory>,
    probeSpace: UnsafeMutablePointer<KernelProbeSpace>
  ) -> Bool {
    guard let base = storage.baseAddress else { return false }
    let storageStart = UInt(bitPattern: base)
    let hookStart = UInt(bitPattern: hookDirectory)
    let spaceStart = UInt(bitPattern: probeSpace)
    guard hookStart % UInt(MemoryLayout<ProbeHookDirectory>.alignment) == 0,
      spaceStart % UInt(MemoryLayout<KernelProbeSpace>.alignment) == 0
    else { return false }
    let hookBytes = MemoryLayout<ProbeHookDirectory>.size
    let spaceBytes = MemoryLayout<KernelProbeSpace>.size
    return Self.rangesDisjoint(storageStart, storage.count, hookStart, hookBytes)
      && Self.rangesDisjoint(storageStart, storage.count, spaceStart, spaceBytes)
      && Self.rangesDisjoint(hookStart, hookBytes, spaceStart, spaceBytes)
  }

  /// Initialize the hook directory and probe space in caller-pinned object
  /// locations over one layout extent. `hookDirectory` and `probeSpace` must
  /// be aligned, mutually disjoint uninitialized storage outside `storage`,
  /// and remain pinned for the kernel's life. All backing memory is
  /// uninitialized and becomes the space's exclusive fixed storage. False
  /// initializes neither object location.
  // Invariant: The caller's pin and initialization promises, taken once.
  @_semantics("tarwin.context.any")
  public func install(
    storage: UnsafeMutableRawBufferPointer,
    hookDirectoryAt hookDirectory: UnsafeMutablePointer<ProbeHookDirectory>,
    probeSpaceAt probeSpace: UnsafeMutablePointer<KernelProbeSpace>,
    objects: UnsafePointer<KernelObjectSpace>, koids: UnsafePointer<KoidSource>,
    resources: UnsafePointer<ResourceDirectory>, policy: ProbeKernelPolicy
  ) -> Bool {
    guard unsafe objectLocationsValid(
      storage: storage, hookDirectory: hookDirectory, probeSpace: probeSpace),
      let hookStorage = unsafe hookPointStorage(in: storage),
      let records = unsafe records(in: storage), let headers = unsafe headers(in: storage),
      let loaded = unsafe loaded(in: storage), let bindings = unsafe bindings(in: storage),
      let locks = unsafe locks(in: storage), let cells = unsafe cells(in: storage),
      let images = unsafe images(in: storage), policy.cpus != 0,
      let directory = unsafe ProbeHookDirectory(storage: hookStorage),
      let space = unsafe KernelProbeSpace(
        objects: objects, koids: koids, resources: resources,
        hooks: UnsafePointer(hookDirectory), policy: policy,
        records: records, headers: headers, loaded: loaded, bindings: bindings, locks: locks,
        cells: cells, images: images)
    else { return false }
    unsafe hookDirectory.initialize(to: directory)
    unsafe probeSpace.initialize(to: space)
    return true
  }
}
