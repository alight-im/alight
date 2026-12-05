import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinKernelCalls
import TarwinObject
import TarwinSync
import TarwinSyscall

/// What the device calls need from the kernel besides the call machine: the
/// platform's access to one device's hardware. Every function runs under the
/// device lock with preemption disabled, so none may sleep, allocate or
/// reenter the device space. The values returned are handles onto pinned
/// platform state; the context uses each for one call and drops it.
public protocol DeviceCallMachine: CallMachine {
  associatedtype Config: SlotConfigSpace
  /// One type serves both control providers: their context protocols name
  /// the same associated type.
  associatedtype Hardware: DevicePowerHardware & DeviceResetHardware
  associatedtype Teardown: GroupTeardown
  /// Memory pinning and the translation unit of a group's domain (Tarwin
  /// §19.4). A machine that names none has no DMA: its slots carry no
  /// domain.
  associatedtype Dma: DeviceDmaHardware = NoDeviceDma
  /// The interrupt controller and interrupt remapping (Tarwin §18.2). A
  /// machine that names none delivers no interrupt to a driver.
  associatedtype Interrupts: DeviceInterruptHardware = NoDeviceInterrupts
  /// The firmware services of devices (Tarwin §19.2). A machine that names
  /// none mediates no firmware service: every `DeviceSlot.firmwareCall` is
  /// refused.
  associatedtype Firmware: DeviceFirmwareHardware = NoDeviceFirmware
  /// The mapping of doorbell pages into clients (Tarwin §22.3). A machine
  /// that names none grants no doorbell.
  associatedtype Doorbells: DeviceDoorbellHardware = NoDeviceDoorbells

  /// The filtered configuration space of `node` (Tarwin §19.2), or nil when
  /// the device has none.
  func configSpace(of node: RegistryNode) -> Config?
  /// The power and reset controls of `node`.
  func controlHardware(of node: RegistryNode) -> Hardware
  /// The page size register mappings are made in.
  @_semantics("tarwin.context.any") var registerPageBytes: UInt64 { get }
  /// Map `bytes` of device registers at the physical address `base` into
  /// `process`, at an address the kernel chooses, and answer that address
  /// (Tarwin §19.3). The mapping has the architecture's device memory
  /// attributes for `.register` (Device-nGnRE on aarch64, uncached on x64,
  /// I/O memory on rv64) and is write-combining for `.frameBuffer`; it is
  /// never executable, is made in that process only and can never be
  /// shared, inherited or remapped into another. It is recorded against
  /// `lease` before it becomes usable, so `Teardown.revokeMaps` of the
  /// lease's group removes it. The span is page-aligned and inside one
  /// enumerated aperture of the leased device. Either the whole span is
  /// mapped or nothing is.
  func mapRegisters(
    lease: GroupLease, process: UnsafePointer<ObjectHeader>, base: UInt64, bytes: UInt64,
    cache: DeviceCache
  ) -> MmioMapOutcome
  /// Attach every member of `group` to a fresh IOMMU domain and establish
  /// interrupt remapping for (group, epoch); false leaves nothing attached.
  func isolate(group: UInt64, epoch: UInt64) -> Bool
  /// The teardown of a revoked group: mask and drain its interrupts, revoke
  /// its register mappings, retire its DMA, reset it (Tarwin §19.6 step 1).
  /// On a machine with DMA, `retireDma` stops the group's devices from
  /// issuing requests and drains those in flight; the device space then
  /// retires the domain's mappings through `dma()` before `reset` runs.
  func teardown() -> Teardown
  /// The DMA hardware, a handle used for one call like the others.
  func dma() -> Dma
  /// The interrupt hardware, a handle used for one call like the others.
  func interrupts() -> Interrupts
  /// The firmware binding, a handle used for one call like the others.
  func firmware() -> Firmware
  /// The doorbell mapping, a handle used for one call like the others.
  func doorbells() -> Doorbells
  /// Append a configuration access to the device recordings of its lease
  /// (Tarwin §33). Called outside the device lock.
  func recordConfig(lease: GroupLease, payload: DeviceRecordingPayload)
  /// A slot object now stands for `lease`; `koid` is the object's. A
  /// machine with transparent driver restart (Tarwin §19.6) admits the
  /// lease to its `KernelDeviceRestarts` here. Called outside the device
  /// lock, before the creator's handle is installed.
  func slotCreated(lease: GroupLease, koid: UInt64)
  /// A device-area diagnostic outside driver restart (Tarwin §35): today
  /// exactly the `TARWIN-D0001` coverage refusal, raised once per refused
  /// creation when the node's device is in no IOMMU group and so can never
  /// be granted (DV-004). Called outside the device lock; it must not
  /// sleep, allocate or reenter the device space. Rate limiting and the
  /// binary or log encoding belong to the trace composition this hands the
  /// typed event to.
  func reportDeviceDiagnostic(_ diagnostic: DeviceDiagnostic)
}

