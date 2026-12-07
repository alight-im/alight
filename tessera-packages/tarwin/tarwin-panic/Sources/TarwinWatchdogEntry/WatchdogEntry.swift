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
/// Zero means the platform has no watchdog hardware: lockup detection is
/// still installed, and no entry ever calls the other hardware symbols.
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
/// Take the hardware's indication of whether the previous boot ended in a
/// watchdog reset: 1 yes, 0 no, 2 when the hardware has no dependable
/// indication. Taking a present indication clears it, so it describes one
/// boot only. This is never called when the platform reports no watchdog.
@_extern(c, "tarwin_watchdog_platform_take_reset_indication")
@_semantics("tarwin.context.any")
func platformTakeResetIndication() -> UInt8
/// Report a lockup on a debug image. `kind` is 1 for a soft lockup and 2
/// for a hard one. Release images panic instead of calling this.
@_extern(c, "tarwin_watchdog_platform_lockup_report")
@_semantics("tarwin.context.any")
func platformLockupReport(
  _ kind: UInt8, _ cpu: UInt32, _ observer: UInt32, _ stalledNanoseconds: UInt64)

/// Arm the hard-lockup interrupt source of `cpu`. This is called only on
/// `cpu` itself, with interrupts masked, after the composition has decided
/// which architectural counter or pseudo-NMI source the watchdog owns. False
/// means that CPU keeps only its neighbour's timer observation; it is not a
/// failure of the whole watchdog installation.
@_extern(c, "tarwin_watchdog_platform_hard_arm")
@_semantics("tarwin.context.any")
func platformHardArm(_ cpu: UInt32) -> Bool
/// Disarm the hard-lockup interrupt source of `cpu`. This is called only on
/// `cpu` itself before it goes offline, into a power state that loses the
/// source, or into a debugger hold. The source's event programming may stay
/// as ownership evidence; its interrupt must not continue to fire.
@_extern(c, "tarwin_watchdog_platform_hard_disarm")
@_semantics("tarwin.context.any")
func platformHardDisarm(_ cpu: UInt32)
/// Attribute a hard-lockup interrupt on `cpu` and, when it is the watchdog
/// source's, start its next period: 0 means the interrupt belongs to another
/// owner (a profiler, platform NMI or spurious source), 1 means the watchdog
/// heartbeat was consumed and re-armed, and 2 means it was consumed but
/// could not be re-armed. Once the answer is 1 or 2 no profiler may consume
/// the interrupt. Any other value is composition damage and is treated as 2.
@_extern(c, "tarwin_watchdog_platform_hard_claim")
@_semantics("tarwin.context.any")
func platformHardClaim(_ cpu: UInt32) -> UInt8

/// The composition's hardware watchdog behind `PlatformWatchdog`.
struct LinkedWatchdogHardware: PlatformWatchdog {
  let maximumTimeoutNanoseconds: UInt64

  @_semantics("tarwin.context.any")
  init(maximumTimeoutNanoseconds: UInt64) {
    self.maximumTimeoutNanoseconds = maximumTimeoutNanoseconds
  }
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
/// same storage. The servicer is absent when the platform has no watchdog
/// hardware or none that can count the policy's timeout: lockup detection
/// is section 30.2 item 2 and stands on its own, so a machine the hardware
/// watchdog cannot protect still panics on a lockup instead of running on
/// unguarded (PN-065).
@safe struct WatchdogInstallation: ~Copyable {
  let detector: LockupDetector
  /// The servicer, in its own region of the same storage, or nil when the
  /// platform has no watchdog hardware that can count the policy's timeout.
  /// A noncopyable servicer cannot sit in the installation behind an
  /// Optional, so the storage keeps it beside the header instead (PN-065).
  let servicer: UnsafeMutablePointer<WatchdogServicer<LinkedWatchdogHardware>>?
  /// The platform has watchdog hardware, even when it cannot count the
  /// policy timeout. Its reset indication can still be boot evidence. This
  /// is broader than `tarwin_watchdog_hardware_present`, which means usable
  /// hardware with an installed servicer.
  let hardwareExists: Bool

