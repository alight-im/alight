// The caller serializes volume access. The private 4 KiB scratch page stays
// mapped and exclusive until the volume is released; it is never driver DMA.
public protocol TrfsMedia {
  var blocks: UInt64 { get }
  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool
  func flush() -> Bool
}

public struct TrfsDigest: Equatable {
  fileprivate let a, b, c, d: UInt64
  public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count == 32 else { return nil }
    self.init(bytes, 0)
  }
  fileprivate init(_ bytes: UnsafeRawBufferPointer, _ at: Int) {
    a = bytes.word(at)
    b = bytes.word(at + 8)
    c = bytes.word(at + 16)
    d = bytes.word(at + 24)
  }
  private init() {
    a = 0
    b = 0
    c = 0
    d = 0
  }
  fileprivate static var zero: Self { Self() }
  public func encode(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard bytes.count == 32 else { return false }
    put(bytes, 0)
    return true
  }
  fileprivate func put(_ p: UnsafeMutableRawBufferPointer, _ at: Int) {
    p.put(at, a)
    p.put(at + 8, b)
    p.put(at + 16, c)
    p.put(at + 24, d)
  }
}

extension UnsafeRawBufferPointer {
  // All callers have checked the exact sector size or 32-byte digest width.
  fileprivate func word(_ at: Int) -> UInt64 {
    UInt64(littleEndian: loadUnaligned(fromByteOffset: at, as: UInt64.self))
  }
}
extension UnsafeMutableRawBufferPointer {
  fileprivate func put(_ at: Int, _ value: UInt64) {
    storeBytes(of: value.littleEndian, toByteOffset: at, as: UInt64.self)
  }
}

public struct TrfsSnapshot: Equatable {
  public let digest: TrfsDigest
  fileprivate let block: UInt64
  fileprivate init(_ block: UInt64, _ digest: TrfsDigest) {
    self.block = block
    self.digest = digest
  }
  fileprivate init(_ p: UnsafeRawBufferPointer, _ at: Int) {
    self.init(p.word(at), TrfsDigest(p, at + 8))
  }
  fileprivate static var empty: Self { Self(0, .zero) }
  fileprivate func put(_ p: UnsafeMutableRawBufferPointer, _ at: Int) {
    p.put(at, block)
    digest.put(p, at + 8)
  }
  fileprivate func valid(before end: UInt64) -> Bool {
    self == .empty || (block >= 2 && block < end && digest != .zero)
  }
}
private struct Anchor {
  var generation: UInt64, tail: UInt64, head: TrfsSnapshot
}
/// In-memory write binding, not a wire type. The same immutable root may
/// be published again by a branch or reopened after an uncertain flush.
struct TrfsPublication: Equatable {
  fileprivate let mount, generation: UInt64
  let root: TrfsSnapshot
}
public enum TrfsLookup: Equatable {
  case absent
  case file(UInt64)
  case directory(UInt64)
  case symlink(UInt64)
  case damaged
}
public enum TrfsNodeKind: UInt8 {
  case file = 1
  case directory = 2
  case symlink = 3
}

public enum TrfsRenameMode { case noReplace, replace, exchange }
private enum TrfsParentLookup: Equatable {
  case absent
  case damaged
  case parent(UInt64)
}
public enum TrfsResizeResult: Equatable { case ok, busy, outOfRange, noSpace, failed }
/// Classifies the root cause of the most recent failed publication attempt.
/// The distinction is observable at the capability boundary: running out of
/// never-reused v1 sectors is NoSpace, while media and integrity failures are
/// operation failures. Every attempted mutation starts a fresh diagnosis.
public enum TrfsVolumeFailure: Equatable { case spaceExhausted, media }
/// One live directory entry in a selected immutable snapshot. IDs remain
/// volume-local facts, never capabilities; the namespace layer checks rights
/// before exposing or resolving them.
public struct TrfsDirectoryEntry: Equatable {
  public let id: UInt64
  public let kind: TrfsNodeKind
  public let name: [UInt8]
  public init(id: UInt64, kind: TrfsNodeKind, name: [UInt8]) {
    self.id = id
    self.kind = kind
    self.name = name
  }
}

