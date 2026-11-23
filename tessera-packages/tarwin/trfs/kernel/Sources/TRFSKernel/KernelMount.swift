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
  let bounce: UnsafeMutableRawBufferPointer

  static var pageBytes: Int { 4096 }
  static var nameBytes: Int { 256 }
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
    guard let base = unsafe scratch.baseAddress, scratch.count > fixed,
      (scratch.count - fixed) % Self.pageBytes == 0,
      let walk = unsafe TrfsWalkStorage(
        bytes: UnsafeMutableRawBufferPointer(start: base, count: TrfsWalkStorage.byteCount))
    else { return nil }
    var at = TrfsWalkStorage.byteCount
    self.walk = walk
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
