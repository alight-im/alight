import KCore
import TarwinPanic
import TarwinPanicEntry

// Tarwin §30.2: the linked kernel's watchdog and lockup entries.
//
// `TarwinPanic` owns the mechanisms: `LockupDetector` decides whether a CPU
// has stopped scheduling or taking interrupts, and `WatchdogServicer` feeds
// the platform watchdog only while scheduling decisions continue. This
// module holds the one instance of them a kernel image has, in memory the
// boot path hands over, and gives the scheduler, timer and interrupt paths
// fixed symbols to call. Integration is then a linking exercise: the
// composition forwards those calls and supplies the hardware through the
// `tarwin_watchdog_platform_*` symbols below.
//
// Every platform symbol is called with interrupts masked or from the
// watchdog thread according to the entry that reaches it, must be callable
// in any context, and must neither block nor allocate.

// MARK: What the composition links in

/// The longest timeout the platform watchdog can count, in nanoseconds.
@_extern(c, "tarwin_watchdog_platform_maximum_timeout")
@_semantics("tarwin.context.any")
func platformMaximumTimeout() -> UInt64
/// Arm the platform watchdog. Unless serviced it resets the machine
/// `timeout` nanoseconds from now.
@_extern(c, "tarwin_watchdog_platform_start")
@_semantics("tarwin.context.any")
func platformStart(_ timeout: UInt64) -> Bool
/// Restart the platform watchdog's countdown.
@_extern(c, "tarwin_watchdog_platform_service")
@_semantics("tarwin.context.any")
func platformService() -> Bool
/// Stop the platform watchdog for suspend, or false when it cannot stop.
@_extern(c, "tarwin_watchdog_platform_stop")
@_semantics("tarwin.context.any")
func platformStop() -> Bool
/// Report a lockup on a debug image. `kind` is 1 for a soft lockup and 2
/// for a hard one. Release images panic instead of calling this.
@_extern(c, "tarwin_watchdog_platform_lockup_report")
@_semantics("tarwin.context.any")
func platformLockupReport(
  _ kind: UInt8, _ cpu: UInt32, _ observer: UInt32, _ stalledNanoseconds: UInt64)

/// The composition's hardware watchdog behind `PlatformWatchdog`.
struct LinkedWatchdogHardware: PlatformWatchdog {
  @_semantics("tarwin.context.any")
  var maximumTimeoutNanoseconds: UInt64 { platformMaximumTimeout() }
  @_semantics("tarwin.context.any")
  mutating func start(timeoutNanoseconds: UInt64) -> Bool {
    platformStart(timeoutNanoseconds)
  }
  @_semantics("tarwin.context.any")
  mutating func service() -> Bool { platformService() }
  @_semantics("tarwin.context.any")
  mutating func stop() -> Bool { platformStop() }
}

/// What `installWatchdogEntry` builds at the head of the storage it is
/// given. The detector's slots and bitmap follow the installation in the
/// same storage.
struct WatchdogInstallation: ~Copyable {
  let detector: LockupDetector
  var servicer: WatchdogServicer<LinkedWatchdogHardware>

  /// Nil when the platform watchdog cannot count the policy's timeout.
  @_semantics("tarwin.context.any")
  init?(detector: consuming LockupDetector, policy: WatchdogPolicy) {
    guard let servicer = WatchdogServicer(hardware: LinkedWatchdogHardware(), policy: policy)
    else { return nil }
    self.detector = detector
    self.servicer = servicer
  }
}

/// Written once by `installWatchdogEntry`, on the boot CPU, before another
/// CPU is started; starting a CPU orders that write before everything the
/// CPU does. Read-only as a pointer from then on.
nonisolated(unsafe) var watchdogInstallation: UnsafeMutablePointer<WatchdogInstallation>? = nil

@_semantics("tarwin.context.any")
private func aligned(_ value: Int, to alignment: Int) -> Int {
  let remainder = value % alignment
  return remainder == 0 ? value : value + alignment - remainder
}

/// The placement of the detector's storage after the installation.
@_semantics("tarwin.context.any")
private func watchdogLayout(cpuCount: UInt32) -> (slots: Int, bitmap: Int, total: Int)? {
  guard cpuCount > 0, cpuCount <= 4096 else { return nil }
  let slotOffset = aligned(MemoryLayout<WatchdogInstallation>.stride, to: 64)
  let slotBytes = MemoryLayout<LockupSlot>.stride * Int(cpuCount)
  let bitmapOffset = aligned(slotOffset + slotBytes, to: MemoryLayout<KernelAtomicUInt64>.alignment)
  let bitmapBytes =
    MemoryLayout<KernelAtomicUInt64>.stride * LockupDetector.bitmapWords(cpuCount: cpuCount)
  return (slotOffset, bitmapOffset, bitmapOffset + bitmapBytes)
}