public struct TrfsVolume<M: TrfsMedia>: ~Copyable {
  private let io: M, page: UnsafeMutableRawBufferPointer
  private var state: Anchor?, next: UInt64 = 0, readonly = false, incarnation: UInt64 = 0
  private var systemAttempted = false
  /// Diagnosis of the most recent mutating publication attempt on this
  /// serialized volume value. It is meaningful immediately after that attempt
  /// fails; read-only operations do not consume or rearm it.
  public private(set) var lastFailure: TrfsVolumeFailure?
  mutating func beginMutation() { lastFailure = nil }
  private mutating func noteFailure(_ failure: TrfsVolumeFailure) {
    if lastFailure == nil { lastFailure = failure }
  }
  private var p: UnsafeRawBufferPointer { .init(page) }
  private static var anchorMagic: UInt64 { 0x0001_0000_5346_5254 }  // TRFS, v1 at byte 6
  private static var nodeMagic: UInt64 { 0x0001_0000_4e46_5254 }  // TRFN
  public var snapshot: TrfsSnapshot? { state?.head }
  var publication: TrfsPublication? {
    guard let state, !readonly else { return nil }
    return .init(mount: incarnation, generation: state.generation, root: state.head)
  }
  var canPublish: Bool { writable != nil }
  public init?(media: M, scratch: UnsafeMutableRawBufferPointer) {
    guard media.blocks >= 4, scratch.count == 4096, scratch.baseAddress != nil else { return nil }
    self.io = media
    self.page = scratch
  }
  private func clear() { for i in page.indices { page[i] = 0 } }
  private func blank(_ from: Int, _ to: Int) -> Bool {
    for i in from..<to where page[i] != 0 { return false }
    return true
  }
  private mutating func publish(_ a: Anchor) -> Bool {
    clear()
    page.put(0, Self.anchorMagic)
    page.put(8, a.generation)
    page.put(16, a.tail)
    page.put(24, io.blocks)
    a.head.put(page, 32)
    TrfsSHA256.hash(.init(rebasing: p[..<4064])).put(page, 4064)
    if !io.write(a.generation & 1, from: p) {
      noteFailure(.media)
      return false
    }
    if !io.flush() {
      noteFailure(.media)
      return false
    }
    return true
  }
  /// Format only provisioned zero anchors. Ordinary mount never formats.
  public mutating func formatBlank() -> Bool {
    guard !systemAttempted, state == nil, incarnation < .max else { return false }
    beginMutation()
    for slot in UInt64(0)...1 {
      guard io.read(slot, into: page), blank(0, 4096) else { return false }
    }
    let a = Anchor(generation: 1, tail: 2, head: .empty)
    guard publish(a) else { return false }
    incarnation += 1
    state = a
    next = a.tail
    readonly = false
    return true
  }
  /// With a pinned digest, open an integrity-checked read-only snapshot.
  /// The system boot path uses mountSystem to require measurement as well.
  public mutating func mount(expected: TrfsDigest? = nil) -> Bool {
    guard !systemAttempted, let a = select(expected: expected) else { return false }
    install(a, readonly: expected != nil)
    return true
  }
  /// Consume one boot attempt. The caller takes the expected hash from the
  /// verified slot's immutable boot set. Its measurement provider must commit
  /// the digest to PCR 11 and publish the matching log event before success.
  public mutating func mountSystem(
    expected: TrfsDigest, measure: (TrfsDigest) -> Bool
  ) -> Bool {
    mountSystem(root: expected, measure: measure)
  }
  /// Input from the boot-set verifier, not a disk field or path. Bad length
  /// consumes this attempt too; a missing root must not select an unpinned mount.
  public mutating func mountSystem(
    bootSetRoot bytes: UnsafeRawBufferPointer, measure: (TrfsDigest) -> Bool
  ) -> Bool {
    mountSystem(root: TrfsDigest(bytes), measure: measure)
  }
  private mutating func mountSystem(
    root: TrfsDigest?, measure: (TrfsDigest) -> Bool
  ) -> Bool {
    guard state == nil, !systemAttempted else { return false }
    systemAttempted = true
    guard let root, let a = select(expected: root), measure(a.head.digest) else { return false }
    install(a, readonly: true)
    return true
  }
  private func select(expected: TrfsDigest?) -> Anchor? {
    guard state == nil, incarnation < .max else { return nil }
    var selected: Anchor?
    for slot in UInt64(0)...1 {
      guard io.read(slot, into: page) else { return nil }
      if blank(0, 4096) { continue }
      guard TrfsSHA256.hash(.init(rebasing: p[..<4064])) == TrfsDigest(p, 4064) else { continue }
      let a = Anchor(generation: p.word(8), tail: p.word(16), head: .init(p, 32))
      guard p.word(0) == Self.anchorMagic, p.word(24) == io.blocks, blank(72, 4064),
        a.generation != 0, a.generation & 1 == slot, a.tail >= 2, a.tail <= io.blocks,
        a.head.valid(before: a.tail)
      else { return nil }
      if let older = selected {
        // The first-unused sector is the append-only high-water mark. If a
        // later anchor moved it backward, later allocations could overwrite
        // sectors committed in the earlier snapshot. That is not a valid
        // alternate generation to recover from; the volume is malformed.
        let higher = a.generation > older.generation ? a : older
        let lower = a.generation > older.generation ? older : a
        guard higher.tail >= lower.tail else { return nil }
      }
      if a.generation > (selected?.generation ?? 0) { selected = a }
    }
    guard let a = selected, expected == nil || (a.head != .empty && expected == a.head.digest),
      a.head == .empty || record(a.head)
    else { return nil }
    return a
  }
  private mutating func install(_ a: Anchor, readonly: Bool) {
    state = a
    incarnation += 1
    self.readonly = readonly
    next = a.tail
  }