extension DeviceCallMachine {
  @_semantics("tarwin.context.any")
  public func slotCreated(lease: GroupLease, koid: UInt64) {}
  @_semantics("tarwin.context.any")
  public func reportDeviceDiagnostic(_ diagnostic: DeviceDiagnostic) {}
}

/// A machine that maps no device registers: every `MmioRange.map` is
/// refused. A machine that maps them implements both members.
extension DeviceCallMachine {
  @_semantics("tarwin.context.any")
  public var registerPageBytes: UInt64 { 0 }
  @_semantics("tarwin.context.any")
  public func mapRegisters(
    lease: GroupLease, process: UnsafePointer<ObjectHeader>, base: UInt64, bytes: UInt64,
    cache: DeviceCache
  ) -> MmioMapOutcome { .unsupported }
}

extension DeviceCallMachine where Dma == NoDeviceDma {
  @_semantics("tarwin.context.any")
  public func dma() -> NoDeviceDma { NoDeviceDma() }
}

extension DeviceCallMachine where Interrupts == NoDeviceInterrupts {
  @_semantics("tarwin.context.any")
  public func interrupts() -> NoDeviceInterrupts { NoDeviceInterrupts() }
}

@_semantics("tarwin.context.any")
func failure(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 5)) }

/// The kernel's side of the `DeviceSlot` providers of TarwinDevice: it
/// resolves a slot name in the calling process's table inside the object
/// space's read epoch, and runs the operation on the device the slot object
/// leases, under the device lock. A kernel registers the providers over it:
///
///     DeviceConfigCalls(devices)
///     DevicePowerCall(devices)
///     DeviceResetCall(devices)
///     MmioCalls(devices)
///     SlotDomainCall(devices)
///     DmaCreateCall(devices)
///     InterruptsCalls(devices)
///     InterruptCompleteCall(devices)
///     FirmwareCalls(devices)
///     DoorbellGrantCall(devices)
///
/// The kernel's `CallMachine` routes a `DeviceSlot`, `MmioRange`,
/// `Interrupt`, `IommuDomain` and `DmaBuffer` to the space: `destroy`
/// to `KernelDeviceSpace.destroy` and `lastHandleClosed` to
/// `KernelDeviceSpace.lastHandleClosed`. The revocation those queue is
/// carried out by the next device call and by `settle` from the timer tick.
@safe
public struct KernelDeviceContext<M: DeviceCallMachine> {
  public var calls: KernelCallContext<M>
  public let devices: UnsafePointer<KernelDeviceSpace>
  /// The most pending revocations one call attempts before it returns.
  public let settleLimit: Int

