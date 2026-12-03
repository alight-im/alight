import Foundation
import TarwinBlockHosted
import TarwinDevice
import TarwinIPC

/// In-process composition for hosted removable FAT and exFAT servers.
///
/// This is the reusable form of the composition loop the hotplug contract
/// requires: every accepted volume receives fresh stable ring memory, one
/// client-side endpoint pair and one worker that owns the server-side
/// endpoint pair and the server value. A medium change or removal stops each
/// worker synchronously before the medium is scanned again or the ring memory
/// is released. Client endpoint access is serialized with hotplug teardown,
/// so a request operation cannot outlive the memory it uses. A worker whose
/// server protocol ends is a terminal mount, not a quiet ring: client access
/// refuses it immediately, and withdrawing it drops the supervisor's launch
/// ownership so a later medium event cannot stop or report that incarnation
/// a second time.
///
/// The type is deliberately in-process. It is suitable for hosted tools and
/// for composition tests; a kernel or multi-process product still has to
/// hand the client endpoints to its own endpoint owner and wire ring arrival
/// notifications there. Share access and peer signalling are composition
/// policy and are therefore supplied by the caller. Those callbacks run on
/// server-worker threads. They must not call back into this value or retain
/// it in a cycle: teardown waits for the worker thread that is executing
/// them.
///
/// Public operations are internally serialized. Client access is the two
/// ring operations themselves rather than a borrow of endpoint state: pushing
/// a request and popping a reply are indivisible with hotplug teardown. After
/// either operation the worker is woken; an extra wake is harmless and covers
/// both newly published requests and reply-ring space made available by a
/// consumed reply.
public final class HostedRemovableInProcess: @unchecked Sendable {
  public typealias LoadShare = HostedRemovableServerWorker.LoadShare
  public typealias StoreShare = HostedRemovableServerWorker.StoreShare
  public typealias Signal = HostedRemovableServerWorker.Signal

  private static let ringCount: UInt32 = 64
  private static let ringStride: UInt32 = 64

  /// One launch whose worker reached a terminal end and whose ring ownership
  /// was withdrawn exactly once. `end` remains the worker's own reason; the
  /// launch is the hotplug identity that no later medium event may repeat.
  public struct EndedServer: Equatable {
    public let launch: HostedRemovableHotplugLaunch
    public let end: HostedRemovableServerWorkerEnd

    public init(launch: HostedRemovableHotplugLaunch, end: HostedRemovableServerWorkerEnd) {
      self.launch = launch
      self.end = end
    }
  }

  /// The externally visible state of one ordinal's server worker.
  public enum ServerState: Equatable {
    /// No active incarnation has this ordinal.
    case inactive
    /// The incarnation is active and its worker has not reported a terminal end.
    case running
    /// The incarnation is still owned by the slot, but its server protocol
    /// ended. Client access already refuses it; `withdrawEnded` removes the
    /// ordinal and releases the ring allocation exactly once.
    case ended(HostedRemovableServerWorkerEnd)
  }

  /// The outcome of an administrative eject request. `withdrawn` carries a
  /// terminal `.ejected` or `.ejectFailed` worker end; `busy` means a request
  /// whose reply has not been consumed still belongs to the client, so no
  /// eject began; `unavailable` means there is no running server to eject.
  public enum EjectOutcome: Equatable {
    case withdrawn(EndedServer)
    case busy
    case unavailable
  }

  /// Ring memory plus the client halves for one mount incarnation. The
  /// server halves have already moved into the server owned by `worker`.
  /// Keeping memory, endpoints and worker in one object is the lifetime
  /// boundary: the worker is stopped before this object can be released, and
  /// neither endpoint value is exposed outside serialized access.
  private final class RingAllocation {
    let volume: HostedRemovableVolume
    let memory: UnsafeMutableRawBufferPointer
    var clientRequests: RingEndpoint?
    var clientReplies: RingEndpoint?
    var worker: HostedRemovableServerWorker?
    /// Successful pushes whose successful reply pops have not happened yet.
    /// Because every access is serialized and the server is FIFO, zero is the
    /// exact admission boundary at which an administrative eject can begin.
    var unansweredRequests: UInt64 = 0