  private func read(_ ref: TrfsSnapshot) -> Bool {
    ref.block >= 2 && ref.block < io.blocks && io.read(ref.block, into: page)
      && TrfsSHA256.hash(p) == ref.digest
  }
  private func record(_ r: TrfsSnapshot) -> Bool {
    guard read(r), p.word(0) == Self.nodeMagic, p.word(8) != 0,
      TrfsSnapshot(p, 32).valid(before: r.block)
    else { return false }
    // An object ID is the allocation index of its creation inode, so no
    // record may use a file-system object that could not yet have existed.
    // Only the creation inode itself may sit exactly at that index.
    let object = p.word(8)
    let nameBytes = Int(page[114])
    guard blank(115, 128), blank(128 + nameBytes, 4096) else { return false }
    let blob = TrfsSnapshot(p, 72)
    switch page[112] {
    case 1:  // directory entry, zero target = whiteout
      return object < r.block && blob == .empty && p.word(16) == 0 && page[113] == 0
        && nameBytes > 0 && (p.word(24) == 0 || p.word(24) < r.block)
        && Self.validName(UnsafeRawBufferPointer(rebasing: p[128..<(128 + nameBytes)]))
    case 2:  // inode, value = size
      if page[113] == TrfsNodeKind.symlink.rawValue {
        return object <= r.block && nameBytes == 0 && p.word(16) == 0
          && (1...4096).contains(p.word(24)) && blob != .empty && blob.valid(before: r.block)
      }
      return object <= r.block && blob == .empty && nameBytes == 0 && p.word(16) == 0
        && (page[113] == 1 || (page[113] == 2 && p.word(24) == 0))
    case 3:  // data page
      return object < r.block && nameBytes == 0 && page[113] == 0 && p.word(24) == 0
        && blob != .empty && blob.valid(before: r.block)
    case 4:  // truncate: older full pages at or above key are holes
      return object < r.block && nameBytes == 0 && page[113] == 0 && p.word(24) == 0
        && blob == .empty && p.word(16) <= (UInt64.max / 4096) + 1
    default: return false
    }
  }
  private static func validName(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard bytes.count > 0 && bytes.count <= 255 else { return false }
    var dotsOnly = bytes.count <= 2
    for i in 0..<bytes.count {
      let b = bytes[i]
      if b < 32 || b == 47 { return false }
      if b != 46 { dotsOnly = false }
    }
    return !dotsOnly
  }

  // nil = media/integrity failure, false = absent. Strictly decreasing
  // backward references bound the walk without consuming kernel stack.
  private func seek(
    _ root: TrfsSnapshot, _ tag: UInt8, _ id: UInt64,
    _ index: UInt64 = 0, _ name: UnsafeRawBufferPointer = .init(start: nil, count: 0)
  ) -> Bool? {
    var r = root
    while r != .empty {
      guard record(r) else { return nil }
      if tag == 3 && page[112] == 4 && p.word(8) == id && index >= p.word(16) {
        return false
      }
      if page[112] == tag && p.word(8) == id && p.word(16) == index && name.count == Int(page[114])
      {
        var matches = true
        for i in 0..<name.count where name[i] != page[128 + i] { matches = false; break }
        if matches { return true }
      }
      r = .init(p, 32)
    }
    return false
  }

  private func inode(_ id: UInt64, _ root: TrfsSnapshot) -> (TrfsNodeKind, UInt64)? {
    guard let a = state, root.valid(before: a.tail), !readonly || root == a.head else { return nil }
    if id == 1 { return (.directory, 0) }
    guard id > 1, seek(root, 2, id) == true, let k = TrfsNodeKind(rawValue: page[113]) else {
      return nil
    }
    return (k, p.word(24))
  }
  public func lookup(_ parent: UInt64, name: [UInt8], in root: TrfsSnapshot) -> TrfsLookup {
    name.withUnsafeBytes { lookup(parent, nameBytes: $0, in: root) }
  }
  /// Borrow a name outside the volume's scratch page for the duration of the walk.
  public func lookup(_ parent: UInt64, nameBytes name: UnsafeRawBufferPointer, in root: TrfsSnapshot) -> TrfsLookup {
    guard Self.validName(name), inode(parent, root)?.0 == .directory,
      let found = seek(root, 1, parent, 0, name)
    else { return .damaged }
    guard found else { return .absent }
    let id = p.word(24)
    if id == 0 { return .absent }
    guard let k = inode(id, root)?.0 else { return .damaged }
    switch k {
    case .file: return .file(id)
    case .directory: return .directory(id)
    case .symlink: return .symlink(id)
    }
  }
  /// Whether the same parent/name pair already occurs in the part of the
  /// chain newer than `end`. Names are compared exactly and whiteouts count:
  /// either kind of newer record suppresses the older record being examined.
  /// This helper rescans rather than retaining a growable hash table so the
  /// kernel enumerator needs no implicit allocation. TRFS v1's chain lookup
  /// is already linear; indexed enumeration is a future format optimization.
  private func newerDirectoryEntry(
    in root: TrfsSnapshot, before end: TrfsSnapshot, parent: UInt64,
    name: borrowing InlineArray<255, UInt8>, count: Int
  ) -> Bool? {
    var reference = root
    while reference != end {
      guard reference != .empty, record(reference) else { return nil }
      let previous = TrfsSnapshot(p, 32)
      if page[112] == 1 && p.word(8) == parent && Int(page[114]) == count {
        var same = true
        for index in 0..<count where page[128 + index] != name[index] {
          same = false
          break
        }
        if same { return true }
      }
      reference = previous
    }
    return false
  }

