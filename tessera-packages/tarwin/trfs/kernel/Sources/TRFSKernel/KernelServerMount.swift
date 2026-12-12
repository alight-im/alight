import TRFS

/// One mounted file-system server's volume as the file calls use it
/// (Tarwin section 20.5): the volume, whose requests go to the server over
/// its ring pair, and the working storage one operation needs. Composition
/// builds one per mount in pinned storage and hands it to one operation at
/// a time, as it does a `KernelMount`.
@safe
public struct KernelServerMount<Link: FsServerLink>: ~Copyable {
  public var volume: ServerVolume<Link>
  /// The largest size a file on this mount may reach.
  public let fileSizeLimit: UInt64
  let path: UnsafeMutableRawBufferPointer
  let name: UnsafeMutableRawBufferPointer
  let other: UnsafeMutableRawBufferPointer
  /// The copied scatter/gather list of one user write: as on a TRFS mount,
  /// 1,024 entries of sixteen bytes. Validation, append gathering and the
  /// requests themselves use this kernel copy, so user memory cannot change
  /// the shape of one call between those steps. Unlike a TRFS mount there is
  /// no large path-walk scratch for this storage to overlap, while the bounce
  /// buffer is in use with the copied list throughout a write. The list
  /// therefore has its own pinned storage.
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
    pageBytes + nameBytes * 2 + scatterBytes + bounce
  }

  /// `scratch` is pinned kernel storage of `scratchBytes(bounce:)` bytes for
  /// some bounce size, aligned to 8, that outlives the mount and is reached
  /// only through it. It is none of the volume's stages: the server never
  /// has access to it.
  // Invariant: The caller's promise above, taken once; every sub-range below
  // is inside the count just checked.
  public init?(
    volume: consuming ServerVolume<Link>, fileSizeLimit: UInt64,
    scratch: UnsafeMutableRawBufferPointer
  ) {
    let fixed = Self.pageBytes + Self.nameBytes * 2 + Self.scatterBytes
    guard let base = scratch.baseAddress, scratch.count > fixed,
      (scratch.count - fixed) % Self.pageBytes == 0
    else { return nil }
    var at = 0
    unsafe path = UnsafeMutableRawBufferPointer(start: base + at, count: Self.pageBytes)
    at += Self.pageBytes
    unsafe name = UnsafeMutableRawBufferPointer(start: base + at, count: Self.nameBytes)
    at += Self.nameBytes
    unsafe other = UnsafeMutableRawBufferPointer(start: base + at, count: Self.nameBytes)
    at += Self.nameBytes
    unsafe scatter = UnsafeMutableRawBufferPointer(start: base + at, count: Self.scatterBytes)
    at += Self.scatterBytes
    unsafe bounce = UnsafeMutableRawBufferPointer(start: base + at, count: scratch.count - at)
    self.volume = volume
    self.fileSizeLimit = fileSizeLimit
  }
}
