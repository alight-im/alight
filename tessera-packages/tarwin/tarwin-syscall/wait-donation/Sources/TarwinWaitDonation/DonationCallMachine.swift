import TarwinCallKernel
import TarwinChannelCalls
import TarwinDiagnosticsKernel
import TarwinIPCChannels
import TarwinKernelCalls
import TarwinLaunchKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinStreamKernel
import TarwinSync
import TarwinSyscall
import TarwinTime
import TarwinTimeKernel
import TarwinWorkIntervalKernel

/// A `CallMachine` composition that makes wait donation an inseparable part
/// of scheduler wait-state publication rather than a second hand-paired edge.
///
/// The wait tables report every `.block`, `.move` and `.ready` through
/// `CallMachine.schedule` while their bucket lock is held. This wrapper first
/// gives that exact event to the pinned `WaitDonation` graph, with `waiter`
/// as the calling thread whose block edge the machine represents, and then
/// forwards the same event and deadline to the underlying scheduler machine.
/// Both halves therefore occur inside the same bucket critical section: a wake,
/// requeue, timeout or cancellation cannot interpose between the donation edge
/// and the scheduler state it accompanies. `WaitDonation` takes its graph lock
/// and releases it before the base machine is entered, preserving the lock
/// order of Tarwin §15.2 (wait bucket, donation graph, scheduler).
///
/// Scheduling-policy replacement is the one other edge with donation state:
/// after the base scheduler commits it, the wrapper reclassifies the target's
/// active wait edge before returning. Every unrelated `CallMachine`
/// requirement is forwarded unchanged. The provider refinement contracts are
/// forwarded conditionally as well, so wrapping a complete production machine
/// does not erase thread control, task usage, process creation, presence,
/// exception, crash, diagnostics, persistent crash-report, time,
/// work-interval, launch, stream or exception-channel capabilities. Machine
/// refinements owned by packages above the syscall layer — the IPC kernel's
/// port, channel, service and
/// timer machines, the memory kernel, the device, GPU, power and counter
/// machines — are outside this adapter's reach because the package may not
/// depend upward into them; the package owning such a refinement, or the
/// kernel composition itself, writes the same one-line conditional
/// forwarding extension in a module where the dependency direction is
/// legal.
///
/// The wrapper is deliberately a value like the machine it wraps: it owns
/// neither the donation storage nor scheduler storage and is cheap to
/// construct for one system-call activation.
@safe
public struct DonationCallMachine<Base: CallMachine, Scheduler: DonationScheduler>: CallMachine {
  public typealias Copy = Base.Copy
  public typealias Word = Base.Word

  /// The machine that owns user memory, timing, parking and object hooks.
  public let base: Base
  /// The kernel's pinned donation graph.
  private let donation: UnsafePointer<WaitDonation>
  /// The scheduler composition donation applies loans through.
  public let scheduler: Scheduler
  /// The kernel thread identity of the calling thread. Only `.block` uses it
  /// directly; move and completion edges recover the sleeper from the wait
  /// slot recorded when it blocked.
  public let waiter: UInt64

  /// Make one call-activation machine. `donation` must be pinned for the
  /// kernel's life and `waiter` must be the live thread identity this machine
  /// may put to sleep, in the same namespace as `liveOwner32`.
  @_semantics("tarwin.context.any")
  public init(
    base: Base, donation: UnsafePointer<WaitDonation>, scheduler: Scheduler, waiter: UInt64
  ) {
    self.base = base
    unsafe self.donation = donation
    self.scheduler = scheduler
    self.waiter = waiter
  }

  public var copy: Copy { base.copy }
  public var userRange: Range<UInt64> { base.userRange }
  @_semantics("tarwin.context.any") public var cpuSlot: Int { base.cpuSlot }
  public var threadSlot: Int { base.threadSlot }