  /// Enumerate the live entries of one directory in one immutable snapshot
  /// without heap storage. The backward walk is newest-first; ordering is a
  /// format artifact and is not part of the namespace contract. A whiteout
  /// suppresses every older entry of the same byte-exact name. The callback
  /// receives borrowed name bytes valid only for that invocation and returns
  /// false to stop early. The result is true for a complete walk, false for
  /// callback stop, and nil for invalid input or media/integrity failure.
  /// The callback must not mutate or reenter the volume because both use the
  /// same serialized scratch page.
  public func forEachEntry(
    of directory: UInt64, in root: TrfsSnapshot,
    body: (UInt64, TrfsNodeKind, UnsafeRawBufferPointer) -> Bool
  ) -> Bool? {
    guard inode(directory, root)?.0 == .directory else { return nil }
    var reference = root
    while reference != .empty {
      guard record(reference) else { return nil }
      let previous = TrfsSnapshot(p, 32)
      if page[112] == 1 && p.word(8) == directory {
        let count = Int(page[114])
        let child = p.word(24)
        var name = InlineArray<255, UInt8>(repeating: 0)
        for index in 0..<count { name[index] = page[128 + index] }
        guard let seen = newerDirectoryEntry(
          in: root, before: reference, parent: directory, name: name, count: count)
        else { return nil }
        if !seen && child != 0 {
          guard let kind = inode(child, root)?.0 else { return nil }
          var proceed = true
          withUnsafeBytes(of: &name) { bytes in
            guard let base = bytes.baseAddress else {
              proceed = false
              return
            }
            proceed = body(child, kind, UnsafeRawBufferPointer(start: base, count: count))
          }
          if !proceed { return false }
        }
      }
      reference = previous
    }
    return true
  }

#if !hasFeature(Embedded)
  /// Enumerate live entries as hosted arrays. Kernel composition uses
  /// `forEachEntry`; this convenience is compiled out of Embedded Swift
  /// because every returned name allocates.
  public func entries(of directory: UInt64, in root: TrfsSnapshot) -> [TrfsDirectoryEntry]? {
    var result: [TrfsDirectoryEntry] = []
    let completed = forEachEntry(of: directory, in: root) { id, kind, bytes in
      result.append(TrfsDirectoryEntry(id: id, kind: kind, name: Array(bytes)))
      return true
    }
    guard completed == true else { return nil }
    return result
  }
#endif
  /// The format-level validity rule for one relative symbolic-link target.
  /// Namespace code uses this before publication rather than treating a bad
  /// caller input as an I/O or transaction failure.
  /// Kernel spelling of link-target validation over borrowed bytes.
  public static func validLinkTargetBytes(_ target: UnsafeRawBufferPointer) -> Bool {
    validTarget(target)
  }
#if !hasFeature(Embedded)
  public static func validLinkTarget(_ target: [UInt8]) -> Bool {
    target.withUnsafeBytes { validTarget($0) }
  }
#endif
  private static func validTarget(_ target: UnsafeRawBufferPointer) -> Bool {
    guard !target.isEmpty, target.count <= 4096 else { return false }
    var n = 0
    for b in target {
      if b == 47 {
        guard n > 0 else { return false }
        n = 0
      } else {
        guard b >= 32, n < 255 else { return false }
        n += 1
      }
    }
    return n > 0
  }
  /// Copy one authenticated symlink target into caller-owned output. This is
  /// the kernel spelling of `readLink`; no heap byte string is constructed.
  public func readLinkBytes(
    _ link: UInt64, in root: TrfsSnapshot, into output: UnsafeMutableBufferPointer<UInt8>
  ) -> Int? {
    copyTarget(of: link, into: output, in: root)
  }

#if !hasFeature(Embedded)
  private func target(of link: UInt64, in root: TrfsSnapshot) -> [UInt8]? {
    guard let (kind, length) = inode(link, root), kind == .symlink, length <= 4096,
      read(.init(p, 72)), blank(Int(length), 4096)
    else { return nil }
    let bytes = Array(p[..<Int(length)])
    return bytes.withUnsafeBytes { Self.validTarget($0) } ? bytes : nil
  }
#endif
  /// Copy one symlink target into walk scratch. The fixed volume metadata page
  /// remains reusable because the resolver owns the copied bytes afterwards.
  private func copyTarget(
    of link: UInt64, into output: UnsafeMutableBufferPointer<UInt8>, in root: TrfsSnapshot
  ) -> Int? {
    guard let (kind, length) = inode(link, root), kind == .symlink, length <= 4096,
      read(.init(p, 72))
    else { return nil }
    let count = Int(length)
    guard count <= output.count, blank(count, 4096) else { return nil }
    for index in 0..<count { output[index] = p[index] }
    guard let base = output.baseAddress else { return nil }
    return Self.validTarget(UnsafeRawBufferPointer(start: base, count: count)) ? count : nil
  }
#if !hasFeature(Embedded)
  /// Authenticate and return one symbolic link's exact relative target in one
  /// immutable snapshot. Media corruption, wrong kind and malformed padding or
  /// components are all failure, never a partial target. Hosted-only because
  /// the returned array allocates; kernel composition uses `readLinkBytes`.
  public func readLink(_ link: UInt64, in root: TrfsSnapshot) -> [UInt8]? {
    target(of: link, in: root)
  }
#endif
  /// The caller resolves the authorized Node to its volume and local inode
  /// first; link targets cannot pop above that original capability. Resolve
  /// one caller-owned relative byte path without heap storage. The
  /// input remains borrowed for the call; the walk itself uses only the
  /// caller-pinned `TrfsWalkStorage` and the volume scratch page.
  public func resolveBytes(
    from node: UInt64, relative: UnsafeRawBufferPointer, followLinks: Bool,
    storage: TrfsWalkStorage, in root: TrfsSnapshot
  ) -> Walk {
    guard let (kind, _) = inode(node, root) else { return .damaged }
    if relative.isEmpty { return .found(node) }
    guard kind == .directory else { return .notDirectory }
    return scopedLookupBytes(node, relative: relative, followLinks: followLinks, storage: storage) {
      parent, name, targetOut in
      switch lookup(parent, nameBytes: name, in: root) {
      case .absent: return .missing
      case .damaged: return .damaged
      case .directory(let id): return .directory(id)
      case .file(let id): return .file(id)
      case .symlink(let id):
        guard let count = copyTarget(of: id, into: targetOut, in: root) else { return .damaged }
        return .symlink(id, count)
      }
    }
  }

#if !hasFeature(Embedded)
  /// Hosted compatibility wrapper for tests and user-space tools. Kernel
  /// composition calls `resolveBytes` directly.
  public func resolve(
    from node: UInt64, relative: [UInt8], followLinks: Bool, storage: TrfsWalkStorage,
    in root: TrfsSnapshot
  ) -> Walk {
    relative.withUnsafeBytes { bytes in
      resolveBytes(
        from: node, relative: bytes, followLinks: followLinks, storage: storage, in: root)
    }
  }
#endif
  private mutating func appendPage(_ bytes: UnsafeRawBufferPointer) -> TrfsSnapshot? {
    guard bytes.count == 4096 else { return nil }
    guard next < io.blocks else {
      noteFailure(.spaceExhausted)
      return nil
    }
    let r = TrfsSnapshot(next, TrfsSHA256.hash(bytes))
    // A zero digest is reserved as the format's empty-reference sentinel; this
    // rejection is a format invariant, not evidence of a media failure.
    guard r.digest != .zero else { return nil }
    guard io.write(next, from: bytes) else {
      noteFailure(.media)
      return nil
    }
    next += 1
    return r
  }
  private static var emptyBytes: UnsafeRawBufferPointer {
    UnsafeRawBufferPointer(start: nil, count: 0)
  }

