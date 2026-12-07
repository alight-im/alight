import LibTesseraTarwin
import TarwinABI

// LibTessera.md section 14.

public struct OpenMode: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let read = OpenMode(rawValue: 1 << 0)
  public static let write = OpenMode(rawValue: 1 << 1)
  public static let append = OpenMode(rawValue: 1 << 2)
  public static let truncate = OpenMode(rawValue: 1 << 3)
  public static let noCache = OpenMode(rawValue: 1 << 4)
  public static let sync = OpenMode(rawValue: 1 << 5)
  /// Every open-mode bit defined for wire version 1.
  static let wireMask = read.union(.write).union(.append).union(.truncate).union(.noCache).union(.sync)
}

@inline(__always) func validateOpenMode(_ mode: OpenMode) throws(TesseraError) {
  let access = OpenMode.read.union(.write).union(.append).union(.truncate)
  guard mode.isSubset(of: .wireMask), !mode.intersection(access).isEmpty else {
    throw TesseraError(.invalidArgument)
  }
}

public enum SyncOptions: UInt32, Sendable { case data, all }
public enum LockMode: UInt32, Sendable { case shared, exclusive }

@inline(__always) func validateAllocateOptions(
  _ options: AllocateOptions, length: UInt64
) throws(TesseraError) {
  guard options.isSubset(of: .wireMask),
    options != AllocateOptions.punchHole.union(.zeroRange), length != 0
  else { throw TesseraError(.invalidArgument) }
}

public struct AllocateOptions: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let punchHole = AllocateOptions(rawValue: 1 << 0)
  public static let zeroRange = AllocateOptions(rawValue: 1 << 1)
  /// Every allocation-option bit defined for wire version 1.
  static let wireMask = punchHole.union(.zeroRange)
}

public struct FileInfo: Equatable, Sendable {
  public var size, allocated, modified: UInt64
  public var blockSize: UInt32
  public var mode: OpenMode
  public var nodeId, volumeId: UInt64
  public static let byteCount = 48
  /// The `Object.info` topic of a File object.
  public static let topic = ObjectType.file.rawValue
  public init(wire b: UnsafeRawBufferPointer) {
    size = Wire.u64(b, 0)
    allocated = Wire.u64(b, 8)
    modified = Wire.u64(b, 16)
    blockSize = Wire.u32(b, 24)
    mode = OpenMode(rawValue: Wire.u32(b, 28))
    nodeId = Wire.u64(b, 32)
    volumeId = Wire.u64(b, 40)
  }

  /// Strictly decode a complete version-1 object record. Every byte of the
  /// fixed record is defined, so strictness here is the complete size and
  /// the closed mode bit space: impossible open-mode bits are kernel or peer
  /// corruption, never a file state the caller can use.
  public init?(strictWire b: UnsafeRawBufferPointer) {
    guard b.count == Self.byteCount else { return nil }
    self.init(wire: b)
    let access = OpenMode.read.rawValue | OpenMode.write.rawValue | OpenMode.append.rawValue
      | OpenMode.truncate.rawValue
    guard mode.rawValue & ~OpenMode.wireMask.rawValue == 0, mode.rawValue & access != 0 else {
      return nil
    }
  }
}

/// The offset that makes `File.write` an atomic append.
public let fileAppendOffset = UInt64.max

extension LibTessera {
  /// Opens a file for data access; result0 is the File handle. Undefined
  /// wire-version-1 mode bits, and a mode that neither accesses nor
  /// truncates the data, are refused locally before any kernel entry.
  public mutating func fileOpen(_ node: Handle, mode: OpenMode, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    try validateOpenMode(mode)
    _ = try call(TarwinCall.fileOpen, node.raw, UInt64(mode.rawValue), port.raw, key)
  }

