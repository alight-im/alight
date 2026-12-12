import TarwinFsWire
import TarwinReadOnlyFS

/// A writable A.5 volume backed by a virtio-fs/FUSE server.
///
/// Server nodeids are protocol identities, not capability identities. This
/// volume allocates its own nonzero A.5 ids, so a host server may use any
/// nodeid values it likes, reuse values after FORGET, or collide with this
/// volume's fixed root id without weakening handle isolation. Names remain
/// exact byte strings and never pass through Unicode or path normalization.
///
/// FUSE handles are deliberately short-lived: every byte operation opens the
/// file, performs the serialized server transaction and releases the handle
/// in `defer`. This preserves access to an object after its last name is
/// removed because the A.5 caller holds the volume-local node capability,
/// not a pathname. It also prevents one leaked kernel request from pinning a
/// host resource forever. Lookup-like FUSE operations consume server
/// references even when they rediscover an object Tarwin already knows; this
/// volume keeps exactly the first reference needed by each live volume-local
/// object, sends exact FORGET traffic for duplicates and issues DESTROY when
/// the volume itself dies. Whole-volume synchronization uses the protocol's
/// SYNCFS operation when the server implements it and answers unsupported
/// truthfully otherwise.
public final class FuseVolume: WritableVolume, FsWatchOverflowSource {
  public private(set) var broken = false
  public var wrote = false
  public let root: UInt64 = 1

  /// One path through which the volume has seen an object. Hard links make
  /// object identity many-to-one; remove and rename still name one link.
  private struct NodePath: Equatable, Hashable {
    var parent: UInt64
    var name: [UInt8]
  }

  private struct Node {
    var server: UInt64
    var paths: [NodePath]
    var attributes: FuseAttributes?
  }

  private let client: FuseClient
  private let notificationSource: FuseNotificationPolling?
  private var sessionEnded = false
  private var nodes: [UInt64: Node] = [:]
  private var idsByServerNode: [UInt64: UInt64] = [:]
  private var idsByPath: [NodePath: UInt64] = [:]
  private var nextNodeId: UInt64 = 2
  private var directoryCache: [UInt64: [FsEntry]] = [:]
  /// Coalesced server-originated namespace or attribute invalidations not
  /// yet reported through the A.5 watch overflow service.
  private var externalWatchOverflow = false

  /// Initialize protocol 7.34 before exposing the volume. Initialization is
  /// the session's only byte-order discovery point; after it every request is
  /// little-endian Tarwin native order. `wantedFuseFlags` is the composition's
  /// exact INIT capability offer; pass `FuseWire.mapAlignmentFlag` when a
  /// validated DAX window exists, and leave it zero for the ordinary fallback.
  /// `notificationSource` is already ring-serviced virtio notification
  /// evidence on this volume's serialized execution context. The volume polls
  /// it before reusing directory or exact-name lineage cache; terminal loss is
  /// volume damage because a silently missed invalidation cannot be repaired.
  public init(
    client: FuseClient,
    wantedFuseFlags: UInt32 = 0,
    notificationSource: FuseNotificationPolling? = nil
  ) throws {
    self.client = client
    self.notificationSource = notificationSource
    try client.initialize(wantedFlags: wantedFuseFlags)
    nodes[root] = Node(server: 1, paths: [], attributes: nil)
    idsByServerNode[1] = root
  }

  /// Ending the volume ends the FUSE session. DESTROY is the only operation
  /// that releases the retained first lookup reference of every object whose
  /// volume-local capability may have survived unlink; duplicate references
  /// were already forgotten as they were acquired. A transport failure here
  /// cannot be reported to a remaining volume user, so destruction is
  /// deliberately best-effort while ordinary operations remain strict.
  deinit { endSession() }

  public func fail() { broken = true }

  /// End the FUSE session exactly once and make every later volume operation
  /// fail closed. DESTROY is best-effort because a transport failure cannot
  /// prove whether the server consumed it; either way this volume must never
  /// reuse the session or send a second destruction.
  public func endSession() {
    guard !sessionEnded else { return }
    sessionEnded = true
    try? client.destroy()
    fail()
  }

  /// End local use after device reset or transport loss, where DESTROY can
  /// no longer be truthfully transmitted. The server session's ownership has
  /// already ended at the device boundary, so no empty frame is invented.
  public func endSessionAfterTransportLoss() {
    guard !sessionEnded else { return }
    sessionEnded = true
    fail()
  }
  /// Cheaply consume already serviced coherence evidence before a writable
  /// server operation. Notification terminality is sticky through `broken`;
  /// trim is nonthrowing because the operation itself reports the failure.
  public func trim() { try? consumeNotifications() }

  /// This volume can report outside change only when composition negotiates
  /// and services the virtio notification queue. Without that queue there is
  /// no truthful signal at all, so the A.5 watch service remains unsupported
  /// rather than polling host state and inventing freshness guarantees.
  public var canWatchOverflow: Bool { notificationSource != nil && !broken }