    init(
      volume: HostedRemovableVolume,
      memory: UnsafeMutableRawBufferPointer,
      clientRequests: consuming RingEndpoint,
      clientReplies: consuming RingEndpoint
    ) {
      self.volume = volume
      self.memory = memory
      self.clientRequests = consume clientRequests
      self.clientReplies = consume clientReplies
    }

    func start(
      server: consuming HostedRemovableServerMount,
      loadShare: @escaping LoadShare,
      storeShare: @escaping StoreShare,
      signalSpace: @escaping Signal,
      signalReply: @escaping Signal
    ) {
      worker = HostedRemovableServerWorker(
        server: consume server, loadShare: loadShare, storeShare: storeShare,
        signalSpace: signalSpace, signalReply: signalReply)
    }

    func stop() {
      let worker = self.worker
      self.worker = nil
      worker?.stop()
    }

    deinit {
      // Normal composition teardown calls stop() before releasing the
      // allocation. This fallback preserves the same ordering if a launch
      // fails after a worker exists but before the allocation becomes active.
      // Endpoints are destroyed explicitly before the mapping they borrow is
      // released, even though the values themselves have no teardown action.
      stop()
      clientRequests = nil
      clientReplies = nil
      memory.deallocate()
    }
  }

  private let lock = NSLock()
  private let loadShare: LoadShare
  private let storeShare: StoreShare
  private let signalSpace: Signal
  private let signalReply: Signal
  private var pending: [RingAllocation] = []
  private var active: [UInt64: RingAllocation] = [:]
  private var nextEpoch: UInt64
  private var supervisor: HostedRemovableHotplug? = nil

  /// `firstEpoch` is the first A.5 epoch handed to a volume and must be
  /// nonzero. Later epochs increase monotonically; exhaustion makes further
  /// volumes fail validation rather than reuse an epoch.
  public init?(
    firstEpoch: UInt64 = 1,
    readOnly: Bool = false,
    loadShare: @escaping LoadShare,
    storeShare: @escaping StoreShare,
    signalSpace: @escaping Signal = {},
    signalReply: @escaping Signal = {}
  ) {
    guard firstEpoch != 0 else { return nil }
    self.nextEpoch = firstEpoch
    self.loadShare = loadShare
    self.storeShare = storeShare
    self.signalSpace = signalSpace
    self.signalReply = signalReply
    self.supervisor = HostedRemovableHotplug(
      readOnly: readOnly,
      epoch: { [weak self] _ in self?.makeEpoch() ?? 0 },
      endpoints: { [weak self] volume in
        guard let self else { return nil }
        return self.endpoints(for: volume)
      },
      start: { [weak self] launch, server in
        guard let self else { return false }
        return self.start(launch, server: consume server)
      },
      stop: { [weak self] launch, _ in self?.stop(launch) })
  }

  deinit {
    // `HostedRemovableHotplug`'s own release hook cannot call back into this
    // object while this object is already being destroyed. Withdraw the exact
    // active and pending allocations here first; the supervisor then has no
    // live launch left to stop.
    lock.lock()
    let allocations = Array(active.values) + pending
    active.removeAll()
    pending.removeAll()
    lock.unlock()
    for allocation in allocations { allocation.stop() }
  }