/// Bytes of pinned storage `installWatchdogEntry` needs for `cpuCount`.
@_semantics("tarwin.context.any")
public func watchdogEntryBytesRequired(cpuCount: UInt32) -> Int? {
  watchdogLayout(cpuCount: cpuCount)?.total
}

/// Give the watchdog entries their state: one lockup detector and one
/// hardware-watchdog servicer, built in `storage`. Call once from the boot
/// CPU before any other CPU starts. `storage` must be 64-byte aligned, at
/// least `watchdogEntryBytesRequired(cpuCount:)` long, used by nothing else,
/// and stay mapped and pinned for the life of the kernel. False, with the
/// entries not installed, when the storage does not fit, the entries are
/// already installed, or the platform watchdog cannot count the policy's
/// timeout.
///
/// The detector's and servicer's concurrent rules are the mechanisms' own:
/// heartbeats and checks may run on every CPU at once; watchdog arming,
/// servicing and suspend/resume are the one watchdog thread's and power
/// management's calls, which the kernel already serializes.
// Invariant: the caller hands over exclusive storage whose size and
// alignment are checked here; the detector initializes its slots before the
// installation's address is published, and no other CPU runs yet.
@_semantics("tarwin.context.any")
@unsafe public func installWatchdogEntry(
  storage: UnsafeMutableRawBufferPointer, cpuCount: UInt32, image: KernelImageKind,
  thresholds: LockupThresholds = .specified, watchdogPolicy: WatchdogPolicy = .standard
) -> Bool {
  guard unsafe watchdogInstallation == nil,
    let layout = watchdogLayout(cpuCount: cpuCount),
    let base = storage.baseAddress, storage.count >= layout.total,
    UInt(bitPattern: base) & 63 == 0
  else { return false }
  let slotsBase = unsafe (base + layout.slots).bindMemory(
    to: LockupSlot.self, capacity: Int(cpuCount))
  let slots = unsafe UnsafeMutableBufferPointer(start: slotsBase, count: Int(cpuCount))
  let bitmapBase = unsafe (base + layout.bitmap).bindMemory(
    to: KernelAtomicUInt64.self, capacity: LockupDetector.bitmapWords(cpuCount: cpuCount))
  let bitmap = unsafe UnsafeMutableBufferPointer(
    start: bitmapBase, count: LockupDetector.bitmapWords(cpuCount: cpuCount))
  guard
    let detector = unsafe LockupDetector(
      slots: slots, bitmap: bitmap, cpuCount: cpuCount, thresholds: thresholds, image: image),
    let installation = WatchdogInstallation(detector: detector, policy: watchdogPolicy)
  else { return false }
  let installed = unsafe base.bindMemory(to: WatchdogInstallation.self, capacity: 1)
  unsafe installed.initialize(to: installation)
  unsafe watchdogInstallation = installed
  return true
}

// MARK: Lockup-detector entries

/// `cpu` came online and starts being monitored.
@_cdecl("tarwin_watchdog_cpu_online")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogCPUOnline(_ cpu: UInt32, _ now: UInt64) {
  guard let installation = unsafe watchdogInstallation else { return }
  unsafe installation.pointee.detector.cpuOnline(cpu, now: now)
}

/// `cpu` is going offline or being parked.
@_cdecl("tarwin_watchdog_cpu_offline")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogCPUOffline(_ cpu: UInt32) {
  guard let installation = unsafe watchdogInstallation else { return }
  unsafe installation.pointee.detector.cpuOffline(cpu)
}

/// `cpu` enters idle with its tick stopped.
@_cdecl("tarwin_watchdog_cpu_enter_idle")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogCPUEnterIdle(_ cpu: UInt32) {
  guard let installation = unsafe watchdogInstallation else { return }
  unsafe installation.pointee.detector.enterIdle(cpu: cpu)
}

/// `cpu` left idle.
@_cdecl("tarwin_watchdog_cpu_exit_idle")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogCPUExitIdle(_ cpu: UInt32, _ now: UInt64) {
  guard let installation = unsafe watchdogInstallation else { return }
  unsafe installation.pointee.detector.exitIdle(cpu: cpu, now: now)
}

/// The scheduler completed a scheduling decision on `cpu` at `now`.
@_cdecl("tarwin_watchdog_note_scheduled")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogNoteScheduled(_ cpu: UInt32, _ now: UInt64) {
  guard let installation = unsafe watchdogInstallation else { return }
  unsafe installation.pointee.detector.noteScheduled(cpu: cpu, now: now)
}

@_semantics("tarwin.context.any")
private func act(on verdict: LockupVerdict, context: UnsafeRawPointer) {
  switch verdict {
  case .healthy:
    return
  case .report(let report):
    platformLockupReport(
      report.kind.rawValue, report.cpu, report.observer, report.stalledNanoseconds)
  case .panic(let report):
    tarwinPanic(report.cause, context: context)
  }
}

