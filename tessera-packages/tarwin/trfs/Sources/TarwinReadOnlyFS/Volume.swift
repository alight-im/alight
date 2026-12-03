/// An immutable image or partition view pinned for the mount's lifetime.
/// Reads must fail on replacement; a node never aliases a different image.
public protocol VolumeMedia {
  var byteCount: UInt64 { get }
  func read(at: UInt64, count: Int) -> [UInt8]?
}

public enum VolumeError: Error {
  case invalidMedia, io, notFound, notDirectory, isDirectory, invalidName, tooLarge
}

public protocol ReadOnlyNode {
  var id: UInt64 { get }
  var name: String { get }
  var size: Int { get }
  var directory: Bool { get }
  var symlink: Bool { get }
}

extension ReadOnlyNode {
  public var symlink: Bool { false }
}

/// O(1) shape evidence collected while the immutable image is validated.
/// Counts use the volume format's data allocation unit and include the root node.
public struct ReadOnlyVolumeGeometry: Equatable {
  public let blockBytes: UInt64, totalBlocks: UInt64, freeBlocks: UInt64, totalNodes: UInt64
  public init?(blockBytes: UInt64, totalBlocks: UInt64, freeBlocks: UInt64, totalNodes: UInt64) {
    guard blockBytes != 0, blockBytes.nonzeroBitCount == 1, totalBlocks != 0,
      freeBlocks <= totalBlocks, totalNodes != 0
    else { return nil }
    self.blockBytes = blockBytes
    self.totalBlocks = totalBlocks
    self.freeBlocks = freeBlocks
    self.totalNodes = totalNodes
  }
}

public protocol ReadOnlyVolume {
  associatedtype Node: ReadOnlyNode
  static var maxNameBytes: UInt32 { get }
  var root: UInt64 { get }
  var geometry: ReadOnlyVolumeGeometry { get }
  func node(_ id: UInt64) throws -> Node
  func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64
  func entry(parent: UInt64, index: UInt64) throws -> Node?
  func bytes(node: UInt64, offset: UInt64, count: Int) throws -> [UInt8]
  /// Exact symlink target bytes, or nil when the node is not a link.
  /// Formats without links use the default implementation.
  func linkTarget(node: UInt64) throws -> [UInt8]?
}

extension ReadOnlyVolume {
  public func linkTarget(node: UInt64) throws -> [UInt8]? { nil }
}

/// A partition a writable server owns for the mount's lifetime. `write`
/// takes any byte range inside the partition: a medium over sectors reads
/// and rewrites the partial sectors at the range's ends itself. A write that
/// returned true is ordered before every later write; `flush` returns once
/// everything written so far is on stable media.
public protocol MutableVolumeMedia: VolumeMedia {
  mutating func write(at: UInt64, bytes: [UInt8]) -> Bool
  mutating func flush() -> Bool
}