  /// Append one metadata record. The name is borrowed only while the record
  /// is encoded; kernel callers never need an allocating byte array.
  private mutating func appendBytes(
    _ prev: TrfsSnapshot, tag: UInt8, id: UInt64, key: UInt64 = 0,
    value: UInt64 = 0, name: UnsafeRawBufferPointer, kind: UInt8 = 0,
    blob: TrfsSnapshot = .empty
  ) -> TrfsSnapshot? {
    guard name.count <= 255 else { return nil }
    clear()
    page.put(0, Self.nodeMagic)
    page.put(8, id)
    page.put(16, key)
    page.put(24, value)
    prev.put(page, 32)
    blob.put(page, 72)
    page[112] = tag
    page[113] = kind
    page[114] = UInt8(name.count)
    for i in 0..<name.count { page[128 + i] = name[i] }
    return appendPage(p)
  }

  private mutating func append(
    _ prev: TrfsSnapshot, tag: UInt8, id: UInt64, key: UInt64 = 0,
    value: UInt64 = 0, name: [UInt8], kind: UInt8 = 0,
    blob: TrfsSnapshot = .empty
  ) -> TrfsSnapshot? {
    name.withUnsafeBytes { bytes in
      appendBytes(
        prev, tag: tag, id: id, key: key, value: value, name: bytes, kind: kind, blob: blob)
    }
  }
  private var writable: Anchor? {
    guard !readonly, let a = state, a.generation < .max else { return nil }
    return a
  }
  private mutating func commit(_ head: TrfsSnapshot, _ base: Anchor) -> Bool {
    let a = Anchor(generation: base.generation + 1, tail: next, head: head)
    // An indeterminate anchor write/flush requires a fresh mount. In
    // particular don't reuse blocks on the basis of an old in-memory head.
    state = nil
    guard io.flush() else {
      noteFailure(.media)
      return false
    }
    guard publish(a) else { return false }
    state = a
    return true
  }
  public mutating func create(_ parent: UInt64, name: [UInt8], kind: TrfsNodeKind) -> UInt64? {
    beginMutation()
    guard kind != .symlink, let a = writable, lookup(parent, name: name, in: a.head) == .absent
    else { return nil }
    let id = next
    guard let i = appendBytes(a.head, tag: 2, id: id, name: Self.emptyBytes, kind: kind.rawValue),
      let d = append(i, tag: 1, id: parent, value: id, name: name), commit(d, a)
    else { return nil }
    return id
  }
  /// Publish target, inode and name together. Targets may be dangling.
  public mutating func createSymlink(_ parent: UInt64, name: [UInt8], target: [UInt8]) -> UInt64? {
    beginMutation()
    guard let a = writable,
      target.withUnsafeBytes({ Self.validLinkTargetBytes($0) }),
      lookup(parent, name: name, in: a.head) == .absent
    else { return nil }
    clear()
    for i in target.indices { page[i] = target[i] }
    guard let blob = appendPage(p) else { return nil }
    let id = next
    guard let i = appendBytes(a.head, tag: 2, id: id, value: UInt64(target.count),
      name: Self.emptyBytes, kind: TrfsNodeKind.symlink.rawValue, blob: blob),
      let d = append(i, tag: 1, id: parent, value: id, name: name), commit(d, a)
    else { return nil }
    return id
  }
  private func nonDirectory(_ entry: TrfsLookup) -> UInt64? {
    switch entry {
    case .file(let id), .symlink(let id): return id
    default: return nil
    }
  }
  /// The namespace caller checks source Delete, destination Create, and
  /// destination Delete when displacing an entry. Never follow either link.
  public mutating func moveFile(
    _ parent: UInt64, name: [UInt8], to dir: UInt64, as dest: [UInt8],
    mode: TrfsRenameMode = .noReplace
  ) -> Bool {
    beginMutation()
    guard let a = writable, let id = nonDirectory(lookup(parent, name: name, in: a.head))
    else { return false }
    // Replacing or exchanging a name with itself is already in its only
    // possible final state, so it is an atomic no-op. No-replace still fails
    // because that destination is not absent.
    if parent == dir && name == dest { return mode != .noReplace }
    let other = lookup(dir, name: dest, in: a.head)
    let replacement: UInt64
    switch (mode, other) {
    case (.noReplace, .absent), (.replace, .absent), (.replace, .file), (.replace, .symlink):
      replacement = 0
    case (.exchange, .file(let second)), (.exchange, .symlink(let second)):
      replacement = second
    default: return false
    }
    // Exchange requires two existing names naming two objects. Even if
    // corruption or a future hard-link facility aliases them, swapping one ID
    // with itself is not the atomic two-name exchange the format specifies.
    if mode == .exchange && replacement == id { return false }
    guard let first = append(a.head, tag: 1, id: parent, value: replacement, name: name),
      let added = append(first, tag: 1, id: dir, value: id, name: dest)
    else { return false }
    return commit(added, a)
  }