  /// `devices` is pinned kernel storage that outlives the call, built over
  /// the object space `calls` uses.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, devices: UnsafePointer<KernelDeviceSpace>, settleLimit: Int = 16
  ) {
    self.calls = calls
    unsafe self.devices = devices
    self.settleLimit = settleLimit
  }

  /// Carry out pending slot revocations, at most `settleLimit` attempts. The
  /// caller holds no handle-table lock.
  // Invariant: `devices` is the pinned storage the initializer was promised.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func settle() -> Int {
    guard unsafe devices.pointee.pendingCount != 0 else { return 0 }
    var teardown = calls.machine.teardown()
    var dma = calls.machine.dma()
    var doorbells = calls.machine.doorbells()
    let calls = self.calls
    return unsafe devices.pointee.settle(
      limit: settleLimit, cpu: calls.machine.cpuSlot, teardown: &teardown, dma: &dma,
      doorbells: &doorbells, signal: { unsafe publishDeviceSignals(calls, $0) },
      dispose: { header in
        var calls = calls
        calls.withRead { _, lifecycle in unsafe lifecycle.retire(header) }
      })
  }

  /// Create the `DeviceSlot` of the registry node `node` for a driver
  /// process and install its handle in the caller's table (Tarwin §19.2).
  /// `root` names the caller's `DeviceRoot` resource, whose authority is its
  /// registered identity and no right bit; `driver` names the driver's
  /// process with `MANAGE`. The slot's operations then
  /// answer only that process, to which the caller transfers the handle.
  /// Returns the new name, or: 2 a name is invalid, 3 a name is of the
  /// wrong type, 4 a right is missing or the resource is not `DeviceRoot`,
  /// 10 the node is in no IOMMU group and can never have a slot, 20 no node
  /// has that identifier, 22 the node cannot be assigned now (its group is
  /// assigned or still torn down, could not be isolated, or the machine is
  /// being reconciled), 30 no slot object or handle is free.
  // Invariant: `devices` and the process state are the pinned storage the
  // initializers were promised. Each pinned header is referenced until its
  // grant is dropped; a fresh slot is the caller's alone until its handle is
  // installed.
  public mutating func createSlot(root: UInt64, node: UInt64, driver: UInt64) -> CallResult {
    let devices = unsafe self.devices
    let machine = calls.machine
    settle()
    var failed: CallResult? = nil
    var authority: DeviceRootAuthority? = nil
    var process: UInt64 = 0
    calls.withRead { reader, lifecycle in
      switch reader.pinWithinEpoch(root, kind: TarwinKind.resource, need: 0) {
      case .invalidHandle: failed = failure(2)
      case .wrongType: failed = failure(3)
      case .accessDenied: failed = failure(4)
      case .found(let grant):
        unsafe authority = devices.pointee.authority(resource: grant.header)
        unsafe grant.drop { unsafe lifecycle.retire($0) }
        if authority == nil { failed = failure(4) }
      }
      guard failed == nil else { return }
      switch reader.pinWithinEpoch(driver, kind: TarwinKind.process, need: TarwinRights.manage) {
      case .invalidHandle: failed = failure(2)
      case .wrongType: failed = failure(3)
      case .accessDenied: failed = failure(4)
      case .found(let grant):
        unsafe process = grant.header.pointee.koid
        unsafe grant.drop { unsafe lifecycle.retire($0) }
      }
    }
    if let failed { return failed }
    guard let authority else { return failure(4) }
    let job = unsafe calls.process.pointee.job
    var made = unsafe devices.pointee.createSlot(
      authority, node: node, process: process, ownerJob: job,
      isolate: { machine.isolate(group: $0, epoch: $1) },
      geometry: { machine.dma().geometry(group: $0, epoch: $1) })
    if made == .exhausted {
      // The pool may only be waiting for readers to leave: one call starts
      // a grace period, the next ends it.
      unsafe devices.pointee.reclaim()
      unsafe devices.pointee.reclaim()
      unsafe made = devices.pointee.createSlot(
        authority, node: node, process: process, ownerJob: job,
        isolate: { machine.isolate(group: $0, epoch: $1) },
      geometry: { machine.dma().geometry(group: $0, epoch: $1) })
    }
    let slot: Int
    switch made {
    case .created(let index): slot = index
    case .exhausted: return failure(30)
    case .missing: return failure(20)
    case .unassignable:
      // The device is in no IOMMU group, so it can never be isolated and
      // never granted: TARWIN-D0001 (Tarwin §35). One creation call reaches
      // this answer at most once, retried or not, and the space has already
      // released the device lock, so the report is exactly one event per
      // refused creation outside every lock.
      machine.reportDeviceDiagnostic(
        DeviceDiagnostic(code: .deviceWithoutIommuCoverage, group: 0, epoch: 0, node: node))
      return failure(10)
    case .refused: return failure(22)
    }
    let header = unsafe devices.pointee.header(of: slot)
    if let lease = unsafe devices.pointee.lease(of: header) {
      unsafe machine.slotCreated(lease: lease, koid: header.pointee.koid)
    }
    let result = calls.withWriter { table, lifecycle -> CallResult in
      let result: CallResult
      switch unsafe table.install(header, rights: KernelDeviceSpace.slotRights) {
      case .installed(let name): result = CallResult(first: name)
      case .limit: result = failure(30)
      case .invalidHandle: result = failure(2)
      case .accessDenied: result = failure(4)
      }
      unsafe devices.pointee.publish(slot, retire: { unsafe lifecycle.retire($0) })
      return result
    }
    settle()
    return result
  }

  // The parts the three provider contexts share.

  // Invariant: The process state is the pinned storage the call context was
  // promised.
  @_semantics("tarwin.context.any")
  func pin(_ visit: (UInt64, HandleReadView) -> PinResult) -> PinResult {
    settle()
    var calls = self.calls
    let process = unsafe calls.process.pointee.koid
    // The pin is move-only and the epoch's closure returns copyable values,
    // so it leaves through a captured slot.
    var pinned: PinResult? = nil
    calls.withRead { reader, _ in pinned = visit(process, reader) }
    return pinned.take() ?? .invalidHandle
  }

  // Invariant: The header is the one whose last reference the provider just
  // released.
  @_semantics("tarwin.context.any")
  mutating func release(_ header: UnsafePointer<ObjectHeader>) {
    calls.withRead { _, lifecycle in unsafe lifecycle.retire(header) }
    settle()
  }
}

