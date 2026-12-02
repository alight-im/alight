import TarwinObject
import TarwinSched

/// Kernel-side metadata attached to a reserved driver submission. Not a wire
/// format or a user handle. A completion must match the whole ticket.
public struct PresentationFrame: Equatable {
  public let queue: UInt64, slotEpoch: UInt64, interval: UInt64, deadline: UInt64
  fileprivate init(queue: UInt64, slotEpoch: UInt64, interval: UInt64, deadline: UInt64) {
    self.queue = queue
    self.slotEpoch = slotEpoch
    self.interval = interval
    self.deadline = deadline
  }
}

/// One serial presentation queue bound by the device service to a live slot,
/// client, driver and GPU context. IDs are resolved kernel identities, not
/// request fields. Creation composes the live context and the process's
/// executable/job entitlement intersection; every later presentation repeats
/// that query against a freshly resolved context proof so a tightened job
/// ceiling or stale epoch cannot continue queue use. Completion and charging
/// of work already admitted do not need new entitlement authority: they are
/// the drain path that keeps reset and teardown explicit.
///
/// `requiredOperations` is the exact operation authority of the queue. It
/// must include render; a low-latency presentation queue also includes
/// lowLatencyPresent, and protected presentation adds protected. Call under
/// the scheduler/queue lock. The member slab is exclusively owned until the
/// slot is revoked and schedulers and completion handlers drain.
public struct PresentationQueue: ~Copyable {
  private let queue: UInt64, presenter: UInt64, driver: UInt64, slotEpoch: UInt64
  private let context: UInt64, adapter: UInt64, device: UInt64, requiredOperations: UInt64
  private var group: WorkInterval, frame: PresentationFrame?, removed = false

  public init?(
    queue: UInt64, presenter: UInt64, driver: UInt64, slotEpoch: UInt64,
    context contextTicket: UInt64, device expectedDevice: UInt64,
    operations requiredOperations: UInt64,
    registry: borrowing GpuContextRegistry,
    client: borrowing ProcessExecution, tree: borrowing JobTree,
    referenceCapacity: UInt32, members: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard queue != 0, presenter != 0, driver != 0, slotEpoch != 0,
      requiredOperations & GpuOperationClass.render != 0,
      let initialContext = registry.proof(
        for: contextTicket, client: client, tree: tree, device: expectedDevice,
        slotEpoch: slotEpoch, requiredOperations: requiredOperations),
      initialContext.process == client.member,
      initialContext.process.id == presenter,
      initialContext.permits(requiredOperations),
      let g = WorkInterval(owner: queue, referenceCapacity: referenceCapacity, members: members)
    else { return nil }
    self.queue = queue
    self.presenter = presenter
    self.driver = driver
    self.slotEpoch = slotEpoch
    context = initialContext.context
    adapter = initialContext.adapter
    device = initialContext.device
    self.requiredOperations = requiredOperations
    group = g
  }

  private func admits(
    _ proof: GpuContextProof, client: borrowing ProcessExecution
  ) -> Bool {
    proof.process == client.member && proof.context == context && proof.adapter == adapter
      && proof.device == device && proof.slotEpoch == slotEpoch
      && proof.permits(requiredOperations)
  }

  /// The kernel supplies the process owning the resolved Thread. A client
  /// cannot nominate arbitrary workers for a scheduler boost.
  public mutating func addWorker(_ thread: UInt64, owner: UInt64, epoch: UInt64) -> Bool {
    guard !removed, owner == driver, epoch == slotEpoch else { return false }
    return group.join(thread, by: queue)
  }

  /// Kernel thread teardown (after charging its final CPU slice).
  public mutating func removeWorker(_ thread: UInt64) -> Bool { group.leave(thread) }

  /// Reserve driver command space first. Admission resolves the exact context
  /// ticket in its registry again and repeats the live entitlement query, then
  /// both starts the work interval and returns its deadline to pass to that
  /// command's workers. Passing the registry rather than a copied proof is
  /// deliberate: removal or generation retirement must be visible here.
  public mutating func present(
    by caller: UInt64, epoch: UInt64, now: UInt64, deadline: UInt64,
    registry: borrowing GpuContextRegistry,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) -> PresentationFrame? {
    guard !removed, caller == presenter, epoch == slotEpoch, frame == nil,
      let proof = registry.proof(
        for: context, client: client, tree: tree, device: device,
        slotEpoch: epoch, requiredOperations: requiredOperations),
      admits(proof, client: client),
      let id = group.begin(by: queue, start: now, deadline: deadline)
    else { return nil }
    let f = PresentationFrame(queue: queue, slotEpoch: slotEpoch, interval: id, deadline: deadline)
    frame = f
    return f
  }

  /// Called by scheduler accounting (not a driver-supplied energy estimate).
  /// Split slices at frame boundaries and charge each slice exactly once.
  public mutating func charge(
    _ f: PresentationFrame, worker: UInt64, from: UInt64, to: UInt64,
    capacity: UInt32
  ) -> Bool {
    guard frame == f else { return false }
    return group.charge(worker, epoch: f.interval, from: from, to: to, capacity: capacity)
  }

  /// A placement hint for this thread, not a realtime reservation. Combine
  /// with other load before ordinary job, isolation and thermal admission.
  public func demand(_ thread: UInt64, now: UInt64) -> UInt32 {
    guard frame != nil else { return 0 }
    return group.demand(thread, now: now)
  }

  public mutating func complete(_ f: PresentationFrame, by caller: UInt64, now: UInt64) -> Bool {
    guard caller == driver, frame == f, group.complete(by: queue, epoch: f.interval, now: now)
    else { return false }
    frame = nil
    return true
  }

  /// The slot owner invalidates the entire group before releasing its storage.
  /// A new registration gets a fresh group; no abandoned work trains it.
  public mutating func disconnect() {
    removed = true
    frame = nil
  }
}
