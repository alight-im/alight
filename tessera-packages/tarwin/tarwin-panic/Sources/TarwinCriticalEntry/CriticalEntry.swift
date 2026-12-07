import KCore
import TarwinPanic
import TarwinPanicEntry

// Tarwin §30.2 rule 3 with §30.1: the linked kernel's system-critical
// service entries.
//
// `CriticalServiceTable` is the mechanism: `tessera.init` registers itself
// and the critical services it starts, the process-exit path reports their
// loss, and the restart deadline timer asks whether a replacement missed its
// deadline. This module holds the one table a kernel image has, in memory
// the boot path hands over, serializes every use of it and gives those call
// sites fixed symbols. A loss that cannot be recovered reaches
// `tarwinPanic`; one the supervisor can act on is published through the
// composition's restart boundary.
//
// Every platform symbol below is called in kernel context, potentially on
// any CPU, and must neither block nor allocate. The restart boundary is a
// leaf notification: it records or publishes the request to the supervisor
// through state the composition already owns, never through the table again,
// never by allocating a message and never by sleeping.

// MARK: What the composition links in

/// Mask maskable interrupts on the calling CPU and return an opaque token
/// for their prior state. The token is handed unchanged to
/// `tarwin_critical_platform_unmask_interrupts`.
@_extern(c, "tarwin_critical_platform_mask_interrupts")
@_semantics("tarwin.context.any")
func platformMaskInterrupts() -> UInt64
/// Restore the interrupt state `token` represents.
@_extern(c, "tarwin_critical_platform_unmask_interrupts")
@_semantics("tarwin.context.any")
func platformUnmaskInterrupts(_ token: UInt64)
/// One CPU relax while another CPU holds the table's short spin critical
/// section.
@_extern(c, "tarwin_critical_platform_relax")
@_semantics("tarwin.context.any")
func platformRelax()
/// Publish to `tessera.init` that `service` must be restarted before
/// `deadline` (Monotonic nanoseconds). Called inside the table's serialized
/// critical section with interrupts masked. This must be a bounded leaf
/// notification in pre-owned kernel state: it must not allocate, sleep, take
/// a lock that can nest under another critical-service use, or call back
/// into a `tarwin_critical_*` entry.
@_extern(c, "tarwin_critical_platform_restart")
@_semantics("tarwin.context.any")
func platformRestart(_ service: UInt64, _ deadline: UInt64)

// MARK: Installation

/// What `installCriticalEntry` builds at the head of the storage it is
/// given. The service slots follow it in the same pinned storage; the table
/// points at them. The installation is 64-byte aligned so its spin lock does
/// not share the caller's surrounding cache-line state.
struct CriticalInstallation: ~Copyable {
  /// The short serialization of every table mutation and read. Interrupts
  /// are masked around it, so a timer interrupt on the holder's own CPU
  /// cannot re-enter and deadlock.
  let lock = RawSpinLock()
  var table: CriticalServiceTable

  @_semantics("tarwin.context.any")
  init(table: consuming CriticalServiceTable) {
    self.table = table
  }
}

/// Written once by `installCriticalEntry`, on the boot CPU, before another
/// CPU is started; starting a CPU orders that write before everything the
/// CPU does. Read-only as a pointer from then on.
nonisolated(unsafe) var criticalInstallation: UnsafeMutablePointer<CriticalInstallation>? = nil

@_semantics("tarwin.context.any")
private func aligned(_ value: Int, to alignment: Int) -> Int {
  let remainder = value % alignment
  return remainder == 0 ? value : value + alignment - remainder
}

/// The placement of the service slots after the installation header.
@_semantics("tarwin.context.any")
private func criticalLayout(serviceCapacity: UInt32) -> (slots: Int, total: Int)? {
  guard serviceCapacity > 0, serviceCapacity <= 4096 else { return nil }
  let offset = aligned(
    MemoryLayout<CriticalInstallation>.stride,
    to: MemoryLayout<CriticalServiceSlot>.alignment)
  return (offset, offset + MemoryLayout<CriticalServiceSlot>.stride * Int(serviceCapacity))
}

/// Bytes of pinned storage `installCriticalEntry` needs for
/// `serviceCapacity` supervised services.
@_semantics("tarwin.context.any")
public func criticalEntryBytesRequired(serviceCapacity: UInt32) -> Int? {
  criticalLayout(serviceCapacity: serviceCapacity)?.total
}

