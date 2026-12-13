import TarwinFsWire
import TarwinIPC

/// What a mounted server volume needs from the kernel around its ring pair
/// (Tarwin section 20.5, Appendix A.5): the server's access to the two
/// stages, one request at a time, and the two events of the pair. It is a
/// handle to kernel state, copied freely. Grants, revocations, observations
/// and server-originated watch delivery are serialized by the mount's lock;
/// `wait` only sleeps for the server's signal and may be used on a copy
/// outside that lock by a composition's watch pump, which then services the
/// completed subscription with `ServerVolume.pollServerWatch` under the lock.
public protocol FsServerLink {
  /// Give the server access to exactly `share` until `revoke`. False when
  /// the server's address space is gone.
  func grant(_ share: FsShare) -> Bool
  /// End the server's access to the stages with these share numbers (0 for
  /// none) and wait until no translation of them remains. False while that
  /// cannot be completed.
  func revoke(input: UInt64, output: UInt64) -> Bool
  /// Signal the server that the request ring has a record, or that the
  /// reply ring has room.
  func notify()
  /// Sleep until the server signalled the pair. False when the server has
  /// gone: its process ended or the volume was taken from it. The wakeup is
  /// a fact about the pair, not a consumable token: an ordinary operation's
  /// waiter and a server-watch pump's waiter may both observe one signal.
  func wait() -> Bool
  /// The file events of section 27.3; empty without an observer.
  func observe(_ event: FsEvent)
  /// One server-originated watch event (decision ST-078), reported while the
  /// mount's lock is held: the watches of `object` learn that `node` changed
  /// in the `mask` ways, with the rename pairing cookie and the name bytes of
  /// the wire record, which are borrowed for this call only. `overflow` means
  /// the server lost events: every watch of the volume rescans. Empty when
  /// the volume never subscribes.
  func watchEvent(
    mask: UInt16, object: UInt64, node: UInt64, cookie: UInt16,
    name: UnsafeBufferPointer<UInt8>
  )
  func watchOverflow()
}

extension FsServerLink {
  public func observe(_ event: FsEvent) {}
  public func watchEvent(
    mask: UInt16, object: UInt64, node: UInt64, cookie: UInt16,
    name: UnsafeBufferPointer<UInt8>
  ) {}
  public func watchOverflow() {}
}

public enum ServerVolumeError: Error, Equatable {
  /// The server refused the request.
  case status(FsStatus)
  /// The server answered with something the protocol does not allow.
  case damaged
  /// The server is gone; every later operation ends the same way.
  case unmounted
  /// The operation cannot be put to a server: a name or size out of range.
  case invalid
}

/// The outcome of servicing the server-originated watch subscription
/// without an ordinary operation.
public enum ServerWatchPoll: Equatable {
  /// No subscription is outstanding: none was wanted, the mount has no
  /// dedicated stage, the server ended the optional service, or its arming
  /// could not presently be published.
  case inactive
  /// A subscription is outstanding and no completion was present. The poll
  /// is deliberately nonblocking: a composition that waits for the server's
  /// signal does so on its copied link outside the mount lock, never inside
  /// it, where a long poll would starve ordinary file operations.
  case waiting
  /// One subscription completion was consumed. Its events were delivered
  /// before the return, and the subscription was re-armed unless the answer
  /// ended the optional service.
  case completed
  /// The server is gone or broke the protocol.
  case unmounted
}

