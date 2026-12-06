import TarwinBlock
import TarwinBlockQos
import TarwinBlockWire
import TarwinIoCompletion
import TarwinIPC

/// Why a replacement driver instance could not be admitted to the data-plane
/// composition. These refusals are ordering and shape evidence, not media
/// failures: the live scheduler and its current ring attachment remain
/// intact unless a result explicitly says recovery succeeded.
public enum BlockKernelDeviceRestartRejection: Equatable {
  /// The control directory no longer carries the device identity this
  /// composition was built from.
  case missingDevice
  /// The control directory's serving instance is still the instance already
  /// attached to these rings. A restart must first authenticate a different
  /// replacement instance through the control ring.
  case noReplacement
  /// The control directory's registration no longer equals the shape the
  /// scheduler and clients already know. A replacement may resume the same
  /// device, never redefine it underneath live work.
  case registrationChanged
  /// The replacement pinned pair storage does not form exactly one
  /// hardware-position-bound pair for each registered hardware queue.
  case invalidReplacementRings
  /// The old driver instance's backend could not be drained. Recovery was
  /// not performed and the composition remains stopped for retry.
  case drainIncomplete
  /// The port-backed scheduler refused recovery after a complete drain, for
  /// example because the device was already removed or its epoch space was
  /// exhausted. The exact terminal cause is scheduler state.
  case schedulerRefused
}

/// Why device removal could not be completed. A drain refusal is retryable:
/// the scheduler remains stopped and the control identity remains registered,
/// so no operation can silently escape either terminal completion or the
/// control directory.
public enum BlockKernelDeviceRemovalRejection: Equatable {
  /// The control directory no longer carries the device identity.
  case missingDevice
  /// The device identity was re-registered with a different shape beneath
  /// this composition. The new control entry is not this attachment's to
  /// erase.
  case registrationChanged
  /// The old backend could not be drained; removal was not performed.
  case drainIncomplete
  /// The port-backed scheduler refused terminal removal after a complete
  /// drain because it was already offline.
  case schedulerRefused
}

/// The production port-backed data-plane composition of one registered block
/// device.
///
/// This value joins facts that are otherwise easy to reassemble incorrectly
/// at a kernel call site: the authenticated control directory entry, the
/// fixed-capacity `PortBlockQueue` constructed from exactly the registered
/// geometry, and the `BlockKernelRingSet` whose lane count and hardware
/// positions are the same registration's hardware queues. Construction is
/// impossible before control-plane registration because the directory lookup
/// is part of initialization; the caller never transcribes `BlockLimits`,
/// queue count or queue depth into the scheduler by hand.
///
/// The value does not own ring memory, pair storage, scheduler slots, port
/// objects or the control directory. Those remain caller-pinned kernel
/// storage. It is the serialized data-plane owner for one device: submission,
/// fanout drains, terminal release, restart and removal must run under the
/// device owner's existing serialization. It allocates nothing and keeps no
/// operation history outside the scheduler slab.
///
/// Restart is deliberately one ordered operation. The replacement instance
/// must already have been admitted by `BlockControlSession` into
/// `BlockDeviceControl`; only then does this composition validate the fresh
/// replacement lane endpoints, stop publication, require exact old-backend
/// drain evidence, advance the scheduler epoch and exchange the ring
/// attachment. A failed drain leaves the composition stopped with the old
/// attachment so the step can be retried without inventing a partial epoch.
/// Removal follows the same drain-first rule and erases the control identity
/// only after every live operation has been made terminal by the scheduler.
@safe
public struct BlockKernelPortDevice: ~Copyable {
  /// Stable nonzero device identity chosen by the control-plane composition.
  public let device: UInt64
  /// The immutable shape admitted for the lifetime of this device identity.
  public let registration: BlockDeviceRegistration
  /// The currently attached driver instance. Replacement control admission
  /// followed by successful recovery changes this exactly once.
  public private(set) var driver: UInt64
  private var scheduler: PortBlockQueue
  private var rings: BlockKernelRingSet

