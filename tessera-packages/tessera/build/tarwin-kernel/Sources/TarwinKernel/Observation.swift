import TarwinBoot
import TarwinImage
import TarwinMM
import TarwinTrace

// The kernel's log and trace (Tarwin §28.1, §28.2, §28.4).
//
// `tarwin-trace` owns both: one log ring for the machine (`KernelLog`) and
// one trace ring per processor (`KernelTraceRings`). This file gives them
// their storage and the composed kernel's sites:
//
//   storage  whole pages from the page allocator, reached through the
//            direct map, never given back. The rings are runs of whole
//            pages inside it, as the logger and trace services will map
//            them.
//   clock    every timestamp is Monotonic, read from the scheduler's clock.
//            The stage starts when that clock exists.
//   readers  no logger or trace service is composed, so both are
//            unattended: a full ring gives up its oldest record and the
//            panic record's tails end at the panic.
//   classes  every trace class starts off (OB-033) and only the trace
//            service turns one on. Nothing here does, except the
//            observation-probe build, which stands in for the service.
//
// A site costs one load and one test while its entry or class is off. Every
// function here is called with interrupts masked or from a trap handler,
// allocates nothing and never waits without bound.

/// Records the log ring keeps and records each processor's trace ring keeps.
private let logCapacity: UInt64 = 256
private let traceCapacity: UInt64 = 1024

/// The kernel's log and trace rings, in the first page of their storage.
struct KernelObservation: ~Copyable {
  let log: KernelLog
  let trace: KernelTraceRings
}

@_semantics("tarwin.context.any")
private func kernelObservation() -> UnsafeMutablePointer<KernelObservation>? {
  guard let record = UnsafeMutablePointer<BootRecord>(bitPattern: UInt(bootStorage().record))
  else { return nil }
  return UnsafeMutablePointer<KernelObservation>(bitPattern: UInt(record.pointee.observation))
}

/// Zeroed whole pages for `bytes`, through the direct map, on frames the
/// page allocator never gets back.
private func observationPages(
  _ memory: UnsafeMutablePointer<KernelMemory>, layout: KernelStartupLayout, bytes: UInt64
) -> UnsafeMutableRawBufferPointer? {
  let page = layout.architecture.pageBytes
  var order: UInt8 = 0
  while page << UInt64(order) < bytes {
    order += 1
    guard order < 10 else { return nil }
  }
  let frames = memory.pointee.frames.allocate(cpu: 0, order: order)
  guard frames.ok, let alias = layout.directMapAddress(physical: frames.address),
    let base = UnsafeMutableRawPointer(bitPattern: UInt(alias))
  else { return nil }
  let count = Int(page << UInt64(order))
  base.initializeMemory(as: UInt8.self, repeating: 0, count: count)
  return UnsafeMutableRawBufferPointer(start: base, count: count)
}

/// Storage the trace rings of `processors` need, for the metadata carve.
func traceStorageBytes(processors: Int) -> Int? {
  guard processors > 0,
    let bytes = KernelTraceRings.storageBytes(cpus: UInt64(processors), capacity: traceCapacity),
    bytes <= UInt64(Int32.max)
  else { return nil }
  return Int(bytes)
}

/// Give the kernel its log and trace rings. Called by the scheduler stage
/// once its clock exists, with interrupts masked. False refuses the boot.
func startObservation(
  _ record: UnsafeMutablePointer<BootRecord>, memory: UnsafeMutablePointer<KernelMemory>,
  layout: KernelStartupLayout
) -> Bool {
  let processors = UInt64(memory.pointee.processorCount)
  guard MemoryLayout<KernelObservation>.stride <= 4096,
    let logBytes = KernelLog.storageBytes(capacity: logCapacity),
    let home = observationPages(memory, layout: layout, bytes: 4096),
    let logStorage = observationPages(memory, layout: layout, bytes: logBytes),
    let traceBase = UnsafeMutableRawPointer(bitPattern: UInt(memory.pointee.traceStorage)),
    let state = home.baseAddress?.bindMemory(to: KernelObservation.self, capacity: 1),
    let log = KernelLog(
      storage: logStorage, capacity: logCapacity, filter: KernelLogFilter(defaultLevel: .info)),
    let trace = KernelTraceRings(
      storage: UnsafeMutableRawBufferPointer(
        start: traceBase, count: memory.pointee.traceStorageBytes),
      cpus: processors, capacity: traceCapacity)
  else { return false }
  state.initialize(to: KernelObservation(log: log, trace: trace))
  guard state.pointee.log.setUnattended(true, cpu: 0), state.pointee.trace.setUnattended(true)
  else { return false }
  #if TARWIN_KERNEL_OBSERVE_PROBE
    // Conformance build only (boot-check.sh observe): what the trace
    // service does when it starts a session of these classes.
    guard state.pointee.trace.gate.set(.contextSwitch, enabled: true),
      state.pointee.trace.gate.set(.interrupt, enabled: true),
      state.pointee.trace.gate.set(.wake, enabled: true)
    else { return false }
  #endif
  record.pointee.observation = UInt64(UInt(bitPattern: state))
  return true
}

/// The processor running this code, for an entry or a record. A kernel
/// thread stays on its processor (Scheduler.swift), so the answer holds
/// while the entry is written.
@_semantics("tarwin.context.any")
private func observingProcessor() -> UInt64 { UInt64(currentProcessorIndex()) }