  /// Take exactly one coalesced outside-change overflow batch. Polling here
  /// is part of the same serialized volume context as request processing:
  /// invalidations first update exact client-side cache evidence, while the
  /// fact that they happened remains latched for the watch service even when
  /// an ordinary operation consumed them before the long poll was driven.
  public func takeWatchOverflow() -> Bool {
    guard canWatchOverflow else { return false }
    try? consumeNotifications()
    guard !broken, externalWatchOverflow else { return false }
    externalWatchOverflow = false
    return true
  }

  /// Internal proof that a lookup-like answer named a host object kind the
  /// A.5 namespace cannot represent. Keeping this distinct from a remote
  /// permission denial lets enumeration omit only the unrepresentable object
  /// rather than hiding an existing child merely because the server denied
  /// its metadata.
  private struct UnrepresentableNode: Error {}

  private func failure(_ error: Error) -> FsFailure {
    if error is UnrepresentableNode { return FsFailure(.denied) }
    if let failure = error as? FsFailure { return failure }
    guard let error = error as? FuseClientError else { return FsFailure(.io) }
    switch error {
    case .remote(let errno):
      switch errno {
      case 1, 13: return FsFailure(.denied)
      case 2, 61: return FsFailure(.notFound)
      case 9, 22, 36: return FsFailure(.invalid)
      case 16: return FsFailure(.busy)
      case 17: return FsFailure(.exists)
      case 21: return FsFailure(.invalid)
      case 20: return FsFailure(.notDirectory)
      case 27, 28: return FsFailure(.noSpace)
      case 30: return FsFailure(.readOnly)
      case 38, 95: return FsFailure(.unsupported)
      case 39: return FsFailure(.notEmpty)
      default: return FsFailure(.io)
      }
    case .invalid: return FsFailure(.invalid)
    case .transport, .malformed, .versionMismatch:
      fail()
      return FsFailure(.io)
    }
  }

  private func validName(_ name: [UInt8]) throws {
    guard !name.isEmpty, name.count <= 255, !name.contains(0), !name.contains(47),
      !(name.count == 1 && name[0] == 46),
      !(name.count == 2 && name[0] == 46 && name[1] == 46)
    else { throw FsFailure(.invalid) }
  }

  private func node(_ id: UInt64) throws -> Node {
    guard !broken else { throw FsFailure(.io) }
    guard id != 0, let node = nodes[id] else { throw FsFailure(.notFound) }
    return node
  }

  /// The A.5 type of a supported host object. virtio-fs servers can expose
  /// FIFOs, sockets, devices and other host objects beneath a shared folder;
  /// Tarwin's namespace has no such node kind, so they are never misreported
  /// as regular files. They are refused at lookup and omitted from directory
  /// enumeration, matching the host-folder server's representability rule.
  private func supportedNodeType(_ attributes: FuseAttributes) -> FsNodeType? {
    if attributes.isDirectory { return .directory }
    if attributes.isSymlink { return .symlink }
    if attributes.isRegular { return .file }
    return nil
  }

  private func entry(id: UInt64, attributes: FuseAttributes, name: [UInt8]) throws -> FsEntry {
    guard let type = supportedNodeType(attributes) else { throw FsFailure(.denied) }
    guard let entry = FsEntry(
      id: id, size: attributes.size, type: type, name: name)
    else { throw FsFailure(.invalid) }
    return entry
  }

  private func register(serverNode: UInt64, attributes: FuseAttributes, parent: UInt64, name: [UInt8])
    throws -> UInt64
  {
    guard supportedNodeType(attributes) != nil else {
      // The lookup-like operation whose reply exposed this object consumed a
      // server reference whether or not Tarwin can represent the object.
      // Drop that duplicate before refusing it; keeping it would pin server
      // memory for an object that can never become an A.5 capability.
      try forgetOrBreak(node: serverNode, lookups: 1)
      throw UnrepresentableNode()
    }
    if let existing = idsByServerNode[serverNode], nodes[existing] != nil {
      // Every successful lookup/create/link operation consumed one server
      // lookup reference, but Tarwin needs only the first reference to keep
      // this volume-local object identity alive. Drop duplicate references
      // immediately: otherwise repeating a fixed lookup forever would grow
      // server memory without bound even though the A.5 object set is fixed.
      // FORGET is exact one-way hiprio traffic, so a transport failure is
      // uncertain session damage rather than something safe to retry.
      try forgetOrBreak(node: serverNode, lookups: 1)
      let path = NodePath(parent: parent, name: name)
      if nodes[existing]?.paths.contains(path) != true {
        nodes[existing]?.paths.append(path)
      }
      idsByPath[path] = existing
      nodes[existing]?.attributes = attributes
      return existing
    }
    guard nextNodeId != 0 else { throw FsFailure(.noSpace) }
    let id = nextNodeId
    nextNodeId &+= 1
    nodes[id] = Node(server: serverNode, paths: [NodePath(parent: parent, name: name)], attributes: attributes)
    idsByServerNode[serverNode] = id
    idsByPath[NodePath(parent: parent, name: name)] = id
    return id
  }

  /// Record a completed server mutation. `wrote` is the writable-server
  /// boundary's partial-publication evidence and is therefore needed even
  /// for operations, such as xattrs and backing allocation, that cannot
  /// change any directory entry.
  private func markMutation() {
    wrote = true
  }