  // Invariant: the servicer pointer is the region of the installation's own
  // pinned storage `installWatchdogEntry` initialized, or nil; it is never
  // dereferenced when nil and never outlives the storage.
  @_semantics("tarwin.context.any")
  init(
    detector: consuming LockupDetector,
    servicer: UnsafeMutablePointer<WatchdogServicer<LinkedWatchdogHardware>>?,
    hardwareExists: Bool
  ) {
    self.detector = detector
    unsafe self.servicer = servicer
    self.hardwareExists = hardwareExists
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

/// The placement of the servicer region, the detector's slots and its
/// bitmap after the installation header.
@_semantics("tarwin.context.any")
private func watchdogLayout(cpuCount: UInt32) -> (
  servicer: Int, slots: Int, bitmap: Int, total: Int
)? {
  guard cpuCount > 0, cpuCount <= 4096 else { return nil }
  let servicerOffset = aligned(
    MemoryLayout<WatchdogInstallation>.stride,
    to: MemoryLayout<WatchdogServicer<LinkedWatchdogHardware>>.alignment)
  let slotOffset = aligned(
    servicerOffset + MemoryLayout<WatchdogServicer<LinkedWatchdogHardware>>.stride, to: 64)
  let slotBytes = MemoryLayout<LockupSlot>.stride * Int(cpuCount)
  let bitmapOffset = aligned(slotOffset + slotBytes, to: MemoryLayout<KernelAtomicUInt64>.alignment)
  let bitmapBytes =
    MemoryLayout<KernelAtomicUInt64>.stride * LockupDetector.bitmapWords(cpuCount: cpuCount)
  return (servicerOffset, slotOffset, bitmapOffset, bitmapOffset + bitmapBytes)
}

/// Bytes of pinned storage `installWatchdogEntry` needs for `cpuCount`.
@_semantics("tarwin.context.any")
public func watchdogEntryBytesRequired(cpuCount: UInt32) -> Int? {
  watchdogLayout(cpuCount: cpuCount)?.total
}

/// Give the watchdog entries their state: one lockup detector and, when the
/// platform's watchdog hardware can count the policy's timeout, one
/// hardware-watchdog servicer, built in `storage`. Call once from the boot
/// CPU before any other CPU starts. `storage` must be 64-byte aligned, at
/// least `watchdogEntryBytesRequired(cpuCount:)` long, used by nothing else,
/// and stay mapped and pinned for the life of the kernel. False, with the
/// entries not installed, when the storage does not fit or the entries are
/// already installed. A platform without usable watchdog hardware does not
/// fail the installation: the lockup detectors stand on their own and
/// `tarwin_watchdog_hardware_present` says the servicer is absent (PN-065).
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
      slots: slots, bitmap: bitmap, cpuCount: cpuCount, thresholds: thresholds, image: image)
  else { return false }
  // The servicer is built in its own region only when the platform's
  // watchdog hardware can count the policy's timeout; the region is never
  // read otherwise, and no hardware symbol is ever called without it.
  let servicerBase = unsafe (base + layout.servicer).bindMemory(
    to: WatchdogServicer<LinkedWatchdogHardware>.self, capacity: 1)
  var servicer: UnsafeMutablePointer<WatchdogServicer<LinkedWatchdogHardware>>?
  let maximumTimeout = platformMaximumTimeout()
  if maximumTimeout != 0,
    let built = WatchdogServicer(
      hardware: LinkedWatchdogHardware(maximumTimeoutNanoseconds: maximumTimeout),
      policy: watchdogPolicy)
  {
    unsafe servicerBase.initialize(to: built)
    unsafe servicer = servicerBase
  }
  let installation = unsafe WatchdogInstallation(
    detector: detector, servicer: servicer, hardwareExists: maximumTimeout != 0)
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
    // Invariant: the context is the interrupted frame the interrupt entries
    // were given, handed to the panic capture untouched.
    unsafe tarwinPanic(report.cause, context: context)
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
  // Invariant: the context is the interrupted frame this entry was given,
  // handed to the panic capture untouched.
  unsafe act(on: verdict, context: context)
}

/// Arm the hard-lockup interrupt source of the calling CPU. The architecture
/// composition calls this fixed entry on `cpu` itself when that CPU's watchdog
/// counter or pseudo-NMI source is ready to be programmed; the platform hook
/// owns discovery, reservation against profilers and the architectural
/// registers. False leaves the neighbour's timer check as the only hard
/// observation of that CPU and is explicit evidence, not a hidden success.
@_cdecl("tarwin_watchdog_hard_source_arm")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogHardSourceArm(_ cpu: UInt32) -> Bool {
  guard let installation = unsafe watchdogInstallation,
    cpu < (unsafe installation.pointee.detector.cpuCount)
  else { return false }
  return platformHardArm(cpu)
}

/// Disarm the hard-lockup interrupt source of the calling CPU. The
/// architecture composition calls this fixed entry on `cpu` itself before
/// offlining, a source-losing power transition or a debugger hold. Logical
/// lockup detection is separately paused by `tarwin_watchdog_pause`; this
/// entry is only the CPU-local hardware source.
@_cdecl("tarwin_watchdog_hard_source_disarm")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogHardSourceDisarm(_ cpu: UInt32) {
  guard let installation = unsafe watchdogInstallation,
    cpu < (unsafe installation.pointee.detector.cpuCount)
  else { return }
  platformHardDisarm(cpu)
}

/// Hard-lockup check of `cpu` from its own NMI or pseudo-NMI source.
/// `context` is the interrupted frame that source was entered with. The
/// interrupt is first attributed through the platform: an answer of 0 means
/// it belongs to another owner and this entry consumes nothing. The return is
/// 0 not the watchdog source or not installed, 1 consumed with the source
/// re-armed, and 2 consumed with the source unable to restart. On a consumed
/// interrupt the detector always runs, including after a restart failure, so
/// losing the next heartbeat cannot hide a CPU already stopped.
@_cdecl("tarwin_watchdog_hard_interrupt")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed, and
// the context is only handed back to the panic entry's capture.
public func tarwinWatchdogHardInterrupt(
  _ cpu: UInt32, _ now: UInt64, _ context: UnsafeRawPointer
) -> UInt8 {
  guard let installation = unsafe watchdogInstallation,
    cpu < (unsafe installation.pointee.detector.cpuCount)
  else { return 0 }
  let claim = platformHardClaim(cpu)
  guard claim != 0 else { return 0 }
  let verdict = unsafe installation.pointee.detector.checkHard(cpu: cpu, now: now)
  // Invariant: the context is the interrupted frame this entry was given,
  // handed to the panic capture untouched.
  unsafe act(on: verdict, context: context)
  return claim == 1 ? 1 : 2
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

/// Whether the installation has a hardware watchdog to service: the
/// platform has one and it can count the policy's timeout. When this is
/// false the arming, service, suspend and resume entries are vacuous and
/// `tarwin_watchdog_extend` never touches the hardware symbols.
@_cdecl("tarwin_watchdog_hardware_present")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogHardwarePresent() -> Bool {
  guard let installation = unsafe watchdogInstallation else { return false }
  return unsafe installation.pointee.servicer != nil
}

/// The installed servicer, or nil when the entries are not installed or the
/// platform has no usable watchdog hardware.
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed, and
// its servicer pointer is the pinned region the installation initialized.
private func installedServicer() -> UnsafeMutablePointer<WatchdogServicer<LinkedWatchdogHardware>>? {
  guard let installation = unsafe watchdogInstallation else { return nil }
  return unsafe installation.pointee.servicer
}

/// Arm the platform watchdog. `dispatches` is the machine-wide count of
/// completed scheduling decisions that later calls to
/// `tarwin_watchdog_service` pass unchanged. False when the platform has no
/// usable watchdog hardware, besides the refusals of the mechanism itself.
@_cdecl("tarwin_watchdog_arm")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogArm(_ now: UInt64, _ dispatches: UInt64) -> Bool {
  guard let servicer = unsafe installedServicer() else { return false }
  return unsafe servicer.pointee.arm(now: now, dispatches: dispatches)
}

/// Service the hardware watchdog when due. The answer is 1 serviced,
/// 2 not due, 3 no scheduling progress, 4 inactive, 5 hardware refusal;
/// 0 means the entries are not installed. No answer in itself panics: when
/// service stops, the hardware is what resets the machine (§30.2 rule 1).
@_cdecl("tarwin_watchdog_service")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogService(_ now: UInt64, _ dispatches: UInt64) -> UInt8 {
  guard unsafe watchdogInstallation != nil else { return 0 }
  // A platform without watchdog hardware answers as inactive: nothing is
  // armed, nothing resets the machine.
  guard let servicer = unsafe installedServicer() else { return 4 }
  // The servicer asks whether a panic is in progress so that it never feeds
  // the watchdog on a failed kernel. The panic entry answers that even while
  // its own storage is still in early boot.
  switch unsafe servicer.pointee.service(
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
  guard let servicer = unsafe installedServicer(),
    let time = unsafe servicer.pointee.nextServiceTime
  else { return .max }
  return time
}

/// Stop the hardware watchdog for suspend. False when it cannot be stopped;
/// the system then must not suspend past its timeout. A platform without
/// watchdog hardware has no countdown to outlast: the answer is vacuously
/// true, as it is for the resume that follows (PN-065).
@_cdecl("tarwin_watchdog_suspend")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogSuspend() -> Bool {
  guard unsafe watchdogInstallation != nil else { return false }
  guard let servicer = unsafe installedServicer() else { return true }
  return unsafe servicer.pointee.suspend()
}

/// Restart the hardware watchdog after suspend.
@_cdecl("tarwin_watchdog_resume")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogResume(_ now: UInt64, _ dispatches: UInt64) -> Bool {
  guard unsafe watchdogInstallation != nil else { return false }
  guard let servicer = unsafe installedServicer() else { return true }
  return unsafe servicer.pointee.resume(now: now, dispatches: dispatches)
}

/// Give the hardware watchdog the one last service of the panic path. The
/// countdown is deliberately not re-armed and the service time is not
/// updated: after this call nothing services it again, so a panic path that
/// hangs is still reset.
@_cdecl("tarwin_watchdog_extend")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogExtend() -> Bool {
  guard let servicer = unsafe installedServicer(),
    unsafe servicer.pointee.isArmed
  else { return false }
  return platformService()
}

/// Take the hardware's once-per-boot indication of whether the previous boot
/// ended in a watchdog reset: 1 yes, 0 no, 2 unknown or unavailable. Calling
/// it consumes the hardware indication. The boot composition that takes it
/// must preserve the answer for diagnostics and recovery.
@_cdecl("tarwin_watchdog_take_reset_indication")
@_semantics("tarwin.context.any")
// Invariant: the installation, once published, is never moved or freed.
public func tarwinWatchdogTakeResetIndication() -> UInt8 {
  guard let installation = unsafe watchdogInstallation, installation.pointee.hardwareExists
  else { return 2 }
  let answer = platformTakeResetIndication()
  return answer <= 1 ? answer : 2
}
