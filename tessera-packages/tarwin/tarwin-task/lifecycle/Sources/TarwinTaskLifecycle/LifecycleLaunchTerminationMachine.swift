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

/// The complete task-lifecycle machine used when the kernel also serves the
/// Launcher queue (Tarwin §§11.1, 11.5). `LaunchTerminationMachine` owns the
/// same cancellation order for kernels without lifecycle composition, but
/// that deliberately small adapter cannot carry lifecycle's recursive machine
/// identity: footprint and memory-pressure termination must re-enter the task
/// space through a machine whose own `terminated` edge settles launches. This
/// composition provides that outer identity while leaving every non-recursive
/// edge in `LifecycleMachine` and the machine beneath it unchanged.
///
/// Termination is ordered by construction. This machine first settles
/// unanswered launch records through a launch context made over itself, then
/// calls the lifecycle machine's exactly-once process teardown. Jetsam
/// passes this outer value recursively to the task space and memory settle
/// edge; footprint enforcement takes the same order when the lifecycle worker
/// draining it is built over this same complete machine. Recursive object or
/// memory operations therefore keep every refinement of the composed kernel
/// machine. The value adds only the launch-space pointer needed for that
/// cancellation context; it does not duplicate object, queue or registry
/// state.
@safe
public struct LifecycleLaunchTerminationMachine<Base, Lock>: MemoryCallMachine, LaunchCallMachine
where Base: MemoryCallMachine, Base: LaunchCallMachine, Lock: KernelSleepLockBackend {
  public typealias Copy = Base.Copy
  public typealias Word = Base.Word
  public typealias MemoryLock = Base.MemoryLock
  public typealias Translations = Base.Translations
  public typealias Ports = Base.Ports

  public let lifecycle: LifecycleMachine<Base, Lock>
  public let launches: UnsafeMutablePointer<KernelLaunchSpace>

  /// `launches` is pinned for the kernel's life and is the same launch space
  /// used by the launch contexts composed over this machine. The object space
  /// is taken from `lifecycle.tasks` rather than supplied separately: launch
  /// records name handles in exactly that space, so the termination edge cannot
  /// be composed over a mismatched object owner.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    lifecycle: LifecycleMachine<Base, Lock>,
    launches: UnsafeMutablePointer<KernelLaunchSpace>
  ) {
    self.lifecycle = lifecycle
    unsafe self.launches = launches
  }

  public var copy: Copy { lifecycle.copy }
  public var userRange: Range<UInt64> { lifecycle.userRange }
  @_semantics("tarwin.context.any")
  public var cpuSlot: Int { lifecycle.cpuSlot }
  public var threadSlot: Int { lifecycle.threadSlot }
  @_semantics("tarwin.context.any")
  public var translations: Translations { lifecycle.translations }

  @_semantics("tarwin.context.any")
  public var virtFaultDirector: UnsafePointer<VirtFaultDirector>? {
    unsafe lifecycle.virtFaultDirector
  }

  @_semantics("tarwin.context.any")
  public func userMemoryTaggingActive(
    for process: UnsafeMutablePointer<ProcessCallState>
  ) -> Bool {
    unsafe lifecycle.userMemoryTaggingActive(for: process)
  }

  public func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
    lifecycle.withWaitWord(address, width: width, body)
  }

  public func critical<R>(_ body: () -> R) -> R { lifecycle.critical(body) }

  @_semantics("tarwin.context.any")
  public func monotonic() -> UInt64 { lifecycle.monotonic() }

  @_semantics("tarwin.context.any")
  public func liveOwner32(encodedWord: UInt32) -> UInt64 {
    lifecycle.liveOwner32(encodedWord: encodedWord)
  }

  @_semantics("tarwin.context.any")
  public func schedule(_ event: AddressChange, deadline: UInt64) {
    lifecycle.schedule(event, deadline: deadline)
  }

  public func park(_ ticket: SleepTicket) -> WaitEnd { lifecycle.park(ticket) }

  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) {
    unsafe lifecycle.destroy(header)
  }

  public func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome {
    unsafe lifecycle.objectInfo(
      object, version: version, address: address, bytesAvailable: bytesAvailable)
  }

  @_semantics("tarwin.context.any")
  public func lastHandleClosed(koid: UInt64, kind: UInt32) {
    lifecycle.lastHandleClosed(koid: koid, kind: kind)
  }

  @_semantics("tarwin.context.any")
  public func invalidated(process: UInt64, name: UInt64) {
    lifecycle.invalidated(process: process, name: name)
  }

  @_semantics("tarwin.context.any")
  public func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
    unsafe lifecycle.signalsChanged(object)
  }

  @_semantics("tarwin.context.any")
  public func kick(process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe lifecycle.kick(process: process)
  }

  @_semantics("tarwin.context.any")
  public func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe lifecycle.stop(thread: thread, of: process)
  }

  public func exitCurrentThread(code: Int64) { lifecycle.exitCurrentThread(code: code) }

  /// Settle unanswered launches before lifecycle teardown. The cancellation
  /// context is made over this outer machine rather than over the narrow
  /// launch adapter: object references retired by cancellation can therefore
  /// recurse through the same complete machine identity, including lifecycle,
  /// memory, exception, diagnostic and memory-pressure refinements. Only the
  /// ownership-arbitrated cancellation walk itself is launch behavior; the
  /// task space still makes this termination edge exactly once before the
  /// inner lifecycle teardown runs.
  @_semantics("tarwin.context.any")
  public func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
    var launch = unsafe KernelLaunchContext(
      calls: KernelCallContext(
        space: unsafe lifecycle.tasks.pointee.space, process: process, machine: self),
      tasks: lifecycle.tasks, launches: launches)
    _ = unsafe launch.cancelLaunches(of: process)
    unsafe lifecycle.terminated(process: process)
  }

  public func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation {
    unsafe lifecycle.prepareThread(thread, launch: launch, of: process)
  }

  public func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe lifecycle.discardThread(thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe lifecycle.started(thread: thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult {
    unsafe lifecycle.apply(policy, toThread: thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func entitlements(of process: UnsafeMutablePointer<ProcessCallState>) -> UInt64 {
    unsafe lifecycle.entitlements(of: process)
  }

  @_semantics("tarwin.context.any")
  public func placementEntropy() -> UInt64? { lifecycle.placementEntropy() }

  @_semantics("tarwin.context.sleepable")
  public func acquireFileBacking(_ header: UnsafePointer<ObjectHeader>) -> MemoryFileBacking? {
    unsafe lifecycle.acquireFileBacking(header)
  }

  @_semantics("tarwin.context.sleepable")
  public func releaseFileBacking(_ backing: MemoryFileBacking) {
    lifecycle.releaseFileBacking(backing)
  }

  @_semantics("tarwin.context.any")
  public func addressSpaceReleased(_ storage: AddressSpaceStorage, slot: Int) {
    lifecycle.addressSpaceReleased(storage, slot: slot)
  }

  /// Forward the footprint evidence to lifecycle's registry with this outer
  /// machine identity. The registry uses the machine for the object-space
  /// read epoch around accounting; limit enforcement itself is drained by the
  /// lifecycle worker, which a complete kernel builds over this same value so
  /// an over-limit process also has its unanswered launches settled before
  /// exactly-once teardown. The concrete composition returns the registry's
  /// accounting application as evidence; use through `MemoryCallMachine` may
  /// discard it because the memory-manager edge itself is complete without a
  /// reply.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func memoryFootprintChanged(
    slot: Int, addressSpace: UInt64, bytes: UInt64
  ) -> LifecycleFootprintApplication? {
    unsafe lifecycle.registry.pointee.memoryFootprintChanged(
      slot: slot, addressSpace: addressSpace, bytes: bytes,
      tasks: lifecycle.tasks, machine: self)
  }

  @_semantics("tarwin.context.any")
  public func invalidateDeviceTranslations(
    device: UInt64, pasid: UInt32, base: UInt64, size: UInt64
  ) -> Bool {
    lifecycle.invalidateDeviceTranslations(
      device: device, pasid: pasid, base: base, size: size)
  }

  @_semantics("tarwin.context.any")
  public func ports() -> Ports { lifecycle.ports() }

  public func permitsLaunch(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    unsafe lifecycle.permitsLaunch(of: process)
  }

  public func launchRequested() { lifecycle.launchRequested() }
}

extension LifecycleLaunchTerminationMachine: MemoryPressureHost
where Base: MemoryPressureHost, Base.MemoryLock == Lock {
  @_semantics("tarwin.context.sleepable")
  public func deliverMemoryPressure(_ state: MemoryPressureState, toProcess koid: UInt64) -> Bool {
    lifecycle.deliverMemoryPressure(state, toProcess: koid)
  }

  /// Jetsam termination is recursive task termination. Perform the same
  /// generation-tokenized lifecycle sequence as `LifecycleMachine`, but hand
  /// this outer machine to the task space and memory settle edge. Using the
  /// inner machine here would bypass launch settlement for exactly the
  /// process whose memory pressure made termination mandatory.
  @_semantics("tarwin.context.sleepable")
  public func terminateForMemory(_ koid: UInt64, reason: JetsamReason) -> Bool {
    guard let outcome = unsafe lifecycle.registry.pointee.terminateForMemoryWithToken(
      koid, reason: reason, tasks: lifecycle.tasks, machine: self)
    else { return false }
    guard outcome.accepted else { return false }
    unsafe lifecycle.registry.pointee.waitForRetirement(of: outcome.token)
    while !(unsafe lifecycle.registry.pointee.memoryTeardownComplete(of: outcome.token)) {
      _ = unsafe lifecycle.registry.pointee.releaseMemory(of: outcome.token)
      unsafe KernelMemorySpace<Lock>.settle(
        UnsafePointer(lifecycle.registry.pointee.memory), machine: self)
    }
    return true
  }

  @_semantics("tarwin.context.any")
  public func reclamationWaitInterrupted() -> Bool {
    lifecycle.reclamationWaitInterrupted()
  }

  @_semantics("tarwin.context.sleepable")
  public func collectMemoryAccesses() -> Bool {
    lifecycle.collectMemoryAccesses()
  }

  @_semantics("tarwin.context.any")
  public func panicOnlySystemCriticalProcessesRemain() -> Never {
    lifecycle.panicOnlySystemCriticalProcessesRemain()
  }
}

extension LifecycleLaunchTerminationMachine: ProcessLaunchMachine where Base: ProcessLaunchMachine {
  public func prepareProcess(
    executable: UnsafePointer<ObjectHeader>, identity: TarwinObjectCalls.ProcessIdentity, stackSize: UInt64
  ) -> ProcessPreparation {
    unsafe lifecycle.prepareProcess(executable: executable, identity: identity, stackSize: stackSize)
  }

  public func discardProcess(_ image: ProcessImage) {
    lifecycle.discardProcess(image)
  }
}

extension LifecycleLaunchTerminationMachine: ThreadControlMachine where Base: ThreadControlMachine {
  public func yield() { lifecycle.yield() }
  public var threadPointer: UInt64 { lifecycle.threadPointer }
  public func setThreadPointer(_ value: UInt64) { lifecycle.setThreadPointer(value) }
}

/// Launch termination composition is outside lifecycle, so it must retain
/// rather than narrow lifecycle's canonical task-information machine edge.
/// Recursive object operations made while launches are cancelled therefore see
/// the same complete object/request pair as any other use of the composed
/// machine.
extension LifecycleLaunchTerminationMachine: LifecycleTaskObjectInformationMachine
  where Base: LifecycleTaskObjectInformationMachine
{
  @_semantics("tarwin.context.any")
  public func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, request: TaskObjectInformationRequest
  ) -> ObjectInfoOutcome {
    unsafe lifecycle.objectInfo(object, request: request)
  }
}

extension LifecycleLaunchTerminationMachine: TaskUsageMachine where Base: TaskUsageMachine {
  @_semantics("tarwin.context.any")
  public func usage(ofProcess process: UnsafeMutablePointer<ProcessCallState>) -> ProcessUsage {
    unsafe lifecycle.usage(ofProcess: process)
  }

  @_semantics("tarwin.context.any")
  public func cpuTime(
    ofThread thread: UnsafePointer<ObjectHeader>,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> UInt64 {
    unsafe lifecycle.cpuTime(ofThread: thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func cpuTime(ofJob job: UnsafePointer<ObjectHeader>) -> UInt64 {
    unsafe lifecycle.cpuTime(ofJob: job)
  }
}

extension LifecycleLaunchTerminationMachine: ThreadSpawnMachine where Base: ThreadSpawnMachine {
  public var pageBytes: UInt64 { lifecycle.pageBytes }
  public var defaultStackBytes: UInt64 { lifecycle.defaultStackBytes }

  @_semantics("tarwin.context.sleepable")
  public func reserveThreadRegion(
    for thread: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadRegion {
    unsafe lifecycle.reserveThreadRegion(
      for: thread, guardBytes: guardBytes, stackBytes: stackBytes,
      controlBytes: controlBytes, of: process)
  }

  @_semantics("tarwin.context.sleepable")
  public func releaseThreadRegion(
    for thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe lifecycle.releaseThreadRegion(for: thread, of: process)
  }
}

extension LifecycleLaunchTerminationMachine: ExceptionMachine where Base: ExceptionMachine {
  @_semantics("tarwin.context.any")
  public func offerException(
    _ message: borrowing TarwinObject.ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool {
    unsafe lifecycle.offerException(message, exchange: exchange, lane: lane, to: handler)
  }

  @_semantics("tarwin.context.any")
  public func recordCrash(_ message: borrowing TarwinObject.ExceptionMessage) {
    lifecycle.recordCrash(message)
  }

  @_semantics("tarwin.context.any")
  public func recordCrash(
    _ message: borrowing TarwinObject.ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe lifecycle.recordCrash(message, of: process)
  }

  @_semantics("tarwin.context.any")
  public func sendCrashReport(
    _ message: borrowing TarwinObject.ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    unsafe lifecycle.sendCrashReport(message, to: reporter)
  }
}

extension LifecycleLaunchTerminationMachine: DebugBreakMachine where Base: DebugBreakMachine {
  @_semantics("tarwin.context.any")
  public func withCallerState(
    _ body: (
      _ address: UInt64, _ registers: UnsafeBufferPointer<UInt64>,
      _ backtrace: UnsafeBufferPointer<UInt64>
    ) -> Void
  ) {
    unsafe lifecycle.withCallerState(body)
  }
}

extension LifecycleLaunchTerminationMachine: CrashReporterMachine where Base: CrashReporterMachine {
  @_semantics("tarwin.context.any")
  public func permitsCrashReporter(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    unsafe lifecycle.permitsCrashReporter(of: process)
  }
}

extension LifecycleLaunchTerminationMachine: MemoryErrorMachine where Base: MemoryErrorMachine {
  @_semantics("tarwin.context.any")
  public func recordMemoryErrorCrash(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe lifecycle.recordMemoryErrorCrash(evidence, of: process)
  }

  @_semantics("tarwin.context.any")
  public func sendMemoryErrorReport(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    unsafe lifecycle.sendMemoryErrorReport(evidence, to: reporter)
  }
}

extension LifecycleLaunchTerminationMachine: SystemInfoMachine where Base: SystemInfoMachine {
  public var systemInfo: PublishedSystemInfo { lifecycle.systemInfo }
}

extension LifecycleLaunchTerminationMachine: PresenceCallMachine where Base: PresenceCallMachine {
  @_semantics("tarwin.context.any")
  public func forwardPresence(
    _ request: PresenceForward, words: UnsafeBufferPointer<UInt64>
  ) -> PresenceOutcome {
    unsafe lifecycle.forwardPresence(request, words: words)
  }
}
