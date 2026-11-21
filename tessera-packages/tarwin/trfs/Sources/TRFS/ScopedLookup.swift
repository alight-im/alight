// IDs are local to the volume bound to the lookup callback, never kernel
// handles. The namespace read lock (or a stable snapshot) spans the walk.
public enum Entry: Equatable {
  case directory(UInt64)
  case file(UInt64)
  /// A symlink object and the exact target byte count copied by the lookup
  /// callback into the walk storage's target buffer.
  case symlink(UInt64, Int)
  case missing
  case damaged
}
public enum Walk: Equatable {
  case found(UInt64)
  case notFound
  case notDirectory
  case invalid
  case escape
  case loop
  case damaged
}

/// Caller-pinned scratch for one serialized confined path walk. The exact
/// worst case follows the format rather than an arbitrary depth limit: a
/// 4,096-byte path can name 2,047 interior one-byte components before its
/// terminal component, so the parent stack carries the root plus 2,047
/// interior directory IDs. Symlink expansion uses one
/// current-path buffer and one target buffer; neither buffer is a copy that
/// escapes the walk.
public struct TrfsWalkStorage {
  public static var parentSlots: Int { 2048 }
  public static var byteCount: Int { parentSlots * 8 + 4096 + 4096 }
  private static var pathOffset: Int { parentSlots * 8 }
  private static var targetOffset: Int { pathOffset + 4096 }

  private let bytes: UnsafeMutableRawBufferPointer

  /// The backing must be pinned, eight-byte aligned and serialized with the
  /// volume walk using it. It remains mutable kernel scratch; no result borrows it.
  public init?(bytes: UnsafeMutableRawBufferPointer) {
    guard bytes.count == Self.byteCount, let base = bytes.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    self.bytes = bytes
  }

  fileprivate var path: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: bytes.baseAddress!.advanced(by: Self.pathOffset), count: 4096)
  }
  fileprivate var target: UnsafeMutableBufferPointer<UInt8> {
    UnsafeMutableBufferPointer(
      start: bytes.baseAddress!.advanced(by: Self.targetOffset).assumingMemoryBound(to: UInt8.self),
      count: 4096)
  }
  fileprivate func parent(_ index: Int) -> UInt64 {
    bytes.load(fromByteOffset: index * 8, as: UInt64.self)
  }
  fileprivate func setParent(_ index: Int, _ value: UInt64) {
    bytes.storeBytes(of: value, toByteOffset: index * 8, as: UInt64.self)
  }
}

/// Resolve a public relative path without heap storage. `lookup` receives a
/// borrowed name in the current-path buffer. For a symlink it copies the exact
/// target bytes into the supplied target buffer and returns their length in
/// the Entry; returning a length that does not describe a valid target fails
/// the walk rather than being trusted.
/// Kernel spelling of the confined walk. The caller owns the input bytes and
/// keeps them live for the call; no array or other heap representation is
/// needed by the resolver itself.
public func scopedLookupBytes(
  _ root: UInt64, relative: UnsafeRawBufferPointer, followLinks: Bool, storage: TrfsWalkStorage,
  lookup: (UInt64, UnsafeRawBufferPointer, UnsafeMutableBufferPointer<UInt8>) -> Entry
) -> Walk {
  if relative.count == 0 { return .found(root) }
  if relative.count > 4096 || relative[0] == 47 { return .invalid }
  // The public LibTessera path grammar is stricter than link contents.
  var component: Int = 0
  for i in 0..<(relative.count + 1) {
    if i == relative.count || relative[i] == 47 {
      let n = i - component
      if n <= 0 || n > 255 { return .invalid }
      if relative[component] == 46 && (n == 1 || (n == 2 && relative[component + 1] == 46)) {
        return .invalid
      }
      component = Int(i) + 1
    } else if relative[i] < 32 {
      return .invalid
    }
  }

  let path = storage.path
  let target = storage.target
  for index in 0..<relative.count { path[index] = relative[index] }
  var pathCount = relative.count
  storage.setParent(0, root)
  var depth = 1
  var links = 0
  var at = 0
  while at < pathCount {
    let start = at
    while at < pathCount && path[at] != 47 { at += 1 }
    let last = at == pathCount
    let n = at - start
    at += 1
    if n < 1 || n > 255 { return .invalid }
    if n == 1 && path[start] == 46 { continue }
    if n == 2 && path[start] == 46 && path[start + 1] == 46 {
      if depth == 1 { return .escape }
      depth -= 1
      continue
    }
    for i in start..<(start + n) where path[i] < 32 { return .invalid }
    guard let pathBase = path.baseAddress else { return .invalid }
    let name = UnsafeRawBufferPointer(start: pathBase.advanced(by: start), count: n)
    switch lookup(storage.parent(depth - 1), name, target) {
    case .damaged: return .damaged
    case .missing: return .notFound
    case .file(let id):
      if !last { return .notDirectory }
      return .found(id)
    case .directory(let id):
      if last { return .found(id) }
      if depth >= TrfsWalkStorage.parentSlots { return .invalid }
      storage.setParent(depth, id)
      depth += 1
    case .symlink(let id, let targetCount):
      // A no-follow lookup names a terminal link itself. Links in interior
      // components still cannot be traversed without following them.
      if !followLinks { return last ? .found(id) : .notDirectory }
      if links >= 40 { return .loop }
      links += 1
      if targetCount == 0 || targetCount > 4096 { return .invalid }
      if target[0] == 47 { return .escape }
      if target[targetCount - 1] == 47 { return .invalid }
      var targetComponent = 0
      var targetIndex = 0
      while targetIndex <= targetCount {
        if targetIndex == targetCount || target[targetIndex] == 47 {
          let count = targetIndex - targetComponent
          if count == 0 || count > 255 { return .invalid }
          targetComponent = targetIndex + 1
        } else if target[targetIndex] < 32 {
          return .invalid
        }
        targetIndex += 1
      }

      let remainder = last ? 0 : pathCount - at
      let expanded = last ? targetCount : targetCount + 1 + remainder
      if expanded > 4096 { return .invalid }
      if !last {
        // Move the not-yet-consumed suffix first; the target and current-path
        // buffers are distinct, but the suffix's old and new positions inside
        // the current path can overlap in either direction. Copy toward the
        // side that has not yet been read, exactly as memmove does.
        let source = at
        let destination = targetCount + 1
        if destination < source {
          for index in 0..<remainder { path[destination + index] = path[source + index] }
        } else if destination > source {
          var index = remainder
          while index > 0 {
            index -= 1
            path[destination + index] = path[source + index]
          }
        }
        path[targetCount] = 47
      }
      for index in 0..<targetCount { path[index] = target[index] }
      pathCount = expanded
      at = 0
    }
  }
  return .found(storage.parent(depth - 1))
}

#if !hasFeature(Embedded)
/// Hosted compatibility wrapper. Kernel composition calls scopedLookupBytes
/// directly so path memory and lifetime remain explicit.
public func scopedLookup(
  _ root: UInt64, _ relative: [UInt8], _ followLinks: Bool, storage: TrfsWalkStorage,
  lookup: (UInt64, UnsafeRawBufferPointer, UnsafeMutableBufferPointer<UInt8>) -> Entry
) -> Walk {
  relative.withUnsafeBytes { bytes in
    scopedLookupBytes(
      root, relative: bytes, followLinks: followLinks, storage: storage, lookup: lookup)
  }
}
#endif
