import KCore
import TarwinCallKernel
import TarwinKernelCalls
import TarwinLaunchKernel
import TarwinMemoryKernel
import TarwinMM
import TarwinMMVirt
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall
import TarwinTaskCore

/// The lifecycle composition of a kernel machine (Tarwin §11). This wrapper
/// forwards every machine obligation to the architecture/memory machine under
/// it, except the four edges that belong to lifecycle composition:
///
/// - a process's first thread preparation admits the never-public process to
///   the lifecycle ledger before any handle to it can escape;
/// - a standing kick is collapsed into the registry's bounded worker queue and
///   still reaches the base scheduler;
/// - process termination retires memory-pressure membership and releases the
///   initial address space through the registry exactly once;
/// - memory footprint reports are charged to jetsam and job accounting by the
///   registry.
///
/// Processes the kernel chooses not to admit (kernel-internal ones, or a
/// process whose creation failed before its first thread preparation) use the
/// registry's unadmitted-image fallback, preserving the call layer's invariant
/// that every process's initial address space is released exactly once. The
/// base machine's own termination hook is therefore not part of the composed
/// machine: lifecycle is the owner of that edge for every process.
///
/// The registry and task space are pinned for the kernel's life. The base
/// machine is copied into each call context just as it would be without this
/// wrapper; the wrapper adds no mutable state of its own.
@safe
public struct LifecycleMachine<Base: MemoryCallMachine, Lock: KernelSleepLockBackend>: MemoryCallMachine {
  public typealias Copy = Base.Copy
  public typealias Word = Base.Word
  public typealias MemoryLock = Base.MemoryLock
  public typealias Translations = Base.Translations

  public let base: Base
  public let registry: UnsafeMutablePointer<TaskLifecycleRegistry<Lock>>
  public let tasks: UnsafeMutablePointer<KernelTaskSpace>

  // Invariant: `registry` and `tasks` are pinned for the life of the kernel.
  @_semantics("tarwin.context.any")
  public init(
    base: Base, registry: UnsafeMutablePointer<TaskLifecycleRegistry<Lock>>,
    tasks: UnsafeMutablePointer<KernelTaskSpace>
  ) {
    self.base = base
    unsafe self.registry = registry
    unsafe self.tasks = tasks
  }

  public var copy: Copy { base.copy }
  public var userRange: Range<UInt64> { base.userRange }
  @_semantics("tarwin.context.any")
  public var cpuSlot: Int { base.cpuSlot }
  public var threadSlot: Int { base.threadSlot }
  @_semantics("tarwin.context.any")
  public var translations: Translations { base.translations }

  /// Translation direction and memory-tag activation are properties of the
  /// architecture/memory machine beneath lifecycle. They are not lifecycle
  /// policy and must survive composition exactly, or a wrapped production
  /// machine would silently lose directed-fault maintenance and MTE copy
  /// validation even though its base machine provides both.
  @_semantics("tarwin.context.any")
  public var virtFaultDirector: UnsafePointer<VirtFaultDirector>? {
    unsafe base.virtFaultDirector
  }

  @_semantics("tarwin.context.any")
  public func userMemoryTaggingActive(
    for process: UnsafeMutablePointer<ProcessCallState>
  ) -> Bool {
    unsafe base.userMemoryTaggingActive(for: process)
  }

