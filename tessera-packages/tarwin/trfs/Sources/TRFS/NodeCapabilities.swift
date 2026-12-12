/// Kernel-side namespace capability data for TRFS (Tarwin §20.4). The object
/// layer owns process handle tables and duplication; these values are the
/// kernel object payload those handles reference. They are never serialized
/// to user space: a user-supplied object number is not authority.
public enum TrfsRights {
  public static let duplicate: UInt64 = 1 << 0
  public static let transfer: UInt64 = 1 << 1
  public static let read: UInt64 = 1 << 2
  public static let write: UInt64 = 1 << 3
  public static let map: UInt64 = 1 << 4
  public static let execute: UInt64 = 1 << 5
  public static let signal: UInt64 = 1 << 6
  public static let wait: UInt64 = 1 << 7
  public static let inspect: UInt64 = 1 << 8
  public static let manage: UInt64 = 1 << 9
  public static let setProperty: UInt64 = 1 << 10
  public static let enumerate: UInt64 = 1 << 11
  public static let create: UInt64 = 1 << 12
  public static let delete: UInt64 = 1 << 13
  public static let traverse: UInt64 = 1 << 14
  /// Bits 15…63 are not TRFS namespace authority. The object layer may use
  /// bit 15 for Presence only; file and node payloads must not carry it.
  public static let namespaceMask: UInt64 = duplicate | transfer | read | write | map | execute
    | signal | wait | inspect | manage | setProperty | enumerate | create | delete | traverse
}

public enum TrfsOpenMode {
  public static let read: UInt64 = 1 << 0
  public static let write: UInt64 = 1 << 1
  public static let append: UInt64 = 1 << 2
  public static let truncate: UInt64 = 1 << 3
  public static let noCache: UInt64 = 1 << 4
  public static let sync: UInt64 = 1 << 5
  public static let mask: UInt64 = read | write | append | truncate | noCache | sync
}

/// Whether a successful rename changed the namespace. A rename to its own
/// exact name is defined as a successful no-op in replace and exchange mode;
/// it is not evidence of a change.
public enum TrfsRenameEffect {
  case unchanged
  case changed
}

public enum TrfsNamespaceError: Error, Equatable {
  case invalidArgument
  case outOfRange
  case invalidPath
  case wrongVolume
  case staleMount
  case accessDenied
  case notFound
  case notDirectory
  case isDirectory
  case alreadyExists
  case protectedNode
  case unsupported
  case busy
  case noSpace
  /// A directory that still holds names (a file-system server's answer).
  case notEmpty
  case operationFailed
  case damaged
}

public struct TrfsNodeCapability: Equatable {
  public let volume: UInt64, mount: UInt64, object: UInt64, rights: UInt64
  public init(volume: UInt64, mount: UInt64, object: UInt64, rights: UInt64) {
    self.volume = volume
    self.mount = mount
    self.object = object
    self.rights = rights
  }
}

/// A File capability has no name or parent and cannot be converted back to a
/// Node. The object identifier pins TRFS's immutable inode chain; v1 never
/// reuses object numbers, so unlinking a name cannot invalidate open data.
public struct TrfsFileCapability: Equatable {
  public let volume: UInt64, mount: UInt64, object: UInt64, rights: UInt64, mode: UInt64
  public init(volume: UInt64, mount: UInt64, object: UInt64, rights: UInt64, mode: UInt64) {
    self.volume = volume
    self.mount = mount
    self.object = object
    self.rights = rights
    self.mode = mode
  }
}

public struct TrfsFileInfo: Equatable {
  public let size: UInt64, node: UInt64, volume: UInt64, blockSize: UInt32, mode: UInt64
  public init(size: UInt64, node: UInt64, volume: UInt64, blockSize: UInt32, mode: UInt64) {
    self.size = size
    self.node = node
    self.volume = volume
    self.blockSize = blockSize
    self.mode = mode
  }
}

/// Protected-object membership for one namespace. Composition owns and pins
/// the backing table for the namespace's whole lifetime, choosing its capacity
/// when the namespace is created. Object 1 (the volume root) is protected even
/// when it is not present in the pinned table; the table itself contains only
/// additional composition-protected objects.
@safe
public struct TrfsProtectedObjects {
  private let objects: UnsafeBufferPointer<UInt64>

  /// Zero is never a valid object number. The referenced bytes must remain
  /// pinned and immutable until every namespace using this view is destroyed.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  @unsafe public init?(pinned objects: UnsafeBufferPointer<UInt64>) {
    var objectIterator = unsafe objects.makeIterator()
    while let object = unsafe objectIterator.next() {
      if object == 0 { return nil }
    }
    unsafe self.objects = objects
  }

  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func contains(_ object: UInt64) -> Bool {
    if object == 1 { return true }
    var protectedIterator = unsafe objects.makeIterator()
    while let protected = unsafe protectedIterator.next() {
      if protected == object { return true }
    }
    return false
  }
}

/// One mounted volume's namespace enforcement context. `volume` is a trusted
/// partition/mount identity chosen by composition; `mount` changes every time
/// the same media is mounted again. The root object and every object named in
/// `protectedObjects` cannot be deleted or displaced through this interface.
public struct TrfsNamespace {
  public let volume: UInt64, mount: UInt64
  private let protectedObjects: TrfsProtectedObjects?

