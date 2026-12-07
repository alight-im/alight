import LibTesseraTarwin
import TarwinABI

// LibTessera.md section 6.

/// The smallest translation granule of any Tarwin target (Tarwin.md section
/// 13.1: 4 KiB on x64 and rv64, 16 KiB on aarch64). A length or alignment
/// that is not a multiple of this can never be a whole number of pages on any
/// target and is refused before the trap; multiples of 4 KiB that are not
/// multiples of the running machine's page size remain the kernel's refusal,
/// because user code learns that size only from `System.info(.machine)`.
private let minimumMemoryPageBytes: UInt64 = 4096

private let memoryOptionsMask = MemoryOptions.resizable.rawValue
  | MemoryOptions.contiguous.rawValue | MemoryOptions.deviceShareable.rawValue
  | MemoryOptions.discardable.rawValue | MemoryOptions.noCommit.rawValue

private let mapOptionsMask = MapOptions.fixed.rawValue | MapOptions.private.rawValue
  | MapOptions.guardBelow.rawValue | MapOptions.guardAbove.rawValue
  | MapOptions.hugePages.rawValue

@inline(__always)
private func wholeMinimumMemoryPages(_ value: UInt64) -> Bool {
  value & (minimumMemoryPageBytes - 1) == 0
}

/// Tarwin's mapping protections are none, read, read-write and read-execute
/// (Tarwin.md section 13.4). Write-only and execute-only can never be valid.
/// Combinations containing write and execute deliberately pass this test:
/// their refusal is the kernel's entitlement decision and carries the audit
/// reference only the kernel can mint (LT-069).
@inline(__always)
private func protectionHasImpossibleShape(_ protection: Protection) -> Bool {
  let raw = protection.rawValue
  if raw & ~(Protection.read.rawValue | Protection.write.rawValue | Protection.execute.rawValue) != 0 {
    return true
  }
  return raw == Protection.write.rawValue || raw == Protection.execute.rawValue
}

@inline(__always)
private func validMemoryRange(base: UInt64, length: UInt64) -> Bool {
  length != 0 && wholeMinimumMemoryPages(base) && wholeMinimumMemoryPages(length)
    && base <= UInt64.max - length
}

/// Creation options of a Memory object. `contiguous` and `deviceShareable`
/// are driver-memory facilities and their entitlement or capability judgment
/// remains with the kernel.
public struct MemoryOptions: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// The object may be resized by a handle carrying Manage.
  public static let resizable = MemoryOptions(rawValue: 1 << 0)
  /// Allocate physically contiguous RAM for a DMA object. Driver entitlement
  /// is judged by the kernel.
  public static let contiguous = MemoryOptions(rawValue: 1 << 1)
  /// The object may be shared with a device through the device-service
  /// contract.
  public static let deviceShareable = MemoryOptions(rawValue: 1 << 2)
  /// The object's contents may be reclaimed while unlocked; locking reports
  /// whether they survived.
  public static let discardable = MemoryOptions(rawValue: 1 << 3)
  /// The object reserves its extent without committing backing; the kernel
  /// refuses pre-commitment and pages are materialized on use.
  public static let noCommit = MemoryOptions(rawValue: 1 << 4)
}

/// Access permissions requested for a mapping. Tarwin has no write-only or
/// execute-only mapping form; executable mappings are read-execute. Write and
/// execute together are nevertheless sent to the kernel rather than refused
/// locally because only the kernel can apply the entitlement rule and mint
/// the audit reference of its refusal.
public struct Protection: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// The mapping may be read.
  public static let read = Protection(rawValue: 1 << 0)
  /// The mapping may be written. This requires the object's Write right unless
  /// the mapping is private.
  public static let write = Protection(rawValue: 1 << 1)
  /// The mapping may be executed. This requires the object's Execute right and,
  /// on Tarwin, a sealed code object.
  public static let execute = Protection(rawValue: 1 << 2)
}