  /// Invalidate exactly the directory listings whose entries can change.
  /// Clearing every cached directory made one create or write cost more as
  /// unrelated directories were enumerated; the cache is indexed by the
  /// volume-local parent id, so namespace mutations invalidate only their
  /// source and destination directories.
  private func invalidateDirectories(_ parents: [UInt64]) {
    for parent in parents { directoryCache.removeValue(forKey: parent) }
  }

  /// Drop cached listings that publish `object` without marking a local
  /// mutation. Outside invalidation is not evidence that the current server
  /// request partly wrote the medium, so it must not participate in the
  /// writable-handler failure fencing that `wrote` controls.
  private func dropListings(of object: UInt64) {
    guard let paths = nodes[object]?.paths else { return }
    for path in paths { directoryCache.removeValue(forKey: path.parent) }
  }

  /// Invalidate every listing known to publish `object`. Hard links are one
  /// object under several parent directories, and a write or resize can
  /// change the size carried by each of those entries. Unrelated directory
  /// caches remain valid because object ids, kinds and names do not change.
  private func invalidateListings(of object: UInt64) {
    dropListings(of: object)
    markMutation()
  }

  /// Remove exact client-side namespace cache for a server notification.
  /// The server node numbers in notifications are protocol identities, so
  /// translation goes through the retained server-node map rather than ever
  /// trusting them as volume-local capabilities. Removing a path mapping is
  /// conservative even for INVAL_ENTRY: if the entry still exists a later
  /// lookup establishes it again, while a stale exact-name mutation preflight
  /// would describe the wrong object after outside replacement.
  private func invalidateExternalEntry(parentServer: UInt64, name: [UInt8]) {
    // The notification is volume evidence even when its parent server node
    // has never been looked up: there is no exact local cache to drop then,
    // but a recursive watch still has to rescan rather than miss the change.
    externalWatchOverflow = true
    guard let parent = idsByServerNode[parentServer] else { return }
    let path = NodePath(parent: parent, name: name)
    if let victim = idsByPath.removeValue(forKey: path) {
      nodes[victim]?.paths.removeAll { $0 == path }
    }
    directoryCache.removeValue(forKey: parent)
  }

  /// Apply every available device-originated coherence notification. Queue
  /// failure is terminal because continuing with an unknown missed batch
  /// would make exact-name lineage unreliable. Exact entry deletion and
  /// invalidation drop only the evidence they name; mandatory, post-7.34 or
  /// unknown forms are damage rather than invented cache policy.
  private func consumeNotifications() throws {
    guard let source = notificationSource else { return }
    guard let events = source.pollNotifications() else {
      fail()
      throw FsFailure(.io)
    }
    for event in events {
      switch event {
      case .invalidateEntry(let parent, let name, _):
        invalidateExternalEntry(parentServer: parent, name: name)
      case .delete(let parent, _, let name):
        invalidateExternalEntry(parentServer: parent, name: name)
      case .invalidateInode(let server, _, _):
        if let id = idsByServerNode[server] {
          nodes[id]?.attributes = nil
          // A cached directory entry carries the object's size. INVAL_INODE
          // does not prove whether the host changed data or attributes, so
          // retaining a size-bearing listing would publish potentially stale
          // facts while the scalar attributes path was correctly refreshed.
          dropListings(of: id)
        }
        externalWatchOverflow = true
      case .poll, .store:
        // Poll readiness is not namespace evidence. STORE is an optional
        // page-cache population hint; this volume does not cache file bytes,
        // so future reads already reacquire the server's bytes.
        continue
      case .retrieve, .resend, .incrementEpoch, .prune, .unknown:
        // RETRIEVE and RESEND are protocol obligations, not passive cache
        // hints. Epoch, prune and unknown codes belong to FUSE minors after
        // this volume's exact 7.34 negotiation or to a future unknown
        // contract; accepting them as harmless would invent semantics. The
        // volume has no dirty writeback cache or restartable session state
        // with which to answer mandatory forms truthfully, so they are damage.
        fail()
        throw FsFailure(.io)
      }
    }
  }

  /// Drop exact duplicate or transient lookup references. FORGET is one-way
  /// hiprio traffic: if its transport fails the request may already have run,
  /// so retrying could drop one reference too many and the session is terminal.
  private func forgetOrBreak(node: UInt64, lookups: UInt64) throws {
    do { try client.forget(node: node, lookups: lookups) }
    catch {
      fail()
      throw FsFailure(.io)
    }
  }

  /// Release one short-lived handle. Release failure cannot rescind the
  /// already completed operation, but transport or server failure means the
  /// session state is no longer trustworthy, so the volume becomes terminal
  /// immediately instead of waiting for a later operation to discover it.
  private func releaseOrBreak(node: UInt64, handle: UInt64, directory: Bool = false) {
    do { try client.release(node: node, handle: handle, directory: directory) }
    catch { fail() }
  }