  /// Construct the data-plane attachment of an already registered device.
  /// Nil means the device is absent, its shape cannot construct the fixed
  /// scheduler, or the supplied pinned pair storage is not exactly the
  /// registered hardware-queue fanout. Nothing is registered or published as
  /// a side effect.
  public init?(
    device: UInt64, control: borrowing BlockDeviceControl,
    slots: UnsafeMutableBufferPointer<BlockSlot>,
    pairs: UnsafeMutableBufferPointer<BlockKernelRingPair>
  ) {
    guard device != 0,
      let driver = control.driver(for: device),
      let registration = control.registration(for: device),
      UInt64(registration.queueCount) == UInt64(pairs.count),
      let scheduler = unsafe registration.makePortQueue(slots: slots),
      let rings = unsafe BlockKernelRingSet(
        queueCount: registration.queueCount, pairs: pairs)
    else { return nil }
    self.device = device
    self.registration = registration
    self.driver = driver
    self.scheduler = scheduler
    self.rings = consume rings
  }

  /// The scheduler epoch currently accepted on completion records.
  public var epoch: UInt64 { scheduler.epoch }

  /// Set polling mode on every hardware lane. This is a boot or power-policy
  /// transition proportional to the registered queue count; record drains
  /// remain explicitly bounded.
  public mutating func setBusy(_ value: Bool) {
    rings.setBusy(value)
  }

  /// Submit kernel-mediated client work through the production QoS and port
  /// boundary. The authenticated thread report is resolved and exactly the
  /// stamped command receives the scheduler slot and completion-port
  /// reservation. Nil means the boundary had no authenticated thread; zero
  /// inside the optional is the device's ordinary shape, capacity or
  /// reservation refusal.
  public mutating func submitStamped<
    T: BlockQosThreading & ~Copyable, P: IoPorts & ~Copyable
  >(
    _ command: BlockCommand, requested: IoQos?,
    object: UInt64, key: UInt64, owner: OperationHandle? = nil, port: UInt64,
    ports: inout P, threading: inout T
  ) -> UInt64? {
    BlockQosSubmission.stamped(
      &scheduler, command, requested: requested, object: object, key: key,
      owner: owner, port: port, ports: &ports, threading: &threading)
  }

  /// The wire-shaped form of `submitStamped`: the command's class byte is
  /// the client's request and is honored only as a lowering.
  public mutating func submitStamped<
    T: BlockQosThreading & ~Copyable, P: IoPorts & ~Copyable
  >(
    _ command: BlockCommand,
    object: UInt64, key: UInt64, owner: OperationHandle? = nil, port: UInt64,
    ports: inout P, threading: inout T
  ) -> UInt64? {
    BlockQosSubmission.stamped(
      &scheduler, command, object: object, key: key, owner: owner, port: port,
      ports: &ports, threading: &threading)
  }

  /// Publish ready operations through the registered multi-queue fanout.
  /// The turn keeps the fanout's persistent lane round-robin order and its
  /// lane, per-lane-record and total-record budgets. Payload resolution is
  /// re-entered for every publication, so restart replay never inherits an
  /// old driver instance's IOVA.
  @discardableResult
  public mutating func drainRequests(
    laneBudget: UInt32, perLaneBudget: UInt32, operationBudget: UInt32,
    payload: (UInt64, UInt64) -> BlockPayload?,
    events: (BlockEvent) -> Void = { _ in }
  ) -> BlockKernelFanoutPublishDrain {
    rings.drainRequests(
      from: &scheduler, laneBudget: laneBudget, perLaneBudget: perLaneBudget,
      operationBudget: operationBudget, payload: payload, events: events)
  }

  /// Consume driver completions through the registered multi-queue fanout.
  /// Accepted records end hardware occupancy immediately; buffer retirement
  /// and port-credit release remain the separate terminal-release drain.
  @discardableResult
  public mutating func drainCompletions(
    laneBudget: UInt32, perLaneBudget: UInt32, operationBudget: UInt32,
    events: (BlockEvent) -> Void = { _ in }
  ) -> BlockKernelFanoutCompletionDrain {
    rings.drainCompletions(
      into: &scheduler, laneBudget: laneBudget, perLaneBudget: perLaneBudget,
      operationBudget: operationBudget, events: events)
  }