/// An interrupt object's signal word changed: wake its `Object.wait`
/// sleepers, then hand it to its `Object.waitAsync` observers, the port a
/// driver bound the interrupt to (Tarwin §18.2 rule 1). The kernel's
/// interrupt handler passes this as the `notify` of
/// `KernelDeviceSpace.deliver`.
// Invariant: The caller holds a reference to `object`, or the space does.
@_semantics("tarwin.context.any")
public func publishDeviceSignals<M: CallMachine>(
  _ calls: KernelCallContext<M>, _ object: UnsafePointer<ObjectHeader>
) {
  let machine = calls.machine
  _ = unsafe wakeObjectWaiters(
    calls.objectWaits, object: object, change: { machine.schedule($0, deadline: .max) })
  unsafe machine.signalsChanged(object)
}

extension KernelDeviceContext: SlotConfigContext {
  public func pinCaller(_ visit: (UInt64, HandleReadView) -> PinResult) -> PinResult { pin(visit) }

  // Invariant: Handed on to `release` under the provider's contract.
  public mutating func retire(_ header: UnsafePointer<ObjectHeader>) { unsafe release(header) }

  public mutating func recordConfig(lease: GroupLease, payload: DeviceRecordingPayload) {
    calls.machine.recordConfig(lease: lease, payload: payload)
  }

  /// A revoked slot, a device that left the machine and a machine being
  /// reconciled all answer `fault`, without touching hardware.
  // Invariant: `devices` is the pinned storage the initializer was promised;
  // the provider holds a reference to the header.
  public mutating func withConfig(
    _ header: UnsafePointer<ObjectHeader>,
    _ visit: (GroupLease, DeviceSlotState, inout M.Config) -> ConfigReply
  ) -> ConfigReply {
    let machine = calls.machine
    return unsafe devices.pointee.withSlot(header) { lease, state, node, _, _ in
      guard var space = machine.configSpace(of: node) else { return .unsupported }
      return visit(lease, state, &space)
    } ?? .fault
  }
}

extension KernelDeviceContext: SlotPowerContext {
  // Invariant: As for `withConfig`.
  public mutating func withPower(
    _ header: UnsafePointer<ObjectHeader>,
    _ visit: (UInt64, DeviceSlotState, UInt8, inout DevicePowerController, inout M.Hardware) ->
      DeviceControlReply
  ) -> DeviceControlReply {
    let machine = calls.machine
    return unsafe devices.pointee.withSlot(header) { lease, state, node, power, reset in
      // A device that does not report D0 has no power states to move between.
      guard var controller = power else { return .completion(.unsupported) }
      // Power and reset serialize across their asynchronous completion: a
      // reset that is still in flight owns the function's configuration
      // header, so no logical power transition may begin or continue.
      guard reset.pending == nil else { return .completion(.busy) }
      var hardware = machine.controlHardware(of: node)
      let reply = visit(lease.epoch, state, node.device.powerStates, &controller, &hardware)
      power = controller
      return reply
    } ?? .fault
  }
}