/// One file-system server's volume as the kernel uses it (Tarwin section
/// 20.5): each operation is one or a few A.5 requests, published on the
/// volume's ring pair and waited for under the mount's lock. The server
/// sees volume-local node numbers, single names and the two stages while a
/// request is outstanding, and nothing else; what it answers is checked
/// before it is used. Names are resolved by the kernel (`MountedLookup`).
///
/// A server that breaks the protocol or goes away ends the volume: the
/// session is disconnected and every later operation is `.unmounted`.
public struct ServerVolume<Link: FsServerLink>: ~Copyable {
  public let volume: UInt64, epoch: UInt64
  /// The node the mount's root `Node` names.
  public let root: UInt64
  private var session: FsRingSession
  private let link: Link
  private let input: FsStage, output: FsStage
  private let walk: TrfsWalkStorage
  /// The dedicated stage of the server-originated watch subscription
  /// (decision ST-078). It stays granted to the server for one outstanding
  /// `watch` request at a time, so it must share no backing bytes with the
  /// two operation stages; a mount without one never subscribes.
  private let watchStage: FsStage?
  /// The outstanding `watch` request's id, 0 for none.
  private var watchRequest: UInt64 = 0
  /// Set once any kernel Watch of the volume asked for the subscription:
  /// re-armed whenever an operation passes until the server ends it.
  private var watchWanted = false
  /// Once the server has answered the subscription with anything but events
  /// it is never armed again: the change service is the server's to offer.
  private var watchEnded = false
  /// The rules a TRFS volume's handles follow, for this volume's.
  let rules: TrfsNamespace
  public private(set) var lost = false
  /// Requests sent over the volume's life.
  public private(set) var requests: UInt64 = 0
  /// The outside-change generation file-memory versions belong to. An
  /// overflow event means the server lost the exact object identity of at
  /// least one outside change; advancing this generation makes versions
  /// acquired before it ineligible for new mappings without scanning the
  /// memory table. Exact events do not advance it: the kernel invalidates
  /// the one file they name. The counter never decides access by itself;
  /// it is coherence evidence read while the mount's lock serializes both
  /// watch completion and mapping acquisition.
  public private(set) var memoryEpoch: UInt64 = 0

  /// The least the stages may hold: two names and their separator, and a
  /// link target.
  public static var inputBytes: Int { 2 * FsEntry.maximumNameBytes + 1 }
  public static var outputBytes: Int { MountedLookup.outputBytes }
  /// The most file bytes one request moves.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public var transferBytes: Int { unsafe min(min(input.bytes.count, output.bytes.count), 1 << 20) }

  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public init?(
    session: consuming FsRingSession, root: UInt64, link: Link, input: FsStage, output: FsStage,
    walk: TrfsWalkStorage, watch watchStage: FsStage? = nil
  ) {
    guard root != 0, input.id != output.id, unsafe input.bytes.count >= Self.inputBytes,
      unsafe output.bytes.count >= Self.outputBytes,
      let rules = TrfsNamespace(volume: session.volume, mount: session.epoch)
    else { return nil }
    if let watchStage {
      // The subscription's share is granted beside one request of either
      // operation stage at all times; overlapping backing would make the
      // channel refuse their requests for sharing memory with it.
      guard watchStage.id != input.id, watchStage.id != output.id,
        !Self.overlaps(watchStage, input), !Self.overlaps(watchStage, output)
      else { return nil }
    }
    self.rules = rules
    volume = session.volume
    epoch = session.epoch
    self.root = root
    self.session = session
    self.link = link
    self.input = input
    self.output = output
    self.walk = walk
    self.watchStage = watchStage
  }

  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  private static func overlaps(_ a: FsStage, _ b: FsStage) -> Bool {
    guard a.backing == b.backing else { return false }
    if a.offset <= b.offset { return unsafe b.offset - a.offset < UInt64(a.bytes.count) }
    return unsafe a.offset - b.offset < UInt64(b.bytes.count)
  }

  /// The server is gone or broke the protocol: take its access away. Call
  /// again until true before the stages are used for another server.
  @discardableResult public mutating func disconnect() -> Bool {
    lost = true
    let link = self.link
    return session.disconnectRetired(
      revoke: { link.revoke(input: $0.input, output: $0.output) }, fail: { _ in })
  }

  /// Arm the server-originated watch subscription (decision ST-078): one
  /// outstanding `watch` request naming the volume's root, its output share
  /// the dedicated stage. A mount arms it when its first kernel Watch is
  /// minted; once armed in intent the volume re-arms it whenever an
  /// operation passes, until the server ends the service or the volume is
  /// gone. False only when it could not be put to the server this time.
  @discardableResult public mutating func armServerWatch() -> Bool {
    watchWanted = true
    return serveWatchArming()
  }