  /// The medium incarnation currently represented by the slot.
  public var incarnation: UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return supervisor?.incarnation ?? 0
  }

  /// Whether the slot currently has a medium, including one whose scan or
  /// launches failed.
  public var mediumPresent: Bool {
    lock.lock()
    defer { lock.unlock() }
    return supervisor?.mediumPresent ?? false
  }

  /// Exactly the launches whose workers have not yet been withdrawn, in
  /// start order.
  public var activeLaunches: [HostedRemovableHotplugLaunch] {
    lock.lock()
    defer { lock.unlock() }
    return supervisor?.activeLaunches ?? []
  }

  /// Attach a medium to an empty slot. Nil means the slot already has one.
  @discardableResult
  public func attach(device: HostedBlockDevice) -> HostedRemovableHotplugCycle? {
    lock.lock()
    defer { lock.unlock() }
    guard let cycle = supervisor?.attach(device: device) else { return nil }
    discardUnusedPending()
    return cycle
  }

  /// Replace the medium's bytes while the same device object remains in the
  /// slot. Every old worker is stopped before the new scan begins.
  @discardableResult
  public func change(device: HostedBlockDevice) -> HostedRemovableHotplugCycle? {
    lock.lock()
    defer { lock.unlock() }
    guard let cycle = supervisor?.change(device: device) else { return nil }
    discardUnusedPending()
    return cycle
  }

  /// Remove the medium. Every returned launch has had its worker stopped
  /// synchronously before this method returns.
  @discardableResult
  public func detach() -> [HostedRemovableHotplugLaunch]? {
    lock.lock()
    defer { lock.unlock() }
    return supervisor?.detach()
  }

  /// The launch state for one active ordinal, or nil after withdrawal.
  public func launch(ordinal: UInt64) -> HostedRemovableHotplugLaunch? {
    lock.lock()
    defer { lock.unlock() }
    return supervisor?.activeLaunches.first(where: { $0.ordinal == ordinal })
  }

  /// Push one client request record on one active mount's ring. Nil means
  /// the ordinal is not active; the ring result is otherwise exactly the
  /// endpoint's result. The worker is woken after every access because even
  /// a full-ring attempt can coincide with server-side progress.
  @discardableResult
  public func pushClient(ordinal: UInt64, record: borrowing RingRecord) -> RingStep? {
    lock.lock()
    guard let allocation = active[ordinal] else {
      lock.unlock()
      return nil
    }
    if allocation.worker?.end != nil {
      _ = withdrawEndedLocked(ordinal: ordinal)
      lock.unlock()
      return nil
    }
    let step = allocation.clientRequests?.push(record)
    if case .transferred? = step { allocation.unansweredRequests += 1 }
    allocation.worker?.wake()
    lock.unlock()
    return step
  }

  /// Pop one server reply record on one active mount's ring. Nil means the
  /// ordinal is not active. Consuming a reply can make reply-ring space, so
  /// the worker is woken after every access, including an empty poll.
  @discardableResult
  public func popClient(ordinal: UInt64, into record: inout RingRecord) -> RingStep? {
    lock.lock()
    guard let allocation = active[ordinal] else {
      lock.unlock()
      return nil
    }
    if allocation.worker?.end != nil {
      _ = withdrawEndedLocked(ordinal: ordinal)
      lock.unlock()
      return nil
    }
    let step = allocation.clientReplies?.pop(into: &record)
    if case .transferred? = step, allocation.unansweredRequests > 0 {
      allocation.unansweredRequests -= 1
    }
    allocation.worker?.wake()
    lock.unlock()
    return step
  }

  /// Administratively eject one running ordinal. Admission closes inside the
  /// composition lock before the worker is asked to drain; the worker then
  /// serves everything already committed to its request ring, waits through
  /// reply-ring backpressure, synchronizes the volume and destroys the server.
  /// Because this composition tracks every successful push and reply pop, a
  /// client with an unconsumed reply receives `.busy` and no eject begins.
  /// The lock is held across the synchronous media flush, just as it is held
  /// across surprise-removal withdrawal, so no client or hotplug operation can
  /// interleave with the terminal ownership transfer. A failed sync is still
  /// terminal and is distinguished by the returned end.
  public func eject(ordinal: UInt64) -> EjectOutcome {
    lock.lock()
    guard let allocation = active[ordinal], allocation.worker?.end == nil else {
      lock.unlock()
      return .unavailable
    }
    guard allocation.unansweredRequests == 0 else {
      lock.unlock()
      return .busy
    }
    guard let worker = allocation.worker else {
      lock.unlock()
      return .unavailable
    }
    worker.eject()
    guard let end = worker.end, end == .ejected || end == .ejectFailed,
      let tracked = supervisor?.activeLaunches.first(where: { $0.ordinal == ordinal }),
      supervisor?.withdrawAfterSynchronousStop(
        incarnation: tracked.incarnation, ordinal: ordinal) != nil
    else {
      lock.unlock()
      return .unavailable
    }
    active.removeValue(forKey: ordinal)
    allocation.stop()
    lock.unlock()
    return .withdrawn(EndedServer(launch: tracked, end: end))
  }

  /// Withdraw one ordinal whose worker has already terminated. Nil means the
  /// ordinal is not active or its server is still running; a live server is
  /// never withdrawn through this path. Because the terminal worker has
  /// already destroyed its server, this withdrawal is synchronous without
  /// waiting for new file-system work. The returned launch has also left the
  /// hotplug supervisor's active list, so medium change and removal cannot
  /// stop it again. Ring memory and both client endpoints are released with
  /// the withdrawn allocation.
  @discardableResult
  public func withdrawEnded(ordinal: UInt64) -> EndedServer? {
    lock.lock()
    defer { lock.unlock() }
    return withdrawEndedLocked(ordinal: ordinal)
  }

  /// The exact worker state of one ordinal. `inactive` means the ordinal is
  /// not currently owned by this composition at all; `running` means its
  /// server remains in the A.5 loop; `ended` exposes why the synchronous
  /// worker terminated without hiding a protocol stop as a healthy mount.
  public func serverState(ordinal: UInt64) -> ServerState {
    lock.lock()
    defer { lock.unlock() }
    guard let allocation = active[ordinal] else { return .inactive }
    if let end = allocation.worker?.end { return .ended(end) }
    return .running
  }

  /// Notify one active worker that ring state may have changed. This remains
  /// useful when caller-supplied share or signal behaviour completes
  /// asynchronously; normal pushes and pops already wake the worker.
  public func wake(ordinal: UInt64) {
    lock.lock()
    let worker = active[ordinal]?.worker
    lock.unlock()
    worker?.wake()
  }

  private func makeEpoch() -> UInt64 {
    let candidate = nextEpoch
    if candidate == 0 { return 0 }
    nextEpoch = candidate == UInt64.max ? 0 : candidate + 1
    return candidate
  }

  private func endpoints(for volume: HostedRemovableVolume) -> HostedRemovableRingEndpoints? {
    let bytes = Int(RingFormat.records) + 2 * Int(Self.ringCount) * Int(Self.ringStride)
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 4096)
    guard let mapping = IoRingMapping(
      initializing: memory, count: Self.ringCount, stride: Self.ringStride),
      let serverRequests = mapping.endpoint(completion: false, producer: false),
      let serverReplies = mapping.endpoint(completion: true, producer: true),
      let clientRequests = mapping.endpoint(completion: false, producer: true),
      let clientReplies = mapping.endpoint(completion: true, producer: false)
    else {
      memory.deallocate()
      return nil
    }
    let allocation = RingAllocation(
      volume: volume, memory: memory,
      clientRequests: consume clientRequests, clientReplies: consume clientReplies)
    pending.append(allocation)
    return HostedRemovableRingEndpoints(
      requests: consume serverRequests, replies: consume serverReplies)
  }

  private func start(
    _ launch: HostedRemovableHotplugLaunch,
    server: consuming HostedRemovableServerMount
  ) -> Bool {
    guard let index = pending.firstIndex(where: { $0.volume == launch.volume })
    else { return false }
    let allocation = pending.remove(at: index)
    allocation.start(
      server: consume server, loadShare: loadShare, storeShare: storeShare,
      signalSpace: signalSpace, signalReply: signalReply)
    active[launch.ordinal] = allocation
    return true
  }

  private func stop(_ launch: HostedRemovableHotplugLaunch) {
    guard let allocation = active.removeValue(forKey: launch.ordinal) else { return }
    allocation.stop()
  }

  /// The caller already holds `lock`. A worker reports `end` only after its
  /// server value has been destroyed, so removing the allocation here cannot
  /// release ring memory underneath file-system work. The supervisor is told
  /// through its exact-identity internal withdrawal rather than its stop
  /// hook: the terminal server is already withdrawn, and calling a stop hook
  /// again would fabricate a second medium-event stop.
  private func withdrawEndedLocked(ordinal: UInt64) -> EndedServer? {
    guard let allocation = active[ordinal], let end = allocation.worker?.end,
      let tracked = supervisor?.activeLaunches.first(where: { $0.ordinal == ordinal }),
      supervisor?.withdrawAfterSynchronousStop(
        incarnation: tracked.incarnation, ordinal: ordinal) != nil
    else { return nil }
    active.removeValue(forKey: ordinal)
    allocation.stop()
    return EndedServer(launch: tracked, end: end)
  }

  /// Ring allocation happens after file-system validation but before server
  /// construction. A candidate that subsequently fails leaves an allocation
  /// in `pending`; because `mountEach` is synchronous, anything still pending
  /// when the scan returns belongs to a failed candidate and has no worker.
  private func discardUnusedPending() {
    pending.removeAll()
  }
}