  private func lookupEntry(parent: UInt64, name: [UInt8]) throws -> (id: UInt64, entry: FuseEntry) {
    try consumeNotifications()
    try validName(name)
    var parentNode = try node(parent)
    if parentNode.attributes == nil {
      let attributes = try client.attributes(parentNode.server)
      nodes[parent]?.attributes = attributes
      parentNode.attributes = attributes
    }
    guard parentNode.attributes?.isDirectory == true else { throw FsFailure(.notDirectory) }
    let found = try client.lookup(parent: parentNode.server, name: name)
    let id = try register(serverNode: found.node, attributes: found.attributes, parent: parent, name: name)
    return (id, found)
  }

  public func lookup(parent: UInt64, name: [UInt8]) throws -> UInt64 {
    do { return try lookupEntry(parent: parent, name: name).id } catch { throw failure(error) }
  }

  public func attributes(_ id: UInt64) throws -> FsEntry {
    do {
      let local = try node(id)
      let attributes = try client.attributes(local.server)
      nodes[id]?.attributes = attributes
      return try entry(id: id, attributes: attributes, name: local.paths.first?.name ?? [])
    } catch { throw failure(error) }
  }

  private func directoryEntries(parent: UInt64) throws -> [FsEntry] {
    try consumeNotifications()
    if let cached = directoryCache[parent] { return cached }
    let local = try node(parent)
    let attributes = try client.attributes(local.server)
    guard attributes.isDirectory else { throw FsFailure(.notDirectory) }
    let handle = try client.open(local.server, flags: 0, directory: true)
    defer { releaseOrBreak(node: local.server, handle: handle, directory: true) }
    var entries: [FsEntry] = []
    var offset: UInt64 = 0
    while true {
      let page = try client.readDirectory(
        node: local.server, handle: handle, offset: offset, count: 64 * 1024)
      if page.isEmpty { break }
      var advanced = false
      for record in page {
        if record.next > offset { offset = record.next; advanced = true }
        if record.name == [46] || record.name == [46, 46] { continue }
        do {
          let found = try lookupEntry(parent: parent, name: record.name)
          entries.append(try entry(id: found.id, attributes: found.entry.attributes, name: record.name))
        } catch {
          // A host process can race through the backing folder. A vanished
          // child is not damage: the scan answers the directory state as it
          // existed when the child was readdir-visible. Host objects Tarwin
          // cannot represent are likewise omitted rather than being published
          // as regular files. Other failures remain damage or real errors
          // rather than being mistaken for absence.
          if error is UnrepresentableNode { continue }
          if let failure = error as? FsFailure, failure.status == .notFound { continue }
          throw error
        }
      }
      guard advanced else { throw FsFailure(.io) }
    }
    entries.sort { $0.name.lexicographicallyPrecedes($1.name) }
    directoryCache[parent] = entries
    return entries
  }

  public func entry(parent: UInt64, index: UInt64) throws -> FsEntry? {
    do {
      let entries = try directoryEntries(parent: parent)
      guard index < UInt64(entries.count) else { return nil }
      return entries[Int(index)]
    } catch { throw failure(error) }
  }

  private func openedFile(
    _ id: UInt64, write: Bool, append: Bool = false
  ) throws -> (node: Node, handle: UInt64) {
    let local = try node(id)
    let attributes = try client.attributes(local.server)
    guard attributes.isRegular else {
      throw FsFailure(.invalid)
    }
    var flags: UInt32 = write ? FuseWire.openWriteOnly : 0
    if append { flags |= FuseWire.openAppend }
    return (local, try client.open(local.server, flags: flags))
  }

  public func read(_ id: UInt64, offset: UInt64, count: Int) throws -> [UInt8] {
    do {
      guard count >= 0 else { throw FsFailure(.invalid) }
      guard count != 0 else { return [] }
      let opened = try openedFile(id, write: false)
      defer { releaseOrBreak(node: opened.node.server, handle: opened.handle) }
      let maximum = client.session?.maximumIOBytes ?? 64 * 1024
      if count <= maximum {
        let bytes = try client.read(node: opened.node.server, handle: opened.handle, offset: offset, count: count)
        guard bytes.count <= count else {
          fail()
          throw FsFailure(.io)
        }
        return bytes
      }
      // Positional reads may be composed because they cannot mutate the file.
      // Each page is exact, and EOF is the only legal short answer.
      var output: [UInt8] = []
      output.reserveCapacity(count)
      var at = offset
      while output.count < count {
        let remaining = count - output.count
        let pieceCount = min(maximum, remaining)
        let piece = try client.read(
          node: opened.node.server, handle: opened.handle, offset: at,
          count: pieceCount)
        // FUSE's outer reply length can be well formed while the server
        // still violates the read contract by answering beyond the requested
        // count. That is semantic session damage, not an oversized answer to
        // expose or trim.
        guard piece.count <= pieceCount else {
          fail()
          throw FsFailure(.io)
        }
        if piece.isEmpty { break }
        output += piece
        guard UInt64(piece.count) <= UInt64.max - at else { throw FsFailure(.io) }
        at += UInt64(piece.count)
        if piece.count < pieceCount { break }
      }
      return output
    } catch { throw failure(error) }
  }