/// Log a message held in the image from the processor running this code.
func kernelLog(_ category: KernelCategory, _ level: KernelLogLevel, _ message: StaticString) {
  // A debug image's early console mirrors the message before the ring is
  // asked for storage; the ring may be gone or full on the panic path, while
  // the framebuffer needs neither.
  earlyConsoleWriteLine(message)
  guard let observation = kernelObservation() else { return }
  _ = observation.pointee.log.log(
    category, level, cpu: observingProcessor(), at: { schedulerMonotonicNow() }, message)
}

/// Log a section 35 diagnostic under its own category and level.
func kernelLog(_ report: TarwinDiagnosticReport) {
  earlyConsoleWriteLine("tarwin panic")
  guard let observation = kernelObservation() else { return }
  _ = observation.pointee.log.report(
    report, cpu: observingProcessor(), at: { schedulerMonotonicNow() })
}

/// The processor stops running thread `previous` and runs `next`.
func traceContextSwitch(previous: UInt64, next: UInt64) {
  guard let observation = kernelObservation() else { return }
  _ = observation.pointee.trace.emit(
    .contextSwitch, cpu: observingProcessor(), at: { schedulerMonotonicNow() }
  ) {
    .contextSwitch(previousThread: previous, nextThread: next)
  }
}

/// Interrupt `number` is entered or left.
func traceInterrupt(number: UInt64, _ phase: KernelEventPhase) {
  guard let observation = kernelObservation() else { return }
  _ = observation.pointee.trace.emit(
    .interrupt, cpu: observingProcessor(), at: { schedulerMonotonicNow() }
  ) {
    .interrupt(number: number, phase: phase)
  }
}

/// Thread `thread` became runnable on this processor. `waker` is the thread
/// that woke it, zero when none is identified: a timer or an interrupt did,
/// or the waker ran on another processor and this one cannot name it.
func traceWakeUp(thread: UInt64, waker: UInt64) {
  guard let observation = kernelObservation() else { return }
  _ = observation.pointee.trace.emit(
    .wake, cpu: observingProcessor(), at: { schedulerMonotonicNow() }
  ) {
    .wakeUp(thread: thread, wakerThread: waker)
  }
}

// MARK: The panic record's tails

/// The log and trace tails of the stopped machine (§28.4), for the panic
/// record. Before the rings exist the log tail is the published cause and
/// the trace tail is empty.
struct ObservationTails {
  private let observation: UnsafeMutablePointer<KernelObservation>?
  private let trace: KernelTraceTail?

  /// Taken by the panicking processor once the others are stopped.
  init() {
    observation = kernelObservation()
    trace = observation.map { $0.pointee.trace.tail() }
  }

  var live: Bool { observation != nil }
  var logBytes: UInt64 { observation.map { $0.pointee.log.tailBytes } ?? 0 }
  func logByte(_ offset: UInt64) -> UInt8 {
    observation.map { $0.pointee.log.tailByte(offset) } ?? 0
  }
  var traceBytes: UInt64 { trace?.byteCount ?? 0 }
  func traceByte(_ offset: UInt64) -> UInt8 { trace?.byte(offset) ?? 0 }
}

/// Offset in the record page of what the previous kernel's panic record
/// holds in its tails, zero when there is no committed record: a 64-bit
/// word, low to high 16 bits each: log entries, context-switch records,
/// interrupt records, and 1 when the newest log entry is the diagnostic the
/// record names as its cause.
let previousPanicTailsOffset = 4064

/// Offset in the record page of the previous panic record's wake-up trace
/// record count, a 64-bit word. It is a word of its own because the tails
/// word's four 16-bit fields are full.
let previousPanicWakesOffset = 4056

/// Read the tails of the previous kernel's panic record and publish what
/// they hold. Every entry is parsed: bytes that are not a record are not
/// counted.
func publishPreviousPanicTails(
  _ record: UnsafeMutablePointer<BootRecord>, region: UnsafePointer<UInt8>, bytes: UInt64
) {
  guard let tails = panicRecordTails(bytes, { region[Int($0)] }),
    let cause = panicRecordCause(bytes, { region[Int($0)] })
  else { return }
  var entries: UInt64 = 0
  var named: UInt64 = 0
  let logCount = panicLogTailEntries(length: tails.logBytes)
  var index: UInt64 = 0
  while index < logCount {
    if let entry = panicLogTailEntry(
      length: tails.logBytes, fromNewest: index, byte: { region[Int(tails.logOffset + $0)] })
    {
      entries += 1
      if index == 0, entry.diagnosticReport?.diagnostic == cause { named = 1 }
    }
    index += 1
  }
  var switches: UInt64 = 0
  var interrupts: UInt64 = 0
  var wakes: UInt64 = 0
  let itemCount = panicTraceTailItems(length: tails.traceBytes)
  index = 0
  while index < itemCount {
    if let item = panicTraceTailItem(
      length: tails.traceBytes, fromNewest: index, byte: { region[Int(tails.traceOffset + $0)] })
    {
      switch item.record.kind {
      case .contextSwitch: switches += 1
      case .interrupt: interrupts += 1
      case .wake: wakes += 1
      default: break
      }
    }
    index += 1
  }
  let word = min(entries, 0xffff) | min(switches, 0xffff) << 16 | min(interrupts, 0xffff) << 32
    | named << 48
  (UnsafeMutableRawPointer(record) + previousPanicTailsOffset)
    .storeBytes(of: word, as: UInt64.self)
  (UnsafeMutableRawPointer(record) + previousPanicWakesOffset)
    .storeBytes(of: wakes, as: UInt64.self)
}
