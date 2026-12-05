/// Trusted VM bindings. Lookup is relative to this mount's immutable snapshot,
/// not a user-supplied inode number. Private frame mappings remain pinned
/// until release, which scrubs them even after a partially failed load.
public protocol TrfsSnapshotFrames {
  func file(for object: UInt64) -> UInt64?
  func mayWrite(_ object: UInt64) -> Bool
  mutating func acquire(_ bytes: UInt64) -> UInt64?
  func mapping(_ physical: UInt64) -> UnsafeMutableRawBufferPointer?
  mutating func release(_ physical: UInt64, bytes: UInt64)
}
extension TrfsSnapshotFrames {
  public func mayWrite(_ object: UInt64) -> Bool { false }
}

/// The volume and snapshot outlive the pager; hold its sleepable mount lock
/// over every fault. No version substitution between validating size and load.
@safe
public struct TrfsSnapshotStore<M: TrfsMedia, F: TrfsSnapshotFrames>: TrfsPageStore {
  private let volume: UnsafePointer<TrfsVolume<M>>, writer: UnsafeMutablePointer<TrfsVolume<M>>?
  private var root: TrfsSnapshot
  private var binding: TrfsPublication?
  private var frames: F
  // Invariant: volume, writer and frame mappings stay pinned; copies remain inside the frame and extent.
  @unsafe public init(volume: UnsafePointer<TrfsVolume<M>>, root: TrfsSnapshot, frames: F) {
    unsafe self.volume = volume
    unsafe self.writer = nil
    self.root = root
    self.frames = frames
  }
  /// Exclusive, serialized writable mount. This store owns its committed head;
  /// changes made through any other publisher invalidate it, never rebase dirty data.
  // Invariant: volume, writer and frame mappings stay pinned; copies remain inside the frame and extent.
  @unsafe public init?(writer: UnsafeMutablePointer<TrfsVolume<M>>, frames: F) {
    guard unsafe writer.pointee.canPublish, let current = unsafe writer.pointee.publication else { return nil }
    unsafe self.volume = UnsafePointer(writer)
    unsafe self.writer = writer
    self.root = current.root
    self.binding = current
    self.frames = frames
  }
  // Invariant: volume, writer and frame mappings stay pinned; copies remain inside the frame and extent.
  private var current: Bool {
    guard let writer = unsafe writer else { return true }
    return unsafe binding != nil && writer.pointee.publication == binding
  }
  // Invariant: volume, writer and frame mappings stay pinned; copies remain inside the frame and extent.
  public func mayFault(object: UInt64, write: Bool) -> Bool {
    current && (!write || (unsafe writer?.pointee.canPublish == true && frames.mayWrite(object)))
      && frames.file(for: object) != nil
  }
  public mutating func acquireFrame(bytes: UInt64) -> UInt64? { frames.acquire(bytes) }
  // Invariant: volume, writer and frame mappings stay pinned; copies remain inside the frame and extent.
  public func load(object: UInt64, offset: UInt64, valid: UInt64, into frame: UInt64) -> Bool {
    guard current, let file = frames.file(for: object), let dst = unsafe frames.mapping(frame),
      dst.count == 4096 || dst.count == 16384, offset % UInt64(dst.count) == 0,
      let size = unsafe volume.pointee.length(file, in: root), offset < size,
      valid == min(size - offset, UInt64(dst.count))
    else { return false }
    var n = 0
    while n < Int(valid) {
      let part = unsafe UnsafeMutableRawBufferPointer(rebasing: dst[n..<(n + 4096)])
      guard
        unsafe volume.pointee.readPage(file, index: (offset + UInt64(n)) / 4096, in: root, into: part)
          == min(4096, Int(valid) - n)
      else {
        // A frame that cannot be published must not retain a prefix of the
        // file pages already read into it. Scrub at the store boundary too;
        // the pager's release path is a second line of erasure, not the only
        // one.
        for index in dst.indices { unsafe dst[index] = 0 }
        return false
      }
      n += 4096
    }
    return true
  }
  // Invariant: volume, writer and frame mappings stay pinned; copies remain inside the frame and extent.
  public func clear(frame: UInt64, from: UInt64, to: UInt64) {
    guard let dst = unsafe frames.mapping(frame), from <= to, to <= dst.count else { return }
    for i in Int(from)..<Int(to) { unsafe dst[i] = 0 }
  }
  // Invariant: volume, writer and frame mappings stay pinned; copies remain inside the frame and extent.
  public mutating func store(object: UInt64, offset: UInt64, valid: UInt64, from frame: UInt64)
    -> Bool
  {
    // Invariant: volume, writer and frame mappings stay pinned; copies remain inside the frame and extent.
    guard let writer = unsafe writer, let binding, mayFault(object: object, write: true),
      let file = frames.file(for: object),
      let src = unsafe frames.mapping(frame), src.count == 4096 || src.count == 16384,
      offset % UInt64(src.count) == 0, let size = unsafe volume.pointee.length(file, in: root),
      offset < size, valid == min(size - offset, UInt64(src.count)),
      unsafe writer.pointee.writeFrame(
        file, index: offset / 4096,
        bytes: .init(rebasing: UnsafeRawBufferPointer(src)[..<Int(valid)]), expected: binding),
      let next = unsafe writer.pointee.publication
    else { return false }
    self.binding = next
    root = next.root
    return true
  }
  public mutating func releaseFrame(_ frame: UInt64, bytes: UInt64) {
    frames.release(frame, bytes: bytes)
  }
}