/// Give the critical-service entries their state: one serialized
/// `CriticalServiceTable` built in `storage`. Call once from the boot CPU
/// before any other CPU starts. `storage` must be 64-byte aligned, at least
/// `criticalEntryBytesRequired(serviceCapacity:)` long, used by nothing
/// else, and stay mapped and pinned for the life of the kernel. False, with
/// nothing changed, when the storage does not fit or the entries are already
/// installed.
// Invariant: the caller hands over exclusive storage whose size and
// alignment are checked here; the table initializes its slots before the
// installation's address is published, and no other CPU runs yet.
@_semantics("tarwin.context.any")
@unsafe public func installCriticalEntry(
  storage: UnsafeMutableRawBufferPointer, serviceCapacity: UInt32,
  policy: CriticalServicePolicy = .standard
) -> Bool {
  guard unsafe criticalInstallation == nil,
    let layout = criticalLayout(serviceCapacity: serviceCapacity),
    let base = storage.baseAddress, storage.count >= layout.total,
    UInt(bitPattern: base) & 63 == 0
  else { return false }
  let slotBase = unsafe (base + layout.slots).bindMemory(
    to: CriticalServiceSlot.self, capacity: Int(serviceCapacity))
  let slots = unsafe UnsafeMutableBufferPointer(
    start: slotBase, count: Int(serviceCapacity))
  guard
    let table = unsafe CriticalServiceTable(storage: slots, policy: policy)
  else { return false }
  let installation = unsafe base.bindMemory(to: CriticalInstallation.self, capacity: 1)
  unsafe installation.initialize(to: CriticalInstallation(table: table))
  unsafe criticalInstallation = installation
  return true
}

// MARK: Serialized access

/// Run `body` with exclusive access to the installed table. Interrupts are
/// masked before the spin lock is taken and restored only after it is
/// released, so the timer entry cannot re-enter on the CPU that already
/// holds the table.
// Invariant: the installation, once published, is never moved or freed; the
// lock and table fields are inside its pinned storage.
@_semantics("tarwin.context.any")
private func withCriticalTable<Result>(
  _ body: (inout CriticalServiceTable) -> Result
) -> Result? {
  guard let installation = unsafe criticalInstallation else { return nil }
  let token = platformMaskInterrupts()
  unsafe installation.pointee.lock.lock(pause: { platformRelax() })
  let result = unsafe body(&installation.pointee.table)
  unsafe installation.pointee.lock.unlock()
  platformUnmaskInterrupts(token)
  return result
}

/// Run one table operation that can produce a `CriticalServiceEvent`. A
/// restart notification is published while the table critical section is
/// still held, so a replacement cannot beat the notification that asks for
/// it. A panic is raised only after the table has been unlocked; it never
/// returns.
// Invariant: the installation, once published, is never moved or freed; the
// lock and table fields are inside its pinned storage.
@_semantics("tarwin.context.any")
private func criticalEvent(
  _ body: (inout CriticalServiceTable) -> CriticalServiceEvent
) -> UInt8 {
  guard let installation = unsafe criticalInstallation else { return 0 }
  let token = platformMaskInterrupts()
  unsafe installation.pointee.lock.lock(pause: { platformRelax() })
  let event = unsafe body(&installation.pointee.table)
  var answer: UInt8 = 0
  var panicCause: PanicCause? = nil
  switch event {
  case .none:
    break
  case .restart(let service, let deadline):
    platformRestart(service, deadline)
    answer = 1
  case .panic(let cause):
    panicCause = cause
  }
  unsafe installation.pointee.lock.unlock()
  platformUnmaskInterrupts(token)
  if let panicCause {
    tarwinPanic(panicCause)
  }
  return answer
}

// MARK: Entries

/// `tessera.init` started as `process`. True once, false for a zero process,
/// a replacement supervisor or entries that are not installed.
@_cdecl("tarwin_critical_register_supervisor")
@_semantics("tarwin.context.any")
public func tarwinCriticalRegisterSupervisor(_ process: UInt64) -> Bool {
  withCriticalTable { $0.registerSupervisor(process: process) } ?? false
}

/// The supervisor started `service` as `process` at Monotonic time `now`.
/// Returns 1 for the first registration, 2 when this is the replacement of
/// a lost service before its deadline and 0 when registration is refused or
/// the entries are not installed. A replacement at or after its deadline is
/// refused: it is not within the deadline, and the outstanding timer remains
/// the panic path for the service that was not restarted in time.
@_cdecl("tarwin_critical_register")
@_semantics("tarwin.context.any")
public func tarwinCriticalRegister(
  _ service: UInt64, _ process: UInt64, _ caller: UInt64, _ now: UInt64
) -> UInt8 {
  let registration = withCriticalTable {
    $0.register(service: service, process: process, caller: caller, now: now)
  }
  switch registration {
  case .registered: return 1
  case .restarted: return 2
  default: return 0
  }
}