  public func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
    base.withWaitWord(address, width: width, body)
  }

  public func critical<R>(_ body: () -> R) -> R {
    base.critical(body)
  }

  @_semantics("tarwin.context.any")
  public func monotonic() -> UInt64 {
    base.monotonic()
  }

  @_semantics("tarwin.context.any")
  public func liveOwner32(encodedWord: UInt32) -> UInt64 {
    base.liveOwner32(encodedWord: encodedWord)
  }

  /// Publish donation and scheduler state as one wait-table edge. Donation is
  /// updated first so that a completion never runs the owner with a loan its
  /// completed waiter no longer owes; the base machine then receives the exact
  /// same event before the bucket lock can be released.
  @_semantics("tarwin.context.any")
  public func schedule(_ event: AddressChange, deadline: UInt64) {
    unsafe donation.pointee.apply(event, thread: waiter, scheduler: scheduler)
    base.schedule(event, deadline: deadline)
  }

  public func park(_ ticket: SleepTicket) -> WaitEnd {
    base.park(ticket)
  }

  @_semantics("tarwin.context.any")
  public func destroy(_ header: UnsafePointer<ObjectHeader>) {
    unsafe base.destroy(header)
  }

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

  @_semantics("tarwin.context.any")
  public func kick(process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.kick(process: process)
  }

  @_semantics("tarwin.context.any")
  public func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.stop(thread: thread, of: process)
  }

  public func exitCurrentThread(code: Int64) {
    base.exitCurrentThread(code: code)
  }

  @_semantics("tarwin.context.any")
  public func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.terminated(process: process)
  }

  public func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation {
    unsafe base.prepareThread(thread, launch: launch, of: process)
  }

  public func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.discardThread(thread, of: process)
  }

  @_semantics("tarwin.context.any")
  public func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.started(thread: thread, of: process)
  }

  /// Forward one scheduling-policy replacement and, only when the scheduler
  /// committed it, reclassify every active wait edge the thread owns. This is
  /// the same atomic composition rule as wait-state publication: `apply` runs
  /// under the process and job-tree serialization, the donation graph leaf is
  /// entered after the scheduler mutation and before this edge returns, and no
  /// graph state can observe the new base class without repropagating it.
  @_semantics("tarwin.context.any")
  public func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult {
    let result = unsafe base.apply(policy, toThread: thread, of: process)
    if result == .ok {
      unsafe donation.pointee.classChanged(of: thread, scheduler: scheduler)
    }
    return result
  }
}

extension DonationCallMachine: ThreadControlMachine where Base: ThreadControlMachine {
  public func yield() {
    base.yield()
  }

  public var threadPointer: UInt64 { base.threadPointer }

  public func setThreadPointer(_ value: UInt64) {
    base.setThreadPointer(value)
  }
}

extension DonationCallMachine: CrashReporterMachine where Base: CrashReporterMachine {
  @_semantics("tarwin.context.any")
  public func permitsCrashReporter(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    unsafe base.permitsCrashReporter(of: process)
  }
}

extension DonationCallMachine: ExceptionMachine where Base: ExceptionMachine {
  @_semantics("tarwin.context.any")
  public func offerException(
    _ message: borrowing ExceptionMessage, exchange: UInt64, lane: ExceptionDestination,
    to handler: UnsafePointer<ObjectHeader>
  ) -> Bool {
    unsafe base.offerException(message, exchange: exchange, lane: lane, to: handler)
  }

  @_semantics("tarwin.context.any")
  public func recordCrash(_ message: borrowing ExceptionMessage) {
    base.recordCrash(message)
  }

  @_semantics("tarwin.context.any")
  public func recordCrash(
    _ message: borrowing ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe base.recordCrash(message, of: process)
  }

  @_semantics("tarwin.context.any")
  public func sendCrashReport(
    _ message: borrowing ExceptionMessage, to reporter: UnsafePointer<ObjectHeader>
  ) -> Bool {
    unsafe base.sendCrashReport(message, to: reporter)
  }
}

extension DonationCallMachine: PresenceCallMachine where Base: PresenceCallMachine {
  @_semantics("tarwin.context.any")
  public func forwardPresence(_ request: PresenceForward, words: UnsafeBufferPointer<UInt64>)
    -> PresenceOutcome
  {
    unsafe base.forwardPresence(request, words: words)
  }
}

extension DonationCallMachine: ProcessLaunchMachine where Base: ProcessLaunchMachine {
  public func prepareProcess(
    executable: UnsafePointer<ObjectHeader>, identity: ProcessIdentity, stackSize: UInt64
  ) -> ProcessPreparation {
    unsafe base.prepareProcess(executable: executable, identity: identity, stackSize: stackSize)
  }

  public func discardProcess(_ image: ProcessImage) {
    base.discardProcess(image)
  }
}

extension DonationCallMachine: SystemInfoMachine where Base: SystemInfoMachine {
  public var systemInfo: PublishedSystemInfo { base.systemInfo }
}

extension DonationCallMachine: TaskUsageMachine where Base: TaskUsageMachine {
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

extension DonationCallMachine: ThreadSpawnMachine where Base: ThreadSpawnMachine {
  public var pageBytes: UInt64 { base.pageBytes }
  public var defaultStackBytes: UInt64 { base.defaultStackBytes }