  /// Find the live parent entry of a directory object. Directory objects are
  /// tree nodes, so exactly one newest non-whiteout entry may value the child.
  /// Older links suppressed by rename whiteouts are not parents, and a second
  /// live link is damage rather than permission to choose one. The nested
  /// newest-record check rescans fixed chain state; no growable link index is
  /// needed.
  private func parentOfDirectory(_ child: UInt64, in root: TrfsSnapshot) -> TrfsParentLookup {
    var reference = root
    var found = false
    var foundParent: UInt64 = 0
    while reference != .empty {
      guard record(reference) else { return .damaged }
      let previous = TrfsSnapshot(p, 32)
      if page[112] == 1, p.word(24) == child {
        let parent = p.word(8)
        guard parent != 0, parent != child else { return .damaged }
        let count = Int(page[114])
        var entryName = InlineArray<255, UInt8>(repeating: 0)
        for index in 0..<count { entryName[index] = page[128 + index] }
        guard let superseded = newerDirectoryEntry(
          in: root, before: reference, parent: parent, name: entryName, count: count)
        else { return .damaged }
        if !superseded {
          if found { return .damaged }
          found = true
          foundParent = parent
        }
      }
      reference = previous
    }
    return found ? .parent(foundParent) : .absent
  }

  /// Walk upward through directory parents without recursion or a growable
  /// visited set. Object IDs are not ordered by parentage after a valid move:
  /// an older directory may be moved beneath a younger one. The walk therefore
  /// uses the volume's sector count as a hard corruption cut rather than
  /// assuming monotonic IDs; a cycle must repeat within fewer records than
  /// the partition can hold.
  private func lineageContains(
    _ ancestor: UInt64, start: UInt64, in root: TrfsSnapshot
  ) -> Bool? {
    if start == ancestor { return true }
    if ancestor == 0 || start <= 1 { return false }
    var current = start
    var steps: UInt64 = 0
    while current != ancestor {
      if current <= 1 { return false }
      guard steps < io.blocks else { return nil }
      steps += 1
      switch parentOfDirectory(current, in: root) {
      case .damaged: return nil
      case .absent: return false
      case .parent(let parent):
        if parent == current { return nil }
        current = parent
      }
    }
    return true
  }

  /// Move a directory to an absent destination without replacing or exchanging
  /// it. The destination parent must not be the directory or one of its
  /// descendants: TRFS directories form a tree, and publishing such a move
  /// would create a cycle that every later snapshot walk would have to carry.
  /// The cycle proof walks the destination's parent lineage in fixed state.
  public mutating func moveDirectory(
    _ parent: UInt64, name: [UInt8], to dir: UInt64, as dest: [UInt8]
  ) -> Bool {
    beginMutation()
    guard let a = writable, case .directory(let id) = lookup(parent, name: name, in: a.head),
      id != 1, lookup(dir, name: dest, in: a.head) == .absent,
      inode(dir, a.head)?.0 == .directory
    else { return false }
    guard lineageContains(id, start: dir, in: a.head) == false else { return false }
    guard let whiteout = append(a.head, tag: 1, id: parent, name: name),
      let added = append(whiteout, tag: 1, id: dir, value: id, name: dest)
    else { return false }
    return commit(added, a)
  }