  public func write(_ id: UInt64, offset: UInt64, bytes: [UInt8]) throws -> Int {
    do {
      guard !bytes.isEmpty else { return 0 }
      let append = offset == UInt64.max
      // A positional write may end at the maximum representable file size,
      // never cross it. Checking before opening the handle also prevents the
      // piece loop below from trapping while forming `at + written`.
      guard append || UInt64(bytes.count) <= UInt64.max - offset else {
        throw FsFailure(.invalid)
      }
      let opened = try openedFile(id, write: true, append: append)
      defer { releaseOrBreak(node: opened.node.server, handle: opened.handle) }
      var at = offset
      if append {
        // The handle carries O_APPEND, so the server—not a lookup followed
        // by a raceable positional write—chooses one atomic end of file.
        // GETATTR remains only a conservative overflow preflight; it is not
        // the position authority. A host writer racing it cannot make this
        // write overwrite another append because the handle semantics apply
        // at the server write itself.
        let attributes = try client.attributes(opened.node.server)
        guard attributes.size <= UInt64.max - UInt64(bytes.count) else { throw FsFailure(.noSpace) }
        at = attributes.size
      }
      let maximum = client.session?.maximumIOBytes ?? 64 * 1024
      if offset == UInt64.max, bytes.count > maximum {
        // An append is one A.5 mutation. Composing it across several FUSE
        // WRITEs would interleave another writer between them on a shared
        // backing folder, so answer a resource failure rather than weaken
        // append semantics.
        throw FsFailure(.noSpace)
      }
      if append {
        // A.5 append is indivisible. Since the byte count was preflighted
        // against one maximum-sized FUSE WRITE, issue exactly one server
        // operation. A short answer is already a host mutation but not the
        // requested append: report failure and mark the mutation so the
        // server boundary fences the volume rather than issuing a second
        // append that another writer could interleave with.
        let done = try client.write(
          node: opened.node.server, handle: opened.handle, offset: at, bytes: bytes)
        guard done <= bytes.count else {
          fail()
          throw FsFailure(.io)
        }
        if done != 0 { invalidateListings(of: id) }
        guard done == bytes.count else {
          // The bytes already changed on the server, so this is not a clean
          // operation failure. Make the session terminal rather than letting
          // a later caller mistake the partial append for unchanged media.
          fail()
          throw FsFailure(.io)
        }
        return done
      }
      var written = 0
      while written < bytes.count {
        let pieceCount = min(maximum, bytes.count - written)
        let piece = Array(bytes[written..<(written + pieceCount)])
        let done = try client.write(
          node: opened.node.server, handle: opened.handle, offset: at + UInt64(written), bytes: piece)
        guard done <= piece.count else {
          fail()
          throw FsFailure(.io)
        }
        if done == 0 { break }
        written += done
        if done < piece.count { break }
      }
      if written != 0 { invalidateListings(of: id) }
      return written
    } catch { throw failure(error) }
  }

  public func resize(_ id: UInt64, to size: UInt64) throws {
    do {
      let local = try node(id)
      let attributes = try client.resize(local.server, to: size)
      nodes[id]?.attributes = attributes
      invalidateListings(of: id)
    } catch { throw failure(error) }
  }

  public func create(parent: UInt64, name: [UInt8], directory: Bool) throws -> UInt64 {
    do {
      try validName(name)
      try consumeNotifications()
      let local = try node(parent)
      let attributes = try client.attributes(local.server)
      guard attributes.isDirectory else { throw FsFailure(.notDirectory) }
      if directory {
        let made = try client.makeDirectory(parent: local.server, name: name)
        let id = try register(serverNode: made.node, attributes: made.attributes, parent: parent, name: name)
        invalidateDirectories([parent])
        markMutation()
        return id
      }
      let made = try client.create(
        parent: local.server, name: name,
        flags: FuseWire.openWriteOnly | FuseWire.openCreate | FuseWire.openExclusive)
      defer { releaseOrBreak(node: made.entry.node, handle: made.handle) }
      let id = try register(
        serverNode: made.entry.node, attributes: made.entry.attributes, parent: parent, name: name)
      invalidateDirectories([parent])
      markMutation()
      return id
    } catch { throw failure(error) }
  }

  /// The exact directory entry a mutation names. A.5 remove and rename carry
  /// parent plus name, not a child capability acquired by an earlier lookup,
  /// so an unseen existing name must be resolved here rather than answered
  /// notFound. The lookup needed for that resolution is transient: mutating a
  /// previously unknown object must not pin server memory or allocate a local
  /// identity nobody can hold. If the server node is already known through
  /// another hard-link name, its existing volume-local identity is used;
  /// host-only special objects are never published as one.
  private struct MutationSubject {
    var id: UInt64?
    var serverParent: UInt64
    var attributes: FuseAttributes
    var representable: Bool
  }