extension KernelDeviceContext: SlotResetContext {
  // Invariant: As for `withConfig`.
  public mutating func withReset(
    _ header: UnsafePointer<ObjectHeader>,
    _ visit: (UInt64, DeviceSlotState, inout DeviceResetController, inout M.Hardware) ->
      DeviceControlReply
  ) -> DeviceControlReply {
    let machine = calls.machine
    return unsafe devices.pointee.withSlot(header) { lease, state, node, power, reset in
      // A pending logical power transition can be in its power-domain phase
      // before the first bus write, so hardware evidence alone is too late.
      // The serialized controllers are the exclusion evidence.
      guard power?.pendingTarget == nil else { return .completion(.busy) }
      var hardware = machine.controlHardware(of: node)
      return visit(lease.epoch, state, &reset, &hardware)
    } ?? .fault
  }
}

extension KernelDeviceContext: MmioCallContext {
  /// `DeviceSlot.mmioRanges` (Tarwin §19.2): install handles to the slot's
  /// range objects in the caller's table. The names are written to the
  /// caller's array after the table and device locks are released, so the
  /// copy may fault and be retried like any other; when it fails for good
  /// the names are closed again and nothing was published.
  // Invariant: `devices` and the process state are the pinned storage the
  // initializers were promised. The scratch bytes are this frame's.
  public mutating func withLockedMmioRanges(_ query: SlotMmioRangesQuery) -> CallResult {
    settle()
    let devices = unsafe self.devices
    let owner = unsafe calls.process.pointee.koid
    var names = InlineArray<16, UInt64>(repeating: 0)
    var count = 0
    var address: UInt64 = 0
    var result = calls.withWriter { table, _ in
      unsafe devices.pointee.withInventory { registry, lookup in
        unsafe query.issue(owner: owner, table: &table, registry: registry, lookup: lookup) {
          to, bytes in
          address = to
          count = min(bytes.count / 8, 16)
          for index in 0..<count {
            unsafe names[index] = bytes.loadUnaligned(fromByteOffset: index * 8, as: UInt64.self)
          }
          return true
        }
      }
    }
    if result.status == 0, count != 0 {
      let copied = withUnsafeBytes(of: &names) { bytes in
        unsafe calls.writeBytes(
          to: address, from: UnsafeRawBufferPointer(rebasing: bytes[..<(count * 8)]))
      }
      if !copied {
        result = calls.withWriter { table, lifecycle in
          withUnsafeBytes(of: &names) { bytes in
            unsafe query.revert(
              names: UnsafeRawBufferPointer(rebasing: bytes[..<(count * 8)]), in: &table
            ) { unsafe lifecycle.retire($0) }
          }
        }
      }
    }
    settle()
    return result
  }

  /// `MmioRange.map` (Tarwin §19.3): map part of one register region into
  /// the calling driver. The checks and the machine's mapping run under the
  /// device lock, so the mapping is made before the group's revocation and
  /// removed by it, or not made.
  // Invariant: As for `withLockedMmioRanges`; the pinned header is
  // referenced until its grant is dropped.
  public mutating func withLockedMmioMap(_ query: SlotMmioMapQuery) -> CallResult {
    let devices = unsafe self.devices
    let machine = calls.machine
    let owner = unsafe calls.process.pointee.koid
    let process = unsafe calls.process.pointee.header
    switch pin({ _, reader in query.pin(reader) }) {
    case .invalidHandle: return failure(2)
    case .wrongType: return failure(3)
    case .accessDenied: return failure(4)
    case .found(let grant):
      let header = unsafe grant.header
      let result = unsafe devices.pointee.withBinding { registry, lookup in
        let lease = unsafe lookup(header)?.lease
        return unsafe query.map(
          header, owner: owner, process: process, registry: registry,
          pageSize: machine.registerPageBytes, lookup: lookup
        ) { process, base, bytes, cache in
          guard let lease else { return .unsupported }
          return unsafe machine.mapRegisters(
            lease: lease, process: process, base: base, bytes: bytes, cache: cache)
        }
      }
      unsafe grant.drop { unsafe release($0) }
      return result
    }
  }
}