  public mutating func unlinkFile(_ parent: UInt64, name: [UInt8]) -> Bool {
    beginMutation()
    guard let a = writable, nonDirectory(lookup(parent, name: name, in: a.head)) != nil,
      let removed = append(a.head, tag: 1, id: parent, name: name)
    else { return false }
    return commit(removed, a)
  }
  /// Remove one directory entry. Nonempty directories require recursive mode;
  /// recursive removal never follows links and publishes every whiteout under
  /// one anchor, so a power cut cannot expose a half-removed subtree. Directory
  /// objects and their data remain reachable through open handles/old roots.
  ///
  /// The recursive walk uses the original chain plus parent-lineage rescans,
  /// not a heap stack of the subtree. Only the newest live entry for each
  /// parent/name pair is whiteouted. Duplicate and already-whiteouted names do
  /// not consume never-recycled v1 sectors.
  public mutating func unlinkDirectory(
    _ parent: UInt64, name: [UInt8], recursive: Bool = false
  ) -> Bool {
    beginMutation()
    guard let a = writable, case .directory(let root) = lookup(parent, name: name, in: a.head),
      root != 1
    else { return false }

    if !recursive {
      var nonempty = false
      let enumeration = forEachEntry(of: root, in: a.head) { _, _, _ in
        nonempty = true
        return false
      }
      guard let completed = enumeration else { return false }
      // A false completion is the deliberate early stop after the first child.
      guard completed || nonempty else { return false }
      return !nonempty && unlinkFileLikeDirectory(parent, name: name, base: a)
    }

    var head = a.head
    guard let first = append(head, tag: 1, id: parent, name: name) else { return false }
    head = first

    var reference = a.head
    while reference != .empty {
      guard record(reference) else { return false }
      let previous = TrfsSnapshot(p, 32)
      if page[112] == 1 {
        let entryParent = p.word(8)
        let child = p.word(24)
        let count = Int(page[114])
        var entryName = InlineArray<255, UInt8>(repeating: 0)
        for index in 0..<count { entryName[index] = page[128 + index] }
        if child != 0,
          lineageContains(root, start: entryParent, in: a.head) == true,
          newerDirectoryEntry(
            in: a.head, before: reference, parent: entryParent,
            name: entryName, count: count) == false
        {
          var nextHead: TrfsSnapshot?
          withUnsafeBytes(of: &entryName) { bytes in
            if let base = bytes.baseAddress {
              nextHead = appendBytes(
                head, tag: 1, id: entryParent,
                name: UnsafeRawBufferPointer(start: base, count: count))
            }
          }
          guard let next = nextHead else { return false }
          head = next
        }
      }
      reference = previous
    }
    return commit(head, a)
  }
  private mutating func unlinkFileLikeDirectory(
    _ parent: UInt64, name: [UInt8], base: Anchor
  ) -> Bool {
    guard let removed = append(base.head, tag: 1, id: parent, name: name) else { return false }
    return commit(removed, base)
  }
  /// Whether a mapping record is the newest mapping for its page and is not
  /// suppressed by a truncate barrier newer than the record. The scan uses
  /// only chain state so cloning needs no growable index map. Indexes copied
  /// by the clone are unique, so their publication order is immaterial.
  private func mappingIsLive(
    in root: TrfsSnapshot, before end: TrfsSnapshot, file: UInt64, index: UInt64
  ) -> Bool? {
    var reference = root
    while reference != end {
      guard reference != .empty, record(reference) else { return nil }
      let previous = TrfsSnapshot(p, 32)
      if p.word(8) == file {
        if page[112] == 3 && p.word(16) == index { return false }
        if page[112] == 4 && index >= p.word(16) { return false }
      }
      reference = previous
    }
    return true
  }

  /// Make destination's bytes exactly source's bytes, sharing immutable data
  /// sectors. A leading barrier invalidates every older destination mapping;
  /// cloned references are newer than it and future writes copy-on-write.
  /// Live source mappings are selected by bounded rescans rather than a
  /// heap dictionary, keeping the in-kernel operation allocation-free.
  public mutating func cloneFile(_ destination: UInt64, from source: UInt64) -> Bool {
    beginMutation()
    guard let a = writable, let size = length(source, in: a.head), length(destination, in: a.head) != nil
    else { return false }
    if destination == source { return true }
    guard var head = appendBytes(a.head, tag: 4, id: destination, key: 0, name: Self.emptyBytes)
    else { return false }
    var reference = a.head
    while reference != .empty {
      guard record(reference) else { return false }
      let previous = TrfsSnapshot(p, 32)
      if page[112] == 3 && p.word(8) == source {
        let index = p.word(16)
        let blob = TrfsSnapshot(p, 72)
        guard let live = mappingIsLive(in: a.head, before: reference, file: source, index: index)
        else { return false }
        if live {
          guard let mapping = appendBytes(
            head, tag: 3, id: destination, key: index, name: Self.emptyBytes, blob: blob)
          else { return false }
          head = mapping
        }
      }
      reference = previous
    }
    guard let inode = appendBytes(head, tag: 2, id: destination, value: size, name: Self.emptyBytes, kind: 1)
    else { return false }
    return commit(inode, a)
  }
  public func length(_ file: UInt64, in root: TrfsSnapshot) -> UInt64? {
    guard let (k, n) = inode(file, root), k == .file else { return nil }
    return n
  }
  /// The volume-local kind of an object in one authenticated snapshot. The
  /// result is a fact used by kernel namespace enforcement, never a capability.
  public func kind(of id: UInt64, in root: TrfsSnapshot) -> TrfsNodeKind? {
    inode(id, root)?.0
  }
  /// Push every committed sector and anchor to the trusted media contract.
  /// TRFS transactions already flush before acknowledgement; File.sync still
  /// completes only after the device reports this terminal flush.
  public func flush() -> Bool { io.flush() }
  /// Caller holds Write and serializes the VM range lock with publication.
  /// Check actual live mappings before shrinking, not just active I/O leases.
  public mutating func resize(
    _ file: UInt64, to size: UInt64, limit: UInt64, isUnmapped: (Range<UInt64>) -> Bool
  ) -> TrfsResizeResult {
    beginMutation()
    guard size <= limit else { return .outOfRange }
    guard let a = writable, let old = length(file, in: a.head) else { return .failed }
    if old == size { return .ok }
    var head = a.head
    if size < old {
      guard isUnmapped(size..<old) else { return .busy }
      let index = size / 4096, tail = Int(size % 4096)
      if tail > 0 {
        guard let found = seek(head, 3, file, index) else { return .failed }
        if found {
          guard read(.init(p, 72)), blank(Int(min(4096, old - index * 4096)), 4096)
          else { return .failed }
          for i in tail..<4096 { page[i] = 0 }
          guard let blob = appendPage(p),
            let map = appendBytes(head, tag: 3, id: file, key: index, name: Self.emptyBytes, blob: blob)
          else { return lastFailure == .spaceExhausted ? .noSpace : .failed }
          head = map
        }
      }
      guard let barrier = appendBytes(head, tag: 4, id: file, key: index + (tail == 0 ? 0 : 1), name: Self.emptyBytes)
      else { return lastFailure == .spaceExhausted ? .noSpace : .failed }
      head = barrier
    }
    guard let inode = appendBytes(head, tag: 2, id: file, value: size, name: Self.emptyBytes, kind: 1), commit(inode, a)
    else { return lastFailure == .spaceExhausted ? .noSpace : .failed }
    return .ok
  }
  /// True only when a live mapping exists. Absence and a hole suppressed by
  /// a truncate barrier are both false; integrity failure is nil.
  func pageIsMapped(_ file: UInt64, index: UInt64, in root: TrfsSnapshot) -> Bool? {
    guard length(file, in: root) != nil else { return nil }
    return seek(root, 3, file, index)
  }