  public init?(volume: UInt64, mount: UInt64) {
    guard volume != 0, mount != 0 else { return nil }
    self.volume = volume
    self.mount = mount
    protectedObjects = nil
  }

  /// The caller keeps `objectsToProtect` pinned and immutable for this
  /// namespace's lifetime. Object 1 is protected even when not listed.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public init?(volume: UInt64, mount: UInt64, protectedObjects: UnsafeBufferPointer<UInt64>) {
    guard volume != 0, mount != 0,
      let protected = unsafe TrfsProtectedObjects(pinned: protectedObjects)
    else { return nil }
    self.volume = volume
    self.mount = mount
    self.protectedObjects = protected
  }

  func valid(rights: UInt64) -> Bool { rights & ~TrfsRights.namespaceMask == 0 }
  private func isProtected(_ object: UInt64) -> Bool {
    if let protectedObjects { return protectedObjects.contains(object) }
    return object == 1
  }
  func valid(node: TrfsNodeCapability) -> TrfsNamespaceError? {
    if node.volume != volume { return .wrongVolume }
    if node.mount != mount { return .staleMount }
    guard node.object != 0, valid(rights: node.rights) else { return .accessDenied }
    return nil
  }
  func valid(file: TrfsFileCapability) -> TrfsNamespaceError? {
    if file.volume != volume { return .wrongVolume }
    if file.mount != mount { return .staleMount }
    guard file.object != 0, valid(rights: file.rights), file.mode & ~TrfsOpenMode.mask == 0
    else { return .accessDenied }
    return nil
  }
  private func require(
    _ rights: UInt64, _ need: UInt64, on capability: UInt64
  ) -> TrfsNamespaceError? {
    rights & need == need ? nil : .accessDenied
  }
  private func capability(object: UInt64, rights: UInt64) -> TrfsNodeCapability {
    TrfsNodeCapability(volume: volume, mount: mount, object: object, rights: rights)
  }
  private func mutationError<M: TrfsMedia>(_ volumeIO: borrowing TrfsVolume<M>) -> TrfsNamespaceError {
    volumeIO.lastFailure == .spaceExhausted ? .noSpace : .operationFailed
  }
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  func componentBytes(_ name: UnsafeRawBufferPointer) -> Bool {
    guard unsafe !name.isEmpty, name.count <= 255 else { return false }
    if name.count <= 2 {
      var dotsOnly = true
      var dotIterator = unsafe name.makeIterator()
      while let byte = unsafe dotIterator.next() {
        if byte != 46 { dotsOnly = false }
      }
      if dotsOnly { return false }
    }
    var byteIterator = unsafe name.makeIterator()
    while let byte = unsafe byteIterator.next() {
      if byte < 32 || byte == 47 { return false }
    }
    return true
  }
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  private func component(_ name: [UInt8]) -> Bool {
    name.withUnsafeBytes { unsafe componentBytes($0) }
  }
  /// Validate the public relative-path grammar without materializing its
  /// components. The resolver consumes the original byte string; namespace
  /// admission needs only the component count and first-component length.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  func pathFactsBytes(_ bytes: UnsafeRawBufferPointer) -> (components: Int, firstLength: Int)? {
    if unsafe bytes.isEmpty { return (0, 0) }
    guard bytes.count <= 4096 else { return nil }
    var components = 0
    var length = 0
    var firstLength = 0
    var dotsOnly = true
    for index in 0...bytes.count {
      if unsafe index == bytes.count || bytes[index] == 47 {
        guard length > 0, length <= 255, !(length <= 2 && dotsOnly) else { return nil }
        components += 1
        if components == 1 { firstLength = length }
        length = 0
        dotsOnly = true
      } else {
        let byte = unsafe bytes[index]
        guard byte >= 32 else { return nil }
        length += 1
        if byte != 46 { dotsOnly = false }
      }
    }
    return (components, firstLength)
  }
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  private func pathFacts(_ bytes: [UInt8]) -> (components: Int, firstLength: Int)? {
    bytes.withUnsafeBytes { unsafe pathFactsBytes($0) }
  }
  func effectiveRights(_ requested: UInt64, base: UInt64) -> UInt64? {
    let rights = requested == .max ? base : requested
    guard valid(rights: rights), rights & ~base == 0 else { return nil }
    return rights
  }

  /// Mint the root capability after proving that the immutable volume root is
  /// a directory in the current mount. `rights` is explicit: RIGHTS_SAME has
  /// no source here.
  public func root<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, rights: UInt64
  ) -> Result<TrfsNodeCapability, TrfsNamespaceError> {
    guard valid(rights: rights), let snapshot = volumeIO.snapshot,
      volumeIO.kind(of: 1, in: snapshot) == .directory
    else { return .failure(.invalidArgument) }
    return .success(capability(object: 1, rights: rights))
  }

  /// Resolve a byte-exact relative path beneath `base` in the current mount.
  /// The result never escapes base: TRFS expansion of `..` is confined by the
  /// starting object. A multi-component descent needs Traverse. Following any
  /// terminal symlink also needs Traverse; this is deliberately conservative
  /// because the target may descend into the subtree. With `followLinks` false
  /// a terminal link is returned as its own Node and no target authority is
  /// resolved; interior links remain untraversable.
  /// Kernel spelling of lookup: the path is borrowed caller memory rather
  /// than an allocating array. The memory only needs to live for this call.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func lookupBytes<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, base: TrfsNodeCapability,
    path bytes: UnsafeRawBufferPointer,
    storage: TrfsWalkStorage, rights requested: UInt64, followLinks: Bool = true
  ) -> Result<TrfsNodeCapability, TrfsNamespaceError> {
    if let error = valid(node: base) { return .failure(error) }
    guard let rights = effectiveRights(requested, base: base.rights) else {
      return .failure(.accessDenied)
    }
    guard let facts = unsafe pathFactsBytes(bytes) else { return .failure(.invalidPath) }
    guard let snapshot = volumeIO.snapshot else { return .failure(.damaged) }
    if facts.components > 1, base.rights & TrfsRights.traverse == 0 {
      return .failure(.accessDenied)
    }
    if facts.components == 1, followLinks, base.rights & TrfsRights.traverse == 0,
      volumeIO.kind(of: base.object, in: snapshot) == .directory
    {
      guard let address = bytes.baseAddress else { return .failure(.damaged) }
      let terminal = unsafe volumeIO.lookup(
        base.object,
        nameBytes: UnsafeRawBufferPointer(start: address, count: facts.firstLength),
        in: snapshot)
      if case .symlink = terminal { return .failure(.accessDenied) }
    }
    switch unsafe volumeIO.resolveBytes(
      from: base.object, relative: bytes, followLinks: followLinks, storage: storage, in: snapshot)
    {
    case .found(let object):
      guard volumeIO.kind(of: object, in: snapshot) != nil else { return .failure(.damaged) }
      return .success(capability(object: object, rights: rights))
    case .notFound: return .failure(.notFound)
    case .notDirectory: return .failure(.notDirectory)
    case .invalid: return .failure(.invalidPath)
    case .escape, .loop: return .failure(.accessDenied)
    case .damaged: return .failure(.damaged)
    }
  }