  private func mutationSubject(parent: UInt64, name: [UInt8]) throws -> MutationSubject {
    try consumeNotifications()
    try validName(name)
    let parentNode = try node(parent)
    guard (try client.attributes(parentNode.server)).isDirectory else {
      throw FsFailure(.notDirectory)
    }
    let path = NodePath(parent: parent, name: name)
    if let cached = idsByPath[path], let local = nodes[cached] {
      let attributes = try client.attributes(local.server)
      return MutationSubject(
        id: cached, serverParent: parentNode.server,
        attributes: attributes, representable: supportedNodeType(attributes) != nil)
    }
    let found = try client.lookup(parent: parentNode.server, name: name)
    // Every lookup consumes a reference even when the mutation itself needs
    // no child fid or handle. Drop it before the mutation; the parent/name
    // operation below is exact and does not depend on this reference staying
    // pinned.
    try forgetOrBreak(node: found.node, lookups: 1)
    return MutationSubject(
      id: idsByServerNode[found.node], serverParent: parentNode.server,
      attributes: found.attributes, representable: supportedNodeType(found.attributes) != nil)
  }

  public func remove(parent: UInt64, name: [UInt8]) throws {
    do {
      let subject = try mutationSubject(parent: parent, name: name)
      try client.remove(
        parent: subject.serverParent, name: name, directory: subject.attributes.isDirectory)
      let path = NodePath(parent: parent, name: name)
      if let id = subject.id {
        nodes[id]?.paths.removeAll { $0 == path }
        idsByPath.removeValue(forKey: path)
      }
      invalidateDirectories([parent])
      markMutation()
    } catch { throw failure(error) }
  }

  public func rename(
    parent: UInt64, name: [UInt8], to destination: UInt64, newName: [UInt8], mode: FsRenameMode
  ) throws {
    do {
      let subject = try mutationSubject(parent: parent, name: name)
      let found = subject.id
      try validName(newName)
      let sourceDirectory = try node(parent)
      let destinationDirectory = try node(destination)
      guard (try client.attributes(sourceDirectory.server)).isDirectory,
        (try client.attributes(destinationDirectory.server)).isDirectory
      else { throw FsFailure(.notDirectory) }
      let flags: UInt32
      switch mode {
      case .replace: flags = 0
      case .noReplace: flags = FuseWire.renameNoReplace
      case .exchange: flags = FuseWire.renameExchange
      }
      let oldPath = NodePath(parent: parent, name: name)
      let newPath = NodePath(parent: destination, name: newName)
      var displacedBefore = idsByPath[newPath]
      var destinationAttributes: FuseAttributes?
      if let cached = displacedBefore, let local = nodes[cached] {
        destinationAttributes = try client.attributes(local.server)
      } else {
        // POSIX rename is a successful no-op when both names are hard links
        // to one object. Discover the destination server node before mutation;
        // otherwise the table update below would mistake the no-op for a move
        // and forget the source link. This lookup is transient, not a hidden
        // volume-local capability: its reference is dropped immediately even
        // when the destination is a different object, so repeated replacement
        // of previously unseen destinations cannot leak server memory.
        do {
          let destinationEntry = try client.lookup(parent: destinationDirectory.server, name: newName)
          try forgetOrBreak(node: destinationEntry.node, lookups: 1)
          displacedBefore = idsByServerNode[destinationEntry.node]
          destinationAttributes = destinationEntry.attributes
        } catch let error as FuseClientError {
          guard error == .remote(2) else { throw error }
        }
      }

      // Renaming one exact link onto itself is already in its only final
      // state. No-replace is the exception: the occupied destination is its
      // failure evidence. This is decided before the host operation because
      // even a backing filesystem without exchange can perform a no-op.
      if parent == destination, name == newName {
        guard mode != .noReplace else { throw FsFailure(.exists) }
        return
      }

      // ST-083's type rules are volume semantics, not optional host policy:
      // a directory moves only to an absent destination, replace never
      // displaces a directory, and exchange names two existing non-directory
      // file/link objects. FUSE/POSIX alone would permit cases A.5 forbids.
      // No-replace never reaches a displacement question, so neither type
      // rule applies to it; its occupied-name answer belongs to the atomic
      // host operation itself.
      let sourceIsDirectory = subject.attributes.isDirectory
      let destinationExists = destinationAttributes != nil
      let destinationIsDirectory = destinationAttributes?.isDirectory == true
      let destinationRepresentable = destinationAttributes.flatMap { supportedNodeType($0) } != nil
      if mode != .noReplace {
        if sourceIsDirectory && destinationExists { throw FsFailure(.unsupported) }
        if destinationExists && destinationIsDirectory { throw FsFailure(.unsupported) }
      }
      if mode == .exchange {
        guard destinationExists else { throw FsFailure(.notFound) }
        // Exchange swaps object identities and therefore has meaning only
        // for two representable non-directory file/link objects. Plain
        // replace and no-replace are exact namespace operations: like the
        // host-folder server, they may move or displace a host-only FIFO,
        // socket or device name without ever publishing it as an A.5 file.
        guard subject.representable, !sourceIsDirectory,
          destinationRepresentable, !destinationIsDirectory
        else { throw FsFailure(.unsupported) }
      }

      try client.rename(
        parent: sourceDirectory.server, name: name, to: destinationDirectory.server,
        newName: newName, flags: flags)
      let displaced = displacedBefore
      if let displaced, let found, displaced == found {
        invalidateDirectories([parent, destination])
        markMutation()
        return
      }
      if mode == .exchange, let displaced, displaced != found {
        // Exchange atomically swaps the two links. The displaced object does
        // not vanish; its destination path becomes the source path.
        if var item = nodes[displaced] {
          item.paths.removeAll { $0 == newPath }
          item.paths.append(oldPath)
          nodes[displaced] = item
        }
        idsByPath[oldPath] = displaced
      } else if mode == .replace, let displaced, displaced != found {
        // Plain replacement unlinks the overwritten name. Other hard links
        // to the same object remain valid.
        nodes[displaced]?.paths.removeAll { $0 == newPath }
        idsByPath.removeValue(forKey: newPath)
      } else {
        idsByPath.removeValue(forKey: newPath)
      }
      if let found, var item = nodes[found] {
        item.paths.removeAll { $0 == oldPath }
        item.paths.append(newPath)
        nodes[found] = item
        if !(mode == .exchange && displaced != nil && displaced != found) { idsByPath.removeValue(forKey: oldPath) }
        idsByPath[newPath] = found
      }
      invalidateDirectories([parent, destination])
      markMutation()
    } catch FuseClientError.remote(22) {
      // Names, flags and type shape were validated before the wire. As with
      // the host-folder server, EINVAL at this point is the backing
      // filesystem or FUSE server refusing the atomic rename mode itself;
      // reporting caller damage would misstate a correct request.
      throw FsFailure(.unsupported)
    } catch { throw failure(error) }
  }