  /// Positional scatter read; result0 = bytes read, short only at the end
  /// of the file. The buffers must stay valid until the completion. The
  /// exported name is `fileReadAt` (LibTessera.md section 2.2).
  public mutating func fileReadAt(
    _ file: Handle, offset: UInt64, buffers: UnsafeBufferPointer<Buffer>, port: Handle,
    key: UInt64
  ) throws(TesseraError) {
    guard !buffers.isEmpty, buffers.count <= Int(UInt32.max) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.fileRead, file.raw, offset, address(buffers.baseAddress), UInt64(buffers.count),
      port.raw, key)
  }

  /// Positional gather write; `fileAppendOffset` appends atomically. The
  /// exported name is `fileWriteAt` (LibTessera.md section 2.2).
  public mutating func fileWriteAt(
    _ file: Handle, offset: UInt64, buffers: UnsafeBufferPointer<Buffer>, port: Handle,
    key: UInt64
  ) throws(TesseraError) {
    guard !buffers.isEmpty, buffers.count <= Int(UInt32.max) else {
      throw TesseraError(.invalidArgument)
    }
    _ = try call(
      TarwinCall.fileWrite, file.raw, offset, address(buffers.baseAddress), UInt64(buffers.count),
      port.raw, key)
  }

  /// Reads straight into a Memory object, with no copy through the caller.
  public mutating func fileReadMemory(
    _ file: Handle, offset: UInt64, memory: Handle, memoryOffset: UInt64, length: UInt64,
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try callWide(
      TarwinCall.fileReadMemory, count: 7,
      (file.raw, offset, memory.raw, memoryOffset, length, port.raw, key, 0, 0, 0, 0, 0))
  }

  public mutating func fileWriteMemory(
    _ file: Handle, offset: UInt64, memory: Handle, memoryOffset: UInt64, length: UInt64,
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try callWide(
      TarwinCall.fileWriteMemory, count: 7,
      (file.raw, offset, memory.raw, memoryOffset, length, port.raw, key, 0, 0, 0, 0, 0))
  }

  /// Completes once the data (and, for `.all`, the metadata) is durable.
  public mutating func fileSync(_ file: Handle, options: SyncOptions, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.fileSync, file.raw, UInt64(options.rawValue), port.raw, key)
  }

  public mutating func fileResize(_ file: Handle, size: UInt64, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.fileResize, file.raw, size, port.raw, key)
  }

  /// Reserves, punches or zeroes a range. Undefined option bits, an empty
  /// range, and the mutually exclusive punch/zero combination are refused
  /// locally before any kernel entry.
  public mutating func fileAllocate(
    _ file: Handle, offset: UInt64, length: UInt64, options: AllocateOptions = AllocateOptions(rawValue: 0), port: Handle,
    key: UInt64
  ) throws(TesseraError) {
    try validateAllocateOptions(options, length: length)
    _ = try call(
      TarwinCall.fileAllocate, file.raw, offset, length, UInt64(options.rawValue), port.raw, key)
  }

  /// Makes `file` share `source`'s extents copy-on-write.
  public mutating func fileClone(_ file: Handle, source: Handle, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    guard file != source else { throw TesseraError(.invalidArgument) }
    _ = try call(TarwinCall.fileClone, file.raw, source.raw, port.raw, key)
  }

  /// Advisory byte-range lock; completes when it is granted.
  public mutating func fileLock(
    _ file: Handle, offset: UInt64, length: UInt64, mode: LockMode, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.fileLock, file.raw, offset, length, UInt64(mode.rawValue), port.raw, key)
  }

  public mutating func fileUnlock(_ file: Handle, offset: UInt64, length: UInt64)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.fileUnlock, file.raw, offset, length)
  }

  /// The file's fixed version-1 `Object.info` record, typed and strictly
  /// decoded as `FileInfo`. This is the generic object-property topic;
  /// `fileInfo(_:)` remains the file data plane's direct synchronous call.
  public mutating func fileObjectInfo(_ file: Handle) throws(TesseraError) -> FileInfo {
    try objectRecord(file, topic: FileInfo.topic, byteCount: FileInfo.byteCount) {
      (bytes) throws(TesseraError) in
      guard let info = FileInfo(strictWire: bytes) else {
        throw TesseraError(.badState, subsystem: .kernel)
      }
      return info
    }
  }

  /// The direct synchronous File.info call. Success means the kernel wrote
  /// the complete fixed record; the same strict version-1 mode checks as the
  /// object-info decoder keep impossible kernel state from becoming a value.
  public mutating func fileInfo(_ file: Handle) throws(TesseraError) -> FileInfo {
    try withRecord(FileInfo.byteCount) { (bytes) throws(TesseraError) in
      _ = try call(TarwinCall.fileInfo, file.raw, address(bytes.baseAddress))
      guard let info = FileInfo(strictWire: UnsafeRawBufferPointer(bytes)) else {
        throw TesseraError(.badState, subsystem: .kernel)
      }
      return info
    }
  }
}
