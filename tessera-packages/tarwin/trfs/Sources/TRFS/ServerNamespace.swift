import TarwinFsWire

/// What a directory entry of a server volume is, for a caller that lists it.
public struct ServerEntry {
  public let node: UInt64, size: UInt64
  public let kind: TrfsNodeKind
}

/// The exact namespace effect of one successful rename. `moved` is the
/// source node; `displaced` is the destination node the operation displaced,
/// or zero when no destination existed. `changed` is false only for the
/// defined same-name no-op, which has no server request and no watch evidence.
public struct ServerRenameResult: Equatable {
  public let moved: UInt64
  public let displaced: UInt64
  public let changed: Bool
  public init(moved: UInt64, displaced: UInt64, changed: Bool) {
    self.moved = moved
    self.displaced = displaced
    self.changed = changed
  }
}

/// `Node` and `File` capabilities on a file-system server's volume (Tarwin
/// section 20.5: "the same capability semantics"). Every rule here is the
/// rule `TrfsNamespace` applies to a TRFS volume, decided by the kernel
/// from the handle's rights before the server is asked anything: the
/// server never sees rights, handles or paths, and cannot widen what a
/// handle allows. The volume's number is the capability's volume and its
/// epoch the capability's mount, so a handle of an earlier mount of the
/// same volume is stale.
extension ServerVolume {
  private func kind(_ type: FsNodeType) -> TrfsNodeKind {
    switch type {
    case .file: return .file
    case .directory: return .directory
    case .symlink: return .symlink
    }
  }

  private func error(_ error: ServerVolumeError) -> TrfsNamespaceError {
    switch error {
    case .unmounted: return .staleMount
    case .damaged: return .damaged
    case .invalid: return .invalidArgument
    case .status(let status):
      switch status {
      case .ok: return .damaged
      case .notFound: return .notFound
      case .denied, .readOnly: return .accessDenied
      case .invalid: return .invalidArgument
      case .io: return .operationFailed
      case .noSpace: return .noSpace
      case .unsupported: return .unsupported
      case .busy: return .busy
      case .exists: return .alreadyExists
      case .notDirectory: return .notDirectory
      case .notEmpty: return .notEmpty
      }
    }
  }

  private func walked(_ result: MountedLookupResult) -> Result<MountedNode, TrfsNamespaceError> {
    switch result {
    case .found(let node): return .success(node)
    case .notFound: return .failure(.notFound)
    case .notDirectory: return .failure(.notDirectory)
    case .invalid: return .failure(.invalidPath)
    case .escape, .loop: return .failure(.accessDenied)
    case .damaged: return .failure(.damaged)
    case .failed(let status): return .failure(error(.status(status)))
    case .unmounted: return .failure(.staleMount)
    }
  }

  /// The root `Node` of the mount.
  public func rootNode(rights: UInt64) -> TrfsNodeCapability? {
    guard !lost, rules.valid(rights: rights) else { return nil }
    return TrfsNodeCapability(volume: volume, mount: epoch, object: root, rights: rights)
  }

  /// Resolve a relative path beneath `base` (`TrfsNamespace.lookupBytes`).
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func lookup(
    base: TrfsNodeCapability, path: UnsafeRawBufferPointer, rights requested: UInt64,
    followLinks: Bool = true
  ) -> Result<TrfsNodeCapability, TrfsNamespaceError> {
    if let error = rules.valid(node: base) { return .failure(error) }
    guard let rights = rules.effectiveRights(requested, base: base.rights) else {
      return .failure(.accessDenied)
    }
    guard let facts = unsafe rules.pathFactsBytes(path) else { return .failure(.invalidPath) }
    let traverse = base.rights & TrfsRights.traverse != 0
    if facts.components > 1, !traverse { return .failure(.accessDenied) }
    // Without Traverse a name is taken as it is: what a link at the end
    // would lead to is not this handle's to reach.
    switch unsafe walked(lookup(from: base.object, relative: path, followLinks: followLinks && traverse)) {
    case .failure(let error): return .failure(error)
    case .success(let found):
      if followLinks, !traverse, found.type == .symlink { return .failure(.accessDenied) }
      return .success(
        TrfsNodeCapability(volume: volume, mount: epoch, object: found.node, rights: rights))
    }
  }

