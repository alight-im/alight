import LibTesseraTarwin
import TarwinABI

// LibTessera.md section 13.

/// Path syntax (section 13.2): components separated by `/`, no leading,
/// trailing or doubled separator, no `.` or `..`, no NUL or control byte, a
/// component of at most 255 bytes and a path of at most 4,096. Checked here
/// so a bad path costs no kernel entry; the kernel checks again.
public enum Path {
  public static let maximumBytes = 4096
  public static let maximumComponentBytes = 255

  /// Throws `nameTooLong`, or `invalidPath` with the offending byte offset
  /// in the error's detail. The empty path names the base node itself.
  public static func validate(_ path: UnsafeRawBufferPointer, singleComponent: Bool = false)
    throws(TesseraError)
  {
    guard path.count <= maximumBytes else { throw TesseraError(.nameTooLong) }
    if path.isEmpty {
      if singleComponent { throw TesseraError(.invalidPath, detail: 0) }
      return
    }
    if let invalid = wireInvalidUTF8Offset(path) {
      throw TesseraError(.invalidPath, detail: UInt64(invalid))
    }
    var start = 0
    for i in 0...path.count {
      if i < path.count {
        let byte = path[i]
        // U+0000 through U+001F are the controls section 13.2 excludes.
        guard byte >= 0x20 else { throw TesseraError(.invalidPath, detail: UInt64(i)) }
        if byte != UInt8(ascii: "/") { continue }
        guard !singleComponent else { throw TesseraError(.invalidPath, detail: UInt64(i)) }
      }
      let length = i - start
      // Empty component: a leading, trailing or doubled separator.
      guard length != 0 else {
        throw TesseraError(.invalidPath, detail: UInt64(min(i, path.count - 1)))
      }
      guard length <= maximumComponentBytes else { throw TesseraError(.nameTooLong) }
      let dot = UInt8(ascii: ".")
      if (length == 1 && path[start] == dot)
        || (length == 2 && path[start] == dot && path[start + 1] == dot)
      {
        throw TesseraError(.invalidPath, detail: UInt64(start))
      }
      start = i + 1
    }
  }
}

public enum NodeKind: UInt32, Sendable { case file, directory, link, selection, special }

public struct NodeInfo: Equatable, Sendable {
  public var kind, flags: UInt32
  public var size, nodeId, volumeId: UInt64
  public var created, modified, accessed, changed: UInt64
  public var rights: Rights
  public var grantId: GrantId
  public var grantExpiry: UInt64
  public var lifetime, attributes, blockSize: UInt32
  public var allocated: UInt64
  public static let byteCount = 128
  public init(wire b: UnsafeRawBufferPointer) {
    kind = Wire.u32(b, 0)
    flags = Wire.u32(b, 4)
    size = Wire.u64(b, 8)
    nodeId = Wire.u64(b, 16)
    volumeId = Wire.u64(b, 24)
    created = Wire.u64(b, 32)
    modified = Wire.u64(b, 40)
    accessed = Wire.u64(b, 48)
    changed = Wire.u64(b, 56)
    rights = Rights(rawValue: Wire.u64(b, 64))
    grantId = GrantId(low: Wire.u64(b, 72), high: Wire.u64(b, 80))
    grantExpiry = Wire.u64(b, 88)
    lifetime = Wire.u32(b, 96)
    attributes = Wire.u32(b, 100)
    blockSize = Wire.u32(b, 104)
    allocated = Wire.u64(b, 112)
  }
}

public struct NodeAttributes: Equatable, Sendable {
  /// Which of the fields below to apply: bit 0 attributes, bit 1 modified,
  /// bit 2 accessed.
  public var mask: UInt32
  public var attributes: UInt32
  public var modified, accessed: UInt64
  public static let byteCount = 32
  public init(mask: UInt32, attributes: UInt32 = 0, modified: UInt64 = 0, accessed: UInt64 = 0) {
    self.mask = mask
    self.attributes = attributes
    self.modified = modified
    self.accessed = accessed
  }
}

/// One packed directory entry from `Node.list`.
public struct DirEntry {
  public let kind: UInt8
  public let flags: UInt8
  public let nodeId, size, modified: UInt64
  public let name: UnsafeRawBufferPointer
  public static let headerByteCount = 32
}

