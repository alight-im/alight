import TRFS

/// One mounted TRFS volume as the file calls use it: the volume, the
/// namespace that enforces capabilities on it, and the working storage one
/// operation needs. Composition builds one per mount in pinned storage and
/// hands it to one operation at a time, so the storage is never shared
/// between two operations.
@safe
public struct KernelMount<Media: TrfsMedia>: ~Copyable {
  public var volume: TrfsVolume<Media>
  public let namespace: TrfsNamespace
  /// The largest size a file on this mount may reach.
  public let fileSizeLimit: UInt64
  let walk: TrfsWalkStorage
  let merge: UnsafeMutableRawBufferPointer
  let path: UnsafeMutableRawBufferPointer
  let name: UnsafeMutableRawBufferPointer
  /// The copied scatter/gather list of one user I/O call: 1,024 entries of
  /// one pointer and one byte count, the Appendix A.3 bound. Copying it once
  /// means validation and the write's single transaction read the same list;
  /// user memory cannot change the shape after validation. This storage
  /// overlaps the walk scratch: both are serialized mount scratch, a data
  /// operation never performs a path walk, and neither scratch carries state
  /// across operations. The overlap keeps the maximum-list copy from adding
  /// 16 KiB to every mount.
  let scatter: UnsafeMutableRawBufferPointer
  let bounce: UnsafeMutableRawBufferPointer

  static var pageBytes: Int { 4096 }
  static var nameBytes: Int { 256 }
  static var scatterEntries: Int { 1024 }
  static var scatterBytes: Int { scatterEntries * 16 }
  /// The working storage a mount needs to move `bounce` bytes per step
  /// between a file and user memory. `bounce` is a positive multiple of
  /// the page size.
  public static func scratchBytes(bounce: Int) -> Int {
    TrfsWalkStorage.byteCount + pageBytes * 2 + nameBytes + bounce
  }

  /// `scratch` is pinned kernel storage of `scratchBytes(bounce:)` bytes for
  /// some bounce size, aligned to 8, that outlives the mount and is reached
  /// only through it.
  // Invariant: The caller's promise above, taken once; every sub-range below
  // is inside the count just checked.
  public init?(
    volume: consuming TrfsVolume<Media>, namespace: TrfsNamespace, fileSizeLimit: UInt64,
    scratch: UnsafeMutableRawBufferPointer
  ) {
    let fixed = TrfsWalkStorage.byteCount + Self.pageBytes * 2 + Self.nameBytes
    guard let base = scratch.baseAddress, scratch.count > fixed,
      (scratch.count - fixed) % Self.pageBytes == 0,
      Self.scatterBytes <= TrfsWalkStorage.byteCount,
      let walk = unsafe TrfsWalkStorage(
        bytes: UnsafeMutableRawBufferPointer(start: base, count: TrfsWalkStorage.byteCount))
    else { return nil }
    var at = TrfsWalkStorage.byteCount
    self.walk = walk
    unsafe scatter = UnsafeMutableRawBufferPointer(start: base, count: Self.scatterBytes)
    unsafe merge = UnsafeMutableRawBufferPointer(start: base + at, count: Self.pageBytes)
    at += Self.pageBytes
    unsafe path = UnsafeMutableRawBufferPointer(start: base + at, count: Self.pageBytes)
    at += Self.pageBytes
    unsafe name = UnsafeMutableRawBufferPointer(start: base + at, count: Self.nameBytes)
    at += Self.nameBytes
    unsafe bounce = UnsafeMutableRawBufferPointer(start: base + at, count: scratch.count - at)
    self.volume = volume
    self.namespace = namespace
    self.fileSizeLimit = fileSizeLimit
  }
}