#if !hasFeature(Embedded)
  /// Hosted compatibility wrapper. Kernel composition calls `lookupBytes`.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func lookup<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, base: TrfsNodeCapability, path bytes: [UInt8],
    storage: TrfsWalkStorage, rights requested: UInt64, followLinks: Bool = true
  ) -> Result<TrfsNodeCapability, TrfsNamespaceError> {
    bytes.withUnsafeBytes { raw in
      unsafe lookupBytes(
        in: volumeIO, base: base, path: raw, storage: storage, rights: requested,
        followLinks: followLinks)
    }
  }
#endif

  /// Enumerate one directory without heap storage. The callback receives
  /// borrowed name bytes valid only for that invocation; returning false
  /// stops the walk early and is a successful bounded enumeration, not an
  /// error. The callback must not mutate or reenter the volume.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func forEachEntry<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, directory: TrfsNodeCapability,
    body: (UInt64, TrfsNodeKind, UnsafeRawBufferPointer) -> Bool
  ) -> TrfsNamespaceError? {
    if let error = valid(node: directory) { return error }
    guard directory.rights & TrfsRights.enumerate != 0 else { return .accessDenied }
    guard let snapshot = volumeIO.snapshot else { return .damaged }
    guard volumeIO.kind(of: directory.object, in: snapshot) == .directory else {
      return .notDirectory
    }
    guard let completed = unsafe volumeIO.forEachEntry(of: directory.object, in: snapshot, body: body)
    else { return .damaged }
    _ = completed
    return nil
  }

  /// `forEachEntry` from a cursor: 0 starts the directory, and `body`
  /// receives with every entry the cursor that resumes after it (0 when no
  /// entry can follow). True when the walk reached the directory's end.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func forEachEntry<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, directory: TrfsNodeCapability, from cursor: UInt64,
    body: (UInt64, TrfsNodeKind, UnsafeRawBufferPointer, UInt64) -> Bool
  ) -> Result<Bool, TrfsNamespaceError> {
    if let error = valid(node: directory) { return .failure(error) }
    guard directory.rights & TrfsRights.enumerate != 0 else { return .failure(.accessDenied) }
    guard let snapshot = volumeIO.snapshot else { return .failure(.damaged) }
    guard volumeIO.kind(of: directory.object, in: snapshot) == .directory else {
      return .failure(.notDirectory)
    }
    guard
      let completed = unsafe volumeIO.forEachEntry(
        of: directory.object, in: snapshot, from: cursor, body: body)
    else { return .failure(.damaged) }
    return .success(completed)
  }

  /// Whether `object` is one this namespace refuses to delete or displace.
  public func protects(_ object: UInt64) -> Bool { isProtected(object) }

#if !hasFeature(Embedded)
  public func list<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, directory: TrfsNodeCapability
  ) -> Result<[TrfsDirectoryEntry], TrfsNamespaceError> {
    if let error = valid(node: directory) { return .failure(error) }
    guard directory.rights & TrfsRights.enumerate != 0 else { return .failure(.accessDenied) }
    guard let snapshot = volumeIO.snapshot else { return .failure(.damaged) }
    guard volumeIO.kind(of: directory.object, in: snapshot) == .directory else {
      return .failure(.notDirectory)
    }
    guard let entries = volumeIO.entries(of: directory.object, in: snapshot) else {
      return .failure(.damaged)
    }
    return .success(entries)
  }