  /// Identify and mark one operation whose completion-port reservation was
  /// cancelled. The reservation's operation attachment and whole token are
  /// still validated by the underlying port-backed scheduler.
  public mutating func cancel(port: UInt64, operation: PortOperation) -> UInt64? {
    scheduler.cancel(port: port, operation: operation)
  }

  /// Release the oldest terminal operation. A failed buffer retirement is
  /// retry evidence and leaves pins, terminal status and port credit intact.
  public mutating func releaseTerminal<P: IoPorts & ~Copyable>(
    at now: UInt64, ports: inout P, retireBuffers: (UInt64) -> Bool
  ) -> BlockTerminalRelease {
    scheduler.releaseTerminal(at: now, ports: &ports, retireBuffers: retireBuffers)
  }

  /// Replace the driver instance and all hardware-lane endpoints after the
  /// control plane has admitted the replacement. `replacementPairs` must be
  /// fresh pinned storage initialized in hardware-queue order for the new
  /// instance's quiescent rings. The old ring memory must remain pinned until
  /// `drainOldBackend` has proved the old instance cannot access it again;
  /// this composition never aliases or reinitializes that memory.
  ///
  /// Nil means recovery succeeded: the scheduler advanced one epoch, live
  /// work is pending replay in acceptance order, `driver` is the replacement
  /// instance and subsequent drains use `replacementPairs`. A rejection
  /// before drain leaves the running attachment untouched. A drain rejection
  /// leaves publication stopped with the old attachment for retry.
  @discardableResult
  public mutating func restart(
    control: borrowing BlockDeviceControl,
    replacementPairs: UnsafeMutableBufferPointer<BlockKernelRingPair>,
    drainOldBackend: () -> Bool
  ) -> BlockKernelDeviceRestartRejection? {
    guard let currentRegistration = control.registration(for: device) else {
      return .missingDevice
    }
    guard currentRegistration == registration else { return .registrationChanged }
    guard let replacementDriver = control.driver(for: device), replacementDriver != driver else {
      return .noReplacement
    }
    guard UInt64(registration.queueCount) == UInt64(replacementPairs.count),
      let replacement = unsafe BlockKernelRingSet(
        queueCount: registration.queueCount, pairs: replacementPairs)
    else { return .invalidReplacementRings }

    scheduler.stop()
    var drained = true
    let recovered = scheduler.recover(removed: false) {
      drained = drainOldBackend()
      return drained
    }
    guard recovered else { return drained ? .schedulerRefused : .drainIncomplete }
    rings = consume replacement
    driver = replacementDriver
    return nil
  }

  /// Terminally remove the device after draining its old backend. The control
  /// entry must still carry this attachment's registered shape. The serving
  /// driver may already be the admitted replacement instance: removal is the
  /// required escalation when replacement cannot complete, and the data plane
  /// still owns the old backend's drain. A device identity re-registered with
  /// another shape belongs to a new control lifecycle and is never erased by
  /// this call. Live and cancelling operations become terminal `.removed`
  /// work in the scheduler;
  /// their buffer retirement and completion-port release remain the exact
  /// `releaseTerminal` drain. The control identity is erased only after the
  /// scheduler transition succeeds, so a failed drain cannot make outstanding
  /// storage work unowned.
  @discardableResult
  public mutating func remove(
    control: inout BlockDeviceControl, drainOldBackend: () -> Bool
  ) -> BlockKernelDeviceRemovalRejection? {
    guard let currentRegistration = control.registration(for: device) else {
      return .missingDevice
    }
    guard currentRegistration == registration else { return .registrationChanged }
    scheduler.stop()
    var drained = true
    let recovered = scheduler.recover(removed: true) {
      drained = drainOldBackend()
      return drained
    }
    guard recovered else { return drained ? .schedulerRefused : .drainIncomplete }
    guard control.remove(device: device) else { return .missingDevice }
    return nil
  }
}