extension KernelDeviceContext {
  /// Resolve the registered DeviceRoot resource `root` in the caller's table.
  /// The authority value is proof for the device lock; it carries no right bit
  /// because the resource itself is the authority (Tarwin §9.4).
  // Invariant: `devices` is the pinned storage the initializer was promised.
  @_semantics("tarwin.context.any")
  fileprivate mutating func deviceRootAuthority(
    _ root: UInt64
  ) -> (authority: DeviceRootAuthority?, failure: CallResult?) {
    let devices = unsafe self.devices
    var authority: DeviceRootAuthority? = nil
    var failed: CallResult? = nil
    calls.withRead { reader, lifecycle in
      switch reader.pinWithinEpoch(root, kind: TarwinKind.resource, need: 0) {
      case .invalidHandle: failed = failure(2)
      case .wrongType: failed = failure(3)
      case .accessDenied: failed = failure(4)
      case .found(let grant):
        unsafe authority = devices.pointee.authority(resource: grant.header)
        unsafe grant.drop { unsafe lifecycle.retire($0) }
        if authority == nil { failed = failure(4) }
      }
    }
    return (authority, failed)
  }
}

extension KernelDeviceContext: DeviceRootCallContext {
  /// `DeviceRoot.change` (Tarwin §19.1): the manager's snapshot/delta
  /// summary. The registry lock is held only while the small answer is made.
  // Invariant: `devices` is the pinned storage the initializer was promised.
  public mutating func change(root: UInt64, after: UInt64) -> CallResult {
    settle()
    let resolved = deviceRootAuthority(root)
    if let failure = resolved.failure { return failure }
    guard let authority = resolved.authority else { return failure(4) }
    let result = unsafe devices.pointee.withRegistry(authority) { registry in
      DeviceRootChangeQuery(after: after).answer(deviceRoot: true, registry: registry)
    }
    settle()
    return result
  }

  /// `DeviceRoot.snapshotNode`: copy one fixed node record out of the exact
  /// revision `change` answered. The record is built under the registry lock
  /// and copied to user memory after the lock is released.
  // Invariant: `words` is this frame's kernel storage; the user address only
  // reaches the call context's fault-recoverable copy.
  public mutating func snapshotNode(
    root: UInt64, revision: UInt64, index: UInt64, output: UInt64
  ) -> CallResult {
    settle()
    let resolved = deviceRootAuthority(root)
    if let failure = resolved.failure { return failure }
    guard let authority = resolved.authority else { return failure(4) }
    var words = InlineArray<64, UInt64>(repeating: 0)
    let query = DeviceRootSnapshotNodeQuery(revision: revision, index: index, output: output)
    let code = unsafe devices.pointee.withRegistry(authority) { registry in
      query.encode(deviceRoot: true, registry: registry, into: &words)
    }
    guard code == 0 else {
      settle()
      return failure(code)
    }
    let copied = withUnsafeBytes(of: &words) { bytes in
      unsafe calls.writeBytes(
        to: output,
        from: UnsafeRawBufferPointer(rebasing: bytes[..<DeviceRootRecord.nodeBytes]))
    }
    settle()
    return copied ? CallResult() : failure(1)
  }

  /// `DeviceRoot.changeEvent`: copy one fixed event record out of the exact
  /// delta `change` answered, under the same revision discipline as a node.
  // Invariant: As for `snapshotNode`.
  public mutating func changeEvent(
    root: UInt64, revision: UInt64, index: UInt64, output: UInt64
  ) -> CallResult {
    settle()
    let resolved = deviceRootAuthority(root)
    if let failure = resolved.failure { return failure }
    guard let authority = resolved.authority else { return failure(4) }
    var words = InlineArray<66, UInt64>(repeating: 0)
    let query = DeviceRootChangeEventQuery(revision: revision, index: index, output: output)
    let code = unsafe devices.pointee.withRegistry(authority) { registry in
      query.encode(deviceRoot: true, registry: registry, into: &words)
    }
    guard code == 0 else {
      settle()
      return failure(code)
    }
    let copied = withUnsafeBytes(of: &words) { bytes in
      unsafe calls.writeBytes(
        to: output,
        from: UnsafeRawBufferPointer(rebasing: bytes[..<DeviceRootRecord.eventBytes]))
    }
    settle()
    return copied ? CallResult() : failure(1)
  }
}
