/// Private A.5 metadata (not a public NodeInfo): a volume-local node, size,
/// type and a single name in bytes (the mount validates its filename encoding).
/// Only the mount may turn a node into a handle. The kernel representation is
/// fixed storage: a wire entry never allocates while being encoded, decoded or
/// compared. Hosted convenience arrays are outside the Embedded kernel build.
public enum FsNodeType: UInt8 {
  case file = 0
  case directory = 1
  case symlink = 2
}

public struct FsEntry: Equatable {
  public static let maximumNameBytes = 255

  public let id: UInt64
  public let size: UInt64
  public let type: FsNodeType
  public let nameLength: UInt8
  private var nameStorage: InlineArray<255, UInt8>

  public var directory: Bool { type == .directory }
  public var symlink: Bool { type == .symlink }
  public var nameCount: Int { Int(nameLength) }
  public var encodedCount: Int { 24 + nameCount }

  public init?(
    id: UInt64, size: UInt64, type: FsNodeType, nameBytes name: UnsafeBufferPointer<UInt8>
  ) {
    guard id != 0, name.count <= Self.maximumNameBytes else { return nil }
    for byte in name where byte == 0 || byte == 47 { return nil }
    guard !(name.count == 1 && name[0] == 46),
      !(name.count == 2 && name[0] == 46 && name[1] == 46)
    else { return nil }
    self.id = id
    self.size = size
    self.type = type
    self.nameLength = UInt8(name.count)
    self.nameStorage = InlineArray(repeating: 0)
    for index in 0..<name.count { nameStorage[index] = name[index] }
  }

  public init?(
    id: UInt64, size: UInt64, directory: Bool, nameBytes name: UnsafeBufferPointer<UInt8>
  ) {
    self.init(id: id, size: size, type: directory ? .directory : .file, nameBytes: name)
  }

  /// Borrow exactly the live name bytes. The pointer is valid only for the
  /// duration of `body`; no copy is made and no allocation is required.
  public func withNameBytes<R>(_ body: (UnsafeBufferPointer<UInt8>) -> R) -> R {
    withUnsafeBytes(of: nameStorage) { raw in
      body(
        UnsafeBufferPointer(
          start: raw.baseAddress?.assumingMemoryBound(to: UInt8.self), count: nameCount))
    }
  }

  /// Encode the canonical 24-byte fixed header followed by the exact name.
  /// Every fixed byte, including reserved bytes, is written so stale caller
  /// memory cannot become wire data. Returns the produced byte count.
  public func encode(into output: UnsafeMutableBufferPointer<UInt8>) -> Int? {
    guard output.count >= encodedCount else { return nil }
    for index in 0..<24 { output[index] = 0 }
    for index in 0..<8 {
      output[index] = UInt8(truncatingIfNeeded: id >> (index * 8))
      output[index + 8] = UInt8(truncatingIfNeeded: size >> (index * 8))
    }
    output[16] = type.rawValue
    output[17] = nameLength
    for index in 0..<nameCount { output[24 + index] = nameStorage[index] }
    return encodedCount
  }

  /// Decode exactly one entry. Reserved bytes are part of the wire contract;
  /// nonzero padding is malformed rather than skipped.
  public init?(bytes input: UnsafeBufferPointer<UInt8>) {
    guard input.count >= 24, input.count == 24 + Int(input[17]),
      let type = FsNodeType(rawValue: input[16])
    else { return nil }
    for index in 18..<24 where input[index] != 0 { return nil }
    var id: UInt64 = 0
    var size: UInt64 = 0
    for index in 0..<8 {
      id |= UInt64(input[index]) << (index * 8)
      size |= UInt64(input[index + 8]) << (index * 8)
    }
    self.init(
      id: id, size: size, type: type,
      nameBytes: UnsafeBufferPointer(rebasing: input[24...]))
  }

  public static func == (left: Self, right: Self) -> Bool {
    guard left.id == right.id, left.size == right.size, left.type == right.type,
      left.nameLength == right.nameLength
    else { return false }
    for index in 0..<left.nameCount where left.nameStorage[index] != right.nameStorage[index] {
      return false
    }
    return true
  }
}

#if !hasFeature(Embedded)
extension FsEntry {
  /// Hosted compatibility view for user-space servers and tests. Kernel code
  /// uses `withNameBytes` or indexes through that closure instead.
  public var name: [UInt8] {
    withNameBytes { bytes in
      var output: [UInt8] = []
      output.reserveCapacity(bytes.count)
      for byte in bytes { output.append(byte) }
      return output
    }
  }

  public init?(id: UInt64, size: UInt64, type: FsNodeType, name: [UInt8]) {
    guard let value = name.withUnsafeBufferPointer({
      Self(id: id, size: size, type: type, nameBytes: $0)
    }) else { return nil }
    self = value
  }

  public init?(id: UInt64, size: UInt64, directory: Bool, name: [UInt8]) {
    guard let value = name.withUnsafeBufferPointer({
      Self(id: id, size: size, directory: directory, nameBytes: $0)
    }) else { return nil }
    self = value
  }

  public func bytes() -> [UInt8] {
    var output = [UInt8](repeating: 0, count: encodedCount)
    let written = output.withUnsafeMutableBufferPointer { encode(into: $0) }
    return written == encodedCount ? output : []
  }

  public init?(bytes input: [UInt8]) {
    guard let value = input.withUnsafeBufferPointer({ Self(bytes: $0) }) else { return nil }
    self = value
  }
}
#endif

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

  private static func put(_ value: UInt64, into bytes: UnsafeMutableBufferPointer<UInt8>, at offset: Int) {
    for index in 0..<8 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
  }
  private static func get(_ bytes: UnsafeBufferPointer<UInt8>, at offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { value |= UInt64(bytes[offset + index]) << (index * 8) }
    return value
  }

  /// Write the exact 64-byte payload without allocating. Every byte is
  /// written; there is no trailing caller-controlled padding.
  public func encode(into output: UnsafeMutableBufferPointer<UInt8>) -> Bool {
    guard output.count == 64 else { return false }
    Self.put(blockBytes, into: output, at: 0)
    Self.put(totalBlocks, into: output, at: 8)
    Self.put(freeBlocks, into: output, at: 16)
    Self.put(availableBlocks, into: output, at: 24)
    Self.put(totalNodes, into: output, at: 32)
    Self.put(freeNodes, into: output, at: 40)
    Self.put(flags, into: output, at: 48)
    Self.put(maxNameBytes, into: output, at: 56)
    return true
  }

  public init?(bytes input: UnsafeBufferPointer<UInt8>) {
    guard input.count == 64 else { return nil }
    self.init(
      blockBytes: Self.get(input, at: 0), totalBlocks: Self.get(input, at: 8),
      freeBlocks: Self.get(input, at: 16), availableBlocks: Self.get(input, at: 24),
      totalNodes: Self.get(input, at: 32), freeNodes: Self.get(input, at: 40),
      flags: Self.get(input, at: 48), maxNameBytes: Self.get(input, at: 56))
  }
}

#if !hasFeature(Embedded)
extension FsVolumeStatistics {
  public func bytes() -> [UInt8] {
    var output = [UInt8](repeating: 0, count: 64)
    let encoded = output.withUnsafeMutableBufferPointer { encode(into: $0) }
    return encoded ? output : []
  }

  public init?(bytes input: [UInt8]) {
    guard let value = input.withUnsafeBufferPointer({ Self(bytes: $0) }) else { return nil }
    self = value
  }
}
#endif
