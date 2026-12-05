import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS

/// The A.5 ring loop for a granted Mac folder. Same contract as
/// ReadOnlyServer: one reply is retained under backpressure, request ids
/// must increase, and a malformed record stops the server.
public struct HostFolderServer: ~Copyable {
  public let volume: HostFolderVolume
  private let epoch: UInt64
  private var requests: RingEndpoint, replies: RingEndpoint, pending: FsReply?, last: UInt64 = 0,
    stopped = false
  /// The one parked long-poll `watch` request (ST-078), held while no
  /// outside change is pending. It stays outstanding while later requests
  /// are answered, exactly as the wire's long poll provides: the kernel
  /// re-arms the subscription after every completion and never has more
  /// than one outstanding.
  private var parkedWatch: (id: UInt64, output: UInt64, outputBytes: UInt32)?
  public init?(
    volume: HostFolderVolume, epoch: UInt64, requests: consuming RingEndpoint,
    replies: consuming RingEndpoint
  ) {
    guard epoch != 0 else { return nil }
    self.volume = volume
    self.epoch = epoch
    self.requests = requests
    self.replies = replies
  }
  /// Write the one overflow record of a completed watch into its output
  /// share. The answer is always the overflow record: the host reports
  /// that the tree changed without an ordering the wire could carry, so
  /// the volume's watches rescan, and no change is ever invented or given
  /// a node it does not belong to. False stops the server.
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
    // A share the kernel revoked under the server is damage the volume
    // answers for, not a reason to stop serving every other request: the
    // error reply ends the service, exactly as the wire provides.
    pending = FsReply(epoch: epoch, id: id, status: stored ? .ok : .denied, produced: stored ? 24 : 0)
  }

  public mutating func step<S: ReadOnlyShares & ~Copyable>(
    shares: inout S, signalSpace: () -> Void, signalReply: () -> Void
  ) -> ReadOnlyStep {
    guard !stopped else { return .stopped }
    if pending == nil, let watch = parkedWatch, volume.takeWatchEvents() {
      parkedWatch = nil
      completeWatch(id: watch.id, output: watch.output, outputBytes: watch.outputBytes, shares: &shares)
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
        // The volume-wide long poll. A request the server can never answer
        // — no output share for even one overflow record, or a host that
        // cannot watch the folder — is unsupported once, never a fault. An
        // answer with events is immediate; with nothing to report the
        // request is parked until a change batch or the volume's end.
        if r.input != 0 || r.inputBytes != 0 || r.output == 0 || r.offset != 0 {
          pending = FsReply(epoch: epoch, id: r.id, status: .invalid, produced: 0)!
        } else if r.outputBytes < 24 || !volume.canWatch || parkedWatch != nil {
          pending = FsReply(epoch: epoch, id: r.id, status: .unsupported, produced: 0)!
        } else if volume.takeWatchEvents() {
          completeWatch(id: r.id, output: r.output, outputBytes: r.outputBytes, shares: &shares)
          guard !stopped else { return .stopped }
        } else {
          parkedWatch = (id: r.id, output: r.output, outputBytes: r.outputBytes)
          // Nothing is outstanding on the reply ring: the driver waits on
          // the request ring and the watcher's wakeup descriptor, and the
          // next step completes the parked watch once a batch is pending.
          return .waitRequest
        }
      } else {
        let (status, n) = volume.handle(r, shares: &shares)
        pending = FsReply(epoch: epoch, id: r.id, status: status, produced: n)!
      }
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