#endif

  /// Create a file or directory and return its Node capped by the creating
  /// directory's rights. OpenExisting applies only to an existing file and
  /// requires that the returned rights include Read.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func create<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, directory: TrfsNodeCapability,
    nameBytes name: UnsafeRawBufferPointer,
    kind: TrfsNodeKind, rights requested: UInt64, exclusive: Bool = false,
    openExisting: Bool = false
  ) -> Result<TrfsNodeCapability, TrfsNamespaceError> {
    if let error = valid(node: directory) { return .failure(error) }
    guard kind == .file || kind == .directory, unsafe componentBytes(name),
      !(exclusive && openExisting)
    else { return .failure(.invalidArgument) }
    // The rights word itself is argument validation: outside the namespace
    // mask, apart from the same-as-source sentinel, it is malformed. A
    // well-formed word that exceeds the directory's own rights is a denial
    // rather than a malformed argument — widening authority is never the
    // caller's to mint — exactly as lookup answers the same widening.
    guard requested == .max || valid(rights: requested) else { return .failure(.invalidArgument) }
    guard let rights = effectiveRights(requested, base: directory.rights)
    else { return .failure(.accessDenied) }
    guard directory.rights & TrfsRights.create != 0 else { return .failure(.accessDenied) }
    guard let snapshot = volumeIO.snapshot else { return .failure(.damaged) }
    switch unsafe volumeIO.lookup(directory.object, nameBytes: name, in: snapshot) {
    case .damaged: return .failure(.damaged)
    case .absent: break
    case .file(let object):
      guard openExisting, !exclusive else { return .failure(.alreadyExists) }
      guard rights & TrfsRights.read != 0 else { return .failure(.accessDenied) }
      return .success(capability(object: object, rights: rights))
    case .directory, .symlink: return .failure(.alreadyExists)
    }
    guard let object = unsafe volumeIO.create(directory.object, nameBytes: name, kind: kind) else {
      return .failure(mutationError(volumeIO))
    }
    return .success(capability(object: object, rights: rights))
  }

  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func create<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, directory: TrfsNodeCapability, name: [UInt8],
    kind: TrfsNodeKind, rights requested: UInt64, exclusive: Bool = false,
    openExisting: Bool = false
  ) -> Result<TrfsNodeCapability, TrfsNamespaceError> {
    name.withUnsafeBytes {
      unsafe create(
        in: &volumeIO, directory: directory, nameBytes: $0, kind: kind, rights: requested,
        exclusive: exclusive, openExisting: openExisting)
    }
  }

  /// Create one relative symbolic link and return its Node capped by the
  /// creating directory's rights. Creation acts on the link itself; the target
  /// is not resolved, need not exist, and receives no authority from this operation.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func createSymlink<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, directory: TrfsNodeCapability,
    nameBytes name: UnsafeRawBufferPointer, targetBytes target: UnsafeRawBufferPointer,
    rights requested: UInt64
  ) -> Result<TrfsNodeCapability, TrfsNamespaceError> {
    if let error = valid(node: directory) { return .failure(error) }
    guard unsafe componentBytes(name),
      unsafe TrfsVolume<M>.validLinkTargetBytes(target)
    else { return .failure(.invalidArgument) }
    guard requested == .max || valid(rights: requested) else { return .failure(.invalidArgument) }
    guard let rights = effectiveRights(requested, base: directory.rights)
    else { return .failure(.accessDenied) }
    guard directory.rights & TrfsRights.create != 0 else { return .failure(.accessDenied) }
    guard let snapshot = volumeIO.snapshot else { return .failure(.damaged) }
    switch unsafe volumeIO.lookup(directory.object, nameBytes: name, in: snapshot) {
    case .damaged: return .failure(.damaged)
    case .absent: break
    case .file, .directory, .symlink: return .failure(.alreadyExists)
    }
    guard let object = unsafe volumeIO.createSymlink(
        directory.object, nameBytes: name, targetBytes: target)
    else { return .failure(mutationError(volumeIO)) }
    return .success(capability(object: object, rights: rights))
  }

  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func createSymlink<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, directory: TrfsNodeCapability, name: [UInt8],
    target: [UInt8], rights requested: UInt64
  ) -> Result<TrfsNodeCapability, TrfsNamespaceError> {
    name.withUnsafeBytes { n in
      target.withUnsafeBytes {
        unsafe createSymlink(
          in: &volumeIO, directory: directory, nameBytes: n, targetBytes: $0, rights: requested)
      }
    }
  }

  /// Read a symlink's own target, never the target object it names. The link
  /// is data-like content in TRFS's capability model, so Read is the required
  /// right; resolution authority is irrelevant because nothing is resolved.
  /// Kernel spelling of readLink: copy the exact target into caller-owned
  /// output and return its byte count. The output is never partially exposed
  /// as a successful result.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func readLinkBytes<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, node: TrfsNodeCapability,
    into output: UnsafeMutableBufferPointer<UInt8>
  ) -> Result<Int, TrfsNamespaceError> {
    if let error = valid(node: node) { return .failure(error) }
    guard node.rights & TrfsRights.read != 0 else { return .failure(.accessDenied) }
    guard let snapshot = volumeIO.snapshot else { return .failure(.damaged) }
    switch volumeIO.kind(of: node.object, in: snapshot) {
    case .symlink: break
    case .file, .directory, nil: return .failure(.invalidArgument)
    }
    guard let count = unsafe volumeIO.readLinkBytes(node.object, in: snapshot, into: output) else {
      return .failure(.damaged)
    }
    return .success(count)
  }

