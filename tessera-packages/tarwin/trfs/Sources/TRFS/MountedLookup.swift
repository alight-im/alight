import TarwinFsWire
import TarwinIPC

/// A kernel-private staging range of one operation on a file-system server:
/// the share the server is granted for one request at a time, and the
/// kernel's own view of the same bytes. The VM keeps both valid until the
/// operation that holds the stage has ended.
@safe
public struct FsStage {
  public let id: UInt64, backing: UInt64, offset: UInt64
  public let bytes: UnsafeMutableRawBufferPointer
  // Invariant: walk and stage storage is pinned and exclusive; copied names stay within checked limits.
  @unsafe public init?(id: UInt64, backing: UInt64, offset: UInt64, bytes: UnsafeMutableRawBufferPointer) {
    guard id != 0, backing != 0, unsafe bytes.baseAddress != nil, bytes.count > 0,
      bytes.count <= Int(UInt32.max), UInt64(bytes.count - 1) <= UInt64.max - offset
    else { return nil }
    self.id = id
    self.backing = backing
    self.offset = offset
    unsafe self.bytes = bytes
  }
  /// The grant of the first `length` bytes for one request.
  func share(volume: UInt64, length: UInt32, writable: Bool) -> FsShare {
    FsShare(
      volume: volume, id: id, backing: backing, offset: offset, length: length,
      writable: writable)
  }
}

/// A node of a file-system server's volume as the kernel learned it: what a
/// `Node` object over the volume names. The numbers are the volume's own and
/// the kernel never takes them from a process.
public struct MountedNode: Equatable {
  public let volume: UInt64, epoch: UInt64, node: UInt64
  public let type: FsNodeType
  public let size: UInt64
  public init(volume: UInt64, epoch: UInt64, node: UInt64, type: FsNodeType, size: UInt64) {
    self.volume = volume
    self.epoch = epoch
    self.node = node
    self.type = type
    self.size = size
  }
}

public enum MountedLookupResult: Equatable {
  case found(MountedNode)
  case notFound, notDirectory, invalid, escape, loop
  /// The server answered with something the protocol does not allow.
  case damaged
  /// The server refused a request with this status.
  case failed(FsStatus)
  /// The server went away before the walk ended.
  case unmounted
}

/// Name resolution under a `Node` of a file-system server's volume (Tarwin
/// sections 20.4 and 20.5). The rule is `ScopedWalk`, the one TRFS volumes
/// use: the kernel walks the path itself, one component at a time, and the
/// server is asked only for one name in one directory (`lookup`), what a
/// node is (`getAttributes`) and where a link points (`readLink`). The
/// server never sees the path, so it cannot resolve a name outside the
/// `Node`, and what it answers is checked before it is used.
///
/// The mount worker owns the operation: `publish` sends the request the
/// walk waits for, `accept` takes that request's receipt, until `result` is
/// set. Both stages are exclusive to this operation.
public struct MountedLookup {
  private enum Phase: Equatable {
    case idle
    case lookup
    case attributes(UInt64)
    case link(UInt64)
  }
  /// The bytes a lookup's answer has: one node number.
  static var lookupBytes: UInt32 { 8 }
  /// The longest link target the walk accepts.
  static var linkBytes: UInt32 { 4096 }
  /// The least a stage for names may hold, and the least the answers need.
  public static var inputBytes: Int { FsEntry.maximumNameBytes }
  public static var outputBytes: Int { Int(linkBytes) }

  public let volume: UInt64, epoch: UInt64
  private var walk: ScopedWalk
  private let followLinks: Bool
  private let input: FsStage, output: FsStage
  private var phase = Phase.idle
  private var known: MountedNode?
  public private(set) var request: UInt64 = 0
  public private(set) var result: MountedLookupResult?
  /// Requests this walk has sent.
  public private(set) var requests = 0

  /// `root` is the node the `Node` handle names; the caller has checked the
  /// handle's rights. `relative` is read during this call only.
  // Invariant: walk and stage storage is pinned and exclusive; copied names stay within checked limits.
  public init?(
    volume: UInt64, epoch: UInt64, root: UInt64, relative: UnsafeRawBufferPointer,
    followLinks: Bool, storage: TrfsWalkStorage, input: FsStage, output: FsStage
  ) {
    guard volume != 0, epoch != 0, root != 0, unsafe input.bytes.count >= Self.inputBytes,
      unsafe output.bytes.count >= Self.outputBytes, input.id != output.id
    else { return nil }
    self.volume = volume
    self.epoch = epoch
    self.input = input
    self.output = output
    walk = unsafe ScopedWalk(root: root, relative: relative, followLinks: followLinks, storage: storage)
    self.followLinks = followLinks
  }

