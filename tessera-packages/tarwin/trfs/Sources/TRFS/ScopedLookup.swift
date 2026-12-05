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
@safe
public struct TrfsWalkStorage {
  public static var parentSlots: Int { 2048 }
  public static var byteCount: Int { parentSlots * 8 + 4096 + 4096 }
  private static var pathOffset: Int { parentSlots * 8 }
  private static var targetOffset: Int { pathOffset + 4096 }

  private let bytes: UnsafeMutableRawBufferPointer

  /// The backing must be pinned, eight-byte aligned and serialized with the
  /// volume walk using it. It remains mutable kernel scratch; no result borrows it.
  // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
  @unsafe public init?(bytes: UnsafeMutableRawBufferPointer) {
    guard bytes.count == Self.byteCount, let base = bytes.baseAddress,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    unsafe self.bytes = bytes
  }

  // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
  fileprivate var path: UnsafeMutableRawBufferPointer {
    unsafe UnsafeMutableRawBufferPointer(
      start: bytes.baseAddress!.advanced(by: Self.pathOffset), count: 4096)
  }
  // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
  fileprivate var target: UnsafeMutableBufferPointer<UInt8> {
    unsafe UnsafeMutableBufferPointer(
      start: bytes.baseAddress!.advanced(by: Self.targetOffset).assumingMemoryBound(to: UInt8.self),
      count: 4096)
  }
  // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
  fileprivate func parent(_ index: Int) -> UInt64 {
    unsafe bytes.load(fromByteOffset: index * 8, as: UInt64.self)
  }
  // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
  fileprivate func setParent(_ index: Int, _ value: UInt64) {
    unsafe bytes.storeBytes(of: value, toByteOffset: index * 8, as: UInt64.self)
  }
}

/// What a confined walk needs next: the entry of one name in one directory,
/// or nothing more.
public enum ScopedStep: Equatable {
  /// Look `ScopedWalk.name` up in this directory and `answer` with it.
  case lookup(parent: UInt64)
  case done(Walk)
}

/// The confined path walk of section 20.4, one lookup at a time, so that a
/// volume whose lookups are answered later (a file-system server, section
/// 20.5) resolves names by the same rule as a volume answered at once. The
/// walk never leaves `root`: a `..` above it and an absolute link target are
/// escapes, and links are followed at most 40 times.
///
/// `next` names the lookup the walk waits for and repeats it until `answer`
/// is called. For a symlink that is followed, the answerer first copies the
/// exact target bytes into `target` and passes their count in the Entry; a
/// count that does not describe a valid target fails the walk rather than
/// being trusted. The storage is the walk's until it is done.
public struct ScopedWalk {
  private let storage: TrfsWalkStorage
  private let followLinks: Bool
  private var pathCount = 0
  private var depth = 1
  private var links = 0
  private var at = 0
  private var nameStart = 0
  private var nameCount = 0
  private var last = false
  private var waiting = false
  private var result: Walk?

  /// The caller owns `relative` and keeps it live for this call only.
  // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
  public init(
    root: UInt64, relative: UnsafeRawBufferPointer, followLinks: Bool, storage: TrfsWalkStorage
  ) {
    self.storage = storage
    self.followLinks = followLinks
    if relative.count == 0 {
      result = .found(root)
      return
    }
    // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
    if unsafe relative.count > 4096 || relative[0] == 47 {
      result = .invalid
      return
    }
    // The public LibTessera path grammar is stricter than link contents.
    var component: Int = 0
    for i in 0..<(relative.count + 1) {
      // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
      if unsafe i == relative.count || relative[i] == 47 {
        let n = i - component
        if n <= 0 || n > 255 {
          result = .invalid
          return
        }
        // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
        if unsafe relative[component] == 46 && (n == 1 || (n == 2 && relative[component + 1] == 46)) {
          result = .invalid
          return
        }
        component = Int(i) + 1
      // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
      } else if unsafe relative[i] < 32 {
        result = .invalid
        return
      }
    }
    // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
    let path = unsafe storage.path
    // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
    for index in 0..<relative.count { unsafe path[index] = relative[index] }
    pathCount = relative.count
    storage.setParent(0, root)
  }

  /// The name of the pending lookup. Valid until `answer`.
  // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
  public var name: UnsafeRawBufferPointer {
    guard waiting, let base = unsafe storage.path.baseAddress else {
      return unsafe UnsafeRawBufferPointer(start: nil, count: 0)
    }
    return unsafe UnsafeRawBufferPointer(start: base.advanced(by: nameStart), count: nameCount)
  }

  /// Where the answerer puts a followed link's target.
  // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
  public var target: UnsafeMutableBufferPointer<UInt8> { unsafe storage.target }

  /// Whether the pending lookup names the path's last component.
  public var terminal: Bool { last }

  // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
  public mutating func next() -> ScopedStep {
    if let result { return .done(result) }
    if waiting { return .lookup(parent: storage.parent(depth - 1)) }
    // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
    let path = unsafe storage.path
    while at < pathCount {
      let start = at
      while unsafe at < pathCount && path[at] != 47 { at += 1 }
      last = at == pathCount
      let n = at - start
      at += 1
      if n < 1 || n > 255 { return finish(.invalid) }
      if unsafe n == 1 && path[start] == 46 { continue }
      if unsafe n == 2 && path[start] == 46 && path[start + 1] == 46 {
        if depth == 1 { return finish(.escape) }
        depth -= 1
        continue
      }
      for i in start..<(start + n) where unsafe path[i] < 32 { return finish(.invalid) }
      nameStart = start
      nameCount = n
      waiting = true
      return .lookup(parent: storage.parent(depth - 1))
    }
    return finish(.found(storage.parent(depth - 1)))
  }

  private mutating func finish(_ walk: Walk) -> ScopedStep {
    result = walk
    return .done(walk)
  }

  /// The entry of the pending lookup. Without a pending lookup it changes
  /// nothing.
  // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
  public mutating func answer(_ entry: Entry) {
    guard waiting, result == nil else { return }
    waiting = false
    // Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
    let path = unsafe storage.path
    let target = unsafe storage.target
    switch entry {
    case .damaged: result = .damaged
    case .missing: result = .notFound
    case .file(let id): result = last ? .found(id) : .notDirectory
    case .directory(let id):
      if last {
        result = .found(id)
      } else if depth >= TrfsWalkStorage.parentSlots {
        result = .invalid
      } else {
        storage.setParent(depth, id)
        depth += 1
      }
    case .symlink(let id, let targetCount):
      // A no-follow lookup names a terminal link itself. Links in interior
      // components still cannot be traversed without following them.
      if !followLinks {
        result = last ? .found(id) : .notDirectory
        return
      }
      if links >= 40 {
        result = .loop
        return
      }
      links += 1
      if targetCount <= 0 || targetCount > 4096 {
        result = .invalid
        return
      }
      if unsafe target[0] == 47 {
        result = .escape
        return
      }
      if unsafe target[targetCount - 1] == 47 {
        result = .invalid
        return
      }
      var targetComponent = 0
      var targetIndex = 0
      while targetIndex <= targetCount {
        if unsafe targetIndex == targetCount || target[targetIndex] == 47 {
          let count = targetIndex - targetComponent
          if count == 0 || count > 255 {
            result = .invalid
            return
          }
          targetComponent = targetIndex + 1
        } else if unsafe target[targetIndex] < 32 {
          result = .invalid
          return
        }
        targetIndex += 1
      }

      let remainder = last ? 0 : pathCount - at
      let expanded = last ? targetCount : targetCount + 1 + remainder
      if expanded > 4096 {
        result = .invalid
        return
      }
      if !last {
        // Move the not-yet-consumed suffix first; the target and current-path
        // buffers are distinct, but the suffix's old and new positions inside
        // the current path can overlap in either direction. Copy toward the
        // side that has not yet been read, exactly as memmove does.
        let source = at
        let destination = targetCount + 1
        if destination < source {
          for index in 0..<remainder { unsafe path[destination + index] = path[source + index] }
        } else if destination > source {
          var index = remainder
          while index > 0 {
            index -= 1
            unsafe path[destination + index] = path[source + index]
          }
        }
        unsafe path[targetCount] = 47
      }
      for index in 0..<targetCount { unsafe path[index] = target[index] }
      pathCount = expanded
      at = 0
    }
  }
}

/// Resolve a public relative path without heap storage, on a volume whose
/// lookups are answered at once: `ScopedWalk` run to its end. `lookup`
/// receives a borrowed name in the current-path buffer. For a symlink it
/// copies the exact target bytes into the supplied target buffer and returns
/// their length in the Entry. The caller owns the input bytes and keeps them
/// live for the call.
// Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
public func scopedLookupBytes(
  _ root: UInt64, relative: UnsafeRawBufferPointer, followLinks: Bool, storage: TrfsWalkStorage,
  lookup: (UInt64, UnsafeRawBufferPointer, UnsafeMutableBufferPointer<UInt8>) -> Entry
) -> Walk {
  var walk = unsafe ScopedWalk(
    root: root, relative: relative, followLinks: followLinks, storage: storage)
  while true {
    switch walk.next() {
    case .done(let result): return result
    case .lookup(let parent): unsafe walk.answer(lookup(parent, walk.name, walk.target))
    }
  }
}

#if !hasFeature(Embedded)
/// Hosted compatibility wrapper. Kernel composition calls scopedLookupBytes
/// directly so path memory and lifetime remain explicit.
// Invariant: walk scratch is pinned and exclusive; component, parent and target indexes stay bounded.
public func scopedLookup(
  _ root: UInt64, _ relative: [UInt8], _ followLinks: Bool, storage: TrfsWalkStorage,
  lookup: (UInt64, UnsafeRawBufferPointer, UnsafeMutableBufferPointer<UInt8>) -> Entry
) -> Walk {
  relative.withUnsafeBytes { bytes in
    unsafe scopedLookupBytes(
      root, relative: bytes, followLinks: followLinks, storage: storage, lookup: lookup)
  }
}
#endif