/// Placement, copy-on-write, guard and large-page options of `memoryMap`.
public struct MapOptions: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// Map exactly at `hint`, which must already be inside a reservation.
  public static let fixed = MapOptions(rawValue: 1 << 0)
  /// Create a copy-on-write private view whose writes never reach the source
  /// object.
  public static let `private` = MapOptions(rawValue: 1 << 1)
  /// Add one inaccessible guard page below the mapping.
  public static let guardBelow = MapOptions(rawValue: 1 << 2)
  /// Add one inaccessible guard page above the mapping.
  public static let guardAbove = MapOptions(rawValue: 1 << 3)
  /// Ask the kernel to prefer large pages where alignment and population
  /// permit. This is advisory, never a different memory contract.
  public static let hugePages = MapOptions(rawValue: 1 << 4)
}

/// The caching behavior of device or ordinary memory. Setting anything other
/// than `cached` requires the driver entitlement and is valid only before the
/// first mapping. `uncached` and `device` are additionally limited by the
/// kernel to device-backed memory.
public enum CachePolicy: UInt32, Sendable {
  /// Ordinary write-back cached memory.
  case cached = 0
  /// Write-combining memory, typically used by frame-buffer-like apertures.
  case writeCombining = 1
  /// Uncached device memory.
  case uncached = 2
  /// The architecture's device-memory translation attributes (Tarwin.md
  /// section 13.3). LibTessera does not decide whether an object is device
  /// memory; that object-kind judgment belongs to the kernel.
  case device = 3
}

/// Whether a slice aliases its parent's bytes or snapshots them lazily.
public enum SliceOptions: UInt32, Sendable {
  /// A window onto the parent: writes through either object are visible through
  /// both.
  case shared = 0
  /// A copy-on-write snapshot of the parent's bytes at the time of the slice.
  case copyOnWrite = 1
}

/// The fixed version-1 `Object.info` record of a Memory object.
public struct MemoryInfo: Equatable, Sendable {
  public var size, committed: UInt64
  public var options: MemoryOptions
  public var cachePolicy: UInt32
  public var objectId, parentId: UInt64
  public static let byteCount = 48
  /// `Object.info` topic for a Memory object.
  public static let topic = ObjectType.memory.rawValue
  public init(wire b: UnsafeRawBufferPointer) {
    size = Wire.u64(b, 0)
    committed = Wire.u64(b, 8)
    options = MemoryOptions(rawValue: Wire.u32(b, 16))
    cachePolicy = Wire.u32(b, 20)
    objectId = Wire.u64(b, 24)
    parentId = Wire.u64(b, 32)
  }

  /// Strictly decode a complete version-1 object record. Undefined option
  /// bits or cache policies, a committed count beyond the object's size and
  /// nonzero reserved bytes are impossible version-1 state rather than
  /// values a caller may interpret.
  public init?(strictWire b: UnsafeRawBufferPointer) {
    guard b.count == Self.byteCount else { return nil }
    self.init(wire: b)
    guard committed <= size,
      options.rawValue & ~memoryOptionsMask == 0,
      CachePolicy(rawValue: cachePolicy) != nil,
      Wire.u64(b, 40) == 0
    else { return nil }
  }
}

/// The fixed version-1 record `memoryQuery` writes for the mapping or
/// reservation containing one address. `objectId` is zero for a reservation
/// with no backing object.
public struct MappingInfo: Equatable, Sendable {
  public var base, length: UInt64
  public var protection: Protection
  public var options: MapOptions
  public var objectId, objectOffset, committed: UInt64
  public static let byteCount = 56
  public init(wire b: UnsafeRawBufferPointer) {
    base = Wire.u64(b, 0)
    length = Wire.u64(b, 8)
    protection = Protection(rawValue: Wire.u32(b, 16))
    options = MapOptions(rawValue: Wire.u32(b, 20))
    objectId = Wire.u64(b, 24)
    objectOffset = Wire.u64(b, 32)
    committed = Wire.u64(b, 40)
  }
}

