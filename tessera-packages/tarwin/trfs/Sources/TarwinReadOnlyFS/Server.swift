import TarwinFsWire
import TarwinIPC

/// Resolves only the named request's exact, volume-local share. Stores are
/// all-or-nothing. No mapped view survives the return of either method.
public protocol ReadOnlyShares: ~Copyable {
  mutating func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]?
  mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool
}

public enum ReadOnlyStep: Equatable { case waitRequest, waitReply, replied, stopped }

public struct ReadOnlyServer<V: ReadOnlyVolume>: ~Copyable {
  private let volume: V, epoch: UInt64
  private var requests: RingEndpoint, replies: RingEndpoint, pending: FsReply?, last: UInt64 = 0,
    stopped = false
  public init?(
    volume: V, epoch: UInt64, requests: consuming RingEndpoint,
    replies: consuming RingEndpoint
  ) {
    guard epoch != 0 else { return nil }
    self.volume = volume
    self.epoch = epoch
    self.requests = requests
    self.replies = replies
  }
  /// One reply may be retained under backpressure. Flush it before consuming
  /// another request; in particular, never repeat a share write on retry.
  public mutating func step<S: ReadOnlyShares & ~Copyable>(
    shares: inout S, signalSpace: () -> Void, signalReply: () -> Void
  ) -> ReadOnlyStep {
    guard !stopped else { return .stopped }
    if pending == nil {
      var wire = RingRecord()
      switch requests.pop(into: &wire) {
      case .wait: return .waitRequest
      case .transferred(let wake): if wake { signalSpace() }
      default:
        stopped = true
        return .stopped
      }
      guard let r = FsRecord(record: wire), r.id > last else {
        stopped = true
        return .stopped
      }
      last = r.id
      let (status, n) = serve(r, shares: &shares)
      pending = FsReply(epoch: epoch, id: r.id, status: status, produced: n)!
    }
    switch replies.push(pending!.record()) {
    case .wait: return .waitReply
    case .transferred(let wake):
      pending = nil
      if wake { signalReply() }
      return .replied
    default:
      stopped = true
      return .stopped
    }
  }
  private func serve<S: ReadOnlyShares & ~Copyable>(_ r: FsRecord, shares: inout S) -> (
    FsStatus, UInt32
  ) {
    do {
      let bytes: [UInt8]
      let node = try volume.node(r.node)
      switch r.op {
      case .lookup:
        guard r.offset == 0, r.inputBytes > 0, r.inputBytes <= min(255, V.maxNameBytes),
          r.outputBytes >= 8
        else {
          return (.invalid, 0)
        }
        guard let name = shares.load(request: r.id, share: r.input, length: r.inputBytes),
          name.count == Int(r.inputBytes)
        else { return (.denied, 0) }
        let id = try volume.lookup(parent: node.id, name: name)
        bytes = (0..<8).map { UInt8(truncatingIfNeeded: id >> ($0 * 8)) }
      case .read:
        guard r.input == 0, r.outputBytes <= 1 << 20 else { return (.invalid, 0) }
        bytes = try volume.bytes(node: node.id, offset: r.offset, count: Int(r.outputBytes))
      case .readDirectory, .getAttributes:
        guard r.input == 0, r.outputBytes > 0 else { return (.invalid, 0) }
        let entry: V.Node
        if r.op == .readDirectory {
          guard let n = try volume.entry(parent: node.id, index: r.offset) else { return (.ok, 0) }
          entry = n
        } else {
          guard r.offset == 0 else { return (.invalid, 0) }
          entry = node
        }
        guard let size = UInt64(exactly: entry.size),
          let record = FsEntry(
            id: entry.id, size: size,
            type: entry.directory ? .directory : entry.symlink ? .symlink : .file,
            name: Array(entry.name.utf8))
        else { return (.invalid, 0) }
        bytes = record.bytes()
      case .statFileSystem:
        guard r.input == 0, r.offset == 0, r.outputBytes >= 64,
          let statistics = FsVolumeStatistics(
            blockBytes: volume.geometry.blockBytes, totalBlocks: volume.geometry.totalBlocks,
            freeBlocks: volume.geometry.freeBlocks, availableBlocks: 0,
            totalNodes: volume.geometry.totalNodes,
            freeNodes: 0, flags: FsVolumeStatistics.readOnly,
            maxNameBytes: UInt64(V.maxNameBytes))
        else { return (.invalid, 0) }
        bytes = statistics.bytes()
      case .readLink:
        guard r.input == 0, r.offset == 0 else { return (.invalid, 0) }
        guard let target = try volume.linkTarget(node: node.id) else { return (.notFound, 0) }
        bytes = target
      case .flush, .sync:
        guard r.input == 0, r.output == 0, r.offset == 0 else { return (.invalid, 0) }
        return (.ok, 0)
      case .write, .setAttributes, .create, .remove, .rename, .link, .symbolicLink, .setXattr,
        .removeXattr:
        return (.readOnly, 0)
      default: return (.unsupported, 0)
      }
      guard bytes.count <= r.outputBytes else { return (.noSpace, 0) }
      if !bytes.isEmpty
        && !shares.store(request: r.id, share: r.output, capacity: r.outputBytes, bytes: bytes)
      {
        return (.denied, 0)
      }
      return (.ok, UInt32(bytes.count))
    } catch VolumeError.notFound { return (.notFound, 0) } catch VolumeError.notDirectory {
      return (.notDirectory, 0)
    } catch VolumeError.io { return (.io, 0) } catch { return (.invalid, 0) }
  }
}

