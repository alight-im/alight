import LibTesseraTarwin
import TarwinABI

// LibTessera.md section 6.

public struct MemoryOptions: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let resizable = MemoryOptions(rawValue: 1 << 0)
  public static let contiguous = MemoryOptions(rawValue: 1 << 1)
  public static let deviceShareable = MemoryOptions(rawValue: 1 << 2)
  public static let discardable = MemoryOptions(rawValue: 1 << 3)
  public static let noCommit = MemoryOptions(rawValue: 1 << 4)
}

public struct Protection: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let read = Protection(rawValue: 1 << 0)
  public static let write = Protection(rawValue: 1 << 1)
  public static let execute = Protection(rawValue: 1 << 2)
}

public struct MapOptions: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let fixed = MapOptions(rawValue: 1 << 0)
  public static let `private` = MapOptions(rawValue: 1 << 1)
  public static let guardBelow = MapOptions(rawValue: 1 << 2)
  public static let guardAbove = MapOptions(rawValue: 1 << 3)
  public static let hugePages = MapOptions(rawValue: 1 << 4)
}

public enum CachePolicy: UInt32, Sendable {
  case cached = 0
  case writeCombining = 1
  case uncached = 2
}

public enum SliceOptions: UInt32, Sendable {
  case shared = 0
  case copyOnWrite = 1
}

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
}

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
      MemoryInfo(wire: $0)
    }
  }

  public mutating func memoryCreate(size: UInt64, options: MemoryOptions = MemoryOptions(rawValue: 0))
    throws(TesseraError) -> Handle
  {
    guard size != 0 else { throw TesseraError(.invalidArgument) }
    return Handle(raw: try call(TarwinCall.memoryCreate, size, UInt64(options.rawValue)).first)
  }

  public mutating func memoryResize(_ memory: Handle, size: UInt64) throws(TesseraError) {
    _ = try call(TarwinCall.memoryResize, memory.raw, size)
  }

  public mutating func memorySlice(
    _ parent: Handle, offset: UInt64, length: UInt64, options: SliceOptions = .shared
  ) throws(TesseraError) -> Handle {
    Handle(
      raw: try call(
        TarwinCall.memorySlice, parent.raw, offset, length, UInt64(options.rawValue)
      ).first)
  }

  public mutating func memoryRead(
    _ memory: Handle, offset: UInt64, out: UnsafeMutableRawBufferPointer
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.memoryRead, memory.raw, offset, address(out.baseAddress), UInt64(out.count))
  }

  public mutating func memoryWrite(_ memory: Handle, offset: UInt64, in bytes: UnsafeRawBufferPointer)
    throws(TesseraError)
  {
    _ = try call(
      TarwinCall.memoryWrite, memory.raw, offset, address(bytes.baseAddress), UInt64(bytes.count))
  }

  /// Maps `length` bytes of a Memory or File at `offset`. W|X is the
  /// kernel's entitlement decision: only it can attach the audit reference a
  /// refusal carries, and a process holding `tessera.jit` may be allowed.
  public mutating func memoryMap(
    _ source: Handle, offset: UInt64, length: UInt64, protection: Protection,
    options: MapOptions = MapOptions(rawValue: 0), hint: UInt64 = 0
  ) throws(TesseraError) -> UInt64 {
    guard length != 0 else { throw TesseraError(.invalidArgument) }
    return try call(
      TarwinCall.memoryMap, source.raw, offset, length, UInt64(protection.rawValue),
      UInt64(options.rawValue), hint
    ).first
  }

  public mutating func memoryUnmap(base: UInt64, length: UInt64) throws(TesseraError) {
    _ = try call(TarwinCall.memoryUnmap, base, length)
  }

  public mutating func memoryProtect(base: UInt64, length: UInt64, protection: Protection)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.memoryProtect, base, length, UInt64(protection.rawValue))
  }

  public mutating func memoryCommit(base: UInt64, length: UInt64) throws(TesseraError) {
    _ = try call(TarwinCall.memoryCommit, base, length)
  }

  public mutating func memoryDecommit(base: UInt64, length: UInt64) throws(TesseraError) {
    _ = try call(TarwinCall.memoryDecommit, base, length)
  }

  /// Reserves address space with no backing. `alignment` is a power of two
  /// and a whole number of pages: the kernel takes no "any alignment" value,
  /// so the page size (`System.info(.Machine).pageSize`) is the smallest.
  public mutating func memoryReserve(length: UInt64, alignment: UInt64, hint: UInt64 = 0)
    throws(TesseraError) -> UInt64
  {
    guard length != 0, alignment != 0, alignment & (alignment &- 1) == 0 else {
      throw TesseraError(.invalidArgument)
    }
    return try call(TarwinCall.memoryReserve, length, alignment, hint).first
  }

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

  public mutating func memoryUnlock(_ memory: Handle) throws(TesseraError) {
    _ = try call(TarwinCall.memoryUnlock, memory.raw)
  }

  public mutating func memorySetCachePolicy(_ memory: Handle, policy: CachePolicy)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.memorySetCachePolicy, memory.raw, UInt64(policy.rawValue))
  }
}