extension LibTessera {
  /// The memory object's fixed version-1 `Object.info` record, typed as
  /// `MemoryInfo`.
  public mutating func memoryInfo(_ memory: Handle) throws(TesseraError) -> MemoryInfo {
    try objectRecord(memory, topic: MemoryInfo.topic, byteCount: MemoryInfo.byteCount) {
      (bytes) throws(TesseraError) in
      guard let info = MemoryInfo(strictWire: bytes) else {
        throw TesseraError(.badState, subsystem: .kernel)
      }
      return info
    }
  }

  /// Creates a zero-filled Memory object of `size` bytes. The size must be
  /// nonzero and a whole number of pages. Object lifetime, quota, backing and
  /// driver entitlement are the kernel's judgment.
  public mutating func memoryCreate(size: UInt64, options: MemoryOptions = MemoryOptions(rawValue: 0))
    throws(TesseraError) -> Handle
  {
    guard size != 0, wholeMinimumMemoryPages(size), options.rawValue & ~memoryOptionsMask == 0
    else { throw TesseraError(.invalidArgument) }
    return Handle(raw: try call(TarwinCall.memoryCreate, size, UInt64(options.rawValue)).first)
  }

  /// Resizes a resizable Memory object. Growing zero-fills the added pages;
  /// shrinking discards them. A size that cannot be whole pages on any Tarwin
  /// target is refused before the trap.
  public mutating func memoryResize(_ memory: Handle, size: UInt64) throws(TesseraError) {
    guard wholeMinimumMemoryPages(size) else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.memoryResize, memory.raw, size)
  }

  /// Creates a window or copy-on-write snapshot of `length` bytes at `offset`
  /// in `parent`. The new handle can be transferred with narrower rights than
  /// its parent. The kernel enforces duplication rights, bounds and backing.
  public mutating func memorySlice(
    _ parent: Handle, offset: UInt64, length: UInt64, options: SliceOptions = .shared
  ) throws(TesseraError) -> Handle {
    guard length != 0, wholeMinimumMemoryPages(offset), wholeMinimumMemoryPages(length),
      offset <= UInt64.max - length
    else { throw TesseraError(.invalidArgument) }
    return Handle(
      raw: try call(
        TarwinCall.memorySlice, parent.raw, offset, length, UInt64(options.rawValue)
      ).first)
  }

  /// Copies bytes out of a Memory object without mapping it. Unlike object
  /// creation and mapping extents, this operation is byte granular.
  public mutating func memoryRead(
    _ memory: Handle, offset: UInt64, out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.memoryRead, memory.raw, offset, address(out.baseAddress), UInt64(out.count))
  }

  /// Copies bytes into a Memory object without mapping it. The kernel checks
  /// the handle's Write right and the exact object extent.
  public mutating func memoryWrite(_ memory: Handle, offset: UInt64, in bytes: UnsafeRawBufferPointer)
    throws(TesseraError)
  {
    _ = try call(
      TarwinCall.memoryWrite, memory.raw, offset, address(bytes.baseAddress), UInt64(bytes.count))
  }

  /// Maps `length` bytes of a Memory or File at `offset`.
  ///
  /// A file is mapped through the stable pager snapshot the kernel acquires
  /// while the File handle is pinned; closing the handle later does not
  /// truncate or invalidate the established mapping. The file's byte size is
  /// rounded only to the backing object's whole-page occupancy, so no page
  /// exists beyond that rounded end. Shared writable mappings require the
  /// source's Write right. A `.private` writable view does not, because its
  /// writes belong to the kernel-owned copy-on-write clone and never reach
  /// the file or memory object.
  ///
  /// W|X is the kernel's entitlement decision: only it can attach the audit
  /// reference a refusal carries; whether any image holds `tessera.jit` is
  /// kernel policy.
  public mutating func memoryMap(
    _ source: Handle, offset: UInt64, length: UInt64, protection: Protection,
    options: MapOptions = MapOptions(rawValue: 0), hint: UInt64 = 0
  ) throws(TesseraError) -> UInt64 {
    guard validMemoryRange(base: offset, length: length), !protectionHasImpossibleShape(protection),
      options.rawValue & ~mapOptionsMask == 0,
      !options.contains(.fixed)
        || (wholeMinimumMemoryPages(hint) && hint <= UInt64.max - length)
    else { throw TesseraError(.invalidArgument) }
    return try call(
      TarwinCall.memoryMap, source.raw, offset, length, UInt64(protection.rawValue),
      UInt64(options.rawValue), hint
    ).first
  }

  /// Unmaps every page intersecting the exact page range. Unmapping part of a
  /// mapping splits it; unmapping a reservation releases that address range.
  public mutating func memoryUnmap(base: UInt64, length: UInt64) throws(TesseraError) {
    guard validMemoryRange(base: base, length: length) else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.memoryUnmap, base, length)
  }

  /// Changes the protection of an existing mapped range. Write-and-execute
  /// requests are deliberately not pre-refused: only the kernel can apply and
  /// audit the JIT entitlement policy.
  public mutating func memoryProtect(base: UInt64, length: UInt64, protection: Protection)
    throws(TesseraError)
  {
    guard validMemoryRange(base: base, length: length), !protectionHasImpossibleShape(protection)
    else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.memoryProtect, base, length, UInt64(protection.rawValue))
  }

  /// Guarantees backing for every page of the range now, rather than at a
  /// later fault.
  public mutating func memoryCommit(base: UInt64, length: UInt64) throws(TesseraError) {
    guard validMemoryRange(base: base, length: length) else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.memoryCommit, base, length)
  }

  /// Releases backing of every page of the range; the pages read as zero when
  /// committed or faulted again.
  public mutating func memoryDecommit(base: UInt64, length: UInt64) throws(TesseraError) {
    guard validMemoryRange(base: base, length: length) else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.memoryDecommit, base, length)
  }

  /// Reserves address space with no backing. `alignment` is a power of two
  /// and a whole number of pages: the kernel takes no "any alignment" value,
  /// so the page size (`System.info(.Machine).pageSize`) is the smallest.
  public mutating func memoryReserve(length: UInt64, alignment: UInt64, hint: UInt64 = 0)
    throws(TesseraError) -> UInt64
  {
    guard length != 0, wholeMinimumMemoryPages(length), alignment != 0,
      wholeMinimumMemoryPages(alignment), alignment & (alignment &- 1) == 0,
      hint <= UInt64.max - (alignment - 1)
    else {
      throw TesseraError(.invalidArgument)
    }
    return try call(TarwinCall.memoryReserve, length, alignment, hint).first
  }

  /// Describes the mapping or reservation containing `address`. The kernel
  /// answers `notFound` for a hole; the returned record is borrowed neither
  /// from the kernel nor from the mapped memory.
  public mutating func memoryQuery(address at: UInt64) throws(TesseraError) -> MappingInfo {
    try withRecord(MappingInfo.byteCount) { (bytes) throws(TesseraError) in
      _ = try call(
        TarwinCall.memoryQuery, at, address(bytes.baseAddress), UInt64(MappingInfo.byteCount))
      return MappingInfo(wire: UnsafeRawBufferPointer(bytes))
    }
  }

  /// Pins a discardable object's contents. False means the contents were
  /// discarded since the last unlock and now read as zeros.
  public mutating func memoryLock(_ memory: Handle) throws(TesseraError) -> Bool {
    try call(TarwinCall.memoryLock, memory.raw).first != 0
  }

  /// Allows a discardable object's pages to be discarded under memory
  /// pressure. The next `memoryLock` reports whether the contents survived.
  public mutating func memoryUnlock(_ memory: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.memoryUnlock, memory.raw)
  }

  /// Sets the object's cache policy before its first mapping. This is a
  /// driver operation: entitlement, object kind and mapping state are the
  /// kernel's judgment.
  public mutating func memorySetCachePolicy(_ memory: Handle, policy: CachePolicy)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.memorySetCachePolicy, memory.raw, UInt64(policy.rawValue))
  }
}