  @_semantics("tarwin.context.sleepable")
  public func reserveThreadRegion(
    for thread: UInt64, guardBytes: UInt64, stackBytes: UInt64, controlBytes: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadRegion {
    unsafe base.reserveThreadRegion(
      for: thread, guardBytes: guardBytes, stackBytes: stackBytes, controlBytes: controlBytes,
      of: process)
  }

  @_semantics("tarwin.context.sleepable")
  public func releaseThreadRegion(
    for thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    unsafe base.releaseThreadRegion(for: thread, of: process)
  }
}

extension DonationCallMachine: DebugBreakMachine where Base: DebugBreakMachine {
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

extension DonationCallMachine: MemoryErrorMachine where Base: MemoryErrorMachine {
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

extension DonationCallMachine: TimeCallMachine where Base: TimeCallMachine {
  @_semantics("tarwin.context.any")
  public func clockCounter() -> UInt64 {
    base.clockCounter()
  }

  @_semantics("tarwin.context.any")
  public func cpuTimeOfCurrentThread() -> UInt64 {
    base.cpuTimeOfCurrentThread()
  }

  @_semantics("tarwin.context.any")
  public func clocksChanged(_ clocks: SystemClocks, counter: UInt64) {
    base.clocksChanged(clocks, counter: counter)
  }
}

extension DonationCallMachine: WorkIntervalMachine where Base: WorkIntervalMachine {
  public func withScheduler<R>(_ body: () -> R) -> R {
    base.withScheduler(body)
  }

  @_semantics("tarwin.context.any")
  public func isScheduled(thread: UInt64) -> Bool {
    base.isScheduled(thread: thread)
  }

  @_semantics("tarwin.context.any")
  public func intervalChanged(_ interval: borrowing WorkInterval, now: UInt64) {
    base.intervalChanged(interval, now: now)
  }

  @_semantics("tarwin.context.any")
  public func memberLeft(thread: UInt64, now: UInt64) {
    base.memberLeft(thread: thread, now: now)
  }
}

extension DonationCallMachine: LaunchCallMachine where Base: LaunchCallMachine {
  @_semantics("tarwin.context.any")
  public func ports() -> Base.Ports {
    base.ports()
  }

  public func permitsLaunch(of process: UnsafeMutablePointer<ProcessCallState>) -> Bool {
    unsafe base.permitsLaunch(of: process)
  }

  public func launchRequested() {
    base.launchRequested()
  }
}

extension DonationCallMachine: StreamCallMachine where Base: StreamCallMachine {
  @_semantics("tarwin.context.any")
  public func ports() -> Base.Ports {
    base.ports()
  }

  @_semantics("tarwin.context.any")
  public func streamBuffer(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> Bool {
    unsafe base.streamBuffer(memory, bytes: bytes)
  }

  public func forwardStream(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, process: UInt64, stream: UInt64,
    port: UInt64
  ) -> StreamOutcome {
    unsafe base.forwardStream(number: number, words: words, process: process, stream: stream, port: port)
  }
}

extension DonationCallMachine: ExceptionChannelMachine where Base: ExceptionChannelMachine {
  public var exceptionScratch: UnsafeMutableRawBufferPointer { unsafe base.exceptionScratch }

  public func withExceptionChannel<R>(
    _ handler: UnsafePointer<ObjectHeader>,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) -> R
  ) -> R? {
    unsafe base.withExceptionChannel(handler, body)
  }
}

extension DonationCallMachine: DiagnosticsMachine where Base: DiagnosticsMachine {
  @_semantics("tarwin.context.any")
  public var callerMayTrace: Bool { base.callerMayTrace }

  @_semantics("tarwin.context.any")
  public func wakeLogReader() {
    base.wakeLogReader()
  }

  @_semantics("tarwin.context.any")
  public func wakeTraceReader() {
    base.wakeTraceReader()
  }
}

/// Crash-report storage is a machine capability beside rather than inside
/// `CallMachine`, but it is part of the same production composition surface:
/// the canonical exception and memory-error recording implementations are
/// available only when the machine preserves this conformance.
extension DonationCallMachine: KernelCrashReportMachine where Base: KernelCrashReportMachine {
  @_semantics("tarwin.context.any")
  public var crashReports: UnsafePointer<KernelCrashReportSpace> { unsafe base.crashReports }

  @_semantics("tarwin.context.any")
  public func wakeCrashReportReader() {
    base.wakeCrashReportReader()
  }

  @_semantics("tarwin.context.any")
  public func persistCrashReportStore() {
    base.persistCrashReportStore()
  }
}