  /// Allocate full zero pages without changing the inode's byte length. The
  /// mappings are ordinary immutable copy-on-write pages: they are invisible
  /// beyond EOF now and provide canonical zeros if a later resize covers them.
  /// Every page and mapping in the range is published under one anchor, so a
  /// crash or media failure cannot expose a prefix of the allocation.
  mutating func allocateZeroPages(_ file: UInt64, first index: UInt64, count: UInt64) -> Bool {
    beginMutation()
    guard count != 0, count - 1 <= UInt64.max - index, let a = writable,
      length(file, in: a.head) != nil
    else { return false }
    var head = a.head
    for offset in 0..<count {
      clear()
      guard let blob = appendPage(p),
        let data = appendBytes(head, tag: 3, id: file, key: index + offset, name: Self.emptyBytes, blob: blob)
      else { return false }
      head = data
    }
    return commit(head, a)
  }

  /// src is private cache memory, disjoint from volume scratch. Bytes past
  /// EOF are always canonical zeros; callers may extend sparsely.
  public mutating func writePage(_ file: UInt64, index: UInt64, bytes: UnsafeRawBufferPointer)
    -> Bool
  {
    guard bytes.count <= 4096, let p = publication else { return false }
    return writeFrame(file, index: index, bytes: bytes, expected: p)
  }

  /// Publish up to one VM frame with a single anchor flip. On a stale
  /// writable binding or failed publication, no partial page becomes visible.
  mutating func writeFrame(
    _ file: UInt64, index: UInt64, bytes: UnsafeRawBufferPointer,
    expected: TrfsPublication
  ) -> Bool {
    beginMutation()
    guard let a = writable, publication == expected, let size = length(file, in: a.head),
      bytes.count > 0, bytes.count <= 16384, index <= (.max - UInt64(bytes.count)) / 4096
    else { return false }
    let end = index * 4096 + UInt64(bytes.count)
    guard bytes.count % 4096 == 0 || end >= size else { return false }
    var head = a.head
    for pos in stride(from: 0, to: bytes.count, by: 4096) {
      clear()
      page.copyMemory(from: .init(rebasing: bytes[pos..<min(bytes.count, pos + 4096)]))
      guard let blob = appendPage(p),
        let data = appendBytes(head, tag: 3, id: file, key: index + UInt64(pos / 4096), name: Self.emptyBytes, blob: blob)
      else { return false }
      head = data
    }
    guard let i = appendBytes(head, tag: 2, id: file, value: max(size, end), name: Self.emptyBytes, kind: 1)
    else { return false }
    return commit(i, a)
  }
  /// Returns valid bytes (including zero for EOF); errors never expose a
  /// partial or unauthenticated block. dst and scratch must not alias.
  public func readPage(
    _ file: UInt64, index: UInt64, in root: TrfsSnapshot,
    into dst: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard dst.count == 4096, index <= .max / 4096, let size = length(file, in: root) else {
      return nil
    }
    let offset = index * 4096
    let valid = offset >= size ? 0 : Int(min(size - offset, 4096))
    if valid > 0 {
      guard let found = seek(root, 3, file, index) else { return nil }
      if found {
        guard read(.init(p, 72)), blank(valid, 4096) else { return nil }
        dst.copyMemory(from: p)
        return valid
      }
    }
    for i in dst.indices { dst[i] = 0 }
    return valid
  }
  /// Clone an issued snapshot in O(1), retaining the allocation high-water
  /// mark. The caller binds roots to the same volume and authorizes rollback.
  public mutating func branch(from root: TrfsSnapshot) -> Bool {
    beginMutation()
    guard let a = writable, root.valid(before: a.tail), root == .empty || record(root) else {
      return false
    }
    return commit(root, a)
  }
}
