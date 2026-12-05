import Foundation
import TarwinReadOnlyFS

/// Why one removable-server worker ended. `compositionStop` means the
/// composition asked for withdrawal and the server was destroyed before it
/// could use the medium again. `serverStopped` means the A.5 protocol itself
/// ended the server (for example a malformed or repeated request or an
/// invalid peer ring), whether or not a stop was also pending.
public enum HostedRemovableServerWorkerEnd: Equatable {
  case compositionStop
  case serverStopped
  /// A drained administrative eject synchronized the volume cleanly before
  /// the server was destroyed.
  case ejected
  /// A drained administrative eject reached the volume's flush or media
  /// error path. The worker is still terminal because that error path fences
  /// the volume against later writes.
  case ejectFailed
}

/// One synchronous worker for a fully constructed removable FAT or exFAT
/// server. Construction moves the server onto the worker's own thread and
/// starts serving its A.5 rings. There is one worker for one mount
/// incarnation; it is never reused for another server, medium or epoch.
///
/// The worker's wait is event driven: the composition wires request- and
/// reply-ring arrival notifications to `wake()`. A wake is edge/level safe —
/// the worker samples the wait generation before polling the rings, so a
/// notification that arrives between an empty poll and the wait is not lost.
/// `stop()` is synchronous and idempotent. When it returns, the worker
/// thread has finished and the server value has been destroyed, so no later
/// medium read or write can come from this incarnation. `stop()` must not be
/// called from one of this worker's share or signal callbacks, because those
/// callbacks run on the worker thread. Releasing the worker without an
/// explicit stop performs the same synchronous withdrawal; composition code
/// should normally stop explicitly and then release the finished worker.
///
/// Share access and peer signalling are supplied by the composition. They
/// are invoked on the worker thread only, but the composition remains
/// responsible for synchronizing them with its own ring and share owner.
public final class HostedRemovableServerWorker: @unchecked Sendable {
  public typealias LoadShare = @Sendable (UInt64, UInt64, UInt32) -> [UInt8]?
  public typealias StoreShare = @Sendable (UInt64, UInt64, UInt32, [UInt8]) -> Bool
  public typealias Signal = @Sendable () -> Void

  private struct ClosureShares: ReadOnlyShares {
    let loadShare: LoadShare
    let storeShare: StoreShare

    mutating func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? {
      loadShare(request, share, length)
    }

    mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
      storeShare(request, share, capacity, bytes)
    }
  }

  private final class State: @unchecked Sendable {
    private enum Withdrawal {
      case none, stop, eject
    }

    private let condition = NSCondition()
    private var generation: UInt64 = 0
    private var withdrawal: Withdrawal = .none
    private var finished = false
    private var terminalEnd: HostedRemovableServerWorkerEnd?

    var shouldStop: Bool {
      condition.lock()
      defer { condition.unlock() }
      return withdrawal == .stop
    }

    var shouldEject: Bool {
      condition.lock()
      defer { condition.unlock() }
      return withdrawal == .eject
    }

    var isFinished: Bool {
      condition.lock()
      defer { condition.unlock() }
      return finished
    }

    var end: HostedRemovableServerWorkerEnd? {
      condition.lock()
      defer { condition.unlock() }
      return terminalEnd
    }

    var workGeneration: UInt64 {
      condition.lock()
      defer { condition.unlock() }
      return generation
    }

    func wake() {
      condition.lock()
      if !finished {
        generation &+= 1
        condition.broadcast()
      }
      condition.unlock()
    }

    func requestStop() {
      condition.lock()
      if withdrawal == .none { withdrawal = .stop }
      generation &+= 1
      condition.broadcast()
      condition.unlock()
    }

    func requestEject() {
      condition.lock()
      if withdrawal == .none { withdrawal = .eject }
      generation &+= 1
      condition.broadcast()
      condition.unlock()
    }

    func waitForWork(since token: UInt64) {
      condition.lock()
      while generation == token && withdrawal != .stop && !finished {
        condition.wait()
      }
      condition.unlock()
    }

    func finish(_ end: HostedRemovableServerWorkerEnd) {
      condition.lock()
      if !finished {
        finished = true
        terminalEnd = end
        generation &+= 1
        condition.broadcast()
      }
      condition.unlock()
    }

    func waitUntilFinished() {
      condition.lock()
      while !finished { condition.wait() }
      condition.unlock()
    }
  }

  /// The crossing point of the noncopyable mount into the escaping thread
  /// closure. The pointer itself is not Sendable in the type system, but the
  /// worker protocol uses it exactly once: initialization happens before the
  /// thread starts and the thread moves the value out before any server step.
  private struct Transfer: @unchecked Sendable {
    let cell: UnsafeMutablePointer<HostedRemovableServerMount>
  }

  private let state = State()
  private var thread: Thread?

  /// The terminal reason, or nil while the worker is still running.
  public var end: HostedRemovableServerWorkerEnd? { state.end }
  /// Whether the worker thread has destroyed its server and exited.
  public var isFinished: Bool { state.isFinished }

  public init(
    server: consuming HostedRemovableServerMount,
    loadShare: @escaping LoadShare,
    storeShare: @escaping StoreShare,
    signalSpace: @escaping Signal = {},
    signalReply: @escaping Signal = {}
  ) {
    // The thread closure must be escaping, while the mount is noncopyable.
    // This cell is the single ownership transfer: the worker thread moves the
    // mount out exactly once before its first step and deallocates the cell.
    // The cell is never read or written anywhere else after `start` below.
    let cell = UnsafeMutablePointer<HostedRemovableServerMount>.allocate(capacity: 1)
    cell.initialize(to: server)
    let transfer = Transfer(cell: cell)
    let state = self.state
    let thread = Thread {
      let mounted = transfer.cell.move()
      transfer.cell.deallocate()
      Self.run(
        mounted, state: state,
        loadShare: loadShare, storeShare: storeShare,
        signalSpace: signalSpace, signalReply: signalReply)
    }
    thread.name = "TRFSHosted removable server"
    self.thread = thread
    thread.start()
  }

  deinit {
    state.requestStop()
    state.waitUntilFinished()
    thread = nil
  }

  /// Notify the worker that either ring may have changed. Extra wakes are
  /// harmless; a missed wake can leave the server asleep, so composition ring
  /// notifications must call this even when they cannot prove which endpoint
  /// changed.
  public func wake() { state.wake() }

  /// Withdraw this mount synchronously without an administrative sync. The
  /// running file-system operation, if one is inside the worker at the moment
  /// of the request, first reaches its own terminal point; no later server
  /// step begins. Repeated calls do not stop or destroy anything twice. This
  /// is the surprise-removal path; a planned eject uses `eject()` instead.
  public func stop() {
    state.requestStop()
    state.waitUntilFinished()
  }

  /// Drain every request already committed to the server ring, synchronize
  /// the volume and then withdraw this mount synchronously. The composition
  /// must close request admission before calling this: the worker can drain
  /// ring entries that already exist, but cannot by itself prove that another
  /// endpoint owner is not about to commit one more. Reply-ring backpressure
  /// is part of that drain, so callers must keep consuming replies. The first
  /// withdrawal request wins against a concurrent `stop()`.
  public func eject() {
    state.requestEject()
    state.waitUntilFinished()
  }

  private static func run(
    _ mounted: consuming HostedRemovableServerMount,
    state: State,
    loadShare: @escaping LoadShare,
    storeShare: @escaping StoreShare,
    signalSpace: @escaping Signal,
    signalReply: @escaping Signal
  ) {
    let end: HostedRemovableServerWorkerEnd
    switch consume mounted {
    case .fat(let server):
      end = drive(
        server: server, state: state,
        loadShare: loadShare, storeShare: storeShare,
        signalSpace: signalSpace, signalReply: signalReply)
    case .exFat(let server):
      end = drive(
        server: server, state: state,
        loadShare: loadShare, storeShare: storeShare,
        signalSpace: signalSpace, signalReply: signalReply)
    }
    state.finish(end)
  }

  private static func drive<V: WritableVolume>(
    server: consuming FsRequestServer<WritableRequestHandler<V>>,
    state: State,
    loadShare: @escaping LoadShare,
    storeShare: @escaping StoreShare,
    signalSpace: @escaping Signal,
    signalReply: @escaping Signal
  ) -> HostedRemovableServerWorkerEnd {
    var server = server
    var shares = ClosureShares(loadShare: loadShare, storeShare: storeShare)
    while !state.shouldStop {
      // Pair this generation with the ring poll below. A wake after the poll
      // but before `waitForWork` advances the generation and therefore does
      // not sleep; a wake before the poll is observed by the poll itself.
      let generation = state.workGeneration
      switch server.step(shares: &shares, signalSpace: signalSpace, signalReply: signalReply) {
      case .replied:
        continue
      case .stopped:
        return .serverStopped
      case .waitRequest:
        if state.shouldEject {
          // The server is single-threaded and request rings are FIFO. Reaching
          // an empty request ring here means every committed change has been
          // served and every produced reply has been published, so one direct
          // volume sync is the administrative eject record's exact equivalent.
          guard !server.handler.volume.broken else { return .ejectFailed }
          do {
            try server.handler.volume.sync()
            return .ejected
          } catch {
            return .ejectFailed
          }
        }
        state.waitForWork(since: generation)
      case .waitReply:
        state.waitForWork(since: generation)
      }
    }
    return .compositionStop
  }
}