  /// Publish the one outstanding `watch` request. Servers with nothing
  /// outside the kernel's mediation to report answer `unsupported` once and
  /// are never asked again.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  private mutating func serveWatchArming() -> Bool {
    guard !lost, !watchEnded, watchRequest == 0, let stage = watchStage,
      unsafe stage.bytes.count <= Int(UInt32.max)
    else { return false }
    let link = self.link
    let share = unsafe stage.share(volume: volume, length: UInt32(stage.bytes.count), writable: true)
    guard link.grant(share) else {
      disconnect()
      return false
    }
    var seen: FsEvent?
    let outcome = session.submit(
      .watch, node: VolumeNode(volume: volume, node: root), other: VolumeNode(volume: 0, node: 0),
      offset: 0, input: 0, inputBytes: 0, output: share.id, outputBytes: share.length,
      resolveShare: { $0 == share.id ? share : nil }, events: { seen = $0 })
    if let seen { link.observe(seen) }
    guard case .ring(.transferred(let wake)) = outcome else {
      // Nothing was published: the server holds no request that names it.
      _ = link.revoke(input: 0, output: share.id)
      if case .ring(.wait) = outcome { return false }
      disconnect()
      return false
    }
    watchRequest = session.lastPublished
    requests &+= 1
    if wake { link.notify() }
    return true
  }

  /// The events of one completed watch request, then its re-arming. False is
  /// protocol damage: a malformed stream is a broken server, never a shorter
  /// valid one. Any answer that is not events — an error status or an empty
  /// completion — ends the service without faulting the volume: the server
  /// has nothing outside the kernel's mediation to report. A re-arming that
  /// the ring cannot take now is tried again by the next operation.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  private mutating func serveWatchCompletion(_ receipt: FsReceipt) -> Bool {
    guard let stage = watchStage, receipt.status != nil else { return false }
    guard receipt.status == .ok, receipt.count != 0 else {
      watchEnded = true
      return true
    }
    let count = unsafe min(Int(receipt.count), stage.bytes.count)
    let link = self.link
    let walked = unsafe fsForEachWatchEvent(
      in: UnsafeBufferPointer(
        start: stage.bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), count: count)
    ) { event in
      if event.overflow {
        // The exact object is unknown, so no object-indexed memory
        // invalidation can prove what a new mapping may share. Crossing
        // this generation boundary is deliberately constant-time; old
        // versions remain valid for the mappings that already hold them.
        memoryEpoch &+= 1
        link.watchOverflow()
      } else {
        unsafe link.watchEvent(
          mask: event.mask, object: event.object, node: event.node, cookie: event.cookie,
          name: event.name)
      }
      return true
    }
    guard walked != nil else { return false }
    _ = serveWatchArming()
    return true
  }

  /// Serve one completion of the server-originated watch subscription if
  /// the reply ring already holds it. This is the composition's pump after
  /// the server signals the pair: it never calls `FsServerLink.wait`, so it
  /// cannot sleep inside the mount lock and cannot be mistaken for the
  /// answer of an ordinary operation. Ordinary operations are synchronous
  /// under the same lock, so when this poll can run their receipts have
  /// already been consumed; a completion naming anything but the outstanding
  /// subscription is protocol damage. A completion whose grants are still
  /// retiring is left in place and reported as waiting, exactly as an
  /// ordinary receipt retries it after a later signal.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  @discardableResult public mutating func pollServerWatch() -> ServerWatchPoll {
    guard !lost else { return .unmounted }
    if watchWanted, watchRequest == 0 { _ = serveWatchArming() }
    guard !lost else { return .unmounted }
    guard watchRequest != 0 else { return .inactive }

    let link = self.link
    var done: FsReceipt?
    var seen: FsEvent?
    let step = session.pollRetired(
      signalSpace: { link.notify() },
      revoke: { link.revoke(input: $0.input, output: $0.output) }, events: { seen = $0 },
      deliver: { done = $0 })
    if let seen { link.observe(seen) }
    switch step {
    case .completed:
      guard let done, done.request == watchRequest else {
        disconnect()
        return .unmounted
      }
      watchRequest = 0
      guard serveWatchCompletion(done) else {
        disconnect()
        return .unmounted
      }
      return .completed
    case .wait, .retiring:
      return .waiting
    case .disconnected, .invalidReply:
      disconnect()
      return .unmounted
    }
  }

  /// Wait for the receipt of the one request outstanding. Completions of
  /// the watch subscription are served on the way: they are the only other
  /// requests the volume ever has outstanding, and they never answer the
  /// operation the caller waits for.
  private mutating func receipt() -> FsReceipt? {
    let link = self.link
    while true {
      var done: FsReceipt?
      var seen: FsEvent?
      let step = session.pollRetired(
        signalSpace: { link.notify() },
        revoke: { link.revoke(input: $0.input, output: $0.output) }, events: { seen = $0 },
        deliver: { done = $0 })
      if let seen { link.observe(seen) }
      switch step {
      case .completed:
        if let done, done.request != 0, done.request == watchRequest {
          watchRequest = 0
          guard serveWatchCompletion(done) else {
            disconnect()
            return nil
          }
          continue
        }
        return done
      case .wait, .retiring:
        guard link.wait() else {
          disconnect()
          return nil
        }
      case .disconnected, .invalidReply:
        disconnect()
        return nil
      }
    }
  }

  /// One request and its reply. `sent` bytes of the input stage and room
  /// for `room` bytes in the output stage are the request's shares.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  private mutating func call(
    _ op: FsOp, node: UInt64, other: UInt64 = 0, offset: UInt64 = 0, sent: Int = 0, room: Int = 0
  ) -> Result<Int, ServerVolumeError> {
    guard !lost else { return .failure(.unmounted) }
    guard node != 0, unsafe sent <= input.bytes.count, unsafe room <= output.bytes.count else {
      return .failure(.invalid)
    }
    if watchWanted, watchRequest == 0 { _ = serveWatchArming() }
    let link = self.link
    let source = sent == 0 ? nil : input.share(volume: volume, length: UInt32(sent), writable: false)
    let destination =
      room == 0 ? nil : output.share(volume: volume, length: UInt32(room), writable: true)
    while true {
      if let source, !link.grant(source) {
        disconnect()
        return .failure(.unmounted)
      }
      if let destination, !link.grant(destination) {
        // The input grant was already made. Nothing has been published, so
        // the session cannot retire it later; withdraw it before ending the
        // volume rather than leaving the server with access to a stage that
        // no outstanding request owns.
        if let source { _ = link.revoke(input: source.id, output: 0) }
        disconnect()
        return .failure(.unmounted)
      }
      var seen: FsEvent?
      let outcome = session.submit(
        op, node: VolumeNode(volume: volume, node: node),
        other: VolumeNode(volume: other == 0 ? 0 : volume, node: other), offset: offset,
        input: source?.id ?? 0, inputBytes: UInt32(sent), output: destination?.id ?? 0,
        outputBytes: UInt32(room),
        resolveShare: { id in
          if id == source?.id { return source }
          if id == destination?.id { return destination }
          return nil
        }, events: { seen = $0 })
      if let seen { link.observe(seen) }
      if case .ring(.transferred(let wake)) = outcome {
        requests &+= 1
        if wake { link.notify() }
        break
      }
      // Nothing was sent: the server holds no request that names the stages.
      guard link.revoke(input: source?.id ?? 0, output: destination?.id ?? 0),
        case .ring(.wait) = outcome, link.wait()
      else {
        disconnect()
        return .failure(.unmounted)
      }
    }
    guard let done = receipt() else { return .failure(.unmounted) }
    guard let status = done.status else { return .failure(.unmounted) }
    guard status == .ok else { return .failure(.status(status)) }
    return .success(Int(done.count))
  }

  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  private func word(_ at: Int = 0) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { unsafe value |= UInt64(output.bytes[at + index]) << (UInt64(index) * 8) }
    return value
  }

  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  private func stage(_ name: UnsafeRawBufferPointer, at: Int = 0) -> Bool {
    guard name.count >= 1, name.count <= FsEntry.maximumNameBytes else { return false }
    if name.count == 1, unsafe name[0] == 46 { return false }
    if name.count == 2, unsafe name[0] == 46, unsafe name[1] == 46 { return false }
    for index in 0..<name.count {
      // A name is one component: the server is never given a path.
      guard unsafe name[index] != 0, unsafe name[index] != UInt8(ascii: "/") else { return false }
    }
    for index in 0..<name.count { unsafe input.bytes[at + index] = name[index] }
    return true
  }

  /// Stage one extended-attribute name. Unlike a path component it is an
  /// opaque byte string to the namespace layer; zero is excluded because it
  /// is the set operation's name/value separator and the list operation's
  /// terminator.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  private func stageXattrName(_ name: UnsafeRawBufferPointer, at: Int = 0) -> Bool {
    guard name.count >= 1, unsafe at <= input.bytes.count, unsafe name.count <= input.bytes.count - at
    else { return false }
    for index in 0..<name.count where unsafe name[index] == 0 { return false }
    for index in 0..<name.count { unsafe input.bytes[at + index] = name[index] }
    return true
  }

  private mutating func damagedVolume() -> ServerVolumeError {
    _ = disconnect()
    return .damaged
  }

  /// One lookup result, ending the volume when the server broke the wire.
  private mutating func lookupOutcome(_ result: MountedLookupResult) -> MountedLookupResult {
    if result == .damaged { disconnect() }
    return result
  }

  // MARK: Names

  /// Resolve `relative` under the node `start` by the rule of section 20.4.
  /// The caller has checked the rights of the `Node` handle that names
  /// `start`. `relative` is read during this call only.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func lookup(
    from start: UInt64, relative: UnsafeRawBufferPointer, followLinks: Bool
  ) -> MountedLookupResult {
    guard !lost else { return .unmounted }
    if watchWanted, watchRequest == 0 { _ = serveWatchArming() }
    guard
      var walking = unsafe MountedLookup(
        volume: volume, epoch: epoch, root: start, relative: relative, followLinks: followLinks,
        storage: walk, input: input, output: output)
    else { return .invalid }
    let link = self.link
    while true {
      if let result = walking.result { return lookupOutcome(result) }
      var seen: FsEvent?
      let outcome = walking.publish(to: &session, grant: { link.grant($0) }, events: { seen = $0 })
      if let seen { link.observe(seen) }
      switch outcome {
      case .ring(.transferred(let wake)):
        requests &+= 1
        if wake { link.notify() }
        guard let done = receipt(), walking.accept(done) else {
          if !lost { disconnect() }
          return .unmounted
        }
      case .rejected:
        // The walk ended without a request, or a grant was refused.
        if let result = walking.result { return lookupOutcome(result) }
        _ = link.revoke(input: input.id, output: output.id)
        disconnect()
        return .unmounted
      case .ring(.wait):
        guard link.revoke(input: input.id, output: output.id), link.wait() else {
          disconnect()
          return .unmounted
        }
      case .ring:
        _ = link.revoke(input: input.id, output: output.id)
        disconnect()
        return .unmounted
      }
    }
  }

  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  private func entry(_ count: Int) -> FsEntry? {
    guard count >= 24, unsafe count <= output.bytes.count else { return nil }
    return unsafe FsEntry(
      bytes: UnsafeBufferPointer(
        start: output.bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), count: count))
  }

  /// What the node `node` is now.
  public mutating func attributes(of node: UInt64) -> Result<MountedNode, ServerVolumeError> {
    switch call(.getAttributes, node: node, room: FsEntry.maximumNameBytes + 24) {
    case .failure(let error): return .failure(error)
    case .success(let count):
      guard let entry = entry(count), entry.id == node else {
        return .failure(damagedVolume())
      }
      return .success(
        MountedNode(volume: volume, epoch: epoch, node: node, type: entry.type, size: entry.size))
    }
  }

  /// The entry at position `index` of a directory, nil past its end. The
  /// name is borrowed from the entry for the caller's use.
  public mutating func entry(of directory: UInt64, at index: UInt64)
    -> Result<FsEntry?, ServerVolumeError>
  {
    switch call(
      .readDirectory, node: directory, offset: index, room: FsEntry.maximumNameBytes + 24)
    {
    case .failure(let error): return .failure(error)
    case .success(0): return .success(nil)
    case .success(let count):
      guard let entry = entry(count), entry.id != 0, entry.nameCount >= 1 else {
        return .failure(damagedVolume())
      }
      return .success(entry)
    }
  }

  /// Make a file or a directory named `name` in `parent`; answers its node.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func create(in parent: UInt64, name: UnsafeRawBufferPointer, directory: Bool)
    -> Result<UInt64, ServerVolumeError>
  {
    // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
    guard unsafe stage(name) else { return .failure(.invalid) }
    switch call(.create, node: parent, offset: directory ? 2 : 1, sent: name.count, room: 8) {
    case .failure(let error): return .failure(error)
    case .success(let count):
      guard count == 8, word() != 0 else { return .failure(damagedVolume()) }
      return .success(word())
    }
  }

  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func remove(from parent: UInt64, name: UnsafeRawBufferPointer)
    -> ServerVolumeError?
  {
    guard unsafe stage(name) else { return .invalid }
    if case .failure(let error) = call(.remove, node: parent, sent: name.count) { return error }
    return nil
  }

  /// Move the name `name` of `parent` to `newName` of `destination` in the
  /// `mode` of Appendix A.5 (decision ST-083): the server enforces the mode
  /// atomically and answers unsupported for one its backing file system
  /// cannot perform. One exact link renamed onto itself is already in its
  /// final state, so replace and exchange succeed without a backing rename
  /// operation while no-replace answers exists.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func rename(
    from parent: UInt64, name: UnsafeRawBufferPointer, to destination: UInt64,
    newName: UnsafeRawBufferPointer, mode: TrfsRenameMode = .replace
  ) -> ServerVolumeError? {
    guard destination != 0, unsafe stage(name), unsafe stage(newName, at: name.count + 1) else {
      return .invalid
    }
    unsafe input.bytes[name.count] = 0
    let wireMode: FsRenameMode =
      mode == .exchange ? .exchange : mode == .noReplace ? .noReplace : .replace
    if case .failure(let error) = call(
      .rename, node: parent, other: destination, offset: wireMode.rawValue,
      sent: name.count + 1 + newName.count)
    {
      return error
    }
    return nil
  }

  /// Give the regular file `node` the additional name `name` in
  /// `destination` (decision ST-082). The server answers unsupported when
  /// its format has no hard links.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func link(
    _ node: UInt64, into destination: UInt64, name: UnsafeRawBufferPointer
  ) -> ServerVolumeError? {
    guard destination != 0, unsafe stage(name) else { return .invalid }
    if case .failure(let error) = call(
      .link, node: node, other: destination, sent: name.count)
    {
      return error
    }
    return nil
  }

  /// Create one relative symbolic link named `name` in `parent`, answering
  /// its volume-local node. The wire input is `name`, one zero separator and
  /// the exact target bytes. Creation does not resolve the target and gives
  /// it no authority. A server whose backing format has no links answers
  /// unsupported; malformed wire answers are volume damage, never a node.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func createSymlink(
    in parent: UInt64, name: UnsafeRawBufferPointer, target: UnsafeRawBufferPointer
  ) -> Result<UInt64, ServerVolumeError> {
    guard unsafe trfsValidLinkTargetBytes(target),
      unsafe name.count + 1 + target.count <= input.bytes.count,
      unsafe stage(name)
    else { return .failure(.invalid) }
    unsafe input.bytes[name.count] = 0
    for index in 0..<target.count { unsafe input.bytes[name.count + 1 + index] = target[index] }
    let sent = name.count + 1 + target.count
    defer { for index in 0..<sent { unsafe input.bytes[index] = 0 } }
    switch call(.symbolicLink, node: parent, sent: sent, room: 8) {
    case .failure(let error): return .failure(error)
    case .success(let count):
      guard count == 8, word() != 0 else { return .failure(damagedVolume()) }
      return .success(word())
    }
  }

  /// Copy the exact target bytes of the symlink `node` into `output`. The
  /// answer is never a prefix: too small a buffer is the server's `noSpace`,
  /// and a malformed or empty target answer ends the volume as damage.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func readLink(
    _ node: UInt64, into outputBytes: UnsafeMutableRawBufferPointer
  ) -> Result<Int, ServerVolumeError> {
    guard outputBytes.count > 0, unsafe outputBytes.count <= output.bytes.count
    else { return .failure(.invalid) }
    let room = min(outputBytes.count, 4096)
    switch call(.readLink, node: node, room: room) {
    case .failure(let error): return .failure(error)
    case .success(let count):
      guard count > 0, count <= room else { return .failure(damagedVolume()) }
      for index in 0..<count { unsafe outputBytes[index] = output.bytes[index] }
      return .success(count)
    }
  }

  // MARK: Data

  /// Read from `offset` of the file `node` into `bytes`; short only at the
  /// end of the file. Reading beyond end-of-file is ordinary, so positions
  /// rather than a file-length end are validated; the whole positional range
  /// is representable before the first request is formed, and a failure
  /// delivers nothing of the failing request.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func read(
    _ node: UInt64, at offset: UInt64, into bytes: UnsafeMutableRawBufferPointer
  ) -> Result<Int, ServerVolumeError> {
    guard unsafe bytes.isEmpty || UInt64(bytes.count - 1) <= UInt64.max - offset else {
      return .failure(.invalid)
    }
    var done = 0
    while done < bytes.count {
      let want = min(bytes.count - done, transferBytes)
      guard UInt64(done + want - 1) <= UInt64.max - offset else { return .failure(.invalid) }
      switch call(.read, node: node, offset: offset + UInt64(done), room: want) {
      // A failure is never end-of-file evidence, even when an earlier piece
      // reached the caller: the answer would otherwise fabricate a short read.
      case .failure(let error): return .failure(error)
      case .success(let count):
        for index in 0..<count { unsafe bytes[done + index] = output.bytes[index] }
        done += count
        if count < want { return .success(done) }
      }
    }
    return .success(done)
  }

  /// Write `bytes` at `offset` of the file `node`, `UInt64.max` for the
  /// server's append position; answers the bytes the server took. An
  /// append is one request, so that it lands in one piece. A positional
  /// range is validated whole before the first request, so a write that
  /// would cross the end of the representable u64 file-size space publishes
  /// no prefix.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func write(_ node: UInt64, at offset: UInt64, from bytes: UnsafeRawBufferPointer)
    -> Result<Int, ServerVolumeError>
  {
    guard unsafe bytes.isEmpty || offset == .max || UInt64(bytes.count) <= UInt64.max - offset else {
      return .failure(.invalid)
    }
    var done = 0
    repeat {
      let want = min(bytes.count - done, transferBytes)
      let at = offset == .max ? offset : offset + UInt64(done)
      guard offset == .max || UInt64(done + want) <= UInt64.max - offset else {
        return .failure(.invalid)
      }
      // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
      for index in 0..<want { unsafe input.bytes[index] = bytes[done + index] }
      let sent = call(.write, node: node, offset: at, sent: want)
      // The stage held the caller's bytes: nothing of them stays behind.
      // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
      for index in 0..<want { unsafe input.bytes[index] = 0 }
      switch sent {
      case .failure(let error): return done == 0 ? .failure(error) : .success(done)
      case .success(let count):
        done += count
        if count < want || offset == .max { return .success(done) }
      }
    } while done < bytes.count
    return .success(done)
  }

  /// Set the length of the file `node`.
  public mutating func resize(_ node: UInt64, to size: UInt64) -> ServerVolumeError? {
    if case .failure(let error) = call(.setAttributes, node: node, offset: size) { return error }
    return nil
  }

  // MARK: Extended attributes

  /// The exact value of the extended attribute `name` of `node`. The value
  /// is opaque and may hold zero bytes. `value` must offer at least one
  /// byte of output-share room even when the attribute's value is empty;
  /// the answer is the produced byte count. Too small a buffer is the
  /// server's `noSpace`, never a prefix. The staged name is scrubbed when
  /// the request ends, as every other caller-supplied input is.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func getXattr(
    of node: UInt64, name: UnsafeRawBufferPointer, into value: UnsafeMutableRawBufferPointer
  ) -> Result<Int, ServerVolumeError> {
    guard value.count > 0, unsafe value.count <= output.bytes.count, unsafe stageXattrName(name)
    else { return .failure(.invalid) }
    defer { for index in 0..<name.count { unsafe input.bytes[index] = 0 } }
    switch call(.getXattr, node: node, sent: name.count, room: value.count) {
    case .failure(let error): return .failure(error)
    case .success(let count):
      guard count <= value.count else { return .failure(damagedVolume()) }
      for index in 0..<count { unsafe value[index] = output.bytes[index] }
      return .success(count)
    }
  }

  /// Create or replace the extended attribute `name` of `node` with the
  /// opaque bytes `value`. The wire input is the name, one zero separator
  /// and the exact value; the staging bytes are scrubbed when the request
  /// ends because attribute values are not the server's to retain.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func setXattr(
    on node: UInt64, name: UnsafeRawBufferPointer, value: UnsafeRawBufferPointer
  ) -> ServerVolumeError? {
    guard unsafe name.count < input.bytes.count,
      unsafe value.count <= input.bytes.count - name.count - 1,
      unsafe stageXattrName(name)
    else { return .invalid }
    unsafe input.bytes[name.count] = 0
    for index in 0..<value.count { unsafe input.bytes[name.count + 1 + index] = value[index] }
    let sent = name.count + 1 + value.count
    defer { for index in 0..<sent { unsafe input.bytes[index] = 0 } }
    if case .failure(let error) = call(.setXattr, node: node, sent: sent) { return error }
    return nil
  }

  /// Remove the extended attribute `name` of `node`.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func removeXattr(
    from node: UInt64, name: UnsafeRawBufferPointer
  ) -> ServerVolumeError? {
    guard unsafe stageXattrName(name) else { return .invalid }
    let sent = name.count
    defer { for index in 0..<sent { unsafe input.bytes[index] = 0 } }
    if case .failure(let error) = call(.removeXattr, node: node, sent: sent) { return error }
    return nil
  }

  /// Every extended-attribute name of `node`, each terminated by zero in
  /// the exact order the server returned. An empty list produces zero
  /// bytes. The wire stream is validated before any of it reaches the
  /// caller: every name is nonempty, terminated and strictly ordered before
  /// the next, which also proves no name occurs twice.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func listXattrs(
    of node: UInt64, into names: UnsafeMutableRawBufferPointer
  ) -> Result<Int, ServerVolumeError> {
    guard names.count > 0, unsafe names.count <= output.bytes.count else { return .failure(.invalid) }
    switch call(.listXattr, node: node, room: names.count) {
    case .failure(let error): return .failure(error)
    case .success(let count):
      guard count <= names.count else { return .failure(damagedVolume()) }
      if count != 0 {
        var at = 0
        var previousStart = 0
        var previousLength = 0
        var havePrevious = false
        while at < count {
          let start = at
          while at < count, unsafe output.bytes[at] != 0 { at += 1 }
          guard at < count, at != start else { return .failure(damagedVolume()) }
          let length = at - start
          if havePrevious {
            var shared = 0
            while shared < previousLength, shared < length,
              unsafe output.bytes[previousStart + shared] == output.bytes[start + shared]
            {
              shared += 1
            }
            let ordered: Bool
            if shared == previousLength {
              // A shorter previous name that is this name's prefix sorts
              // first; equality is not strict order.
              ordered = shared != length
            } else if shared == length {
              ordered = false
            } else {
              ordered = unsafe output.bytes[previousStart + shared] < output.bytes[start + shared]
            }
            guard ordered else { return .failure(damagedVolume()) }
          }
          previousStart = start
          previousLength = length
          havePrevious = true
          at += 1
        }
        guard at == count else { return .failure(damagedVolume()) }
      }
      for index in 0..<count { unsafe names[index] = output.bytes[index] }
      return .success(count)
    }
  }

  /// Preallocate, punch a hole in or zero nonzero `length` bytes of the file
  /// `node` at `offset` (Appendix A.5, decision ST-084): the input share is the
  /// length and the options of LibTessera's `AllocateOptions`. A server
  /// whose backing file system cannot perform the option answers
  /// unsupported.
  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func allocate(
    _ node: UInt64, at offset: UInt64, length: UInt64, options: UInt32
  ) -> ServerVolumeError? {
    guard length != 0, length <= UInt64.max - offset,
      options & ~TrfsAllocateOptions.mask == 0,
      options & TrfsAllocateOptions.punchHole == 0
        || options & TrfsAllocateOptions.zeroRange == 0,
      unsafe input.bytes.count >= 12
    else { return .invalid }
    for index in 0..<8 { unsafe input.bytes[index] = UInt8(truncatingIfNeeded: length >> (index * 8)) }
    for index in 0..<4 {
      unsafe input.bytes[8 + index] = UInt8(truncatingIfNeeded: options >> (index * 8))
    }
    if case .failure(let error) = call(.allocate, node: node, offset: offset, sent: 12) {
      return error
    }
    return nil
  }

  /// Make the contents of the file `destination` the contents of the file
  /// `source` (Appendix A.5, decision ST-085): a copy the two files may
  /// share beneath the server. The server answers unsupported when its
  /// backing file system cannot clone, and the caller copies.
  public mutating func clone(into destination: UInt64, from source: UInt64) -> ServerVolumeError? {
    guard destination != 0, source != 0, destination != source else { return .invalid }
    if case .failure(let error) = call(.clone, node: destination, other: source) {
      return error
    }
    return nil
  }

  /// Have the server put what it holds of `node` on stable storage.
  public mutating func sync(_ node: UInt64) -> ServerVolumeError? {
    if case .failure(let error) = call(.sync, node: node) { return error }
    return nil
  }

  // Invariant: shares are distinct and pinned for one request; copies are bounded and revocation is terminal.
  public mutating func statistics() -> Result<FsVolumeStatistics, ServerVolumeError> {
    switch call(.statFileSystem, node: root, room: 64) {
    case .failure(let error): return .failure(error)
    case .success(let count):
      guard count == 64,
        let found = unsafe FsVolumeStatistics(
          bytes: UnsafeBufferPointer(
            start: output.bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), count: 64))
      else { return .failure(damagedVolume()) }
      return .success(found)
    }
  }
}