  public func sync() throws {
    do {
      _ = try node(root)
      try client.synchronizeFilesystem()
    } catch FuseClientError.remote(38), FuseClientError.remote(95) {
      throw FsFailure(.unsupported)
    } catch { throw failure(error) }
  }

  public func statistics() throws -> FsVolumeStatistics {
    do {
      let local = try node(root)
      let statistics = try client.statistics(local.server)
      guard let answer = FsVolumeStatistics(
        blockBytes: UInt64(statistics.blockSize), totalBlocks: statistics.blocks,
        freeBlocks: statistics.free, availableBlocks: statistics.available,
        totalNodes: statistics.files, freeNodes: statistics.freeFiles,
        flags: 0, maxNameBytes: min(255, UInt64(statistics.nameLimit)))
      else { throw FsFailure(.io) }
      return answer
    } catch { throw failure(error) }
  }

  public func link(_ source: UInt64, into parent: UInt64, name: [UInt8]) throws {
    do {
      try validName(name)
      try consumeNotifications()
      let linked = try node(source)
      let target = try node(parent)
      // A.5 hard links name regular files only. Enforcing that before the
      // wire is necessary because POSIX linkat can otherwise hard-link a
      // symlink object itself on a host server, which would publish a shape
      // Tarwin's namespace explicitly forbids.
      guard (try client.attributes(linked.server)).isRegular else { throw FsFailure(.invalid) }
      guard (try client.attributes(target.server)).isDirectory else { throw FsFailure(.notDirectory) }
      let made = try client.hardLink(linked.server, into: target.server, name: name)
      _ = try register(serverNode: made.node, attributes: made.attributes, parent: parent, name: name)
      invalidateDirectories([parent])
      markMutation()
    } catch { throw failure(error) }
  }

  public func symbolicLink(parent: UInt64, name: [UInt8], target: [UInt8]) throws -> UInt64 {
    do {
      try validName(name)
      guard !target.isEmpty, target.count <= 4096, !target.contains(0) else { throw FsFailure(.invalid) }
      try consumeNotifications()
      let directory = try node(parent)
      guard (try client.attributes(directory.server)).isDirectory else { throw FsFailure(.notDirectory) }
      let made = try client.makeLink(parent: directory.server, name: name, target: target)
      let id = try register(serverNode: made.node, attributes: made.attributes, parent: parent, name: name)
      invalidateDirectories([parent])
      markMutation()
      return id
    } catch { throw failure(error) }
  }

  public func readLink(_ id: UInt64) throws -> [UInt8] {
    do {
      let local = try node(id)
      guard (try client.attributes(local.server)).isSymlink else { throw FsFailure(.invalid) }
      return try client.readLink(local.server)
    } catch { throw failure(error) }
  }

  public func getXattr(_ id: UInt64, name: [UInt8]) throws -> [UInt8] {
    do { return try client.getXattr(node: try node(id).server, name: name) }
    catch { throw failure(error) }
  }

  public func setXattr(_ id: UInt64, name: [UInt8], value: [UInt8]) throws {
    do {
      try client.setXattr(node: try node(id).server, name: name, value: value)
      markMutation()
    } catch { throw failure(error) }
  }

  public func listXattr(_ id: UInt64) throws -> [[UInt8]] {
    do {
      let names = try client.listXattr(node: try node(id).server)
      // A.5's list wire answer is stable sorted byte concatenation. FUSE
      // leaves order to the server, so the volume boundary sorts the exact
      // byte names itself rather than letting host implementation order
      // become Tarwin semantics. Duplicate keys cannot name distinct xattrs
      // in one object and are therefore server damage, not a list to publish.
      let sorted = names.sorted { $0.lexicographicallyPrecedes($1) }
      if sorted.count > 1 {
        for index in 1..<sorted.count where sorted[index] == sorted[index - 1] {
          fail()
          throw FsFailure(.io)
        }
      }
      return sorted
    }
    catch { throw failure(error) }
  }