  /// What a node is and how long, with nothing but a handle on it needed.
  public mutating func describe(_ node: TrfsNodeCapability)
    -> Result<ServerEntry, TrfsNamespaceError>
  {
    if let error = rules.valid(node: node) { return .failure(error) }
    switch attributes(of: node.object) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let found):
      return .success(ServerEntry(node: found.node, size: found.size, kind: kind(found.type)))
    }
  }

  /// List a directory from the position `cursor` (0 at first). `visit`
  /// borrows each name for its call and returns false to stop before that
  /// entry; the position to continue from is then the entry's. Answers
  /// whether the directory ended.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func forEachEntry(
    directory: TrfsNodeCapability, from cursor: UInt64,
    _ visit: (ServerEntry, UnsafeRawBufferPointer, UInt64) -> Bool
  ) -> Result<Bool, TrfsNamespaceError> {
    if let error = rules.valid(node: directory) { return .failure(error) }
    guard directory.rights & TrfsRights.enumerate != 0 else { return .failure(.accessDenied) }
    var index = cursor
    while true {
      switch entry(of: directory.object, at: index) {
      case .failure(let failure): return .failure(error(failure))
      case .success(nil): return .success(true)
      case .success(let entry?):
        guard index < .max else { return .failure(.damaged) }
        let found = ServerEntry(node: entry.id, size: entry.size, kind: kind(entry.type))
        let more = unsafe entry.withNameBytes { unsafe visit(found, UnsafeRawBufferPointer($0), index + 1) }
        guard more else { return .success(false) }
        index += 1
      }
    }
  }

  /// What the name `name` of a directory leads to, nil when nothing.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  private mutating func child(_ directory: UInt64, _ name: UnsafeRawBufferPointer)
    -> Result<MountedNode?, TrfsNamespaceError>
  {
    // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
    switch unsafe lookup(from: directory, relative: name, followLinks: false) {
    case .found(let node): return .success(node)
    case .notFound: return .success(nil)
    case let other:
      if case .failure(let error) = walked(other) { return .failure(error) }
      return .failure(.damaged)
    }
  }

  /// Create a file or a directory (`TrfsNamespace.create`). `existed`
  /// reports that the name was there and its file was opened.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func create(
    directory: TrfsNodeCapability, name: UnsafeRawBufferPointer, kind: TrfsNodeKind,
    rights requested: UInt64, exclusive: Bool = false, openExisting: Bool = false
  ) -> Result<(node: TrfsNodeCapability, existed: Bool), TrfsNamespaceError> {
    if let error = rules.valid(node: directory) { return .failure(error) }
    guard kind == .file || kind == .directory, unsafe rules.componentBytes(name),
      !(exclusive && openExisting)
    else { return .failure(.invalidArgument) }
    guard requested == .max || rules.valid(rights: requested) else {
      return .failure(.invalidArgument)
    }
    guard let rights = rules.effectiveRights(requested, base: directory.rights)
    else { return .failure(.accessDenied) }
    guard directory.rights & TrfsRights.create != 0 else { return .failure(.accessDenied) }
    switch unsafe child(directory.object, name) {
    case .failure(let error): return .failure(error)
    case .success(let found?):
      guard found.type == .file, openExisting, !exclusive else { return .failure(.alreadyExists) }
      guard rights & TrfsRights.read != 0 else { return .failure(.accessDenied) }
      return .success(
        (TrfsNodeCapability(volume: volume, mount: epoch, object: found.node, rights: rights), true))
    case .success(nil): break
    }
    switch unsafe create(in: directory.object, name: name, directory: kind == .directory) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let made):
      return .success(
        (TrfsNodeCapability(volume: volume, mount: epoch, object: made, rights: rights), false))
    }
  }

  /// Create one relative symbolic link (`TrfsNamespace.createSymlink`). The
  /// target is validated but never resolved: it receives no authority from
  /// creation. The server's atomic create-or-refuse answer is the truth of
  /// the namespace change after this capability check has authorized it.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func createSymlink(
    directory: TrfsNodeCapability, name: UnsafeRawBufferPointer,
    target: UnsafeRawBufferPointer, rights requested: UInt64
  ) -> Result<TrfsNodeCapability, TrfsNamespaceError> {
    if let error = rules.valid(node: directory) { return .failure(error) }
    guard unsafe rules.componentBytes(name), unsafe trfsValidLinkTargetBytes(target)
    else { return .failure(.invalidArgument) }
    guard requested == .max || rules.valid(rights: requested) else {
      return .failure(.invalidArgument)
    }
    guard let rights = rules.effectiveRights(requested, base: directory.rights)
    else { return .failure(.accessDenied) }
    guard directory.rights & TrfsRights.create != 0 else { return .failure(.accessDenied) }
    switch unsafe child(directory.object, name) {
    case .failure(let error): return .failure(error)
    case .success(.some): return .failure(.alreadyExists)
    case .success(nil): break
    }
    switch unsafe createSymlink(in: directory.object, name: name, target: target) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let made):
      return .success(TrfsNodeCapability(volume: volume, mount: epoch, object: made, rights: rights))
    }
  }

  /// Read a symlink's own target, never the object it names. This is the
  /// server-volume spelling of `TrfsNamespace.readLinkBytes`: Read is the
  /// required right because the bytes are the link's contents; resolution
  /// authority is irrelevant because nothing is resolved. A short output is
  /// the server's no-space answer, never a successful prefix.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func readLinkBytes(
    node: TrfsNodeCapability, into outputBytes: UnsafeMutableRawBufferPointer
  ) -> Result<Int, TrfsNamespaceError> {
    if let error = rules.valid(node: node) { return .failure(error) }
    guard node.rights & TrfsRights.read != 0 else { return .failure(.accessDenied) }
    switch attributes(of: node.object) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let found):
      guard found.type == .symlink else { return .failure(.invalidArgument) }
    }
    switch unsafe readLink(node.object, into: outputBytes) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let count): return .success(count)
    }
  }