  /// Send the request the walk waits for. On ring backpressure call again.
  /// `.rejected` means nothing was sent: the walk has ended (`result` is
  /// set), a request is outstanding, the session is another mount's or has
  /// no pending slot free. A ring that failed ends the walk as unmounted.
  ///
  /// `grant` gives the server access to one share of the request before
  /// the request is published; when it refuses, nothing is sent. A caller
  /// that granted and did not get `.ring(.transferred)` withdraws both
  /// stages.
  // Invariant: walk and stage storage is pinned and exclusive; copied names stay within checked limits.
  public mutating func publish(
    to session: inout FsRingSession, grant: (FsShare) -> Bool = { _ in true },
    events: (FsEvent) -> Void = { _ in }
  ) -> FsPublish {
    guard result == nil, request == 0, session.volume == volume, session.epoch == epoch else {
      return .rejected
    }
    if phase == .idle {
      switch walk.next() {
      case .lookup: phase = .lookup
      case .done(let end):
        guard case .found(let id) = end else {
          finish(end)
          return .rejected
        }
        if let known, known.node == id {
          result = .found(known)
          return .rejected
        }
        // The walk ended on a node whose attributes were not the last ones
        // read: the root itself, or a directory a link climbed back to.
        phase = .attributes(id)
      }
    }
    let op: FsOp
    let node: UInt64
    var named: UInt32 = 0
    let produced: UInt32
    switch phase {
    case .idle: return .rejected
    case .lookup:
      guard case .lookup(let parent) = walk.next() else { return .rejected }
      // Invariant: walk and stage storage is pinned and exclusive; copied names stay within checked limits.
      let name = unsafe walk.name
      // Invariant: walk and stage storage is pinned and exclusive; copied names stay within checked limits.
      for index in 0..<name.count { unsafe input.bytes[index] = name[index] }
      op = .lookup
      node = parent
      named = UInt32(name.count)
      produced = Self.lookupBytes
    case .attributes(let id):
      op = .getAttributes
      node = id
      produced = UInt32(FsEntry.maximumNameBytes + 24)
    case .link(let id):
      op = .readLink
      node = id
      produced = Self.linkBytes
    }
    let source = named == 0 ? nil : input.share(volume: volume, length: named, writable: false)
    let destination = output.share(volume: volume, length: produced, writable: true)
    if let source, !grant(source) { return .rejected }
    guard grant(destination) else { return .rejected }
    let outcome = session.submit(
      op, node: VolumeNode(volume: volume, node: node), other: VolumeNode(volume: 0, node: 0),
      offset: 0, input: source?.id ?? 0, inputBytes: named, output: destination.id,
      outputBytes: produced,
      resolveShare: { id in
        if id == destination.id { return destination }
        if id == source?.id { return source }
        return nil
      }, events: events)
    switch outcome {
    case .ring(.transferred):
      request = session.lastPublished
      requests += 1
    case .ring(.wait), .rejected: break
    case .ring: result = .unmounted
    }
    return outcome
  }

  /// The receipt of the request last published, which the session issues
  /// only after the server's access to the stages was revoked. Returns false
  /// for a receipt that is not this operation's.
  // Invariant: walk and stage storage is pinned and exclusive; copied names stay within checked limits.
  public mutating func accept(_ done: FsReceipt) -> Bool {
    guard result == nil, request != 0, done.volume == volume, done.epoch == epoch,
      done.request == request
    else { return false }
    request = 0
    guard let status = done.status else {
      result = .unmounted
      return true
    }
    let count = Int(done.count)
    switch phase {
    case .idle: result = .damaged
    case .lookup:
      switch status {
      case .ok:
        var id: UInt64 = 0
        if count == Int(Self.lookupBytes) {
          for index in 0..<8 { unsafe id |= UInt64(output.bytes[index]) << (UInt64(index) * 8) }
        }
        if id == 0 { result = .damaged } else { phase = .attributes(id) }
      case .notFound:
        walk.answer(.missing)
        phase = .idle
      case .notDirectory: result = .notDirectory
      default: result = .failed(status)
      }
    case .attributes(let id):
      guard status == .ok else {
        result = status == .notFound ? .notFound : .failed(status)
        return true
      }
      guard count >= 24, unsafe count <= output.bytes.count,
        let entry = unsafe FsEntry(
          bytes: UnsafeBufferPointer(
            start: output.bytes.baseAddress?.assumingMemoryBound(to: UInt8.self), count: count)),
        entry.id == id
      else {
        result = .damaged
        return true
      }
      let node = MountedNode(
        volume: volume, epoch: epoch, node: id, type: entry.type, size: entry.size)
      known = node
      if case .done = walk.next() {
        // The attributes of the node the walk ended on.
        result = .found(node)
        return true
      }
      switch entry.type {
      case .file:
        walk.answer(.file(id))
        phase = .idle
      case .directory:
        walk.answer(.directory(id))
        phase = .idle
      case .symlink:
        if followLinks {
          phase = .link(id)
        } else {
          walk.answer(.symlink(id, 0))
          phase = .idle
        }
      }
    case .link(let id):
      guard status == .ok else {
        result = .failed(status)
        return true
      }
      let target = unsafe walk.target
      guard count > 0, count <= target.count, unsafe count <= output.bytes.count else {
        result = .damaged
        return true
      }
      for index in 0..<count { unsafe target[index] = output.bytes[index] }
      walk.answer(.symlink(id, count))
      phase = .idle
    }
    if result == nil, phase == .idle, case .done(let end) = walk.next() {
      if case .found(let id) = end {
        if let known, known.node == id { result = .found(known) }
      } else {
        finish(end)
      }
    }
    return true
  }

  private mutating func finish(_ end: Walk) {
    switch end {
    case .found: break
    case .notFound: result = .notFound
    case .notDirectory: result = .notDirectory
    case .invalid: result = .invalid
    case .escape: result = .escape
    case .loop: result = .loop
    case .damaged: result = .damaged
    }
  }
}