/// A system-critical process exited, terminated or crashed. Returns 0 when
/// the entries are not installed or the process number is zero, and 1 when
/// the supervisor was told to restart the service. When the loss is the
/// supervisor's, an unsupervised critical process or a crash loop this entry
/// raises the §30.1 panic and does not return.
///
/// This is the already-filtered form. The process lifecycle normally calls
/// `tarwin_critical_process_ended`, which applies the critical-band test
/// before taking the table lock.
@_cdecl("tarwin_critical_process_lost")
@_semantics("tarwin.context.any")
public func tarwinCriticalProcessLost(
  _ process: UInt64, _ reason: UInt64, _ now: UInt64, _ cpu: UInt32
) -> UInt8 {
  criticalEvent { $0.processLost(process: process, reason: reason, now: now, cpu: cpu) }
}

/// A process exited, terminated or crashed. `critical` is nonzero exactly
/// when process management's band state says the process was in the
/// system-critical band (§13.10); a zero value is the ordinary fast path and
/// returns 0 without taking the supervision lock. For a critical process the
/// behavior is exactly `tarwin_critical_process_lost`: 1 means the supervisor
/// was told to restart the service, while an unrecoverable loss panics and
/// does not return.
///
/// The kernel calls this for every process exit rather than trying to filter
/// critical processes in an unserialized side table. Keeping the test at the
/// fixed boundary makes the cheap ordinary path explicit while ensuring every
/// critical loss reaches the one supervision mechanism. Process 0 is never a
/// process and is ignored even when marked critical.
@_cdecl("tarwin_critical_process_ended")
@_semantics("tarwin.context.any")
public func tarwinCriticalProcessEnded(
  _ process: UInt64, _ reason: UInt64, _ now: UInt64, _ cpu: UInt32, _ critical: UInt8
) -> UInt8 {
  guard critical != 0, process != 0 else { return 0 }
  return tarwinCriticalProcessLost(process, reason, now, cpu)
}

/// Jetsam selected `process` for termination while trying to reclaim
/// `footprint` bytes. `critical` is nonzero exactly when the process is in
/// the system-critical band. A noncritical selection returns 0 and the
/// memory manager may terminate it. A critical selection is the §13.10
/// configuration failure and raises `criticalProcessJetsam`; it never
/// returns, so no system-critical process is killed in order to keep the
/// kernel running.
///
/// Process 0 is not a jetsam victim and returns 0 even when marked critical:
/// there is no process identity to put in the diagnostic. Everything else
/// trusts the band the caller passes because process bands are process
/// management's state, not state this table duplicates.
@_cdecl("tarwin_critical_process_would_jetsam")
@_semantics("tarwin.context.any")
public func tarwinCriticalProcessWouldJetsam(
  _ process: UInt64, _ footprint: UInt64, _ cpu: UInt32, _ critical: UInt8
) -> UInt8 {
  guard critical != 0, process != 0 else { return 0 }
  tarwinPanic(.criticalProcessJetsam(cpu: cpu, process: process, footprint: footprint))
}

/// The supervisor reports that it cannot restart `service`. A valid report
/// raises the §30.1 panic and does not return; anything else is ignored.
@_cdecl("tarwin_critical_restart_failed")
@_semantics("tarwin.context.any")
public func tarwinCriticalRestartFailed(_ service: UInt64, _ caller: UInt64, _ cpu: UInt32) {
  _ = criticalEvent { $0.restartFailed(service: service, caller: caller, cpu: cpu) }
}

/// The earliest outstanding restart deadline in Monotonic nanoseconds, or
/// `UInt64.max` when no service is waiting for a replacement or the entries
/// are not installed. The timer owner uses this to arm the supervision timer.
@_cdecl("tarwin_critical_next_deadline")
@_semantics("tarwin.context.any")
public func tarwinCriticalNextDeadline() -> UInt64 {
  withCriticalTable { $0.nextDeadline ?? .max } ?? .max
}

/// The restart-deadline timer fired on `cpu` at `now`. A service whose
/// replacement missed its deadline raises the §30.1 panic and does not
/// return.
@_cdecl("tarwin_critical_poll")
@_semantics("tarwin.context.any")
public func tarwinCriticalPoll(_ now: UInt64, _ cpu: UInt32) {
  _ = criticalEvent { $0.poll(now: now, cpu: cpu) }
}