#if !hasFeature(Embedded)
  /// Read a symlink target into a new byte array. Kernel composition uses
  /// `readLinkBytes` so no heap byte string is constructed there.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func readLink(
    node: TrfsNodeCapability
  ) -> Result<[UInt8], TrfsNamespaceError> {
    var output = [UInt8](repeating: 0, count: 4096)
    let result = output.withUnsafeMutableBytes { buffer in
      unsafe readLinkBytes(node: node, into: buffer)
    }
    switch result {
    case .success(let count):
      output.removeSubrange(count..<output.count)
      return .success(output)
    case .failure(let failure): return .failure(failure)
    }
  }
#endif

  /// Remove every entry of one directory, bottom up. The wire removes one
  /// name at a time and names no stable directory snapshot, so the position
  /// is not advanced after a successful removal: the next entry takes the
  /// removed entry's place in the compact positional enumeration every
  /// conforming server here uses. A server that instead leaves holes makes
  /// the parent's removal answer `.notEmpty`; it never makes the kernel
  /// claim success while entries remain. Depth is bounded because a broken
  /// server could otherwise invent a directory cycle.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  @_semantics("tarwin.recursion.bound.64")
  private mutating func removeTree(_ directory: UInt64, depth: Int) -> TrfsNamespaceError? {
    guard depth < 64 else { return .damaged }
    while true {
      switch entry(of: directory, at: 0) {
      case .failure(let failure): return error(failure)
      case .success(nil): return nil
      case .success(let found?):
        if found.type == .directory {
          guard depth + 1 < 64 else { return .damaged }
          if let failure = removeTree(found.id, depth: depth + 1) { return failure }
        }
        let failure = unsafe found.withNameBytes {
          unsafe remove(from: directory, name: UnsafeRawBufferPointer($0))
        }
        if let failure { return error(failure) }
      }
    }
  }

  /// Remove a name (`TrfsNamespace.delete`); answers the node it led to.
  /// A recursive removal empties a directory bottom up through the same
  /// capability that authorized the operation, then removes its name. The
  /// walk costs the subtree it removes, never unrelated volume history.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func delete(
    directory: TrfsNodeCapability, name: UnsafeRawBufferPointer, recursive: Bool = false
  ) -> Result<UInt64, TrfsNamespaceError> {
    if let error = rules.valid(node: directory) { return .failure(error) }
    guard unsafe rules.componentBytes(name) else { return .failure(.invalidPath) }
    guard directory.rights & TrfsRights.delete != 0 else { return .failure(.accessDenied) }
    let gone: MountedNode
    switch unsafe child(directory.object, name) {
    case .failure(let error): return .failure(error)
    case .success(nil): return .failure(.notFound)
    case .success(let found?): gone = found
    }
    guard gone.node != root else { return .failure(.protectedNode) }
    if gone.type == .directory, recursive, directory.rights & TrfsRights.traverse == 0 {
      return .failure(.accessDenied)
    }
    if gone.type == .directory, recursive, let failure = removeTree(gone.node, depth: 1) {
      return .failure(failure)
    }
    if let failure = unsafe remove(from: directory.object, name: name) {
      return .failure(error(failure))
    }
    return .success(gone.node)
  }

  /// Rename inside the volume (`TrfsNamespace.rename`); answers the nodes
  /// the operation affected. The mode reaches the server in the request's
  /// offset (decision ST-083): the server enforces no-replace, replace and
  /// exchange atomically, so the checks here authorize the call and answer
  /// cheap failures, and the server's answer is the truth of the change.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func rename(
    fromDirectory: TrfsNodeCapability, fromName: UnsafeRawBufferPointer,
    toDirectory: TrfsNodeCapability, toName: UnsafeRawBufferPointer, mode: TrfsRenameMode
  ) -> Result<ServerRenameResult, TrfsNamespaceError> {
    if let error = rules.valid(node: fromDirectory) { return .failure(error) }
    if let error = rules.valid(node: toDirectory) { return .failure(error) }
    guard unsafe rules.componentBytes(fromName), unsafe rules.componentBytes(toName) else {
      return .failure(.invalidPath)
    }
    guard fromDirectory.rights & TrfsRights.delete != 0,
      toDirectory.rights & TrfsRights.create != 0
    else { return .failure(.accessDenied) }
    let source: MountedNode
    switch unsafe child(fromDirectory.object, fromName) {
    case .failure(let error): return .failure(error)
    case .success(nil): return .failure(.notFound)
    case .success(let found?): source = found
    }
    guard source.node != root else { return .failure(.protectedNode) }
    var same = fromDirectory.object == toDirectory.object && fromName.count == toName.count
    if same {
      for index in 0..<fromName.count where unsafe fromName[index] != toName[index] { same = false }
    }
    if same {
      return mode == .noReplace
        ? .failure(.alreadyExists)
        : .success(ServerRenameResult(moved: source.node, displaced: source.node, changed: false))
    }
    var displacedNode: UInt64 = 0
    switch unsafe child(toDirectory.object, toName) {
    case .failure(let error): return .failure(error)
    case .success(nil):
      if mode == .exchange { return .failure(.notFound) }
    case .success(let displaced?):
      guard displaced.node != root else { return .failure(.protectedNode) }
      if mode == .noReplace { return .failure(.alreadyExists) }
      if toDirectory.rights & TrfsRights.delete == 0 { return .failure(.accessDenied) }
      // Replace and exchange never displace a directory, and a directory
      // moves only to an absent destination (Appendix A.5).
      if displaced.type == .directory || source.type == .directory {
        return .failure(.unsupported)
      }
      displacedNode = displaced.node
    }
    if let failure = unsafe rename(
      from: fromDirectory.object, name: fromName, to: toDirectory.object, newName: toName,
      mode: mode)
    {
      return .failure(error(failure))
    }
    return .success(
      ServerRenameResult(moved: source.node, displaced: displacedNode, changed: true))
  }

  /// Give the regular file `node` the additional name `name` in
  /// `directory` (decision ST-082). Creation authority on the destination
  /// directory authorizes the new name; Inspect authority on the source is
  /// what proves that the object is a regular file before the server is
  /// asked. The operation publishes no new node number: both names resolve
  /// to the same volume-local object identity.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func link(
    node: TrfsNodeCapability, into directory: TrfsNodeCapability,
    name: UnsafeRawBufferPointer
  ) -> Result<Void, TrfsNamespaceError> {
    if let error = rules.valid(node: node) { return .failure(error) }
    if let error = rules.valid(node: directory) { return .failure(error) }
    guard unsafe rules.componentBytes(name) else { return .failure(.invalidArgument) }
    guard node.rights & TrfsRights.inspect != 0,
      directory.rights & TrfsRights.create != 0
    else { return .failure(.accessDenied) }
    switch attributes(of: node.object) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let found):
      guard found.type == .file else { return .failure(.invalidArgument) }
    }
    switch attributes(of: directory.object) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let found):
      guard found.type == .directory else { return .failure(.notDirectory) }
    }
    if let failure = unsafe link(node.object, into: directory.object, name: name) {
      return .failure(error(failure))
    }
    return .success(())
  }

  /// The exact value of an extended attribute of `node` (decision ST-081).
  /// Extended attributes are metadata rather than file contents, so Inspect
  /// is the authority to read one and the wire value's bytes are otherwise
  /// opaque to the namespace layer.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func getXattr(
    node: TrfsNodeCapability, name: UnsafeRawBufferPointer,
    into value: UnsafeMutableRawBufferPointer
  ) -> Result<Int, TrfsNamespaceError> {
    if let error = rules.valid(node: node) { return .failure(error) }
    guard node.rights & TrfsRights.inspect != 0 else { return .failure(.accessDenied) }
    switch unsafe getXattr(of: node.object, name: name, into: value) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let count): return .success(count)
    }
  }

  /// Create or replace an extended attribute of `node`. The operation is
  /// the file-system form of changing object metadata, so SetProperty is
  /// its authority.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func setXattr(
    node: TrfsNodeCapability, name: UnsafeRawBufferPointer,
    value: UnsafeRawBufferPointer
  ) -> TrfsNamespaceError? {
    if let error = rules.valid(node: node) { return error }
    guard node.rights & TrfsRights.setProperty != 0 else { return .accessDenied }
    if let failure = unsafe setXattr(on: node.object, name: name, value: value) {
      return error(failure)
    }
    return nil
  }

  /// Remove an extended attribute of `node` under the same metadata-change
  /// authority as setting it.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func removeXattr(
    node: TrfsNodeCapability, name: UnsafeRawBufferPointer
  ) -> TrfsNamespaceError? {
    if let error = rules.valid(node: node) { return error }
    guard node.rights & TrfsRights.setProperty != 0 else { return .accessDenied }
    if let failure = unsafe removeXattr(from: node.object, name: name) {
      return error(failure)
    }
    return nil
  }

  /// Every extended-attribute name of `node` in the server's packed wire
  /// order, validated by the volume before any byte is exposed.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func listXattrs(
    node: TrfsNodeCapability, into names: UnsafeMutableRawBufferPointer
  ) -> Result<Int, TrfsNamespaceError> {
    if let error = rules.valid(node: node) { return .failure(error) }
    guard node.rights & TrfsRights.inspect != 0 else { return .failure(.accessDenied) }
    switch unsafe listXattrs(of: node.object, into: names) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let count): return .success(count)
    }
  }

  /// Open a file `Node` into a `File` (`TrfsNamespace.openFile`).
  /// `isUnmapped` says whether no mapping holds bytes of the file in the
  /// range: a truncating open does not cut a file under its mappings.
  public mutating func openFile(
    node: TrfsNodeCapability, mode: UInt64, isUnmapped: (Range<UInt64>) -> Bool = { _ in true }
  ) -> Result<TrfsFileCapability, TrfsNamespaceError> {
    if let error = rules.valid(node: node) { return .failure(error) }
    let changing = TrfsOpenMode.write | TrfsOpenMode.append | TrfsOpenMode.truncate
    guard mode & ~TrfsOpenMode.mask == 0, mode & (TrfsOpenMode.read | changing) != 0 else {
      return .failure(.invalidArgument)
    }
    if mode & TrfsOpenMode.read != 0, node.rights & TrfsRights.read == 0 {
      return .failure(.accessDenied)
    }
    if mode & changing != 0, node.rights & TrfsRights.write == 0 { return .failure(.accessDenied) }
    switch attributes(of: node.object) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let found):
      switch found.type {
      case .file: break
      case .directory: return .failure(.isDirectory)
      case .symlink: return .failure(.notFound)
      }
    }
    if mode & TrfsOpenMode.truncate != 0 {
      guard isUnmapped(0..<UInt64.max) else { return .failure(.busy) }
      if let failure = resize(node.object, to: 0) { return .failure(error(failure)) }
    }
    // Map: the kernel caches the file's data in memory objects (Tarwin
    // section 20.5), which the mount's page store fills from the server.
    var rights = TrfsRights.duplicate | TrfsRights.transfer | TrfsRights.wait | TrfsRights.inspect
      | TrfsRights.map
    if mode & TrfsOpenMode.read != 0 { rights |= TrfsRights.read }
    if mode & changing != 0 { rights |= TrfsRights.write }
    return .success(
      TrfsFileCapability(
        volume: volume, mount: epoch, object: node.object, rights: rights, mode: mode))
  }

  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func readFile(
    file: TrfsFileCapability, offset: UInt64, into bytes: UnsafeMutableRawBufferPointer
  ) -> Result<Int, TrfsNamespaceError> {
    if let error = rules.valid(file: file) { return .failure(error) }
    guard file.rights & TrfsRights.read != 0 else { return .failure(.accessDenied) }
    // UInt64.max has no append meaning for a read: it is the ordinary EOF
    // position. The volume operation validates only whether every requested
    // byte position is representable, exactly as the wire does.
    switch unsafe read(file.object, at: offset, into: bytes) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let count): return .success(count)
    }
  }

  /// Write at `offset`, `UInt64.max` for the end of the file. A file opened
  /// for appending is written nowhere else. The composing system's hard size
  /// ceiling is checked over the whole range before the server is asked, so
  /// an out-of-range write publishes no prefix.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func writeFile(
    file: TrfsFileCapability, offset: UInt64, bytes: UnsafeRawBufferPointer, limit: UInt64
  ) -> Result<Int, TrfsNamespaceError> {
    if let error = rules.valid(file: file) { return .failure(error) }
    guard file.rights & TrfsRights.write != 0 else { return .failure(.accessDenied) }
    if file.mode & TrfsOpenMode.append != 0, offset != .max { return .failure(.invalidArgument) }
    // An append is one request so that it lands in one piece.
    guard offset != .max || bytes.count <= transferBytes else { return .failure(.outOfRange) }
    var start = offset
    if offset == .max {
      switch attributes(of: file.object) {
      case .failure(let failure): return .failure(error(failure))
      case .success(let found): start = found.size
      }
    }
    guard UInt64(bytes.count) <= UInt64.max - start, start + UInt64(bytes.count) <= limit
    else { return .failure(.outOfRange) }
    switch unsafe write(file.object, at: offset, from: bytes) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let count):
      if file.mode & TrfsOpenMode.sync != 0, let failure = sync(file.object) {
        return .failure(error(failure))
      }
      return .success(count)
    }
  }

  /// `isUnmapped` says whether no mapping holds bytes of the file in the
  /// range: a file is not cut below what a mapping of it reaches.
  public mutating func resizeFile(
    file: TrfsFileCapability, size: UInt64, limit: UInt64,
    isUnmapped: (Range<UInt64>) -> Bool = { _ in true }
  ) -> TrfsNamespaceError? {
    if let error = rules.valid(file: file) { return error }
    guard file.rights & TrfsRights.write != 0 else { return .accessDenied }
    guard size <= limit else { return .outOfRange }
    guard size == .max || isUnmapped(size..<UInt64.max) else { return .busy }
    return resize(file.object, to: size).map { error($0) }
  }

  public mutating func syncFile(file: TrfsFileCapability) -> TrfsNamespaceError? {
    if let error = rules.valid(file: file) { return error }
    return sync(file.object).map { error($0) }
  }

  /// `File.allocate` on a server volume (decision ST-084): the rule is the
  /// TRFS rule — Write, a nonzero length, options of `AllocateOptions` with
  /// hole and zero never combined, the range inside the composing limit —
  /// and the wire operation is the server's to perform or refuse as unsupported.
  public mutating func allocateFile(
    file: TrfsFileCapability, offset: UInt64, length: UInt64, options: UInt32, limit: UInt64
  ) -> TrfsNamespaceError? {
    if let error = rules.valid(file: file) { return error }
    guard file.rights & TrfsRights.write != 0 else { return .accessDenied }
    guard length != 0, options & ~TrfsAllocateOptions.mask == 0,
      options & TrfsAllocateOptions.punchHole == 0
        || options & TrfsAllocateOptions.zeroRange == 0
    else { return .invalidArgument }
    guard length <= UInt64.max - offset, offset + length <= limit else { return .outOfRange }
    return allocate(file.object, at: offset, length: length, options: options).map { error($0) }
  }

  /// `File.clone` on a server volume (decision ST-085): the wire's clone,
  /// after the TRFS rule — the destination may be written, the source may
  /// be read, and the two are never one node.
  public mutating func cloneFile(
    destination: TrfsFileCapability, source: TrfsFileCapability, limit: UInt64
  ) -> TrfsNamespaceError? {
    if let error = rules.valid(file: destination) { return error }
    if let error = rules.valid(file: source) { return error }
    guard destination.rights & TrfsRights.write != 0,
      source.rights & TrfsRights.read != 0
    else { return .accessDenied }
    guard destination.object != source.object else { return .invalidArgument }
    switch attributes(of: source.object) {
    case .failure(let failure): return error(failure)
    case .success(let found):
      guard found.size <= limit else { return .outOfRange }
    }
    return clone(into: destination.object, from: source.object).map { error($0) }
  }

  public mutating func fileInfo(file: TrfsFileCapability)
    -> Result<TrfsFileInfo, TrfsNamespaceError>
  {
    if let error = rules.valid(file: file) { return .failure(error) }
    guard file.rights & TrfsRights.inspect != 0 else { return .failure(.accessDenied) }
    switch attributes(of: file.object) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let found):
      return .success(
        TrfsFileInfo(
          size: found.size, node: file.object, volume: volume, blockSize: 4096, mode: file.mode))
    }
  }

  /// Watch a node (`TrfsNamespace.watch`). Changes made through the kernel
  /// are posted by the file space; minting the watch also arms the volume's
  /// lazy server-originated event subscription (decision ST-078). Arming is
  /// best-effort here: the subscription is retried by later operations, and
  /// a server without one still serves every operation of the volume.
  // Invariant: borrowed names and namespace scratch stay live; every copied component is length-checked.
  public mutating func watch(
    node: TrfsNodeCapability, mask: UInt32, storage: UnsafeMutableBufferPointer<UInt8>
  ) -> Result<TrfsWatch, TrfsNamespaceError> {
    if let error = rules.valid(node: node) { return .failure(error) }
    guard mask & ~TrfsWatchMask.validBits == 0, mask & TrfsWatchMask.eventBits != 0 else {
      return .failure(.invalidArgument)
    }
    switch attributes(of: node.object) {
    case .failure(let failure): return .failure(error(failure))
    case .success(let found):
      switch found.type {
      case .directory:
        guard node.rights & TrfsRights.enumerate != 0 else { return .failure(.accessDenied) }
        if mask & TrfsWatchMask.recursive != 0, node.rights & TrfsRights.traverse == 0 {
          return .failure(.accessDenied)
        }
      case .file:
        guard mask & TrfsWatchMask.recursive == 0 else { return .failure(.invalidArgument) }
        guard node.rights & TrfsRights.read != 0 else { return .failure(.accessDenied) }
      case .symlink: return .failure(.unsupported)
      }
    }
    guard
      let watch = unsafe TrfsWatch(
        volume: volume, mount: epoch, object: node.object, mask: mask, storage: storage)
    else { return .failure(.invalidArgument) }
    _ = armServerWatch()
    return .success(watch)
  }
}