  public func removeXattr(_ id: UInt64, name: [UInt8]) throws {
    do {
      try client.removeXattr(node: try node(id).server, name: name)
      markMutation()
    } catch { throw failure(error) }
  }

  /// FUSE FALLOCATE maps A.5's three exact allocation operations onto Linux
  /// fallocate modes. KEEP_SIZE is always set because neither preallocation,
  /// hole punching nor zeroing may alter the logical file length. A host
  /// filesystem or server without the operation answers unsupported; the
  /// default byte-copy fallback is deliberately not used because punching a
  /// hole or preallocating backing cannot be emulated with equivalent
  /// persistence semantics.
  public func allocate(_ id: UInt64, at offset: UInt64, length: UInt64, options: UInt32) throws {
    do {
      guard length != 0, length <= UInt64.max - offset,
        options & ~3 == 0, options & 3 != 3
      else { throw FsFailure(.invalid) }
      let opened = try openedFile(id, write: true)
      defer { releaseOrBreak(node: opened.node.server, handle: opened.handle) }
      var mode = FuseWire.fallocateKeepSize
      if options & 1 != 0 { mode |= FuseWire.fallocatePunchHole }
      if options & 2 != 0 { mode |= FuseWire.fallocateZeroRange }
      try client.allocate(
        node: opened.node.server, handle: opened.handle, mode: mode, offset: offset, length: length)
      markMutation()
    } catch { throw failure(error) }
  }

  /// Install one direct-access mapping of a regular file. The window owner
  /// supplies the CPU translation and allocator; this volume supplies exactly
  /// the server node and an open handle whose access mode matches the mapping.
  /// A successful setup transfers that handle to the window for exactly the
  /// server mapping's lifetime, as VM-020 requires; a failed setup releases it
  /// through the ordinary short-lived-handle edge. Rights remain a kernel
  /// File-capability decision above this
  /// volume: passing `.readWrite` here is proof that the caller authorized a
  /// writable memory object, never a filesystem permission check in itself.
  /// The range is preflighted against the file's current size so a scalar
  /// access cannot be published beyond EOF by construction. Later truncation,
  /// write synchronization, unmapping and CPU-cache policy remain the memory
  /// composition's ownership, exactly as with TRFS file memory.
  public func setupDaxMapping(
    _ id: UInt64, window: VirtioFSDaxWindow,
    fileOffset: UInt64, length: UInt64, access: VirtioFSDaxAccess
  ) throws -> VirtioFSDaxMappingHandle {
    do {
      let local = try node(id)
      let attributes = try client.attributes(local.server)
      guard attributes.isRegular, length != 0, fileOffset <= attributes.size,
        length <= attributes.size - fileOffset
      else { throw FsFailure(.invalid) }
      let flags: UInt32 = access == .readWrite ? FuseWire.openReadWrite : 0
      let handle = try client.open(local.server, flags: flags)
      do {
        return try window.setup(
          client: client, node: local.server, handle: handle,
          fileOffset: fileOffset, length: length, access: access)
      } catch {
        // Setup failure did not transfer the authorizing handle to the window,
        // so this operation still owns its normal short-lived release edge.
        releaseOrBreak(node: local.server, handle: handle)
        throw error
      }
    } catch let error as VirtioFSDaxError {
      if case .fuse(let fuseError) = error {
        switch fuseError {
        case .remote:
          // A negative errno is the server's truthful answer to this mapping
          // operation, not evidence that session ownership was lost.
          break
        case .transport, .malformed, .versionMismatch, .invalid:
          fail()
        }
      }
      throw error
    } catch { throw failure(error) }
  }

  /// Remove one exact direct-access mapping. Removal deliberately does not
  /// resolve the volume-local node again: a memory mapping may outlive every
  /// name of its file, and the window owner recorded the server identity,
  /// authorizing handle and range when the capability was created. The handle
  /// is released only after REMOVEMAPPING succeeds; while removal remains
  /// uncertain it stays retained for the exact retry.
  public func removeDaxMapping(
    _ mapping: VirtioFSDaxMappingHandle, window: VirtioFSDaxWindow
  ) throws {
    do {
      guard !broken else { throw FsFailure(.io) }
      try window.remove(mapping, client: client)
    } catch let error as VirtioFSDaxError {
      if case .fuse(let fuseError) = error {
        switch fuseError {
        case .remote:
          // A negative errno is the server's truthful answer to this mapping
          // operation, not evidence that session ownership was lost.
          break
        case .transport, .malformed, .versionMismatch, .invalid:
          fail()
        }
      }
      throw error
    } catch { throw failure(error) }
  }

  /// A FUSE server has COPY_FILE_RANGE but not the cross-file atomic clone
  /// contract A.5 requires for the destination's contents to become the
  /// source's atomically. Until virtio-fs negotiation exposes a server-
  /// atomic clone primitive this volume answers unsupported, and the caller
  /// copies through the volume protocol exactly as decision ST-085 requires.
  public func clone(into destination: UInt64, from source: UInt64) throws {
    _ = try node(destination)
    _ = try node(source)
    throw FsFailure(.unsupported)
  }
}