/// What answers one A.5 request of a volume: the status and the bytes
/// produced (output bytes, or input bytes consumed by a write).
public protocol FsRequestHandler {
  mutating func handle<S: ReadOnlyShares & ~Copyable>(_ request: FsRecord, shares: inout S) -> (
    FsStatus, UInt32
  )
}

/// The A.5 ring loop of a server whose volume changes. Same contract as
/// `ReadOnlyServer`: request numbers increase, a malformed record stops the
/// server, and one reply is retained under backpressure, so a request is
/// never applied twice.
public struct FsRequestServer<H: FsRequestHandler>: ~Copyable {
  public private(set) var handler: H
  private let epoch: UInt64
  private var requests: RingEndpoint, replies: RingEndpoint, pending: FsReply?, last: UInt64 = 0,
    stopped = false
  public init?(
    handler: H, epoch: UInt64, requests: consuming RingEndpoint, replies: consuming RingEndpoint
  ) {
    guard epoch != 0 else { return nil }
    self.handler = handler
    self.epoch = epoch
    self.requests = requests
    self.replies = replies
  }
  public mutating func step<S: ReadOnlyShares & ~Copyable>(
    shares: inout S, signalSpace: () -> Void, signalReply: () -> Void
  ) -> ReadOnlyStep {
    guard !stopped else { return .stopped }
    if pending == nil {
      var wire = RingRecord()
      switch requests.pop(into: &wire) {
      case .wait: return .waitRequest
      case .transferred(let wake): if wake { signalSpace() }
      default:
        stopped = true
        return .stopped
      }
      guard let r = FsRecord(record: wire), r.id > last else {
        stopped = true
        return .stopped
      }
      last = r.id
      let (status, n) = handler.handle(r, shares: &shares)
      guard let reply = FsReply(epoch: epoch, id: r.id, status: status, produced: n) else {
        stopped = true
        return .stopped
      }
      pending = reply
    }
    switch replies.push(pending!.record()) {
    case .wait: return .waitReply
    case .transferred(let wake):
      pending = nil
      if wake { signalReply() }
      return .replied
    default:
      stopped = true
      return .stopped
    }
  }
}

/// A volume-side source of outside-change evidence for the A.5 long-poll
/// `watch` operation (decision ST-078). The source is not expected to
/// manufacture exact events: host and network change notification often
/// proves only that ordering or content may have changed. `take` therefore
/// reports one coalesced overflow batch, exactly once, and the server turns
/// that batch into the wire's overflow record so every kernel Watch rescans.
///
/// Implementations must never drop a batch without returning true for it.
/// Coalescing several batches into one true answer is correct because the
/// answer is already a whole-volume rescan; answering true when nothing
/// changed is conservative but wastes work. `canWatchOverflow` is false only
/// when the backing filesystem has no outside-change signal at all, in which
/// case the service is unsupported rather than silently incomplete.
public protocol FsWatchOverflowSource: AnyObject {
  var canWatchOverflow: Bool { get }
  func takeWatchOverflow() -> Bool
}