/// Walks the packed entries `Node.list` wrote. A record that would run
/// past the buffer ends the walk: nothing outside `bytes` is ever read.
public struct DirEntryIterator: IteratorProtocol {
  private let bytes: UnsafeRawBufferPointer
  private var offset = 0
  public init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }
  public mutating func next() -> DirEntry? {
    guard bytes.count - offset >= DirEntry.headerByteCount else { return nil }
    let size = Int(Wire.u16(bytes, offset))
    let nameLength = Int(Wire.u16(bytes, offset + 4))
    guard size >= DirEntry.headerByteCount + nameLength, size % 8 == 0,
      size <= bytes.count - offset
    else { return nil }
    let at = offset
    offset += size
    return DirEntry(
      kind: Wire.u8(bytes, at + 2), flags: Wire.u8(bytes, at + 3), nodeId: Wire.u64(bytes, at + 8),
      size: Wire.u64(bytes, at + 16), modified: Wire.u64(bytes, at + 24),
      name: UnsafeRawBufferPointer(rebasing: bytes[(at + 32)..<(at + 32 + nameLength)]))
  }
}

public enum CreateKind: UInt32, Sendable { case file, directory }

public struct CreateOptions: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let exclusive = CreateOptions(rawValue: 1 << 0)
  public static let openExisting = CreateOptions(rawValue: 1 << 1)
}

public struct DeleteOptions: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let recursive = DeleteOptions(rawValue: 1 << 0)
  public static let permanent = DeleteOptions(rawValue: 1 << 1)
}

public struct RenameOptions: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let replace = RenameOptions(rawValue: 1 << 0)
  public static let exchange = RenameOptions(rawValue: 1 << 1)
}

public struct WatchMask: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let created = WatchMask(rawValue: 1 << 0)
  public static let deleted = WatchMask(rawValue: 1 << 1)
  public static let modified = WatchMask(rawValue: 1 << 2)
  public static let renamed = WatchMask(rawValue: 1 << 3)
  public static let attributesChanged = WatchMask(rawValue: 1 << 4)
  public static let recursive = WatchMask(rawValue: 1 << 8)
}

/// One packed event from `Watch.read`.
public struct WatchEvent {
  public let mask: UInt16
  /// Pairs the two halves of a rename.
  public let cookie: UInt16
  public let nodeId: UInt64
  public let name: UnsafeRawBufferPointer
  public static let headerByteCount = 16
}

public struct WatchEventIterator: IteratorProtocol {
  private let bytes: UnsafeRawBufferPointer
  private var offset = 0
  public init(_ bytes: UnsafeRawBufferPointer) { self.bytes = bytes }
  public mutating func next() -> WatchEvent? {
    guard bytes.count - offset >= WatchEvent.headerByteCount else { return nil }
    let size = Int(Wire.u16(bytes, offset))
    let nameLength = Int(Wire.u16(bytes, offset + 4))
    guard size >= WatchEvent.headerByteCount + nameLength, size % 8 == 0,
      size <= bytes.count - offset
    else { return nil }
    let at = offset
    offset += size
    return WatchEvent(
      mask: Wire.u16(bytes, at + 2), cookie: Wire.u16(bytes, at + 6),
      nodeId: Wire.u64(bytes, at + 8),
      name: UnsafeRawBufferPointer(rebasing: bytes[(at + 16)..<(at + 16 + nameLength)]))
  }
}

extension LibTessera {
  /// Resolves `path` under `base`; the completion's result0 is the Node
  /// handle. `Rights.same` asks for the rights the base grants.
  public mutating func nodeLookup(
    base: Handle, path: UnsafeRawBufferPointer, rights: Rights, port: Handle, key: UInt64
  ) throws(TesseraError) {
    try Path.validate(path)
    _ = try call(
      TarwinCall.nodeLookup, base.raw, address(path.baseAddress), UInt64(path.count),
      rights.rawValue, port.raw, key)
  }