/// The whole of `cpu`'s timer-interrupt watchdog duty: stamp its interrupt
/// heartbeat, check that it has scheduled, then check its neighbour's
/// interrupts. `context` is the interrupted frame the timer handler was
/// entered with; a release-image lockup panic's capture starts from it. On a
/// debug image a lockup is reported through the platform once per stall.
@_cdecl("tarwin_watchdog_timer_interrupt")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed, and
// the context is only handed back to the panic entry's capture.
public func tarwinWatchdogTimerInterrupt(_ cpu: UInt32, _ now: UInt64, _ context: UnsafeRawPointer) {
  guard let installation = unsafe watchdogInstallation else { return }
  let verdict = unsafe installation.pointee.detector.timerInterrupt(cpu: cpu, now: now)
  act(on: verdict, context: context)
}

/// Hard-lockup check of `cpu` from its own NMI or pseudo-NMI source.
/// `context` is the interrupted frame that source was entered with.
@_cdecl("tarwin_watchdog_hard_interrupt")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed, and
// the context is only handed back to the panic entry's capture.
public func tarwinWatchdogHardInterrupt(_ cpu: UInt32, _ now: UInt64, _ context: UnsafeRawPointer) {
  guard let installation = unsafe watchdogInstallation else { return }
  let verdict = unsafe installation.pointee.detector.checkHard(cpu: cpu, now: now)
  act(on: verdict, context: context)
}

/// Stop lockup detection while the system is suspended or the kernel
/// debugger has every CPU stopped.
@_cdecl("tarwin_watchdog_pause")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogPause() {
  guard let installation = unsafe watchdogInstallation else { return }
  unsafe installation.pointee.detector.pause()
}

/// Resume lockup detection; time while paused counts against no CPU.
@_cdecl("tarwin_watchdog_resume_detection")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogResumeDetection(_ now: UInt64) {
  guard let installation = unsafe watchdogInstallation else { return }
  unsafe installation.pointee.detector.resume(now: now)
}

// MARK: Hardware-watchdog entries

/// Arm the platform watchdog. `dispatches` is the machine-wide count of
/// completed scheduling decisions that later calls to
/// `tarwin_watchdog_service` pass unchanged.
@_cdecl("tarwin_watchdog_arm")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogArm(_ now: UInt64, _ dispatches: UInt64) -> Bool {
  guard let installation = unsafe watchdogInstallation else { return false }
  return unsafe installation.pointee.servicer.arm(now: now, dispatches: dispatches)
}

/// Service the hardware watchdog when due. The answer is 1 serviced,
/// 2 not due, 3 no scheduling progress, 4 inactive, 5 hardware refusal;
/// 0 means the entries are not installed. No answer in itself panics: when
/// service stops, the hardware is what resets the machine (§30.2 rule 1).
@_cdecl("tarwin_watchdog_service")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogService(_ now: UInt64, _ dispatches: UInt64) -> UInt8 {
  guard let installation = unsafe watchdogInstallation else { return 0 }
  // The servicer asks whether a panic is in progress so that it never feeds
  // the watchdog on a failed kernel. The panic entry answers that even while
  // its own storage is still in early boot.
  switch unsafe installation.pointee.servicer.service(
    now: now, dispatches: dispatches, panicActive: tarwinPanicInProgress())
  {
  case .serviced: return 1
  case .notDue: return 2
  case .noSchedulingProgress: return 3
  case .inactive: return 4
  case .failed: return 5
  }
}

/// When the watchdog thread must next run, or `UInt64.max` when nothing is
/// armed.
@_cdecl("tarwin_watchdog_next_service_time")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogNextServiceTime() -> UInt64 {
  guard let installation = unsafe watchdogInstallation,
    let time = unsafe installation.pointee.servicer.nextServiceTime
  else { return .max }
  return time
}

/// Stop the hardware watchdog for suspend. False when it cannot be stopped;
/// the system then must not suspend past its timeout.
@_cdecl("tarwin_watchdog_suspend")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogSuspend() -> Bool {
  guard let installation = unsafe watchdogInstallation else { return false }
  return unsafe installation.pointee.servicer.suspend()
}

/// Restart the hardware watchdog after suspend.
@_cdecl("tarwin_watchdog_resume")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogResume(_ now: UInt64, _ dispatches: UInt64) -> Bool {
  guard let installation = unsafe watchdogInstallation else { return false }
  return unsafe installation.pointee.servicer.resume(now: now, dispatches: dispatches)
}

/// Give the hardware watchdog the one last service of the panic path. The
/// countdown is deliberately not re-armed and the service time is not
/// updated: after this call nothing services it again, so a panic path that
/// hangs is still reset.
@_cdecl("tarwin_watchdog_extend")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogExtend() -> Bool {
  guard let installation = unsafe watchdogInstallation,
    unsafe installation.pointee.servicer.isArmed
  else { return false }
  return platformService()
}
