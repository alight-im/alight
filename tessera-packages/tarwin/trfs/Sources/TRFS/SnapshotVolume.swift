/// Whole-sector media underneath one serialized TRFS volume.
///
/// The caller serializes volume access. The private 4 KiB scratch page stays
/// mapped and exclusive until the volume is released; it is never driver DMA.
/// Implementations must report only terminally completed transfers: a failed
/// or uncertain transfer is never repaired into success by this protocol.
public protocol TrfsMedia {
  /// Number of 4 KiB sectors in the exact partition geometry admitted at mount.
  var blocks: UInt64 { get }
  /// Read one complete sector, returning false without fabricating zeros on failure.
  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
  /// Write one complete sector, returning false when the transfer failed or is uncertain.
  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool
  /// Make all prior writes stable before returning true.
  func flush() -> Bool
  /// Write one sector and return only once it, and nothing else, is known to
  /// be on stable media: a forced-unit-access write where the device has
  /// one, a write and a flush otherwise. The anchor of a publication is
  /// written this way, after the flush of what it names.
  func writeDurable(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool
  /// Tell the device that `count` sectors from `first` hold nothing the
  /// volume will read before it writes them again. Advisory: false means the
  /// device was not told (it has no such command, or the command failed) and
  /// changes nothing for the volume.
  @discardableResult func discard(_ first: UInt64, count: UInt64) -> Bool
}

extension TrfsMedia {
  /// Default durable publication write for devices without forced unit access.
  ///
  /// This is a write followed by a flush. Devices with a true durable-write
  /// command should override it so the anchor reaches stable media as one
  /// operation.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func writeDurable(_ block: UInt64, from bytes: UnsafeRawBufferPointer) -> Bool {
    unsafe write(block, from: bytes) && flush()
  }
  /// Default for devices with no discard operation.
  @discardableResult public func discard(_ first: UInt64, count: UInt64) -> Bool { false }
}

/// A 256-bit authenticated content digest stored as four little-endian words.
///
/// A digest is evidence over exact plaintext bytes. It is never a capability
/// and never authorizes access by itself; callers also carry object identity,
/// rights and publication context where those are required.
public struct TrfsDigest: Equatable {
  let a, b, c, d: UInt64
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count == 32 else { return nil }
    unsafe self.init(bytes, 0)
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  init(_ bytes: UnsafeRawBufferPointer, _ at: Int) {
    a = unsafe bytes.word(at)
    b = unsafe bytes.word(at + 8)
    c = unsafe bytes.word(at + 16)
    d = unsafe bytes.word(at + 24)
  }
  private init() {
    a = 0
    b = 0
    c = 0
    d = 0
  }
  static var zero: Self { Self() }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func encode(into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard bytes.count == 32 else { return false }
    unsafe put(bytes, 0)
    return true
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  func put(_ p: UnsafeMutableRawBufferPointer, _ at: Int) {
    unsafe p.put(at, a)
    unsafe p.put(at + 8, b)
    unsafe p.put(at + 16, c)
    unsafe p.put(at + 24, d)
  }
}

extension UnsafeRawBufferPointer {
  // All callers have checked the exact sector size or 32-byte digest width.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  func word(_ at: Int) -> UInt64 {
    unsafe UInt64(littleEndian: loadUnaligned(fromByteOffset: at, as: UInt64.self))
  }
}
extension UnsafeMutableRawBufferPointer {
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  func put(_ at: Int, _ value: UInt64) {
    unsafe storeBytes(of: value.littleEndian, toByteOffset: at, as: UInt64.self)
  }
}