  /// Fills `out` with packed `DirEntry` records starting at `cursor` (0 at
  /// first). Completion: result0 = bytes written, result1 = next cursor,
  /// 0 once the listing is complete.
  public mutating func nodeList(
    directory: Handle, cursor: UInt64, out: UnsafeMutableRawBufferPointer, port: Handle,
    key: UInt64
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.nodeList, directory.raw, cursor, address(out.baseAddress), UInt64(out.count),
      port.raw, key)
  }

  public mutating func nodeCreate(
    directory: Handle, name: UnsafeRawBufferPointer, kind: CreateKind,
    options: CreateOptions = CreateOptions(rawValue: 0), rights: Rights, port: Handle, key: UInt64
  ) throws(TesseraError) {
    try Path.validate(name, singleComponent: true)
    _ = try callWide(
      TarwinCall.nodeCreate, count: 8,
      (
        directory.raw, address(name.baseAddress), UInt64(name.count), UInt64(kind.rawValue),
        UInt64(options.rawValue), rights.rawValue, port.raw, key, 0, 0, 0, 0
      ))
  }

  public mutating func nodeDelete(
    directory: Handle, name: UnsafeRawBufferPointer, options: DeleteOptions = DeleteOptions(rawValue: 0), port: Handle,
    key: UInt64
  ) throws(TesseraError) {
    try Path.validate(name, singleComponent: true)
    _ = try call(
      TarwinCall.nodeDelete, directory.raw, address(name.baseAddress), UInt64(name.count),
      UInt64(options.rawValue), port.raw, key)
  }

  /// Atomic within a volume. `replace` and `exchange` exclude each other.
  public mutating func nodeRename(
    fromDirectory: Handle, fromName: UnsafeRawBufferPointer, toDirectory: Handle,
    toName: UnsafeRawBufferPointer, options: RenameOptions = RenameOptions(rawValue: 0), port: Handle, key: UInt64
  ) throws(TesseraError) {
    try Path.validate(fromName, singleComponent: true)
    try Path.validate(toName, singleComponent: true)
    guard options != RenameOptions.replace.union(.exchange) else { throw TesseraError(.invalidArgument) }
    _ = try callWide(
      TarwinCall.nodeRename, count: 9,
      (
        fromDirectory.raw, address(fromName.baseAddress), UInt64(fromName.count),
        toDirectory.raw, address(toName.baseAddress), UInt64(toName.count),
        UInt64(options.rawValue), port.raw, key, 0, 0, 0
      ))
  }

  /// Writes a 128-byte `NodeInfo` into `out` when the completion arrives.
  public mutating func nodeInfo(
    _ node: Handle, out: UnsafeMutableRawBufferPointer, port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard out.count >= NodeInfo.byteCount else {
      throw TesseraError(.bufferTooSmall, detail: UInt64(NodeInfo.byteCount))
    }
    _ = try call(
      TarwinCall.nodeInfo, node.raw, address(out.baseAddress), UInt64(out.count), port.raw, key)
  }

  public mutating func nodeSetAttributes(
    _ node: Handle, attributes: NodeAttributes, port: Handle, key: UInt64
  ) throws(TesseraError) {
    try withRecord(NodeAttributes.byteCount) { (bytes) throws(TesseraError) in
      Wire.put(attributes.mask, bytes, 0)
      Wire.put(attributes.attributes, bytes, 4)
      Wire.put(attributes.modified, bytes, 8)
      Wire.put(attributes.accessed, bytes, 16)
      _ = try call(
        TarwinCall.nodeSetAttributes, node.raw, address(bytes.baseAddress), port.raw, key)
    }
  }

  /// The path to show a person; never a path to resolve. result0 = bytes.
  public mutating func nodeDisplayPath(
    _ node: Handle, out: UnsafeMutableRawBufferPointer, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.nodeDisplayPath, node.raw, address(out.baseAddress), UInt64(out.count),
      port.raw, key)
  }

  /// The Watch asserts `readable` while events are queued and `overrun`
  /// when some were dropped.
  public mutating func nodeWatch(_ node: Handle, mask: WatchMask) throws(TesseraError) -> Handle {
    guard !mask.subtracting(.recursive).isEmpty else { throw TesseraError(.invalidArgument) }
    return Handle(raw: try call(TarwinCall.nodeWatch, node.raw, UInt64(mask.rawValue)).first)
  }

  /// Drains packed `WatchEvent` records; returns the bytes written.
  public mutating func watchRead(_ watch: Handle, out: UnsafeMutableRawBufferPointer)
    throws(TesseraError) -> Int
  {
    Int(
      try call(TarwinCall.watchRead, watch.raw, address(out.baseAddress), UInt64(out.count))
        .first)
  }

  /// Opens a container shared by an app group; result0 is its root Node.
  public mutating func sharedContainerOpen(
    id: UnsafeRawBufferPointer, rights: Rights, port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !id.isEmpty else { throw TesseraError(.invalidArgument) }
    guard id.count <= Path.maximumBytes else { throw TesseraError(.nameTooLong) }
    _ = try call(
      TarwinCall.sharedContainerOpen, address(id.baseAddress), UInt64(id.count), rights.rawValue,
      port.raw, key)
  }
}