#if !hasFeature(Embedded)
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func readLink<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, node: TrfsNodeCapability
  ) -> Result<[UInt8], TrfsNamespaceError> {
    var output = [UInt8](repeating: 0, count: 4096)
    let result = output.withUnsafeMutableBufferPointer { buffer in
      unsafe readLinkBytes(in: volumeIO, node: node, into: buffer)
    }
    switch result {
    case .success(let count):
      output.removeSubrange(count..<output.count)
      return .success(output)
    case .failure(let error): return .failure(error)
    }
  }
#endif

  /// Mint the kernel payload of a change-notification stream on this Node.
  /// Directory watches require Enumerate; file watches require Read. Recursive
  /// scope is meaningful only for a directory and additionally requires the
  /// Traverse right that authorizes the subtree. The caller supplies the fixed
  /// event storage it pins inside the resulting kernel object.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func watch<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, node: TrfsNodeCapability, mask: UInt32,
    storage: UnsafeMutableBufferPointer<UInt8>
  ) -> Result<TrfsWatch, TrfsNamespaceError> {
    if let error = valid(node: node) { return .failure(error) }
    guard mask & ~TrfsWatchMask.validBits == 0, mask & TrfsWatchMask.eventBits != 0
    else { return .failure(.invalidArgument) }
    guard let snapshot = volumeIO.snapshot else { return .failure(.damaged) }
    switch volumeIO.kind(of: node.object, in: snapshot) {
    case .directory:
      guard node.rights & TrfsRights.enumerate != 0 else { return .failure(.accessDenied) }
      if mask & TrfsWatchMask.recursive != 0, node.rights & TrfsRights.traverse == 0 {
        return .failure(.accessDenied)
      }
    case .file:
      guard mask & TrfsWatchMask.recursive == 0 else { return .failure(.invalidArgument) }
      guard node.rights & TrfsRights.read != 0 else { return .failure(.accessDenied) }
    case .symlink:
      return .failure(.unsupported)
    case nil:
      return .failure(.notFound)
    }
    guard let watch = unsafe TrfsWatch(
      volume: volume, mount: mount, object: node.object, mask: mask, storage: storage)
    else { return .failure(.invalidArgument) }
    return .success(watch)
  }

  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func delete<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, directory: TrfsNodeCapability,
    nameBytes name: UnsafeRawBufferPointer, recursive: Bool = false
  ) -> TrfsNamespaceError? {
    if let error = valid(node: directory) { return error }
    guard unsafe componentBytes(name) else { return .invalidPath }
    guard directory.rights & TrfsRights.delete != 0 else { return .accessDenied }
    guard let snapshot = volumeIO.snapshot else { return .damaged }
    switch unsafe volumeIO.lookup(directory.object, nameBytes: name, in: snapshot) {
    case .damaged: return .damaged
    case .absent: return .notFound
    case .file(let object), .symlink(let object):
      guard !isProtected(object) else { return .protectedNode }
      return unsafe volumeIO.unlinkFile(directory.object, nameBytes: name) ? nil : mutationError(volumeIO)
    case .directory(let object):
      guard !isProtected(object) else { return .protectedNode }
      if recursive, directory.rights & TrfsRights.traverse == 0 { return .accessDenied }
      return unsafe volumeIO.unlinkDirectory(directory.object, nameBytes: name, recursive: recursive)
        ? nil : mutationError(volumeIO)
    }
  }

  /// Rename a file or link inside one mounted volume. Replace and exchange
  /// require Delete on the destination capability as well as Create, because
  /// they displace existing destination authority.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func renameEffect<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, fromDirectory: TrfsNodeCapability,
    fromNameBytes fromName: UnsafeRawBufferPointer, toDirectory: TrfsNodeCapability,
    toNameBytes toName: UnsafeRawBufferPointer, mode: TrfsRenameMode
  ) -> Result<TrfsRenameEffect, TrfsNamespaceError> {
    if let error = valid(node: fromDirectory) { return .failure(error) }
    if let error = valid(node: toDirectory) { return .failure(error) }
    guard unsafe componentBytes(fromName), unsafe componentBytes(toName) else {
      return .failure(.invalidPath)
    }
    guard fromDirectory.rights & TrfsRights.delete != 0,
      toDirectory.rights & TrfsRights.create != 0
    else { return .failure(.accessDenied) }
    let sameName = unsafe fromDirectory.object == toDirectory.object
      && TrfsVolume<M>.sameBytes(fromName, toName)
    guard let snapshot = volumeIO.snapshot else { return .failure(.damaged) }
    guard volumeIO.kind(of: fromDirectory.object, in: snapshot) == .directory,
      volumeIO.kind(of: toDirectory.object, in: snapshot) == .directory
    else { return .failure(.notDirectory) }

    let source = unsafe volumeIO.lookup(fromDirectory.object, nameBytes: fromName, in: snapshot)
    let sourceObject: UInt64
    let sourceKind: TrfsNodeKind
    switch source {
    case .damaged: return .failure(.damaged)
    case .absent: return .failure(.notFound)
    case .file(let object):
      sourceObject = object
      sourceKind = .file
    case .symlink(let object):
      sourceObject = object
      sourceKind = .symlink
    case .directory(let object):
      sourceObject = object
      sourceKind = .directory
    }
    guard !isProtected(sourceObject) else { return .failure(.protectedNode) }
    if sameName {
      return mode == .noReplace ? .failure(.alreadyExists) : .success(.unchanged)
    }

    let destination = unsafe volumeIO.lookup(toDirectory.object, nameBytes: toName, in: snapshot)
    switch destination {
    case .damaged: return .failure(.damaged)
    case .absent:
      if mode == .exchange { return .failure(.notFound) }
    case .file(let object), .symlink(let object):
      guard !isProtected(object) else { return .failure(.protectedNode) }
      if mode == .noReplace { return .failure(.alreadyExists) }
      if toDirectory.rights & TrfsRights.delete == 0 { return .failure(.accessDenied) }
    case .directory(let object):
      guard !isProtected(object) else { return .failure(.protectedNode) }
      if mode == .noReplace { return .failure(.alreadyExists) }
      if toDirectory.rights & TrfsRights.delete == 0 { return .failure(.accessDenied) }
      return .failure(.unsupported)
    }

    if sourceKind == .directory {
      guard mode != .exchange, case .absent = destination else { return .failure(.unsupported) }
      return unsafe volumeIO.moveDirectory(
        fromDirectory.object, nameBytes: fromName, to: toDirectory.object, asBytes: toName)
        ? .success(.changed) : .failure(mutationError(volumeIO))
    }
    return unsafe volumeIO.moveFile(
      fromDirectory.object, nameBytes: fromName, to: toDirectory.object, asBytes: toName,
      mode: mode)
      ? .success(.changed) : .failure(mutationError(volumeIO))
  }

  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func renameEffect<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, fromDirectory: TrfsNodeCapability, fromName: [UInt8],
    toDirectory: TrfsNodeCapability, toName: [UInt8], mode: TrfsRenameMode
  ) -> Result<TrfsRenameEffect, TrfsNamespaceError> {
    fromName.withUnsafeBytes { from in
      toName.withUnsafeBytes {
        unsafe renameEffect(
          in: &volumeIO, fromDirectory: fromDirectory, fromNameBytes: from,
          toDirectory: toDirectory, toNameBytes: $0, mode: mode)
      }
    }
  }

  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public func rename<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, fromDirectory: TrfsNodeCapability,
    fromNameBytes fromName: UnsafeRawBufferPointer, toDirectory: TrfsNodeCapability,
    toNameBytes toName: UnsafeRawBufferPointer, mode: TrfsRenameMode
  ) -> TrfsNamespaceError? {
    switch unsafe renameEffect(
      in: &volumeIO, fromDirectory: fromDirectory, fromNameBytes: fromName,
      toDirectory: toDirectory, toNameBytes: toName, mode: mode)
    {
    case .success: return nil
    case .failure(let error): return error
    }
  }

  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func delete<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, directory: TrfsNodeCapability, name: [UInt8],
    recursive: Bool = false
  ) -> TrfsNamespaceError? {
    name.withUnsafeBytes {
      unsafe delete(in: &volumeIO, directory: directory, nameBytes: $0, recursive: recursive)
    }
  }
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func rename<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, fromDirectory: TrfsNodeCapability, fromName: [UInt8],
    toDirectory: TrfsNodeCapability, toName: [UInt8], mode: TrfsRenameMode
  ) -> TrfsNamespaceError? {
    fromName.withUnsafeBytes { from in
      toName.withUnsafeBytes {
        unsafe rename(
          in: &volumeIO, fromDirectory: fromDirectory, fromNameBytes: from,
          toDirectory: toDirectory, toNameBytes: $0, mode: mode)
      }
    }
  }

  /// Open a file Node into a nameless data capability. Truncation is committed
  /// before the File capability exists; the caller supplies the VM exclusion
  /// proof for the removed range.
  public func openFile<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, node: TrfsNodeCapability, mode: UInt64,
    isUnmapped: (Range<UInt64>) -> Bool
  ) -> Result<TrfsFileCapability, TrfsNamespaceError> {
    if let error = valid(node: node) { return .failure(error) }
    guard mode & ~TrfsOpenMode.mask == 0, mode & (TrfsOpenMode.read | TrfsOpenMode.write
      | TrfsOpenMode.append | TrfsOpenMode.truncate) != 0
    else { return .failure(.invalidArgument) }
    if mode & TrfsOpenMode.read != 0, node.rights & TrfsRights.read == 0 {
      return .failure(.accessDenied)
    }
    if mode & (TrfsOpenMode.write | TrfsOpenMode.append | TrfsOpenMode.truncate) != 0,
      node.rights & TrfsRights.write == 0
    {
      return .failure(.accessDenied)
    }
    guard let snapshot = volumeIO.snapshot else { return .failure(.damaged) }
    switch volumeIO.kind(of: node.object, in: snapshot) {
    case .file: break
    case .directory: return .failure(.isDirectory)
    case .symlink, nil: return .failure(.notFound)
    }
    if mode & TrfsOpenMode.truncate != 0 {
      switch volumeIO.resize(node.object, to: 0, limit: .max, isUnmapped: isUnmapped) {
      case .ok: break
      case .busy: return .failure(.busy)
      case .outOfRange: return .failure(.outOfRange)
      case .noSpace: return .failure(.noSpace)
      case .failed: return .failure(.operationFailed)
      }
    }
    var rights = TrfsRights.duplicate | TrfsRights.transfer | TrfsRights.wait
      | TrfsRights.inspect | TrfsRights.map
    if mode & TrfsOpenMode.read != 0 { rights |= TrfsRights.read }
    if mode & (TrfsOpenMode.write | TrfsOpenMode.append | TrfsOpenMode.truncate) != 0 {
      rights |= TrfsRights.write
    }
    return .success(TrfsFileCapability(
      volume: volume, mount: mount, object: node.object, rights: rights, mode: mode))
  }

  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func readFile<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, file: TrfsFileCapability, offset: UInt64,
    into bytes: UnsafeMutableRawBufferPointer, mergePage: UnsafeMutableRawBufferPointer
  ) -> Result<Int, TrfsNamespaceError> {
    if let error = valid(file: file) { return .failure(error) }
    guard file.rights & TrfsRights.read != 0 else { return .failure(.accessDenied) }
    guard let snapshot = volumeIO.snapshot,
      let count = unsafe TrfsFileData.read(
        volume: volumeIO, file: file.object, offset: offset, into: bytes,
        mergePage: mergePage, in: snapshot)
    else { return .failure(.damaged) }
    return .success(count)
  }

  /// Scatter/gather positional read. The concatenated buffers are one read
  /// range: EOF stops the whole operation once, while media or integrity
  /// damage remains an error rather than a fabricated EOF.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func readFile<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, file: TrfsFileCapability, offset: UInt64,
    buffers: UnsafeBufferPointer<UnsafeMutableRawBufferPointer>,
    mergePage: UnsafeMutableRawBufferPointer
  ) -> Result<Int, TrfsNamespaceError> {
    if let error = valid(file: file) { return .failure(error) }
    guard file.rights & TrfsRights.read != 0 else { return .failure(.accessDenied) }
    guard let snapshot = volumeIO.snapshot,
      let count = unsafe TrfsFileData.read(
        volume: volumeIO, file: file.object, offset: offset, buffers: buffers,
        mergePage: mergePage, in: snapshot)
    else { return .failure(.damaged) }
    return .success(count)
  }

  /// Positional write whose bytes are produced page by page. `fill` copies
  /// exactly the slice it is given and answers false when its input cannot
  /// be copied; the range is still one transaction, so input failure after
  /// the first page publishes no prefix and is answered `invalidArgument`.
  /// The caller owns whatever user- or memory-object access rules stand
  /// behind `fill`.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func writeFile<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, file: TrfsFileCapability, offset: UInt64,
    count: Int, mergePage: UnsafeMutableRawBufferPointer, limit: UInt64,
    fill: (Int, UnsafeMutableRawBufferPointer) -> Bool
  ) -> Result<Int, TrfsNamespaceError> {
    if let error = valid(file: file) { return .failure(error) }
    guard file.rights & TrfsRights.write != 0 else { return .failure(.accessDenied) }
    if file.mode & TrfsOpenMode.append != 0, offset != .max { return .failure(.invalidArgument) }
    guard count >= 0 else { return .failure(.invalidArgument) }
    guard let snapshot = volumeIO.snapshot, let size = volumeIO.length(file.object, in: snapshot)
    else { return .failure(.damaged) }
    if count == 0 { return .success(0) }
    let start = offset == .max ? size : offset
    let length = UInt64(count)
    guard length <= UInt64.max - start, start + length <= limit
    else { return .failure(.outOfRange) }
    var inputFailed = false
    volumeIO.beginMutation()
    guard
      unsafe volumeIO.writeRange(
        file.object, start: start, count: count, mergePage: mergePage,
        fill: { at, page in
          guard unsafe fill(at, page) else {
            inputFailed = true
            return false
          }
          return true
        })
    else { return .failure(inputFailed ? .invalidArgument : mutationError(volumeIO)) }
    // OpenMode.Sync is already satisfied: TRFS acknowledges the transaction
    // only after the pre-anchor flush and durable anchor publication. A
    // second media flush cannot make the write more durable, and its failure
    // must not falsely contradict the committed write.
    return .success(count)
  }

  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func writeFile<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, file: TrfsFileCapability, offset: UInt64,
    bytes: UnsafeRawBufferPointer, mergePage: UnsafeMutableRawBufferPointer,
    limit: UInt64
  ) -> Result<Int, TrfsNamespaceError> {
    guard unsafe TrfsFileData.disjointForWrite(bytes, mergePage) else {
      return .failure(.invalidArgument)
    }
    return unsafe writeFile(
      in: &volumeIO, file: file, offset: offset, count: bytes.count, mergePage: mergePage,
      limit: limit
    ) { at, page in
      unsafe page.copyMemory(
        from: UnsafeRawBufferPointer(rebasing: bytes[at..<(at + page.count)]))
      return true
    }
  }

  /// Scatter/gather positional write. The buffers concatenate into one range
  /// for append-position selection and the composing system's hard file-size
  /// check, so a range already known to cross that limit publishes no prefix.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func writeFile<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, file: TrfsFileCapability, offset: UInt64,
    buffers: UnsafeBufferPointer<UnsafeRawBufferPointer>,
    mergePage: UnsafeMutableRawBufferPointer, limit: UInt64
  ) -> Result<Int, TrfsNamespaceError> {
    var total = 0
    var inputIterator = unsafe buffers.makeIterator()
    while let bytes = unsafe inputIterator.next() {
      guard unsafe TrfsFileData.disjointForWrite(bytes, mergePage) else {
        return .failure(.invalidArgument)
      }
      guard bytes.count <= Int.max - total else { return .failure(.outOfRange) }
      total += bytes.count
    }
    // `fill` is asked for rising offsets, so one cursor walks the list once.
    var buffer = 0
    var consumed = 0
    return unsafe writeFile(
      in: &volumeIO, file: file, offset: offset, count: total, mergePage: mergePage, limit: limit
    ) { _, page in
      var filled = 0
      while filled < page.count {
        while unsafe consumed == buffers[buffer].count {
          buffer += 1
          consumed = 0
        }
        let n = unsafe min(page.count - filled, buffers[buffer].count - consumed)
        unsafe UnsafeMutableRawBufferPointer(rebasing: page[filled..<(filled + n)]).copyMemory(
          from: UnsafeRawBufferPointer(rebasing: buffers[buffer][consumed..<(consumed + n)]))
        filled += n
        consumed += n
      }
      return true
    }
  }

  /// File.allocate: preallocate, punch a hole, or zero a nonzero range. The
  /// operation requires Write because it mutates allocation or data even when EOF does
  /// not move. The namespace boundary rejects ranges beyond the composing
  /// maximum file size before any page can be published.
  // Invariant: borrowed names, object storage and scratch stay live; component and object bounds are checked.
  public func allocateFile<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, file: TrfsFileCapability, offset: UInt64,
    length: UInt64, options: UInt32, limit: UInt64,
    mergePage: UnsafeMutableRawBufferPointer
  ) -> TrfsNamespaceError? {
    if let error = valid(file: file) { return error }
    guard file.rights & TrfsRights.write != 0 else { return .accessDenied }
    guard length != 0, options & ~TrfsAllocateOptions.mask == 0,
      options & TrfsAllocateOptions.punchHole == 0
        || options & TrfsAllocateOptions.zeroRange == 0
    else { return .invalidArgument }
    guard length <= UInt64.max - offset, offset + length <= limit else { return .outOfRange }
    return unsafe TrfsFileData.allocate(
      volume: &volumeIO, file: file.object, offset: offset, length: length,
      options: options, mergePage: mergePage)
      ? nil : mutationError(volumeIO)
  }

  public func resizeFile<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, file: TrfsFileCapability, size: UInt64,
    limit: UInt64, isUnmapped: (Range<UInt64>) -> Bool
  ) -> TrfsNamespaceError? {
    if let error = valid(file: file) { return error }
    guard file.rights & TrfsRights.write != 0 else { return .accessDenied }
    switch volumeIO.resize(file.object, to: size, limit: limit, isUnmapped: isUnmapped) {
    case .ok: return nil
    case .busy: return .busy
    case .outOfRange: return .outOfRange
    case .noSpace: return .noSpace
    case .failed: return .operationFailed
    }
  }

  public func cloneFile<M: TrfsMedia>(
    in volumeIO: inout TrfsVolume<M>, destination: TrfsFileCapability,
    source: TrfsFileCapability, limit: UInt64
  ) -> TrfsNamespaceError? {
    if let error = valid(file: destination) { return error }
    if let error = valid(file: source) { return error }
    guard destination.rights & TrfsRights.write != 0,
      source.rights & TrfsRights.read != 0
    else { return .accessDenied }
    guard let snapshot = volumeIO.snapshot, let size = volumeIO.length(source.object, in: snapshot)
    else { return .damaged }
    guard size <= limit else { return .outOfRange }
    return volumeIO.cloneFile(destination.object, from: source.object) ? nil : mutationError(volumeIO)
  }

  /// Commit nothing further for `File.sync` on TRFS. Every namespace mutation
  /// is itself one ordered publication: appended bytes were flushed before the
  /// durable anchor write whose success acknowledged the mutation. There is no
  /// transaction-scoped writeback left in this volume object afterwards, so an
  /// additional device flush here would measure the media rather than make the
  /// file any more durable. Kernel writeback settles mappings into published
  /// transactions before invoking this operation; failure there is the write's
  /// error, not a later sync error. Reserved extents are outside file metadata
  /// and are not made durable by file synchronization.
  public func syncFile<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, file: TrfsFileCapability
  ) -> TrfsNamespaceError? {
    if let error = valid(file: file) { return error }
    guard volumeIO.snapshot != nil else { return .damaged }
    return nil
  }

  public func fileInfo<M: TrfsMedia>(
    in volumeIO: borrowing TrfsVolume<M>, file: TrfsFileCapability
  ) -> Result<TrfsFileInfo, TrfsNamespaceError> {
    if let error = valid(file: file) { return .failure(error) }
    guard file.rights & TrfsRights.inspect != 0 else { return .failure(.accessDenied) }
    guard let snapshot = volumeIO.snapshot, let size = volumeIO.length(file.object, in: snapshot)
    else { return .failure(.damaged) }
    return .success(TrfsFileInfo(
      size: size, node: file.object, volume: volume, blockSize: 4096, mode: file.mode))
  }
}