/// An immutable head reference naming one committed snapshot of a volume.
///
/// The sector index is volume-internal evidence used for authentication and
/// backward ordering. Clients retain snapshots through this package rather
/// than trying to construct references from untrusted bytes.
public struct TrfsSnapshot: Equatable {
  /// SHA-256 digest of the exact head record sector.
  public let digest: TrfsDigest
  let block: UInt64
  init(_ block: UInt64, _ digest: TrfsDigest) {
    self.block = block
    self.digest = digest
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  init(_ p: UnsafeRawBufferPointer, _ at: Int) {
    unsafe self.init(p.word(at), TrfsDigest(p, at + 8))
  }
  static var empty: Self { Self(0, .zero) }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  func put(_ p: UnsafeMutableRawBufferPointer, _ at: Int) {
    unsafe p.put(at, block)
    unsafe digest.put(p, at + 8)
  }
  func valid(before end: UInt64) -> Bool {
    self == .empty || (block >= 2 && block < end && digest != .zero)
  }
}
struct TrfsAnchor {
  var generation: UInt64, tail: UInt64, head: TrfsSnapshot
  /// Not anchor fields: the head record's index reference, and whether this
  /// head is answered from the index (an empty volume starts one).
  var index = TrfsSnapshot.empty, indexed = true
}
/// What one lookup found: the record's or index entry's value, subtype and
/// reference, and for a directory in the index its parent and name key.
struct TrfsHit {
  var value: UInt64, subtype: UInt8, blob: TrfsSnapshot
  var parent: UInt64 = 0, parentKey: UInt64 = 0
}
enum TrfsFound { case absent, hit(TrfsHit) }
enum TrfsIndexMode { case chain, tree(TrfsSnapshot) }
/// In-memory write binding, not a wire type. The same immutable root may
/// be published again by a branch or reopened after an uncertain flush.
struct TrfsPublication: Equatable {
  let mount, generation: UInt64
  let root: TrfsSnapshot
}
/// Result of resolving one directory entry in one immutable snapshot.
public enum TrfsLookup: Equatable {
  /// No live entry exists at the exact byte-string name.
  case absent
  /// The entry names a regular file object ID.
  case file(UInt64)
  /// The entry names a directory object ID.
  case directory(UInt64)
  /// The entry names a symbolic-link object ID.
  case symlink(UInt64)
  /// Authenticated or structural evidence is damaged; this is never absence.
  case damaged
}
/// TRFS object kinds visible through directory entries and attributes.
public enum TrfsNodeKind: UInt8 {
  case file = 1
  case directory = 2
  case symlink = 3
}

/// Sectors a file reserves outside every snapshot's contents, bound to the
/// mount that looked them up.
public struct TrfsExtent: Equatable {
  public let first: UInt64
  public let sectors: UInt64
  let mount: UInt64
}
/// Result of asking whether one file owns a reserved extent.
public enum TrfsExtentLookup: Equatable {
  /// No reservation is live in the selected snapshot.
  case absent
  /// Reservation evidence is damaged; this is never absence.
  case damaged
  /// The file owns this mount-bound extent.
  case extent(TrfsExtent)
}

/// Atomic rename semantics for file and symbolic-link objects.
public enum TrfsRenameMode { case noReplace, replace, exchange }
private enum TrfsParentLookup: Equatable {
  case absent
  case damaged
  case parent(UInt64)
}
/// Outcome classification for a logical file resize.
///
/// `busy` means a file-memory version pins the old size. `outOfRange` means
/// the requested boundary violates the file-size ceiling or object shape.
/// `noSpace` is append-only volume exhaustion, while `failed` is media or
/// integrity failure.
public enum TrfsResizeResult: Equatable { case ok, busy, outOfRange, noSpace, failed }
/// Classifies the root cause of the most recent failed publication attempt.
/// The distinction is observable at the capability boundary: running out of
/// never-reused v1 sectors or reaching the final publication generation is
/// NoSpace, while media and integrity failures are operation failures. Every
/// attempted mutation starts a fresh diagnosis.
public enum TrfsVolumeFailure: Equatable { case spaceExhausted, generationExhausted, media }
/// One live directory entry in a selected immutable snapshot. IDs remain
/// volume-local facts, never capabilities; the namespace layer checks rights
/// before exposing or resolving them.
public struct TrfsDirectoryEntry: Equatable {
  public let id: UInt64
  public let kind: TrfsNodeKind
  public let name: [UInt8]
  /// Construct one copied directory-entry fact.
  public init(id: UInt64, kind: TrfsNodeKind, name: [UInt8]) {
    self.id = id
    self.kind = kind
    self.name = name
  }
}

/// The shared format-level validity rule for one relative symbolic-link
/// target. TRFS publication and server-volume namespace admission use the
/// same rule, so a link that cannot later be confined by the section 20.4
/// resolver is never created through either surface.
// Invariant: the target bytes are borrowed only for this validation.
func trfsValidLinkTargetBytes(_ target: UnsafeRawBufferPointer) -> Bool {
  guard unsafe !target.isEmpty, target.count <= 4096 else { return false }
  var component = 0
  var iterator = unsafe target.makeIterator()
  while let byte = unsafe iterator.next() {
    if byte == 47 {
      guard component > 0 else { return false }
      component = 0
    } else {
      guard byte >= 32, component < 255 else { return false }
      component += 1
    }
  }
  return component > 0
}

/// Serialized owner of one mounted or formatable TRFS v1 volume.
///
/// The value owns the media implementation and one private 4 KiB scratch page.
/// It implements record-chain reads, copy-on-write index maintenance and the
/// append/flush/alternate-anchor publication protocol. Namespace rights,
/// concurrency and kernel handle ownership are deliberately above this type.
@safe
public struct TrfsVolume<M: TrfsMedia>: ~Copyable {
  let io: M, page: UnsafeMutableRawBufferPointer
  var state: TrfsAnchor?, next: UInt64 = 0, readonly = false, incarnation: UInt64 = 0
  /// First sector of the transaction being built: sectors from here on are
  /// in no snapshot yet.
  var txStart: UInt64 = 0
  /// Answer from the record chain alone, as a checker of the index does.
  var chainOnly = false
  /// Which bits of a name's hash form its index key. Only tests narrow it,
  /// to make names share a key.
  var nameKeyMask: UInt64 = .max
  private var systemAttempted = false
  /// Diagnosis of the most recent mutating publication attempt on this
  /// serialized volume value. It is meaningful immediately after that attempt
  /// fails; read-only operations do not consume or rearm it.
  public private(set) var lastFailure: TrfsVolumeFailure?
  mutating func beginMutation() { lastFailure = nil }
  mutating func noteFailure(_ failure: TrfsVolumeFailure) {
    if lastFailure == nil { lastFailure = failure }
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  var p: UnsafeRawBufferPointer { unsafe .init(page) }
  private static var anchorMagic: UInt64 { 0x0001_0000_5346_5254 }  // TRFS, v1 at byte 6
  private static var nodeMagic: UInt64 { 0x0001_0000_4e46_5254 }  // TRFN
  /// Offset of a metadata record's index reference.
  static var indexAt: Int { 4056 }
/// Immutable head of the currently selected committed snapshot, when mounted.
  public var snapshot: TrfsSnapshot? { state?.head }
  var publication: TrfsPublication? {
    guard let state, !readonly else { return nil }
    return .init(mount: incarnation, generation: state.generation, root: state.head)
  }
  var canPublish: Bool { writable != nil }
  /// Construct a volume owner over caller-pinned, exclusive 4 KiB scratch memory.
  ///
  /// The scratch memory must remain mapped, private to this volume and outside
  /// driver DMA for the lifetime of the value. Construction does not mount or
  /// format; callers explicitly choose `mount`, `mountSystem` or `formatBlank`.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  @unsafe public init?(media: M, scratch: UnsafeMutableRawBufferPointer) {
    guard media.blocks >= 4, scratch.count == 4096, unsafe scratch.baseAddress != nil else { return nil }
    self.io = media
    unsafe self.page = scratch
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  func clear() { for i in unsafe page.indices { unsafe page[i] = 0 } }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  func blank(_ from: Int, _ to: Int) -> Bool {
    for i in from..<to where unsafe page[i] != 0 { return false }
    return true
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private mutating func publish(_ a: TrfsAnchor) -> Bool {
    clear()
    unsafe page.put(0, Self.anchorMagic)
    unsafe page.put(8, a.generation)
    unsafe page.put(16, a.tail)
    unsafe page.put(24, io.blocks)
    unsafe a.head.put(page, 32)
    unsafe TrfsSHA256.hash(.init(rebasing: p[..<4064])).put(page, 4064)
    // One forced-unit-access write where the device has one; the sectors
    // the anchor names were flushed before this.
    if unsafe !io.writeDurable(a.generation & 1, from: p) {
      noteFailure(.media)
      return false
    }
    return true
  }
  /// Format only provisioned zero anchors. Ordinary mount never formats.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func formatBlank() -> Bool {
    guard !systemAttempted, state == nil, incarnation < .max else { return false }
    beginMutation()
    for slot in UInt64(0)...1 {
      guard unsafe io.read(slot, into: page), blank(0, 4096) else { return false }
    }
    // Nothing beyond the anchors belongs to the new volume. Told before the
    // anchor is written, so a crash in between leaves a blank volume.
    io.discard(2, count: io.blocks - 2)
    let a = TrfsAnchor(generation: 1, tail: 2, head: .empty)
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
  /// Consume the one measured system-mount attempt.
  ///
  /// The caller takes the expected hash from the
  /// verified slot's immutable boot set. Its measurement provider must commit
  /// the digest to PCR 11 and publish the matching log event before success.
  public mutating func mountSystem(
    expected: TrfsDigest, measure: (TrfsDigest) -> Bool
  ) -> Bool {
    mountSystem(root: expected, measure: measure)
  }
  /// Input from the boot-set verifier, not a disk field or path. Bad length
  /// consumes this attempt too; a missing root must not select an unpinned mount.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func mountSystem(
    bootSetRoot bytes: UnsafeRawBufferPointer, measure: (TrfsDigest) -> Bool
  ) -> Bool {
    unsafe mountSystem(root: TrfsDigest(bytes), measure: measure)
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
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func select(expected: TrfsDigest?) -> TrfsAnchor? {
    guard state == nil, incarnation < .max else { return nil }
    var selected: TrfsAnchor?
    for slot in UInt64(0)...1 {
      guard unsafe io.read(slot, into: page) else { return nil }
      if blank(0, 4096) { continue }
      guard unsafe TrfsSHA256.hash(.init(rebasing: p[..<4064])) == TrfsDigest(p, 4064) else { continue }
      let a = unsafe TrfsAnchor(generation: p.word(8), tail: p.word(16), head: .init(p, 32))
      // Generation one is the formatter's exact initial state. Any written
      // chain has advanced the generation, so a checksum-valid anchor that
      // keeps generation one while moving the tail or head is malformed.
      guard unsafe p.word(0) == Self.anchorMagic, unsafe p.word(24) == io.blocks, blank(72, 4064),
        a.generation != 0, a.generation & 1 == slot, a.tail >= 2, a.tail <= io.blocks,
        a.head.valid(before: a.tail),
        a.generation != 1 || (a.tail == 2 && a.head == .empty)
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
    guard var a = selected, expected == nil || (a.head != .empty && expected == a.head.digest),
      a.head == .empty || record(a.head)
    else { return nil }
    if a.head != .empty {
      a.index = unsafe TrfsSnapshot(p, Self.indexAt)
      a.indexed = a.index != .empty
    }
    return a
  }
  private mutating func install(_ a: TrfsAnchor, readonly: Bool) {
    state = a
    incarnation += 1
    self.readonly = readonly
    next = a.tail
  }

  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  func read(_ ref: TrfsSnapshot) -> Bool {
    unsafe ref.block >= 2 && ref.block < io.blocks && io.read(ref.block, into: page)
      && TrfsSHA256.hash(p) == ref.digest
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func record(_ r: TrfsSnapshot) -> Bool {
    guard read(r), unsafe p.word(0) == Self.nodeMagic, unsafe p.word(8) != 0,
      unsafe TrfsSnapshot(p, 32).valid(before: r.block)
    else { return false }
    // An object ID is the allocation index of its creation inode, so no
    // record may use a file-system object that could not yet have existed.
    // Only the creation inode itself may sit exactly at that index.
    let object = unsafe p.word(8)
    let nameBytes = unsafe Int(page[114])
    guard blank(115, 128), blank(128 + nameBytes, Self.indexAt),
      unsafe TrfsSnapshot(p, Self.indexAt).valid(before: r.block)
    else { return false }
    let blob = unsafe TrfsSnapshot(p, 72)
    switch unsafe page[112] {
    case 1:  // directory entry, zero target = whiteout
      return unsafe object < r.block && blob == .empty && p.word(16) == 0 && page[113] == 0
        && nameBytes > 0 && (p.word(24) == 0 || p.word(24) < r.block)
        && Self.validName(UnsafeRawBufferPointer(rebasing: p[128..<(128 + nameBytes)]))
    case 2:  // inode, value = size
      if unsafe page[113] == TrfsNodeKind.symlink.rawValue {
        return unsafe object <= r.block && nameBytes == 0 && p.word(16) == 0
          && (1...4096).contains(p.word(24)) && blob != .empty && blob.valid(before: r.block)
      }
      return unsafe object <= r.block && blob == .empty && nameBytes == 0 && p.word(16) == 0
        && (page[113] == 1 || (page[113] == 2 && p.word(24) == 0))
    case 3:  // data page
      return unsafe object < r.block && nameBytes == 0 && page[113] == 0 && p.word(24) == 0
        && p.word(16) <= UInt64.max / 4096 && blob != .empty && blob.valid(before: r.block)
    case 4:  // truncate: older full pages at or above key are holes
      return unsafe object < r.block && nameBytes == 0 && page[113] == 0 && p.word(24) == 0
        && blob == .empty && p.word(16) <= (UInt64.max / 4096) + 1
    case 5:  // reserved extent: key = first sector, value = sectors, all before this record
      let first = unsafe p.word(16), count = unsafe p.word(24)
      return unsafe object < r.block && nameBytes == 0 && page[113] == 0 && blob == .empty
        && first >= 2 && count != 0 && first < r.block && count <= r.block - first
    default: return false
    }
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  static func validName(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard bytes.count > 0 && bytes.count <= 255 else { return false }
    var dotsOnly = bytes.count <= 2
    for i in 0..<bytes.count {
      let b = unsafe bytes[i]
      if b < 32 || b == 47 { return false }
      if b != 46 { dotsOnly = false }
    }
    return !dotsOnly
  }

  // nil = media/integrity failure, false = absent. Strictly decreasing
  // backward references bound the walk without consuming kernel stack.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func seek(
    _ root: TrfsSnapshot, _ tag: UInt8, _ id: UInt64,
    _ index: UInt64 = 0, _ name: UnsafeRawBufferPointer = unsafe .init(start: nil, count: 0)
  ) -> Bool? {
    var r = root
    while r != .empty {
      guard record(r) else { return nil }
      if unsafe tag == 3 && page[112] == 4 && p.word(8) == id && index >= p.word(16) {
        return false
      }
      if unsafe page[112] == tag && p.word(8) == id && p.word(16) == index && name.count == Int(page[114])
      {
        var matches = true
        for i in 0..<name.count where unsafe name[i] != page[128 + i] { matches = false; break }
        if matches { return true }
      }
      r = unsafe .init(p, 32)
    }
    return false
  }

  /// Where a snapshot's answers come from: its head record's index, or the
  /// record chain when the head carries none.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func mode(_ root: TrfsSnapshot) -> TrfsIndexMode? {
    if chainOnly { return .chain }
    if root == .empty { return .tree(.empty) }
    if let a = state, a.head == root { return a.indexed ? .tree(a.index) : .chain }
    guard record(root) else { return nil }
    let index = unsafe TrfsSnapshot(p, Self.indexAt)
    return index == .empty ? .chain : .tree(index)
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func hit(at o: Int) -> TrfsHit {
    if unsafe page[o + 16] == 2 && page[o + 17] == 2 {
      return unsafe .init(
        value: 0, subtype: 2, blob: .empty, parent: p.word(o + 32), parentKey: p.word(o + 40))
    }
    return unsafe .init(value: p.word(o + 24), subtype: page[o + 17], blob: .init(p, o + 32))
  }
  /// The newest state of one key in a snapshot; nil is a media or integrity
  /// failure. A removed name is absent in the index and a zero value in the
  /// chain.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func find(
    _ root: TrfsSnapshot, _ tag: UInt8, _ id: UInt64,
    _ index: UInt64 = 0, _ name: UnsafeRawBufferPointer = unsafe .init(start: nil, count: 0)
  ) -> TrfsFound? {
    guard let mode = mode(root) else { return nil }
    switch mode {
    case .chain:
      guard let found = unsafe seek(root, tag, id, index, name) else { return nil }
      return unsafe found
        ? .hit(.init(value: p.word(24), subtype: page[113], blob: .init(p, 72))) : .absent
    case .tree(let tree):
      if tag == 1 {
        switch unsafe indexDirent(tree, id, name) {
        case .failed: return nil
        case .absent: return .absent
        case .found(_, let child, let kind):
          return .hit(.init(value: child, subtype: kind, blob: .empty))
        }
      }
      switch indexFind(tree, .init(id, tag, index)) {
      case .failed: return nil
      case .absent: return .absent
      case .at(let o): return .hit(hit(at: o))
      }
    }
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func inodeHit(_ id: UInt64, _ root: TrfsSnapshot) -> TrfsHit? {
    guard let a = state, root.valid(before: a.tail), !readonly || root == a.head, id > 1,
      case .hit(let h)? = unsafe find(root, 2, id), TrfsNodeKind(rawValue: h.subtype) != nil
    else { return nil }
    return h
  }
  private func inode(_ id: UInt64, _ root: TrfsSnapshot) -> (TrfsNodeKind, UInt64)? {
    guard let a = state, root.valid(before: a.tail), !readonly || root == a.head else { return nil }
    if id == 1 { return (.directory, 0) }
    guard let h = inodeHit(id, root), let k = TrfsNodeKind(rawValue: h.subtype) else { return nil }
    return (k, h.value)
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func lookup(_ parent: UInt64, name: [UInt8], in root: TrfsSnapshot) -> TrfsLookup {
    name.withUnsafeBytes { unsafe lookup(parent, nameBytes: $0, in: root) }
  }
  /// Borrow a name outside the volume's scratch page for the duration of the walk.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func lookup(_ parent: UInt64, nameBytes name: UnsafeRawBufferPointer, in root: TrfsSnapshot) -> TrfsLookup {
    guard unsafe Self.validName(name), inode(parent, root)?.0 == .directory,
      let found = unsafe find(root, 1, parent, 0, name)
    else { return .damaged }
    guard case .hit(let entry) = found else { return .absent }
    let id = entry.value
    if id == 0 { return .absent }
    // An index entry carries the child's kind; a chain record does not.
    guard let k = TrfsNodeKind(rawValue: entry.subtype) ?? inode(id, root)?.0 else {
      return .damaged
    }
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
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func newerDirectoryEntry(
    in root: TrfsSnapshot, before end: TrfsSnapshot, parent: UInt64,
    name: borrowing InlineArray<255, UInt8>, count: Int
  ) -> Bool? {
    var reference = root
    while reference != end {
      guard reference != .empty, record(reference) else { return nil }
      let previous = unsafe TrfsSnapshot(p, 32)
      if unsafe page[112] == 1 && p.word(8) == parent && Int(page[114]) == count {
        var same = true
        for index in 0..<count where unsafe page[128 + index] != name[index] {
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
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func forEachEntry(
    of directory: UInt64, in root: TrfsSnapshot,
    body: (UInt64, TrfsNodeKind, UnsafeRawBufferPointer) -> Bool
  ) -> Bool? {
    guard inode(directory, root)?.0 == .directory, let mode = mode(root) else { return nil }
    if case .tree(let tree) = mode { return unsafe forEachIndexed(tree, directory, body) }
    var reference = root
    while reference != .empty {
      guard record(reference) else { return nil }
      let previous = unsafe TrfsSnapshot(p, 32)
      if unsafe page[112] == 1 && p.word(8) == directory {
        let count = unsafe Int(page[114])
        let child = unsafe p.word(24)
        var name = InlineArray<255, UInt8>(repeating: 0)
        for index in 0..<count { name[index] = unsafe page[128 + index] }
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
            proceed = unsafe body(child, kind, UnsafeRawBufferPointer(start: base, count: count))
          }
          if !proceed { return false }
        }
      }
      reference = previous
    }
    return true
  }

  /// Enumerate from the index: a directory's names are adjacent leaf entries
  /// that carry the child and its kind, so nothing else is read. The leaf is
  /// found again by key if `body` used the scratch page.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func forEachIndexed(
    _ tree: TrfsSnapshot, _ directory: UInt64,
    _ body: (UInt64, TrfsNodeKind, UnsafeRawBufferPointer) -> Bool
  ) -> Bool? {
    unsafe forEachIndexed(tree, directory, from: 0) { child, kind, name, _ in unsafe body(child, kind, name) }
  }

  /// Enumerate one directory from a cursor, so a listing that is read in
  /// several calls costs each call only the entries it returns. Cursor 0
  /// starts the directory; `body` receives with every entry the cursor that
  /// resumes after it, or 0 when no entry can follow. In an indexed snapshot
  /// the cursor is a position in the directory's key order and resuming is
  /// one index descent; a snapshot answered from the record chain has no
  /// such order and the cursor counts entries, so resuming walks past them.
  /// Results and `body`'s obligations are those of `forEachEntry(of:in:body:)`.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func forEachEntry(
    of directory: UInt64, in root: TrfsSnapshot, from cursor: UInt64,
    body: (UInt64, TrfsNodeKind, UnsafeRawBufferPointer, UInt64) -> Bool
  ) -> Bool? {
    guard inode(directory, root)?.0 == .directory, let mode = mode(root) else { return nil }
    if case .tree(let tree) = mode { return unsafe forEachIndexed(tree, directory, from: cursor, body) }
    var ordinal: UInt64 = 0
    return unsafe forEachEntry(of: directory, in: root) { child, kind, name in
      ordinal += 1
      if ordinal <= cursor { return true }
      return unsafe body(child, kind, name, ordinal)
    }
  }

  /// The directory that holds the directory `id`, or nil when `id` is the
  /// root, is not a directory, or the snapshot is answered from the record
  /// chain, which does not store it.
  public func parent(ofDirectory id: UInt64, in root: TrfsSnapshot) -> UInt64? {
    guard let hit = inodeHit(id, root), hit.subtype == TrfsNodeKind.directory.rawValue,
      hit.parent != 0
    else { return nil }
    return hit.parent
  }

  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func forEachIndexed(
    _ tree: TrfsSnapshot, _ directory: UInt64, from cursor: UInt64,
    _ body: (UInt64, TrfsNodeKind, UnsafeRawBufferPointer, UInt64) -> Bool
  ) -> Bool? {
    let end = TrfsIndexKey(directory, 2, 0)
    var from = TrfsIndexKey(directory, 1, cursor)
    while true {
      var o: Int
      switch indexCeil(tree, from, before: end) {
      case .failed: return nil
      case .end: return true
      case .at(let at): o = at
      }
      while true {
        let key = indexKey(o), child = unsafe p.word(o + 24)
        from = key.successor
        if child != 0 {
          guard let kind = unsafe TrfsNodeKind(rawValue: page[o + 17]) else { return nil }
          let count = unsafe Int(page[o + 18])
          var name = InlineArray<255, UInt8>(repeating: 0)
          for index in 0..<count { name[index] = unsafe page[o + 32 + index] }
          var proceed = true
          withUnsafeBytes(of: &name) { bytes in
            guard let base = bytes.baseAddress else {
              proceed = false
              return
            }
            proceed = unsafe body(
              child, kind, UnsafeRawBufferPointer(start: base, count: count), key.key &+ 1)
          }
          if !proceed { return false }
          guard unsafe p.word(0) == Self.indexMagic, unsafe page[8] == 0, o + 32 <= 32 + indexUsed,
            indexKey(o) == key
          else { break }
        }
        o += leafSize(o)
        guard o < 32 + indexUsed else { break }
        guard indexKey(o).precedes(end) else { return true }
      }
    }
  }

#if !hasFeature(Embedded)
  /// Enumerate live entries as hosted arrays. Kernel composition uses
  /// `forEachEntry`; this convenience is compiled out of Embedded Swift
  /// because every returned name allocates.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func entries(of directory: UInt64, in root: TrfsSnapshot) -> [TrfsDirectoryEntry]? {
    var result: [TrfsDirectoryEntry] = []
    let completed = unsafe forEachEntry(of: directory, in: root) { id, kind, bytes in
      unsafe result.append(TrfsDirectoryEntry(id: id, kind: kind, name: Array(bytes)))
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
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public static func validLinkTargetBytes(_ target: UnsafeRawBufferPointer) -> Bool {
    unsafe trfsValidLinkTargetBytes(target)
  }
#if !hasFeature(Embedded)
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public static func validLinkTarget(_ target: [UInt8]) -> Bool {
    target.withUnsafeBytes { unsafe trfsValidLinkTargetBytes($0) }
  }
#endif
  /// Copy one authenticated symlink target into caller-owned output. This is
  /// the kernel spelling of `readLink`; no heap byte string is constructed.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func readLinkBytes(
    _ link: UInt64, in root: TrfsSnapshot, into output: UnsafeMutableBufferPointer<UInt8>
  ) -> Int? {
    unsafe copyTarget(of: link, into: output, in: root)
  }

#if !hasFeature(Embedded)
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func target(of link: UInt64, in root: TrfsSnapshot) -> [UInt8]? {
    guard let h = inodeHit(link, root), h.subtype == 3, h.value <= 4096,
      read(h.blob), blank(Int(h.value), 4096)
    else { return nil }
    let length = h.value
    let bytes = unsafe Array(p[..<Int(length)])
    return Self.validLinkTarget(bytes) ? bytes : nil
  }
#endif
  /// Copy one symlink target into walk scratch. The fixed volume metadata page
  /// remains reusable because the resolver owns the copied bytes afterwards.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func copyTarget(
    of link: UInt64, into output: UnsafeMutableBufferPointer<UInt8>, in root: TrfsSnapshot
  ) -> Int? {
    guard let h = inodeHit(link, root), h.subtype == 3, h.value <= 4096, read(h.blob)
    else { return nil }
    let count = Int(h.value)
    guard count <= output.count, blank(count, 4096) else { return nil }
    for index in 0..<count { unsafe output[index] = p[index] }
    guard let base = output.baseAddress else { return nil }
    return unsafe Self.validLinkTargetBytes(UnsafeRawBufferPointer(start: base, count: count)) ? count : nil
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
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func resolveBytes(
    from node: UInt64, relative: UnsafeRawBufferPointer, followLinks: Bool,
    storage: TrfsWalkStorage, in root: TrfsSnapshot
  ) -> Walk {
    guard let (kind, _) = inode(node, root) else { return .damaged }
    if unsafe relative.isEmpty { return .found(node) }
    guard kind == .directory else { return .notDirectory }
    return unsafe scopedLookupBytes(node, relative: relative, followLinks: followLinks, storage: storage) {
      parent, name, targetOut in
      switch unsafe lookup(parent, nameBytes: name, in: root) {
      case .absent: return .missing
      case .damaged: return .damaged
      case .directory(let id): return .directory(id)
      case .file(let id): return .file(id)
      case .symlink(let id):
        guard let count = unsafe copyTarget(of: id, into: targetOut, in: root) else { return .damaged }
        return .symlink(id, count)
      }
    }
  }

#if !hasFeature(Embedded)
  /// Hosted compatibility wrapper for tests and user-space tools. Kernel
  /// composition calls `resolveBytes` directly.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func resolve(
    from node: UInt64, relative: [UInt8], followLinks: Bool, storage: TrfsWalkStorage,
    in root: TrfsSnapshot
  ) -> Walk {
    relative.withUnsafeBytes { bytes in
      unsafe resolveBytes(
        from: node, relative: bytes, followLinks: followLinks, storage: storage, in: root)
    }
  }
#endif
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  mutating func appendPage(_ bytes: UnsafeRawBufferPointer) -> TrfsSnapshot? {
    guard bytes.count == 4096 else { return nil }
    guard next < io.blocks else {
      noteFailure(.spaceExhausted)
      return nil
    }
    let r = unsafe TrfsSnapshot(next, TrfsSHA256.hash(bytes))
    // A zero digest is reserved as the format's empty-reference sentinel; this
    // rejection is a format invariant, not evidence of a media failure.
    guard r.digest != .zero else { return nil }
    guard unsafe io.write(next, from: bytes) else {
      noteFailure(.media)
      return nil
    }
    next += 1
    return r
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private static var emptyBytes: UnsafeRawBufferPointer {
    unsafe UnsafeRawBufferPointer(start: nil, count: 0)
  }

  /// Append one metadata record. The name is borrowed only while the record
  /// is encoded; kernel callers never need an allocating byte array.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private mutating func appendBytes(
    _ prev: TrfsSnapshot, tag: UInt8, id: UInt64, key: UInt64 = 0,
    value: UInt64 = 0, name: UnsafeRawBufferPointer, kind: UInt8 = 0,
    blob: TrfsSnapshot = .empty, index: TrfsSnapshot? = nil
  ) -> TrfsSnapshot? {
    guard name.count <= 255 else { return nil }
    clear()
    unsafe page.put(0, Self.nodeMagic)
    unsafe page.put(8, id)
    unsafe page.put(16, key)
    unsafe page.put(24, value)
    unsafe prev.put(page, 32)
    unsafe blob.put(page, 72)
    unsafe page[112] = tag
    unsafe page[113] = kind
    unsafe page[114] = UInt8(name.count)
    for i in 0..<name.count { unsafe page[128 + i] = name[i] }
    unsafe (index ?? .empty).put(page, Self.indexAt)
    return unsafe appendPage(p)
  }

  /// Start one transaction on the published head. Sectors past the anchor's
  /// first unused sector are in no snapshot, so whatever a failed transaction
  /// left there is written over. The second value is the head's index, or nil
  /// when the head is answered from the record chain and stays that way.
  private mutating func begin() -> (TrfsAnchor, TrfsSnapshot?)? {
    beginMutation()
    guard let a = writable else {
      if !readonly, let state, state.generation == .max { noteFailure(.generationExhausted) }
      return nil
    }
    next = a.tail
    txStart = a.tail
    return (a, a.indexed && !chainOnly ? a.index : nil)
  }
  /// Whether the diagnosed publication failure is exhaustion rather than
  /// media or integrity damage. Generation exhaustion is terminal append
  /// capacity in v1 even when sectors remain physically unused.
  var noSpaceFailure: Bool {
    lastFailure == .spaceExhausted || lastFailure == .generationExhausted
  }
  private mutating func indexSet(_ tree: inout TrfsSnapshot?, _ e: TrfsIndexEntry) -> Bool {
    guard let old = tree else { return true }
    guard let new = indexPut(old, e) else { return false }
    tree = new
    return true
  }
  /// Name `child` in the index. Returns the name's key (zero without an index).
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private mutating func indexLink(
    _ tree: inout TrfsSnapshot?, _ parent: UInt64, _ name: UnsafeRawBufferPointer,
    _ child: UInt64, _ kind: UInt8
  ) -> UInt64? {
    guard let old = tree else { return 0 }
    let key: UInt64
    switch unsafe indexDirent(old, parent, name) {
    case .failed: return nil
    case .absent(let free): key = free
    case .found(let found, _, _): key = found
    }
    guard
      let new = unsafe indexPut(
        old, .init(key: .init(parent, 1, key), subtype: kind, value: child, name: name))
    else { return nil }
    tree = new
    return key
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private mutating func indexUnlink(
    _ tree: inout TrfsSnapshot?, _ parent: UInt64, _ name: UnsafeRawBufferPointer
  ) -> Bool {
    guard let old = tree else { return true }
    switch unsafe indexDirent(old, parent, name) {
    case .failed: return false
    case .absent: return true
    case .found(let key, _, _):
      guard let new = indexRemoveDirent(old, parent, key: key) else { return false }
      tree = new
      return true
    }
  }
  private mutating func indexCut(
    _ tree: inout TrfsSnapshot?, from lo: TrfsIndexKey, before end: TrfsIndexKey
  ) -> Bool {
    guard let old = tree else { return true }
    guard let new = indexRemoveRange(old, from: lo, before: end) else { return false }
    tree = new
    return true
  }
  private static func directoryEntry(_ id: UInt64, parent: UInt64, key: UInt64) -> TrfsIndexEntry {
    // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
    unsafe .init(key: .init(id, 2, 0), subtype: 2, parent: parent, parentKey: key)
  }
  private static func fileEntry(_ id: UInt64, length: UInt64) -> TrfsIndexEntry {
    // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
    unsafe .init(key: .init(id, 2, 0), subtype: 1, value: length)
  }
  private static func pageEntry(_ id: UInt64, _ index: UInt64, _ blob: TrfsSnapshot)
    -> TrfsIndexEntry
  {
    // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
    unsafe .init(key: .init(id, 3, index), blob: blob)
  }
  private var writable: TrfsAnchor? {
    guard !readonly, let a = state, a.generation < .max else { return nil }
    return a
  }
  private mutating func commit(_ head: TrfsSnapshot, _ base: TrfsAnchor, _ tree: TrfsSnapshot?)
    -> Bool
  {
    // A record whose index reference is empty is answered from the chain, so
    // a head with an index always names a node.
    if let tree, (tree == .empty) != (head == .empty) { return false }
    let a = TrfsAnchor(
      generation: base.generation + 1, tail: next, head: head, index: tree ?? .empty,
      indexed: tree != nil)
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
  // Names and link targets are borrowed bytes, disjoint from the volume
  // scratch page, so a kernel caller names an entry without an array. The
  // array forms below forward here.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func create(
    _ parent: UInt64, nameBytes name: UnsafeRawBufferPointer, kind: TrfsNodeKind
  ) -> UInt64? {
    guard kind != .symlink, let (a, base) = begin(),
      unsafe lookup(parent, nameBytes: name, in: a.head) == .absent
    else { return nil }
    var tree = base
    let id = next
    guard let i = unsafe appendBytes(a.head, tag: 2, id: id, name: Self.emptyBytes, kind: kind.rawValue),
      let key = unsafe indexLink(&tree, parent, name, id, kind.rawValue),
      indexSet(
        &tree,
        kind == .directory
          ? Self.directoryEntry(id, parent: parent, key: key) : Self.fileEntry(id, length: 0)),
      let d = unsafe appendBytes(i, tag: 1, id: parent, value: id, name: name, index: tree),
      commit(d, a, tree)
    else { return nil }
    return id
  }
  /// Publish target, inode and name together. Targets may be dangling.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func createSymlink(
    _ parent: UInt64, nameBytes name: UnsafeRawBufferPointer,
    targetBytes target: UnsafeRawBufferPointer
  ) -> UInt64? {
    guard let (a, base) = begin(),
      unsafe Self.validLinkTargetBytes(target),
      unsafe lookup(parent, nameBytes: name, in: a.head) == .absent
    else { return nil }
    var tree = base
    clear()
    for i in 0..<target.count { unsafe page[i] = target[i] }
    guard let blob = unsafe appendPage(p) else { return nil }
    let id = next
    guard let i = unsafe appendBytes(a.head, tag: 2, id: id, value: UInt64(target.count),
      name: Self.emptyBytes, kind: TrfsNodeKind.symlink.rawValue, blob: blob),
      unsafe indexLink(&tree, parent, name, id, TrfsNodeKind.symlink.rawValue) != nil,
      unsafe indexSet(
        &tree,
        .init(key: .init(id, 2, 0), subtype: 3, value: UInt64(target.count), blob: blob)),
      let d = unsafe appendBytes(i, tag: 1, id: parent, value: id, name: name, index: tree),
      commit(d, a, tree)
    else { return nil }
    return id
  }
  private func nonDirectory(_ entry: TrfsLookup) -> UInt64? {
    switch entry {
    case .file(let id), .symlink(let id): return id
    default: return nil
    }
  }
  private func kindByte(_ entry: TrfsLookup) -> UInt8 {
    switch entry {
    case .file: return 1
    case .directory: return 2
    case .symlink: return 3
    default: return 0
    }
  }
  /// The namespace caller checks source Delete, destination Create, and
  /// destination Delete when displacing an entry. Never follow either link.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func moveFile(
    _ parent: UInt64, nameBytes name: UnsafeRawBufferPointer, to dir: UInt64,
    asBytes dest: UnsafeRawBufferPointer, mode: TrfsRenameMode = .noReplace
  ) -> Bool {
    guard let (a, base) = begin() else { return false }
    let source = unsafe lookup(parent, nameBytes: name, in: a.head)
    guard let id = nonDirectory(source) else { return false }
    var tree = base
    // Replacing or exchanging a name with itself is already in its only
    // possible final state, so it is an atomic no-op. No-replace still fails
    // because that destination is not absent.
    if unsafe parent == dir && Self.sameBytes(name, dest) { return mode != .noReplace }
    let other = unsafe lookup(dir, nameBytes: dest, in: a.head)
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
    guard let first = unsafe appendBytes(a.head, tag: 1, id: parent, value: replacement, name: name),
      unsafe replacement == 0
        ? indexUnlink(&tree, parent, name)
        : indexLink(&tree, parent, name, replacement, kindByte(other)) != nil,
      unsafe indexLink(&tree, dir, dest, id, kindByte(source)) != nil,
      let added = unsafe appendBytes(first, tag: 1, id: dir, value: id, name: dest, index: tree)
    else { return false }
    return commit(added, a, tree)
  }

  /// Find the live parent entry of a directory object. Directory objects are
  /// tree nodes, so exactly one newest non-whiteout entry may value the child.
  /// Older links suppressed by rename whiteouts are not parents, and a second
  /// live link is damage rather than permission to choose one. The nested
  /// newest-record check rescans fixed chain state; no growable link index is
  /// needed.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func parentOfDirectory(_ child: UInt64, in root: TrfsSnapshot) -> TrfsParentLookup {
    guard let mode = mode(root) else { return .damaged }
    if case .tree(let tree) = mode {
      // The index keeps each directory's parent beside its inode.
      guard case .at(let o) = indexFind(tree, .init(child, 2, 0)), unsafe page[o + 17] == 2 else {
        return .damaged
      }
      let parent = unsafe p.word(o + 32)
      guard parent != child else { return .damaged }
      return parent == 0 ? .absent : .parent(parent)
    }
    var reference = root
    var found = false
    var foundParent: UInt64 = 0
    while reference != .empty {
      guard record(reference) else { return .damaged }
      let previous = unsafe TrfsSnapshot(p, 32)
      if unsafe page[112] == 1, unsafe p.word(24) == child {
        let parent = unsafe p.word(8)
        guard parent != 0, parent != child else { return .damaged }
        let count = unsafe Int(page[114])
        var entryName = InlineArray<255, UInt8>(repeating: 0)
        for index in 0..<count { entryName[index] = unsafe page[128 + index] }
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
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func moveDirectory(
    _ parent: UInt64, nameBytes name: UnsafeRawBufferPointer, to dir: UInt64,
    asBytes dest: UnsafeRawBufferPointer
  ) -> Bool {
    guard let (a, base) = begin(),
      case .directory(let id) = unsafe lookup(parent, nameBytes: name, in: a.head),
      id != 1, unsafe lookup(dir, nameBytes: dest, in: a.head) == .absent,
      inode(dir, a.head)?.0 == .directory
    else { return false }
    guard lineageContains(id, start: dir, in: a.head) == false else { return false }
    var tree = base
    guard let whiteout = unsafe appendBytes(a.head, tag: 1, id: parent, name: name),
      unsafe indexUnlink(&tree, parent, name),
      let key = unsafe indexLink(&tree, dir, dest, id, 2),
      indexSet(&tree, Self.directoryEntry(id, parent: dir, key: key)),
      let added = unsafe appendBytes(whiteout, tag: 1, id: dir, value: id, name: dest, index: tree)
    else { return false }
    return commit(added, a, tree)
  }

  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func unlinkFile(_ parent: UInt64, nameBytes name: UnsafeRawBufferPointer) -> Bool {
    guard let (a, base) = begin(), unsafe nonDirectory(lookup(parent, nameBytes: name, in: a.head)) != nil
    else { return false }
    var tree = base
    guard unsafe indexUnlink(&tree, parent, name),
      let removed = unsafe appendBytes(a.head, tag: 1, id: parent, name: name, index: tree)
    else { return false }
    return commit(removed, a, tree)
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
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func unlinkDirectory(
    _ parent: UInt64, nameBytes name: UnsafeRawBufferPointer, recursive: Bool = false
  ) -> Bool {
    guard let (a, base) = begin(),
      case .directory(let root) = unsafe lookup(parent, nameBytes: name, in: a.head), root != 1
    else { return false }

    if !recursive {
      var nonempty = false
      let enumeration = unsafe forEachEntry(of: root, in: a.head) { _, _, _ in
        nonempty = true
        return false
      }
      guard let completed = enumeration else { return false }
      // A false completion is the deliberate early stop after the first child.
      guard completed || nonempty else { return false }
      return unsafe !nonempty && unlinkFileLikeDirectory(parent, name: name, id: root, base: a, base)
    }
    if let base { return unsafe unlinkIndexedTree(parent, name: name, root: root, a, base) }

    var head = a.head
    guard let first = unsafe appendBytes(head, tag: 1, id: parent, name: name) else { return false }
    head = first

    var reference = a.head
    while reference != .empty {
      guard record(reference) else { return false }
      let previous = unsafe TrfsSnapshot(p, 32)
      if unsafe page[112] == 1 {
        let entryParent = unsafe p.word(8)
        let child = unsafe p.word(24)
        let count = unsafe Int(page[114])
        var entryName = InlineArray<255, UInt8>(repeating: 0)
        for index in 0..<count { entryName[index] = unsafe page[128 + index] }
        if child != 0,
          lineageContains(root, start: entryParent, in: a.head) == true,
          newerDirectoryEntry(
            in: a.head, before: reference, parent: entryParent,
            name: entryName, count: count) == false
        {
          var nextHead: TrfsSnapshot?
          withUnsafeBytes(of: &entryName) { bytes in
            if let base = bytes.baseAddress {
              nextHead = unsafe appendBytes(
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
    return commit(head, a, nil)
  }
  /// Recursive removal through the index. The subtree is walked depth first
  /// in the index of the published head, which this transaction never
  /// changes; the way back up is each directory's stored parent and name key,
  /// so the walk keeps no stack. Every live name gets its whiteout record and
  /// each directory's names leave the new index as one range.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private mutating func unlinkIndexedTree(
    _ parent: UInt64, name: UnsafeRawBufferPointer, root: UInt64, _ a: TrfsAnchor,
    _ base: TrfsSnapshot
  ) -> Bool {
    var tree: TrfsSnapshot? = base
    var head = a.head
    var current = root
    var cursor = TrfsIndexKey(root, 1, 0)
    var entryName = InlineArray<255, UInt8>(repeating: 0)
    while true {
      switch indexCeil(base, cursor, before: .init(current, 2, 0)) {
      case .failed: return false
      case .at(let o):
        let child = unsafe p.word(o + 24), kind = unsafe page[o + 17], count = unsafe Int(page[o + 18])
        cursor = indexKey(o).successor
        guard child != 0 else { continue }
        for index in 0..<count { entryName[index] = unsafe page[o + 32 + index] }
        var nextHead: TrfsSnapshot?
        withUnsafeBytes(of: &entryName) { bytes in
          if let start = bytes.baseAddress {
            nextHead = unsafe appendBytes(
              head, tag: 1, id: current, name: UnsafeRawBufferPointer(start: start, count: count))
          }
        }
        guard let appended = nextHead else { return false }
        head = appended
        if kind == 2 {
          current = child
          cursor = .init(child, 1, 0)
        }
      case .end:
        guard indexCut(&tree, from: .init(current, 1, 0), before: .init(current, 2, 0)),
          indexSet(&tree, Self.directoryEntry(current, parent: 0, key: 0))
        else { return false }
        if current == root {
          guard unsafe indexUnlink(&tree, parent, name),
            let last = unsafe appendBytes(head, tag: 1, id: parent, name: name, index: tree)
          else { return false }
          return commit(last, a, tree)
        }
        guard case .at(let o) = indexFind(base, .init(current, 2, 0)), unsafe page[o + 17] == 2,
          unsafe p.word(o + 32) != 0
        else { return false }
        cursor = unsafe TrfsIndexKey(p.word(o + 32), 1, p.word(o + 40)).successor
        current = unsafe p.word(o + 32)
      }
    }
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private mutating func unlinkFileLikeDirectory(
    _ parent: UInt64, name: UnsafeRawBufferPointer, id: UInt64, base: TrfsAnchor,
    _ index: TrfsSnapshot?
  ) -> Bool {
    var tree = index
    guard unsafe indexUnlink(&tree, parent, name),
      indexSet(&tree, Self.directoryEntry(id, parent: 0, key: 0)),
      let removed = unsafe appendBytes(base.head, tag: 1, id: parent, name: name, index: tree)
    else { return false }
    return commit(removed, base, tree)
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func create(_ parent: UInt64, name: [UInt8], kind: TrfsNodeKind) -> UInt64? {
    name.withUnsafeBytes { unsafe create(parent, nameBytes: $0, kind: kind) }
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func createSymlink(_ parent: UInt64, name: [UInt8], target: [UInt8]) -> UInt64? {
    name.withUnsafeBytes { n in
      target.withUnsafeBytes { unsafe createSymlink(parent, nameBytes: n, targetBytes: $0) }
    }
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func moveFile(
    _ parent: UInt64, name: [UInt8], to dir: UInt64, as dest: [UInt8],
    mode: TrfsRenameMode = .noReplace
  ) -> Bool {
    name.withUnsafeBytes { n in
      dest.withUnsafeBytes { unsafe moveFile(parent, nameBytes: n, to: dir, asBytes: $0, mode: mode) }
    }
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func moveDirectory(
    _ parent: UInt64, name: [UInt8], to dir: UInt64, as dest: [UInt8]
  ) -> Bool {
    name.withUnsafeBytes { n in
      dest.withUnsafeBytes { unsafe moveDirectory(parent, nameBytes: n, to: dir, asBytes: $0) }
    }
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func unlinkFile(_ parent: UInt64, name: [UInt8]) -> Bool {
    name.withUnsafeBytes { unsafe unlinkFile(parent, nameBytes: $0) }
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func unlinkDirectory(
    _ parent: UInt64, name: [UInt8], recursive: Bool = false
  ) -> Bool {
    name.withUnsafeBytes { unsafe unlinkDirectory(parent, nameBytes: $0, recursive: recursive) }
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  static func sameBytes(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer) -> Bool {
    guard a.count == b.count else { return false }
    for i in 0..<a.count where unsafe a[i] != b[i] { return false }
    return true
  }
  /// Whether a mapping record is the newest mapping for its page and is not
  /// suppressed by a truncate barrier newer than the record. The scan uses
  /// only chain state so cloning needs no growable index map. Indexes copied
  /// by the clone are unique, so their publication order is immaterial.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  private func mappingIsLive(
    in root: TrfsSnapshot, before end: TrfsSnapshot, file: UInt64, index: UInt64
  ) -> Bool? {
    var reference = root
    while reference != end {
      guard reference != .empty, record(reference) else { return nil }
      let previous = unsafe TrfsSnapshot(p, 32)
      if unsafe p.word(8) == file {
        if unsafe page[112] == 3 && p.word(16) == index { return false }
        if unsafe page[112] == 4 && index >= p.word(16) { return false }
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
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func cloneFile(_ destination: UInt64, from source: UInt64) -> Bool {
    guard let (a, base) = begin(), let size = length(source, in: a.head),
      length(destination, in: a.head) != nil
    else { return false }
    if destination == source { return true }
    guard var head = unsafe appendBytes(a.head, tag: 4, id: destination, key: 0, name: Self.emptyBytes)
    else { return false }
    if let base {
      // The source's live pages are adjacent in the index.
      var tree: TrfsSnapshot? = base
      guard indexCut(&tree, from: .init(destination, 3, 0), before: .init(destination, 4, 0))
      else { return false }
      let end = TrfsIndexKey(source, 4, 0)
      var cursor = TrfsIndexKey(source, 3, 0)
      copy: while true {
        switch indexCeil(base, cursor, before: end) {
        case .failed: return false
        case .end: break copy
        case .at(let o):
          let index = unsafe p.word(o + 8), blob = unsafe TrfsSnapshot(p, o + 32)
          cursor = indexKey(o).successor
          guard
            let mapping = unsafe appendBytes(
              head, tag: 3, id: destination, key: index, name: Self.emptyBytes, blob: blob),
            indexSet(&tree, Self.pageEntry(destination, index, blob))
          else { return false }
          head = mapping
        }
      }
      guard indexSet(&tree, Self.fileEntry(destination, length: size)),
        let inode = unsafe appendBytes(
          head, tag: 2, id: destination, value: size, name: Self.emptyBytes, kind: 1, index: tree)
      else { return false }
      return commit(inode, a, tree)
    }
    var reference = a.head
    while reference != .empty {
      guard record(reference) else { return false }
      let previous = unsafe TrfsSnapshot(p, 32)
      if unsafe page[112] == 3 && p.word(8) == source {
        let index = unsafe p.word(16)
        let blob = unsafe TrfsSnapshot(p, 72)
        guard let live = mappingIsLive(in: a.head, before: reference, file: source, index: index)
        else { return false }
        if live {
          guard let mapping = unsafe appendBytes(
            head, tag: 3, id: destination, key: index, name: Self.emptyBytes, blob: blob)
          else { return false }
          head = mapping
        }
      }
      reference = previous
    }
    guard let inode = unsafe appendBytes(head, tag: 2, id: destination, value: size, name: Self.emptyBytes, kind: 1)
    else { return false }
    return commit(inode, a, nil)
  }
  public func length(_ file: UInt64, in root: TrfsSnapshot) -> UInt64? {
    guard let (k, n) = inode(file, root), k == .file else { return nil }
    return n
  }

  /// Sector-backed bytes live for `file` in `root`.
  ///
  /// TRFS backs every mapped file page with one whole 4 KiB sector, including
  /// a partial final page and zero-page backing preallocated beyond EOF. The
  /// answer is therefore the number of live page mappings times 4 KiB, never
  /// the byte length rounded up: holes never backed and mappings removed by a
  /// truncate barrier are absent, while canonical zero backing published for a
  /// punch or zero range and clone-shared mappings still belong to each file
  /// that names them. A reserved extent also belongs to the file although no
  /// snapshot exposes its bytes, so its whole sectors are counted too; a clone
  /// does not acquire that reservation. An indexed snapshot enumerates only
  /// the adjacent live tag-3 entries. A chain snapshot applies the same
  /// newest-mapping and truncate-barrier rule as cloning, with bounded rescans
  /// rather than heap state. Nil is media or integrity damage, or a non-file
  /// object. If a theoretical maximum-size file ever has more backing than a
  /// byte count can represent, the answer saturates at `UInt64.max`; no
  /// smaller answer is rounded.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func allocatedBytes(of file: UInt64, in root: TrfsSnapshot) -> UInt64? {
    guard length(file, in: root) != nil, let mode = mode(root) else { return nil }
    var backing: UInt64 = 0
    switch mode {
    case .tree(let tree):
      let end = TrfsIndexKey(file, 4, 0)
      var cursor = TrfsIndexKey(file, 3, 0)
      scan: while true {
        switch indexCeil(tree, cursor, before: end) {
        case .failed: return nil
        case .end: break scan
        case .at(let o):
          cursor = indexKey(o).successor
          backing += 1
        }
      }
    case .chain:
      var reference = root
      while reference != .empty {
        guard record(reference) else { return nil }
        let previous = unsafe TrfsSnapshot(p, 32)
        if unsafe page[112] == 3 && p.word(8) == file {
          let index = unsafe p.word(16)
          guard let live = mappingIsLive(in: root, before: reference, file: file, index: index)
          else { return nil }
          if live { backing += 1 }
        }
        reference = previous
      }
    }
    switch extent(of: file, in: root) {
    case .damaged: return nil
    case .absent: break
    case .extent(let extent):
      let sum = backing.addingReportingOverflow(extent.sectors)
      backing = sum.overflow ? .max : sum.partialValue
    }
    let counted = backing.multipliedReportingOverflow(by: 4096)
    return counted.overflow ? .max : counted.partialValue
  }

  /// The volume-local kind of an object in one authenticated snapshot. The
  /// result is a fact used by kernel namespace enforcement, never a capability.
  public func kind(of id: UInt64, in root: TrfsSnapshot) -> TrfsNodeKind? {
    inode(id, root)?.0
  }
  /// Push every sector and anchor to the trusted media contract. Ordinary
  /// committed transactions already flushed before acknowledgement, so this
  /// terminal operation is for media shared with out-of-transaction users
  /// such as reserved extents, not for making an acknowledged file mutation
  /// durable a second time.
  public func flush() -> Bool { io.flush() }
  /// Caller holds Write and serializes the VM range lock with publication.
  /// Check actual live mappings before shrinking, not just active I/O leases.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func resize(
    _ file: UInt64, to size: UInt64, limit: UInt64, isUnmapped: (Range<UInt64>) -> Bool
  ) -> TrfsResizeResult {
    beginMutation()
    guard size <= limit else { return .outOfRange }
    guard let (a, base) = begin(), let old = length(file, in: a.head) else {
      return noSpaceFailure ? .noSpace : .failed
    }
    if old == size { return .ok }
    var head = a.head
    var tree = base
    if size < old {
      guard isUnmapped(size..<old) else { return .busy }
      let index = size / 4096, tail = Int(size % 4096)
      if tail > 0 {
        guard let found = unsafe find(head, 3, file, index) else { return .failed }
        if case .hit(let mapped) = found {
          guard read(mapped.blob), blank(Int(min(4096, old - index * 4096)), 4096)
          else { return .failed }
          for i in tail..<4096 { unsafe page[i] = 0 }
          guard let blob = unsafe appendPage(p),
            let map = unsafe appendBytes(head, tag: 3, id: file, key: index, name: Self.emptyBytes, blob: blob),
            indexSet(&tree, Self.pageEntry(file, index, blob))
          else { return noSpaceFailure ? .noSpace : .failed }
          head = map
        }
      }
      let first = index + (tail == 0 ? 0 : 1)
      guard let barrier = unsafe appendBytes(head, tag: 4, id: file, key: first, name: Self.emptyBytes),
        indexCut(&tree, from: .init(file, 3, first), before: .init(file, 4, 0))
      else { return noSpaceFailure ? .noSpace : .failed }
      head = barrier
    }
    guard indexSet(&tree, Self.fileEntry(file, length: size)),
      let inode = unsafe appendBytes(
        head, tag: 2, id: file, value: size, name: Self.emptyBytes, kind: 1, index: tree),
      commit(inode, a, tree)
    else { return noSpaceFailure ? .noSpace : .failed }
    return .ok
  }
  /// True only when a live mapping exists. Absence and a hole suppressed by
  /// a truncate barrier are both false; integrity failure is nil.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  func pageIsMapped(_ file: UInt64, index: UInt64, in root: TrfsSnapshot) -> Bool? {
    guard length(file, in: root) != nil else { return nil }
    guard let found = unsafe find(root, 3, file, index) else { return nil }
    if case .hit = found { return true }
    return false
  }

  /// Allocate full zero pages without changing the inode's byte length. The
  /// mappings are ordinary immutable copy-on-write pages: they are invisible
  /// beyond EOF now and provide canonical zeros if a later resize covers them.
  /// Every page and mapping in the range is published under one anchor, so a
  /// crash or media failure cannot expose a prefix of the allocation.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  mutating func allocateZeroPages(_ file: UInt64, first index: UInt64, count: UInt64) -> Bool {
    // A page key names byte positions in the format's UInt64 byte space;
    // higher keys cannot represent even their first byte.
    guard count != 0, index <= UInt64.max / 4096,
      count - 1 <= UInt64.max / 4096 - index,
      let (a, base) = begin(), length(file, in: a.head) != nil
    else { return false }
    var head = a.head
    var tree = base
    for offset in 0..<count {
      clear()
      guard let blob = unsafe appendPage(p),
        indexSet(&tree, Self.pageEntry(file, index + offset, blob)),
        let data = unsafe appendBytes(
          head, tag: 3, id: file, key: index + offset, name: Self.emptyBytes, blob: blob,
          index: offset == count - 1 ? tree : nil)
      else { return false }
      head = data
    }
    return commit(head, a, tree)
  }

  /// Allocate every unmapped page in the inclusive page range, skipping pages
  /// that already have backing. Unlike `allocateZeroPages`, the holes need
  /// not be contiguous. The whole allocation is one transaction: page blobs,
  /// page mappings and the terminal inode record are published under one
  /// anchor. That inode repeats the length unchanged because a transaction's
  /// index reference belongs on its last record; it is not a size mutation.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  mutating func allocateZeroPageHoles(_ file: UInt64, first: UInt64, last: UInt64) -> Bool {
    guard first <= last, last <= UInt64.max / 4096,
      let (a, base) = begin(), let size = length(file, in: a.head)
    else { return false }
    var head = a.head
    var tree = base
    var wrote = false
    var index = first
    while true {
      guard let mapped = pageIsMapped(file, index: index, in: a.head) else { return false }
      if !mapped {
        clear()
        guard let blob = unsafe appendPage(p),
          indexSet(&tree, Self.pageEntry(file, index, blob)),
          let data = unsafe appendBytes(
            head, tag: 3, id: file, key: index, name: Self.emptyBytes, blob: blob)
        else { return false }
        head = data
        wrote = true
      }
      if index == last { break }
      index += 1
    }
    guard wrote else { return true }
    guard indexSet(&tree, Self.fileEntry(file, length: size)),
      let inode = unsafe appendBytes(
        head, tag: 2, id: file, value: size, name: Self.emptyBytes, kind: 1, index: tree),
      commit(inode, a, tree)
    else { return false }
    return true
  }

  /// src is private cache memory, disjoint from volume scratch. Bytes past
  /// EOF are always canonical zeros; callers may extend sparsely.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func writePage(_ file: UInt64, index: UInt64, bytes: UnsafeRawBufferPointer)
    -> Bool
  {
    guard bytes.count <= 4096, let p = publication else { return false }
    // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
    return unsafe writeFrame(file, index: index, bytes: bytes, expected: p)
  }

  /// Publish up to one VM frame with a single anchor flip. On a stale
  /// writable binding or failed publication, no partial page becomes visible.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  mutating func writeFrame(
    _ file: UInt64, index: UInt64, bytes: UnsafeRawBufferPointer,
    expected: TrfsPublication
  ) -> Bool {
    guard let (a, base) = begin(), publication == expected, let size = length(file, in: a.head),
      bytes.count > 0, bytes.count <= 16384, index <= (.max - UInt64(bytes.count)) / 4096
    else { return false }
    let end = index * 4096 + UInt64(bytes.count)
    guard bytes.count % 4096 == 0 || end >= size else { return false }
    var head = a.head
    var tree = base
    for pos in stride(from: 0, to: bytes.count, by: 4096) {
      clear()
      unsafe page.copyMemory(from: .init(rebasing: bytes[pos..<min(bytes.count, pos + 4096)]))
      guard let blob = unsafe appendPage(p),
        let data = unsafe appendBytes(head, tag: 3, id: file, key: index + UInt64(pos / 4096), name: Self.emptyBytes, blob: blob),
        indexSet(&tree, Self.pageEntry(file, index + UInt64(pos / 4096), blob))
      else { return false }
      head = data
    }
    guard indexSet(&tree, Self.fileEntry(file, length: max(size, end))),
      let i = unsafe appendBytes(
        head, tag: 2, id: file, value: max(size, end), name: Self.emptyBytes, kind: 1,
        index: tree)
    else { return false }
    return commit(i, a, tree)
  }
  /// Publish `count` bytes of one file at byte `start` under one anchor:
  /// every page, mapping and the length, or nothing. `fill(offset, into)`
  /// copies the range's bytes from `offset` on; it is called once for each
  /// page, in rising order and answers false when its input cannot be
  /// copied. False aborts the transaction before its anchor, exactly like
  /// a media failure: no prefix of the range becomes visible. A page the
  /// range covers in part keeps its other committed bytes, merged in
  /// `mergePage`, which is 4096 private bytes disjoint from the volume
  /// scratch page.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  mutating func writeRange(
    _ file: UInt64, start: UInt64, count: Int, mergePage: UnsafeMutableRawBufferPointer,
    fill: (Int, UnsafeMutableRawBufferPointer) -> Bool
  ) -> Bool {
    guard let (a, base) = begin(), let size = length(file, in: a.head), count > 0,
      mergePage.count == 4096, UInt64(count) <= UInt64.max - start
    else { return false }
    let end = start + UInt64(count)
    var head = a.head
    var tree = base
    var done = 0
    while done < count {
      let position = start + UInt64(done)
      let index = position / 4096
      let interior = Int(position % 4096)
      let part = min(4096 - interior, count - done)
      if part == 4096 {
        guard unsafe fill(done, page) else { return false }
      } else {
        // The committed root, not this transaction: no page is written twice.
        guard unsafe readPage(file, index: index, in: a.head, into: mergePage) != nil else {
          return false
        }
        guard
          unsafe fill(done, UnsafeMutableRawBufferPointer(rebasing: mergePage[interior..<(interior + part)]))
        else { return false }
        // The file's committed prefix of the page and the bytes written, never
        // what the page held past both.
        let pageStart = index * 4096
        let live = pageStart >= size ? 0 : Int(min(UInt64(4096), size - pageStart))
        let keep = max(interior + part, live)
        clear()
        unsafe page.copyMemory(from: UnsafeRawBufferPointer(rebasing: mergePage[..<keep]))
      }
      guard let blob = unsafe appendPage(p),
        let data = unsafe appendBytes(
          head, tag: 3, id: file, key: index, name: Self.emptyBytes, blob: blob),
        indexSet(&tree, Self.pageEntry(file, index, blob))
      else { return false }
      head = data
      done += part
    }
    guard indexSet(&tree, Self.fileEntry(file, length: max(size, end))),
      let last = unsafe appendBytes(
        head, tag: 2, id: file, value: max(size, end), name: Self.emptyBytes, kind: 1,
        index: tree)
    else { return false }
    return commit(last, a, tree)
  }

  /// Publish canonical zeros over one existing byte range under one anchor.
  /// This is the write-range algorithm specialized for a zero fill, keeping a
  /// full UInt64 range rather than imposing the byte count of a memory buffer.
  /// Edge bytes outside the caller's range keep their committed contents.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  mutating func zeroRange(
    _ file: UInt64, start: UInt64, count: UInt64, mergePage: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let (a, base) = begin(), let size = length(file, in: a.head), count > 0,
      mergePage.count == 4096, count <= UInt64.max - start
    else { return false }
    let end = start + count
    guard end <= size else { return false }
    var head = a.head
    var tree = base
    var done: UInt64 = 0
    while done < count {
      let position = start + done
      let index = position / 4096
      let interior = Int(position % 4096)
      let part = Int(min(UInt64(4096 - interior), count - done))
      if part == 4096 {
        clear()
      } else {
        // The committed root, not this transaction: no page is written twice.
        guard unsafe readPage(file, index: index, in: a.head, into: mergePage) != nil else {
          return false
        }
        for byte in interior..<(interior + part) { unsafe mergePage[byte] = 0 }
        // The file's committed prefix of the page and the bytes written, never
        // what the page held past both.
        let pageStart = index * 4096
        let live = pageStart >= size ? 0 : Int(min(UInt64(4096), size - pageStart))
        let keep = max(interior + part, live)
        clear()
        unsafe page.copyMemory(from: UnsafeRawBufferPointer(rebasing: mergePage[..<keep]))
      }
      guard let blob = unsafe appendPage(p),
        let data = unsafe appendBytes(
          head, tag: 3, id: file, key: index, name: Self.emptyBytes, blob: blob),
        indexSet(&tree, Self.pageEntry(file, index, blob))
      else { return false }
      head = data
      done += UInt64(part)
    }
    guard indexSet(&tree, Self.fileEntry(file, length: size)),
      let last = unsafe appendBytes(
        head, tag: 2, id: file, value: size, name: Self.emptyBytes, kind: 1, index: tree)
    else { return false }
    return commit(last, a, tree)
  }

  /// Returns valid bytes (including zero for EOF); errors never expose a
  /// partial or unauthenticated block. dst and scratch must not alias.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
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
      guard let found = unsafe find(root, 3, file, index) else { return nil }
      if case .hit(let mapped) = found {
        guard read(mapped.blob), blank(valid, 4096) else { return nil }
        unsafe dst.copyMemory(from: p)
        return valid
      }
    }
    for i in dst.indices { unsafe dst[i] = 0 }
    return valid
  }
  // Reserved extents (TRFS.md, "Reserved extents"): sectors a file sets
  // aside for contents that no snapshot describes. Swap is the user.

  /// The extent `file` reserves in a snapshot. Absence is an answer; a media
  /// or integrity failure is damage and never authorizes a new reservation.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func extent(of file: UInt64, in root: TrfsSnapshot) -> TrfsExtentLookup {
    guard let kind = kind(of: file, in: root), let mode = mode(root) else { return .damaged }
    guard kind == .file else { return .absent }
    switch mode {
    case .tree(let tree):
      switch indexFind(tree, .init(file, 5, 0)) {
      case .failed: return .damaged
      case .absent: return .absent
      case .at(let o):
        return unsafe .extent(.init(first: p.word(o + 32), sectors: p.word(o + 24), mount: incarnation))
      }
    case .chain:
      var reference = root
      while reference != .empty {
        guard record(reference) else { return .damaged }
        if unsafe page[112] == 5 && p.word(8) == file {
          return unsafe .extent(.init(first: p.word(16), sectors: p.word(24), mount: incarnation))
        }
        reference = unsafe .init(p, 32)
      }
      return .absent
    }
  }
  /// Reserve `sectors` sectors for a regular file that has no extent. The
  /// sectors are taken from the unused end of the volume and are not written:
  /// the cost is the record and its index path, whatever the size.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func reserveExtent(_ file: UInt64, sectors: UInt64) -> TrfsExtent? {
    guard sectors != 0, let (a, base) = begin(), kind(of: file, in: a.head) == .file,
      extent(of: file, in: a.head) == .absent
    else { return nil }
    guard next < io.blocks, sectors <= io.blocks - next else {
      noteFailure(.spaceExhausted)
      return nil
    }
    let first = next
    next += sectors
    var tree = base
    guard
      unsafe indexSet(
        &tree, .init(key: .init(file, 5, 0), value: sectors, blob: .init(first, .zero))),
      let r = unsafe appendBytes(
        a.head, tag: 5, id: file, key: first, value: sectors, name: Self.emptyBytes, index: tree),
      commit(r, a, tree)
    else { return nil }
    return .init(first: first, sectors: sectors, mount: incarnation)
  }
  /// Extent sectors are read and written in place, outside transactions:
  /// nothing is hashed, flushed or published. Only the writable mount that
  /// looked the extent up may touch it; a remount ends the binding. A writer
  /// fenced by a failed publication keeps it, because no anchor it may have
  /// left behind lets anything else allocate those sectors.
  private func extentSector(_ e: TrfsExtent, _ sector: UInt64, _ count: Int) -> UInt64? {
    guard !readonly, incarnation != 0, e.mount == incarnation, count == 4096,
      sector < e.sectors, e.first >= 2, e.first < io.blocks, e.sectors <= io.blocks - e.first
    else { return nil }
    return e.first + sector
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func readExtent(
    _ e: TrfsExtent, sector: UInt64, into bytes: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard let block = extentSector(e, sector, bytes.count) else { return false }
    return unsafe io.read(block, into: bytes)
  }
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public func writeExtent(_ e: TrfsExtent, sector: UInt64, from bytes: UnsafeRawBufferPointer)
    -> Bool
  {
    guard let block = extentSector(e, sector, bytes.count) else { return false }
    // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
    return unsafe io.write(block, from: bytes)
  }
  /// Tell the device that an extent holds nothing: what an earlier boot left
  /// in it means nothing to this one. The caller states that no sector of
  /// the extent written under this mount is still needed; the swap store
  /// calls this once, before its first frame. Advisory, like the media's.
  @discardableResult public func discardExtent(_ e: TrfsExtent) -> Bool {
    guard extentSector(e, 0, 4096) != nil else { return false }
    return io.discard(e.first, count: e.sectors)
  }
  /// The extent of the file `name` in `directory`, at least `sectors` long,
  /// for the mount in progress. An existing extent that is long enough is
  /// used again, so a boot does not spend sectors; a file without one gets
  /// one; a shorter one is replaced by a new file (version 1 does not recycle
  /// the old sectors).
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func openExtent(
    in directory: UInt64, nameBytes name: UnsafeRawBufferPointer, sectors: UInt64
  ) -> TrfsExtent? {
    guard sectors != 0, let head = writable?.head else { return nil }
    var file: UInt64
    switch unsafe lookup(directory, nameBytes: name, in: head) {
    case .absent:
      guard let made = unsafe create(directory, nameBytes: name, kind: .file) else { return nil }
      file = made
    case .file(let id):
      file = id
      switch extent(of: id, in: head) {
      case .damaged: return nil
      case .absent: break
      case .extent(let e):
        if e.sectors >= sectors { return e }
        guard unsafe unlinkFile(directory, nameBytes: name),
          let made = unsafe create(directory, nameBytes: name, kind: .file)
        else { return nil }
        file = made
      }
    case .directory, .symlink, .damaged: return nil
    }
    return reserveExtent(file, sectors: sectors)
  }

  /// Clone an issued snapshot in O(1), retaining the allocation high-water
  /// mark. The caller binds roots to the same volume and authorizes rollback.
  // Invariant: scratch and media buffers are pinned and exclusive; checked bounds confine sectors and records.
  public mutating func branch(from root: TrfsSnapshot) -> Bool {
    guard let (a, _) = begin(), root.valid(before: a.tail), root == .empty || record(root) else {
      return false
    }
    // The root keeps the way it is answered: its own index, or its chain.
    let index = unsafe root == .empty ? TrfsSnapshot.empty : TrfsSnapshot(p, Self.indexAt)
    return commit(root, a, root == .empty || index != .empty ? index : nil)
  }
}