  public func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
    base.withWaitWord(address, width: width, body)
  }

  public func critical<R>(_ body: () -> R) -> R { base.critical(body) }

  @_semantics("tarwin.context.any")
  public func monotonic() -> UInt64 { base.monotonic() }

  @_semantics("tarwin.context.any")
  public func liveOwner32(encodedWord: UInt32) -> UInt64 {
    base.liveOwner32(encodedWord: encodedWord)
  }

  @_semantics("tarwin.context.any")
  public func schedule(_ event: AddressChange, deadline: UInt64) {
    base.schedule(event, deadline: deadline)
  }

  public func park(_ ticket: SleepTicket) -> WaitEnd { base.park(ticket) }

  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) { unsafe base.destroy(header) }

  public func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome {
    unsafe base.objectInfo(object, version: version, address: address, bytesAvailable: bytesAvailable)
  }

  @_semantics("tarwin.context.any")
  public func lastHandleClosed(koid: UInt64, kind: UInt32) {
    base.lastHandleClosed(koid: koid, kind: kind)
  }

  @_semantics("tarwin.context.any")
  public func invalidated(process: UInt64, name: UInt64) {
    base.invalidated(process: process, name: name)
  }

  @_semantics("tarwin.context.any")
  public func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
    unsafe base.signalsChanged(object)
  }

  /// A kick is level state. Queue the lifecycle half without sleeping, then
  /// forward the scheduler half unchanged; an unadmitted kernel process still
  /// has threads whose return gates must be rechecked.
  @_semantics("tarwin.context.any")
  public func kick(process: UnsafeMutablePointer<ProcessCallState>) {
    _ = unsafe registry.pointee.queueStandingSync(for: process)
    unsafe base.kick(process: process)
  }

  @_semantics("tarwin.context.any")
  public func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.stop(thread: thread, of: process)
  }

  public func exitCurrentThread(code: Int64) { base.exitCurrentThread(code: code) }

  /// The final task-space edge. For an admitted process the registry performs
  /// the exactly-once memory release and pressure retirement. For one outside
  /// the lifecycle registry (including rollback before first admission) its
  /// unadmitted-image fallback releases the prepared address space directly.
  @_semantics("tarwin.context.any")
  public func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
    _ = unsafe registry.pointee.terminatedReleasingUnadmittedImage(process: process)
  }

  /// The first machine preparation of a thread in a process is the latest
  /// creation edge at which the process still cannot have been published. Use
  /// it to admit the process: admission failure aborts the spawn before the
  /// caller's table can name the process, and later thread creations find the
  /// existing generation-tokenized record.
  public func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation {
    if unsafe registry.pointee.token(ofProcess: process) == nil {
      switch unsafe registry.pointee.admitCreated(process: process, tasks: tasks) {
      case .success:
        break
      case .failure(let failure):
        switch failure {
        case .invalidArgument, .duplicate, .duplicateAddressSpace, .invalidAddressSpace:
          return .invalidArgument
        case .tableFull, .pressureFull, .noStanding, .jobMemoryLimit:
          return .outOfMemory
        }
      }
    }
    return unsafe base.prepareThread(thread, launch: launch, of: process)
  }

  public func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.discardThread(thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.started(thread: thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult {
    unsafe base.apply(policy, toThread: thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func entitlements(of process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 {
    unsafe base.entitlements(of: process)
  }

  @_semantics("tarwin.context.any")
  public func placementEntropy() -> UInt64? { base.placementEntropy() }

  @_semantics("tarwin.context.sleepable")
  public func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? {
    unsafe base.acquireFileBacking(header)
  }

  @_semantics("tarwin.context.sleepable")
  public func releaseFileBacking(_ backing: MemoryFileBacking) {
    base.releaseFileBacking(backing)
  }

  @_semantics("tarwin.context.any")
  public func addressSpaceReleased(_ storage: AddressSpaceStorage, slot: Int) {
    // Lifecycle matches the completion to the exact retired generation before
    // the architecture/memory machine receives the storage back. The callback
    // runs under the memory lock, so this is spin-protected index work only.
    _ = unsafe registry.pointee.addressSpaceReleased(slot: slot)
    base.addressSpaceReleased(storage, slot: slot)
  }

  /// tarwin-mm calls this with its memory lock held. The registry performs
  /// only spin-protected bookkeeping here; its downstream pressure and job
  /// ledger operations are the any-context fixed-cost operations those
  /// packages define for this edge.
  @_semantics("tarwin.context.any")
  public func memoryFootprintChanged(slot: Int, addressSpace: UInt64, bytes: UInt64) {
    _ = unsafe registry.pointee.memoryFootprintChanged(
      slot: slot, addressSpace: addressSpace, bytes: bytes, tasks: tasks, machine: self)
  }

  @_semantics("tarwin.context.any")
  public func invalidateDeviceTranslations(
    device: UInt64, pasid: UInt32, base: UInt64, size: UInt64
  ) -> Bool {
    self.base.invalidateDeviceTranslations(
      device: device, pasid: pasid, base: base, size: size)
  }
}

/// Memory-pressure host composition (Tarwin §§11.5, 13.10, 14.5). The
/// wrapped machine keeps the kernel-specific halves — pressure-event
/// delivery, waiting-thread interruption, access collection and the
/// misconfiguration panic — while lifecycle owns the one half section 11
/// defines: exact jetsam termination and teardown of the process generation.
///
/// `terminateForMemory` accepts the termination through the task space,
/// sleeps until that generation's pressure membership is retired, then runs
/// the memory space's settle edge until the address-space completion has
/// returned through `addressSpaceReleased`. It therefore returns only when
/// the memory is gone, as `MemoryPressureHost` requires. A teardown refusal
/// is requeued by tarwin-mm and retried here; a machine that can never
/// revoke the translation is required by the memory contract to treat that
/// as an integrity failure rather than make this loop permanent.
extension LifecycleMachine: MemoryPressureHost where Base: MemoryPressureHost, Base.MemoryLock == Lock {
  @_semantics("tarwin.context.sleepable")
  public func deliverMemoryPressure(_ state: MemoryPressureState, toProcess koid: UInt64) -> Bool {
    base.deliverMemoryPressure(state, toProcess: koid)
  }

  @_semantics("tarwin.context.sleepable")
  public func terminateForMemory(_ koid: UInt64, reason: JetsamReason) -> Bool {
    guard let outcome = unsafe registry.pointee.terminateForMemoryWithToken(
      koid, reason: reason, tasks: tasks, machine: self)
    else { return false }
    guard outcome.accepted else { return false }
    unsafe registry.pointee.waitForRetirement(of: outcome.token)
    while !(unsafe registry.pointee.memoryTeardownComplete(of: outcome.token)) {
      // A teardown that could not be queued at the termination edge remains
      // exact pending work on the retired generation. Retry it before settling
      // rather than letting the record either leak silently or recycle early.
      _ = unsafe registry.pointee.releaseMemory(of: outcome.token)
      unsafe KernelMemorySpace<Lock>.settle(UnsafePointer(registry.pointee.memory), machine: self)
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public func reclamationWaitInterrupted() -> Bool {
    base.reclamationWaitInterrupted()
  }

  @_semantics("tarwin.context.sleepable")
  public func collectMemoryAccesses() -> Bool {
    base.collectMemoryAccesses()
  }

  @_semantics("tarwin.context.any")
  public func panicOnlySystemCriticalProcessesRemain() -> Never {
    base.panicOnlySystemCriticalProcessesRemain()
  }
}

extension LifecycleMachine: ProcessLaunchMachine where Base: ProcessLaunchMachine {
  public func prepareProcess(
    executable: UnsafePointer<ObjectHeader>, identity: TarwinObjectCalls.ProcessIdentity, stackSize: UInt64
  ) -> ProcessPreparation {
    unsafe base.prepareProcess(executable: executable, identity: identity, stackSize: stackSize)
  }

  public func discardProcess(_ image: ProcessImage) {
    base.discardProcess(image)
  }
}

/// The launch queue's machine edge belongs to the object, security and
/// Launcher-service owners beneath lifecycle. Forward it unchanged when the
/// base machine provides it. Without this conformance a lifecycle-composed
/// machine cannot instantiate `KernelLaunchContext`, even though the public
/// process-launch half and the service half are both part of section 11.
/// Preserving the refinement also keeps the required termination order
/// available: `LifecycleLaunchTerminationMachine` can make its cancellation
/// context over a complete outer machine that contains this value, settle
/// unanswered launches first and only then enter lifecycle's exactly-once
/// teardown.
extension LifecycleMachine: LaunchCallMachine where Base: LaunchCallMachine {
  public typealias Ports = Base.Ports

  @_semantics("tarwin.context.any")
  public func ports() -> Ports {
    base.ports()
  }

  public func permitsLaunch(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    unsafe base.permitsLaunch(of: process)
  }

  public func launchRequested() {
    base.launchRequested()
  }
}

extension LifecycleMachine: ThreadControlMachine where Base: ThreadControlMachine {
  public func yield() { base.yield() }
  public var threadPointer: UInt64 { base.threadPointer }
  public func setThreadPointer(_ value: UInt64) { base.setThreadPointer(value) }
}

/// Canonical task object information is a machine-capability refinement, not
/// an optional convenience wrapper. When the machine beneath lifecycle can
/// receive the pinned object together with the complete validated request,
/// lifecycle composition preserves that exact edge; when it cannot, this
/// wrapper deliberately does not synthesize a narrowed substitute that would
/// erase the evidence again.
extension LifecycleMachine: LifecycleTaskObjectInformationMachine
  where Base: LifecycleTaskObjectInformationMachine
{
  @_semantics("tarwin.context.any")
  public func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, request: TaskObjectInformationRequest
  ) -> ObjectInfoOutcome {
    unsafe base.objectInfo(object, request: request)
  }
}

extension LifecycleMachine: TaskUsageMachine where Base: TaskUsageMachine {
  @_semantics("tarwin.context.any")
  public func usage(ofProcess process: UnsafeMutablePointer<ProcessCallState>) -> ProcessUsage {
    unsafe base.usage(ofProcess: process)
  }

  @_semantics("tarwin.context.any")
  public func cpuTime(
    ofThread thread: UnsafePointer<ObjectHeader>,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64 {
    unsafe base.cpuTime(ofThread: thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func cpuTime(ofJob job: UnsafePointer<ObjectHeader>) -> UInt64 {
    unsafe base.cpuTime(ofJob: job)
  }
}

/// The fused-spawn machine edge is scheduler/address-space behavior beneath
/// lifecycle composition, not lifecycle policy. Forward it unchanged when the
/// base machine provides it; otherwise the wrapper would silently erase the
/// `KernelTaskContext` `ThreadSpawnContext` conformance the call composition
/// requires.
extension LifecycleMachine: ThreadSpawnMachine where Base: ThreadSpawnMachine {
  public var pageBytes: UInt64 { base.pageBytes }
  public var defaultStackBytes: UInt64 { base.defaultStackBytes }

  @_semantics("tarwin.context.sleepable")
  public func reserveThreadRegion(
    for thread: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadRegion {
    unsafe base.reserveThreadRegion(
      for: thread, guardBytes: guardBytes, stackBytes: stackBytes,
      controlBytes: controlBytes, of: process)
  }

  @_semantics("tarwin.context.sleepable")
  public func releaseThreadRegion(
    for thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe base.releaseThreadRegion(for: thread, of: process)
  }
}

/// Exception transport and crash recording are owned by the channel and
/// diagnostic machine beneath lifecycle. The wrapper deliberately performs no
/// lane routing or report transformation itself; dropping the refinement here
/// would make the exact `LifecycleExceptionObjectProjection` boundary
/// impossible to instantiate over an otherwise complete kernel machine.
extension LifecycleMachine: ExceptionMachine where Base: ExceptionMachine {
  @_semantics("tarwin.context.any")
  public func offerException(
    _ message: borrowing TarwinObject.ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool {
    unsafe base.offerException(message, exchange: exchange, lane: lane, to: handler)
  }

  @_semantics("tarwin.context.any")
  public func recordCrash(_ message: borrowing TarwinObject.ExceptionMessage) {
    base.recordCrash(message)
  }

  @_semantics("tarwin.context.any")
  public func recordCrash(
    _ message: borrowing TarwinObject.ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe base.recordCrash(message, of: process)
  }

  @_semantics("tarwin.context.any")
  public func sendCrashReport(
    _ message: borrowing TarwinObject.ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    unsafe base.sendCrashReport(message, to: reporter)
  }
}

extension LifecycleMachine: DebugBreakMachine where Base: DebugBreakMachine {
  @_semantics("tarwin.context.any")
  public func withCallerState(
    _ body: (
      _ address: UInt64, _ registers: UnsafeBufferPointer<UInt64>,
      _ backtrace: UnsafeBufferPointer<UInt64>
    ) -> Void
  ) {
    unsafe base.withCallerState(body)
  }
}

extension LifecycleMachine: CrashReporterMachine where Base: CrashReporterMachine {
  @_semantics("tarwin.context.any")
  public func permitsCrashReporter(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    unsafe base.permitsCrashReporter(of: process)
  }
}

extension LifecycleMachine: MemoryErrorMachine where Base: MemoryErrorMachine {
  @_semantics("tarwin.context.any")
  public func recordMemoryErrorCrash(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe base.recordMemoryErrorCrash(evidence, of: process)
  }

  @_semantics("tarwin.context.any")
  public func sendMemoryErrorReport(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    unsafe base.sendMemoryErrorReport(evidence, to: reporter)
  }
}

extension LifecycleMachine: SystemInfoMachine where Base: SystemInfoMachine {
  public var systemInfo: PublishedSystemInfo { base.systemInfo }
}

extension LifecycleMachine: PresenceCallMachine where Base: PresenceCallMachine {
  @_semantics("tarwin.context.any")
  public func forwardPresence(
    _ request: PresenceForward, words: UnsafeBufferPointer<UInt64>
  ) -> PresenceOutcome {
    unsafe base.forwardPresence(request, words: words)
  }
}
