/// Private A.5 metadata (not a public NodeInfo): a volume-local node, size,
/// type and a single name in bytes (the mount validates its filename encoding). Only the mount may turn a node into a handle.
public enum FsNodeType: UInt8 {
  case file = 0
  case directory = 1
  case symlink = 2
}

public struct FsEntry: Equatable {
  public let id: UInt64, size: UInt64, type: FsNodeType, name: [UInt8]
  public var directory: Bool { type == .directory }
  public var symlink: Bool { type == .symlink }
  public init?(id: UInt64, size: UInt64, type: FsNodeType, name: [UInt8]) {
    guard id != 0, name.count <= 255, !name.contains(0), !name.contains(47), name != [46],
      name != [46, 46]
    else { return nil }
    self.id = id
    self.size = size
    self.type = type
    self.name = name
  }
  public init?(id: UInt64, size: UInt64, directory: Bool, name: [UInt8]) {
    self.init(id: id, size: size, type: directory ? .directory : .file, name: name)
  }
  public func bytes() -> [UInt8] {
    var b = [UInt8](repeating: 0, count: 24)
    for i in 0..<8 {
      b[i] = UInt8(truncatingIfNeeded: id >> (i * 8))
      b[i + 8] = UInt8(truncatingIfNeeded: size >> (i * 8))
    }
    b[16] = type.rawValue
    b[17] = UInt8(name.count)
    return b + name
  }
  public init?(bytes b: [UInt8]) {
    guard b.count >= 24, b.count == 24 + Int(b[17]), let type = FsNodeType(rawValue: b[16]),
      b[18..<24].allSatisfy({ $0 == 0 })
    else { return nil }
    var id: UInt64 = 0
    var size: UInt64 = 0
    for i in 0..<8 {
      id |= UInt64(b[i]) << (8 * i)
      size |= UInt64(b[i + 8]) << (8 * i)
    }
    self.init(id: id, size: size, type: type, name: Array(b[24...]))
  }
}

/// Private fixed-size statFileSystem payload. Counts are volume-format data
/// allocation units, not bytes and not host filesystem blocks. Bit zero of
/// flags is read-only; every other flag bit is currently reserved zero.
public struct FsVolumeStatistics: Equatable {
  public static let readOnly: UInt64 = 1
  public let blockBytes: UInt64
  public let totalBlocks: UInt64
  public let freeBlocks: UInt64
  public let availableBlocks: UInt64
  public let totalNodes: UInt64
  public let freeNodes: UInt64
  public let flags: UInt64
  public let maxNameBytes: UInt64

  public init?(
    blockBytes: UInt64, totalBlocks: UInt64, freeBlocks: UInt64, availableBlocks: UInt64,
    totalNodes: UInt64, freeNodes: UInt64, flags: UInt64, maxNameBytes: UInt64
  ) {
    guard blockBytes != 0, blockBytes.nonzeroBitCount == 1, totalBlocks != 0,
      freeBlocks <= totalBlocks, availableBlocks <= freeBlocks, totalNodes != 0,
      freeNodes <= totalNodes, flags & ~Self.readOnly == 0, (1...255).contains(maxNameBytes)
    else { return nil }
    self.blockBytes = blockBytes
    self.totalBlocks = totalBlocks
    self.freeBlocks = freeBlocks
    self.availableBlocks = availableBlocks
    self.totalNodes = totalNodes
    self.freeNodes = freeNodes
    self.flags = flags
    self.maxNameBytes = maxNameBytes
  }

  private static func put(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
    for i in 0..<8 { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> (i * 8)) }
  }
  private static func get(_ bytes: [UInt8], at offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<8 { value |= UInt64(bytes[offset + i]) << (i * 8) }
    return value
  }

  public func bytes() -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 64)
    let values = [
      blockBytes, totalBlocks, freeBlocks, availableBlocks,
      totalNodes, freeNodes, flags, maxNameBytes,
    ]
    for (index, value) in values.enumerated() { Self.put(value, into: &out, at: index * 8) }
    return out
  }

  public init?(bytes: [UInt8]) {
    guard bytes.count == 64 else { return nil }
    self.init(
      blockBytes: Self.get(bytes, at: 0), totalBlocks: Self.get(bytes, at: 8),
      freeBlocks: Self.get(bytes, at: 16), availableBlocks: Self.get(bytes, at: 24),
      totalNodes: Self.get(bytes, at: 32), freeNodes: Self.get(bytes, at: 40),
      flags: Self.get(bytes, at: 48), maxNameBytes: Self.get(bytes, at: 56))
  }
}