/// The writable A.5 ring loop with the volume-wide long-poll watch service.
/// Ordinary requests go through `handler` exactly as in `FsRequestServer`.
/// A well-formed `watch` request either answers one overflow record
/// immediately or remains parked while later ordinary requests are served;
/// the kernel never has more than one such request outstanding. The parked
/// request is completed only by outside-change evidence, never by a timeout
/// that would falsely imply the server knows nothing changed.
public struct FsWatchableRequestServer<H: FsRequestHandler>: ~Copyable {
  public private(set) var handler: H
  private let watch: (any FsWatchOverflowSource)?
  private let epoch: UInt64
  private var requests: RingEndpoint, replies: RingEndpoint, pending: FsReply?, last: UInt64 = 0,
    stopped = false
  /// The one parked long-poll request. Its output share remains granted by
  /// the kernel until this exact reply; it must be dedicated watch storage
  /// disjoint from the operation stages, as the kernel mount enforces.
  private var parkedWatch: (id: UInt64, output: UInt64, outputBytes: UInt32)?

  public init?(
    handler: H, watch: (any FsWatchOverflowSource)?, epoch: UInt64,
    requests: consuming RingEndpoint, replies: consuming RingEndpoint
  ) {
    guard epoch != 0 else { return nil }
    self.handler = handler
    self.watch = watch
    self.epoch = epoch
    self.requests = requests
    self.replies = replies
  }

  private mutating func answer(_ id: UInt64, _ status: FsStatus, produced: UInt32 = 0) {
    guard let reply = FsReply(epoch: epoch, id: id, status: status, produced: produced) else {
      stopped = true
      return
    }
    pending = reply
  }

  /// Encode one whole-volume overflow into the parked or immediate watch
  /// share. Failure of the store is answered as denied rather than stopping
  /// the server: kernel ownership of the share is the failure being reported.
  private mutating func completeWatch<S: ReadOnlyShares & ~Copyable>(
    id: UInt64, output: UInt64, outputBytes: UInt32, shares: inout S
  ) {
    var record = [UInt8](repeating: 0, count: 24)
    let size = record.withUnsafeMutableBufferPointer { FsWatchEvent.encodeOverflow(into: $0) }
    guard size == 24 else {
      stopped = true
      return
    }
    let stored = shares.store(request: id, share: output, capacity: outputBytes, bytes: record)
    answer(id, stored ? .ok : .denied, produced: stored ? 24 : 0)
  }

  public mutating func step<S: ReadOnlyShares & ~Copyable>(
    shares: inout S, signalSpace: () -> Void, signalReply: () -> Void
  ) -> ReadOnlyStep {
    guard !stopped else { return .stopped }
    if pending == nil, let parked = parkedWatch, watch?.takeWatchOverflow() == true {
      parkedWatch = nil
      completeWatch(id: parked.id, output: parked.output, outputBytes: parked.outputBytes, shares: &shares)
      guard !stopped else { return .stopped }
    }
    if pending == nil {
      var wire = RingRecord()
      switch requests.pop(into: &wire) {
      case .wait: return .waitRequest
      case .transferred(let wake): if wake { signalSpace() }
      default:
        stopped = true
        return .stopped
      }
      guard let r = FsRecord(record: wire), r.id > last else {
        stopped = true
        return .stopped
      }
      last = r.id
      if r.op == .watch {
        if r.input != 0 || r.inputBytes != 0 || r.output == 0 || r.offset != 0 {
          answer(r.id, .invalid)
          guard !stopped else { return .stopped }
        } else if r.outputBytes < 24 || parkedWatch != nil {
          answer(r.id, .unsupported)
        } else if let source = watch, source.canWatchOverflow {
          if source.takeWatchOverflow() {
            completeWatch(id: r.id, output: r.output, outputBytes: r.outputBytes, shares: &shares)
            guard !stopped else { return .stopped }
          } else {
            parkedWatch = (id: r.id, output: r.output, outputBytes: r.outputBytes)
            return .waitRequest
          }
        } else {
          answer(r.id, .unsupported)
        }
      } else {
        let (status, n) = handler.handle(r, shares: &shares)
        answer(r.id, status, produced: n)
        guard !stopped else { return .stopped }
      }
    }
    guard let reply = pending else {
      stopped = true
      return .stopped
    }
    switch replies.push(reply.record()) {
    case .wait: return .waitReply
    case .transferred(let wake):
      pending = nil
      if wake { signalReply() }
      return .replied
    default:
      stopped = true
      return .stopped
    }
  }
}
