import Foundation
import TarwinArchHostedMachine
import TarwinArchHostedTrace
import TarwinPanic
import TarwinPanicRecord
import TarwinTrace

// The Trace suite's panic-across-reset case (Tarwin.md sections 28.4 rule 2
// and 30, section 34.1 key `trace.panic-warm-reset`) executed on hosted
// virtual CPUs. The panicking kernel is built of the production pieces —
// `PanicState`'s orchestration, `PanicCaptureArea`, the kernel log and the
// per-CPU trace rings, the record module's `writePanicRecord` mirroring into
// tarwin-trace's `ErstStore` over the hosted firmware error store — and the
// machine really resets: the evidence is what the next boot of the same
// reset domain collects through the port composition of `kernel-ports`.

/// What a CPU's loop does on each pass.
private enum HostedPanicWork: Equatable {
  /// Take interrupts and emit one scheduling trace record.
  case schedule
  /// Mask interrupts and spin: only a non-maskable stop reaches it.
  case stallMasked
  /// Fail a kernel assertion.
  case fail
}

/// One boot of the small kernel the case panics: a loop per hosted CPU, the
/// production panic state and capture area, the production kernel log and
/// trace rings the record's tails come from, and the section 28.4 record
/// writer over the reset domain's reserved region, mirrored into the
/// firmware's persistent error store. The counter is manual: the case moves
/// time and the CPUs follow it, so the stop budget's intervals are exact.
private final class HostedPanicKernel: @unchecked Sendable {
  static let registerBytes: UInt32 = 24
  static let frameLimit: UInt32 = 16
  static let ringRecords: UInt64 = 64

  let machine: HostedMachine
  let cpuCount: UInt32
  let state: UnsafeMutablePointer<PanicState>
  let area: UnsafeMutablePointer<PanicCaptureArea>
  private let areaStorage: UnsafeMutableRawBufferPointer
  private let log: UnsafeMutablePointer<KernelLog>
  private let trace: UnsafeMutablePointer<KernelTraceRings>
  private let ringStorage: [UnsafeMutableRawBufferPointer]
  private var threads: [HostedCPUThread] = []

  private let lock = NSLock()
  private var work: [HostedPanicWork]
  private var seen: [UInt64]
  private var halted: [Bool]
  private var masked: [Bool]
  private var quit = false
  private var panicTime: UInt64 = 0
  private var results: [(cpu: UInt32, outcome: PanicOutcome)] = []

  /// What each CPU that entered the panic sequence was told when it returned.
  var outcomes: [(cpu: UInt32, outcome: PanicOutcome)] { lock.withLock { results } }

  init?(machine: HostedMachine, cpus: UInt32, bootedAt start: UInt64) {
    self.machine = machine
    cpuCount = cpus
    guard
      let bytes = PanicCaptureArea.bytesRequired(
        cpuCount: cpus, registerCapacity: Self.registerBytes, frameCapacity: Self.frameLimit)
    else { return nil }
    areaStorage = .allocate(byteCount: bytes, alignment: 8)
    state = .allocate(capacity: 1)
    state.initialize(to: PanicState())
    area = .allocate(capacity: 1)
    guard
      let captureArea = PanicCaptureArea(
        storage: areaStorage, cpuCount: cpus, registerCapacity: Self.registerBytes,
        frameCapacity: Self.frameLimit)
    else { return nil }
    area.initialize(to: captureArea)
    guard
      let logBytes = KernelLog.storageBytes(capacity: Self.ringRecords),
      let traceBytes = KernelTraceRings.storageBytes(cpus: UInt64(cpus), capacity: Self.ringRecords)
    else { return nil }
    let logStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(logBytes), alignment: 16384)
    let traceStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(traceBytes), alignment: 16384)
    logStorage.initializeMemory(as: UInt8.self, repeating: 0)
    traceStorage.initializeMemory(as: UInt8.self, repeating: 0)
    ringStorage = [logStorage, traceStorage]
    log = .allocate(capacity: 1)
    trace = .allocate(capacity: 1)
    guard
      let kernelLog = KernelLog(
        storage: logStorage, capacity: Self.ringRecords,
        filter: KernelLogFilter(defaultLevel: .info)),
      let rings = KernelTraceRings(storage: traceStorage, cpus: UInt64(cpus), capacity: Self.ringRecords)
    else { return nil }
    log.initialize(to: kernelLog)
    trace.initialize(to: rings)
    _ = trace.pointee.gate.set(.contextSwitch, enabled: true)
    _ = log.pointee.log(.boot, .notice, cpu: 0, at: { start }, "hosted kernel")
    work = Array(repeating: .schedule, count: Int(cpus))
    seen = Array(repeating: 0, count: Int(cpus))
    halted = Array(repeating: false, count: Int(cpus))
    masked = Array(repeating: false, count: Int(cpus))
    machine.setInterruptHandler { [unowned self] in self.interrupt($0) }
    for cpu in 0..<cpus {
      guard let thread = machine.start(cpu: Int(cpu), { [unowned self] in self.run(cpu) }) else {
        return nil
      }
      threads.append(thread)
    }
  }

  /// Ends the boot: lets the reset machine's CPUs go and waits for every
  /// CPU's thread.
  func shutDown() {
    lock.withLock { quit = true }
    machine.powerOff()
    for thread in threads { thread.join() }
    threads = []
    machine.setInterruptHandler(nil)
  }

  deinit {
    area.deinitialize(count: 1)
    area.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
    areaStorage.deallocate()
    log.deinitialize(count: 1)
    log.deallocate()
    trace.deinitialize(count: 1)
    trace.deallocate()
    ringStorage.forEach { $0.deallocate() }
  }

  /// Changes what a CPU's loop does. A CPU told to stall has masked its
  /// interrupts by the time this returns, so the stall is a fact of the
  /// machine before the panic rather than a race with it.
  func set(_ cpu: UInt32, _ new: HostedPanicWork) {
    lock.withLock { work[Int(cpu)] = new }
    guard new == .stallMasked else { return }
    let giveUp = Date().addingTimeInterval(30)
    while !lock.withLock({ masked[Int(cpu)] }), Date() < giveUp { usleep(50) }
  }

  /// Whether every CPU has run at least one pass of its loop.
  var allCPUsSeen: Bool {
    lock.withLock { seen.allSatisfy { $0 > 0 } }
  }

  // MARK: CPUs

  private func run(_ cpu: UInt32) {
    machine.restoreInterrupts(0)
    while !machine.isReset, !(lock.withLock { quit || halted[Int(cpu)] }) {
      let entered = machine.counter()
      machine.pollInterrupts()
      if machine.isReset || lock.withLock({ halted[Int(cpu)] || quit }) { break }
      switch lock.withLock({ work[Int(cpu)] }) {
      case .schedule:
        let now = machine.counter()
        // Nothing drains this machine's rings: a full one refuses, and the
        // record holds what it kept.
        _ = trace.pointee.emit(
          .contextSwitch, cpu: UInt64(cpu), at: { now },
          event: { .contextSwitch(previousThread: 0, nextThread: UInt64(cpu) + 1) })
      case .stallMasked:
        _ = machine.maskInterrupts()
        lock.withLock { masked[Int(cpu)] = true }
      case .fail:
        panic(.assertion(cpu: cpu, pc: 0x1000 + UInt64(cpu), site: 7), on: cpu)
      }
      lock.withLock { seen[Int(cpu)] = entered == 0 ? 1 : entered }
      usleep(20)
    }
  }

  /// The kernel's panic entry: the production orchestration. It returns so
  /// that the caller halts.
  private func panic(_ cause: PanicCause, on cpu: UInt32) {
    var platform = HostedPanicPlatform(kernel: self, hardware: HostedPanicHardware(machine: machine))
    let outcome = state.pointee.run(
      cause, cpu: cpu, image: .release, area: area.pointee, platform: &platform)
    lock.withLock {
      results.append((cpu, outcome))
      halted[Int(cpu)] = true
    }
  }

  private func interrupt(_ interrupt: HostedInterrupt) {
    let cpu = UInt32(interrupt.cpu)
    guard interrupt.source == .stop else { return }
    var platform = HostedPanicPlatform(kernel: self, hardware: HostedPanicHardware(machine: machine))
    let park = state.pointee.handleStop(
      cpu: cpu, source: interrupt.nonMaskable ? .nonMaskable : .interrupt, area: area.pointee,
      platform: &platform)
    if park { lock.withLock { halted[Int(cpu)] = true } }
  }

  // MARK: PanicPlatform

  struct HostedPanicPlatform: PanicPlatform {
    let kernel: HostedPanicKernel
    var hardware: HostedPanicHardware

    mutating func maskInterrupts() { hardware.maskInterrupts() }
    mutating func monotonicNow() -> UInt64 { hardware.monotonicNow() }
    mutating func relax() { hardware.relax() }
    func isOnline(_ cpu: UInt32) -> Bool { hardware.isOnline(cpu) }
    mutating func extendWatchdog() { hardware.extendWatchdog() }
    mutating func requestStop(excluding cpu: UInt32) { hardware.requestStop(excluding: cpu) }
    mutating func forceStop(_ cpu: UInt32) { hardware.forceStop(cpu) }
    mutating func reset() { hardware.reset() }
    mutating func writeKernelDump() -> Bool { false }

    /// The hosted CPU's state: its number, what its loop was doing and the
    /// time of its last pass, then a bounded return-address ladder standing
    /// in for the host thread's backtrace. The values are the machine's own,
    /// so the record diffs exactly between boots of the same input.
    mutating func capture(cpu: UInt32, into area: borrowing PanicCaptureArea) {
      let (doing, pass) = kernel.lock.withLock {
        (kernel.work[Int(cpu)], kernel.seen[Int(cpu)])
      }
      let code: UInt64
      switch doing {
      case .schedule: code = 0
      case .stallMasked: code = 1
      case .fail: code = 2
      }
      for (index, word) in [UInt64(cpu), code, pass].enumerated() {
        for byte in 0..<8 {
          _ = area.putRegisterByte(
            cpu: cpu, offset: UInt32(index * 8 + byte),
            UInt8(truncatingIfNeeded: word >> UInt64(byte * 8)))
        }
      }
      var frame: UInt32 = 0
      while frame < HostedPanicKernel.frameLimit {
        let pc = 0xffff_8000_0010_0000 &+ (UInt64(cpu) &<< 20) &+ (UInt64(frame) &<< 4)
        if !area.appendFrame(cpu: cpu, pc) { break }
        frame += 1
      }
    }

    mutating func publish(_ cause: PanicCause, time: UInt64) {
      kernel.lock.withLock { kernel.panicTime = time }
      reportPanicCause(
        cause, time: time, cpu: UInt32(kernel.machine.currentCPU ?? 0), to: kernel.log.pointee)
    }

    mutating func writeRecord(
      _ cause: PanicCause, from area: borrowing PanicCaptureArea
    ) -> PanicRecordOutcome {
      let region = kernel.machine.resetDomain.reservedRegion
      return writePanicRecord(
        cause, time: kernel.lock.withLock { kernel.panicTime }, area: area,
        log: kernel.log.pointee, trace: kernel.trace.pointee, capacity: UInt64(region.count),
        put: { region[Int($0)] = $1 }, persist: {},
        // §28.4 rule 2: the committed record, read back from the region.
        mirrorCommitted: { length in
          kernel.firmwareStore?.mirrorPanic(length: length) { region[Int($0)] } ?? false
        })
    }
  }

  /// tarwin-trace's store over the hosted firmware's persistent error store,
  /// nil on a platform without one.
  var firmwareStore: HostedFirmwarePanicStore?
}

/// What the archive of the next boot collected: each record handed over
/// whole, in order.
private final class HostedPanicArchive {
  var records: [[UInt8]] = []
  private var open: [UInt8]?

  func collect(_ stores: HostedPanicStores) -> HostedPanicCollection {
    stores.collect(
      beginArchive: {
        self.open = [UInt8](repeating: 0, count: Int($0))
        return true
      },
      archiveByte: {
        self.open?[Int($0)] = $1
        return true
      },
      finishArchive: {
        guard let record = self.open else { return false }
        self.records.append(record)
        self.open = nil
        return true
      })
  }
}

private func hostedPanicVerdict(_ holds: Bool) -> String {
  holds ? "completed-passed" : "completed-failed"
}

/// The first boot: four hosted CPUs run the production panic pieces, CPU 2
/// stalls with interrupts masked so only the non-maskable stop reaches it,
/// and CPU 1 fails an assertion. Returns nil when the boot itself could not
/// be composed — a machine refusal, not kernel evidence.
private func hostedPanicFirstBoot(
  _ context: HostedCaseContext, cpus: UInt32
) -> (kernel: HostedPanicKernel, ownerOutcome: PanicOutcome?)? {
  let machine = context.machine
  guard let kernel = HostedPanicKernel(machine: machine, cpus: cpus, bootedAt: machine.counter())
  else { return nil }
  // The boot's own read of the firmware tables: the store the panic path
  // mirrors the committed record into.
  let stores = HostedPanicStores(machine: machine)
  kernel.firmwareStore = stores.firmware

  // Let every CPU come online and emit before the failure.
  let giveUp = Date().addingTimeInterval(30)
  while !kernel.allCPUsSeen, Date() < giveUp, !machine.isReset { usleep(50) }
  machine.advanceCounter(by: 1_000_000)
  kernel.set(2, .stallMasked)
  kernel.set(1, .fail)

  // The panic sequence waits on the machine counter: keep time moving in
  // small steps until the machine has reset and the owner has returned.
  let resetBound = Date().addingTimeInterval(60)
  while !machine.isReset
    || (kernel.state.pointee.isPanicking
      && !kernel.outcomes.contains(where: { $0.outcome.role == .owner }))
  {
    machine.advanceCounter(by: 10_000)
    if Date() > resetBound { break }
    usleep(100)
  }
  let owner = kernel.outcomes.first { $0.outcome.role == .owner }?.outcome
  kernel.shutDown()
  _ = stores.close()
  guard machine.isReset, let owner else { return (kernel, owner) }
  return (kernel, owner)
}

/// The second boot: a new machine on the same reset domain collects what
/// the panic left, through the kernel-ports store composition.
private func hostedPanicSecondBoot(
  _ domain: HostedResetDomain, cpus: UInt32
) -> (
  indication: HostedResetRecord?, collection: HostedPanicCollection, records: [[UInt8]],
  recordCountAfter: Int, regionLengthAfter: UInt64
)? {
  guard let machine = HostedMachine(
    cpuCount: Int(cpus), counter: .manual(start: 2_000_000), resetDomain: domain)
  else { return nil }
  let indication = domain.takeResetIndication()
  let stores = HostedPanicStores(machine: machine)
  let archive = HostedPanicArchive()
  // Collection runs on a machine CPU: the firmware's operations take the
  // machine's time on the calling CPU, as the kernel's boot path has them.
  guard let collection = machine.run(cpu: 0, { archive.collect(stores) }) else {
    machine.powerOff()
    return nil
  }
  let regionLength = panicSize(stores.reservedCapacity, { stores.reservedByte($0) })
  let firmwareCount = machine.resetDomain.errorStore?.recordCount ?? 0
  _ = stores.close()
  machine.powerOff()
  return (indication, collection, archive.records, firmwareCount, regionLength)
}

func makePanicWarmResetCase() -> HostedCase {
  HostedCase(
    key: "trace.panic-warm-reset", suite: HostedSuiteName.trace,
    title: "panic record across a warm reset, collected at the next boot",
    cpuCount: 4, reservedBytes: Int(PanicLayout.maxBytes)
  ) { context in
    let cpus: UInt32 = 4
    let machine = context.machine
    let domain = machine.resetDomain
    guard domain.installErrorStore() != nil else {
      return .notVerified("the platform refused its firmware error store")
    }
    guard let boot = hostedPanicFirstBoot(context, cpus: cpus) else {
      return .notVerified("the panicking kernel could not be composed")
    }
    guard let owner = boot.ownerOutcome else {
      return .failed("the machine did not reset through the panic sequence")
    }
    _ = boot.kernel

    // §30: CPU 1 owns the panic; the other three are accounted for.
    let ownerHolds = owner.role == .owner && owner.cause.code == .assertionFailed
      && owner.stoppedCPUs == cpus - 1 && owner.unresponsiveCPUs == 0 && owner.resetRequested
    let mirrored = owner.record == .ramAndFirmware

    guard let second = hostedPanicSecondBoot(domain, cpus: cpus) else {
      return .failed("the next boot could not be composed on the reset domain")
    }
    let indicationHolds = second.indication?.kind == .warm
      && second.indication?.cause == .software && second.indication?.cpu == 1
      && domain.takeResetIndication() == nil

    // §28.4 rule 2: the one panic is collected whole from the reserved
    // region and from the firmware store, byte-identical, exactly once.
    let collectionHolds = second.collection.reservedRegion && second.collection.firmwareStore
      && second.records.count == 2 && second.records.first == second.records.last
      && !(second.records.first?.isEmpty ?? true)
    let exactlyOnce = second.regionLengthAfter == 0 && second.recordCountAfter == 0

    // The archived record validates through the production evidence reader:
    // the cause is the assertion, every CPU is accounted for the way it was
    // stopped, the log tail ends with the cause and the trace tail covers
    // every CPU.
    var evidenceHolds = false
    var stopSourcesHold = false
    var logTailHolds = false
    var traceTailHolds = false
    if let record = second.records.first {
      var cpuStatuses: [PanicCaptureStatus] = []
      var logEntries: [KernelLogEntry] = []
      var tracedCPUs = Set<UInt32>()
      let evidence = readPanicEvidence(
        UInt64(record.count), byte: { record[Int($0)] },
        cpu: { cpuStatuses.append($0.status) },
        logEntry: { logEntries.append($0) },
        traceItem: { tracedCPUs.insert($0.cpu) })
      evidenceHolds = evidence?.cpuCount == UInt64(cpus)
        && evidence?.cause == panicRecordDiagnostic(.assertionFailed)
      let expected: [PanicCaptureStatus] = [
        .captured(.interrupt), .captured(.panicking), .captured(.nonMaskable), .captured(.interrupt),
      ]
      stopSourcesHold = cpuStatuses == expected
      logTailHolds = logEntries.first?.category == .boot && logEntries.last?.category == .panic
      traceTailHolds = tracedCPUs == Set(0..<cpus)
    }

    let rows = [
      "panic-warm-reset\towner-outcome\t" + hostedPanicVerdict(ownerHolds),
      "panic-warm-reset\trecord-mirror\t" + hostedPanicVerdict(mirrored),
      "panic-warm-reset\treset-indication\t" + hostedPanicVerdict(indicationHolds),
      "panic-warm-reset\tdual-source-collection\t" + hostedPanicVerdict(collectionHolds),
      "panic-warm-reset\tcollection-exactly-once\t" + hostedPanicVerdict(exactlyOnce),
      "panic-warm-reset\tevidence-validation\t" + hostedPanicVerdict(evidenceHolds),
      "panic-warm-reset\tstop-sources\t" + hostedPanicVerdict(stopSourcesHold),
      "panic-warm-reset\tlog-tail\t" + hostedPanicVerdict(logTailHolds),
      "panic-warm-reset\ttrace-tail\t" + hostedPanicVerdict(traceTailHolds),
    ]
    let holds = ownerHolds && mirrored && indicationHolds && collectionHolds && exactlyOnce
      && evidenceHolds && stopSourcesHold && logTailHolds && traceTailHolds
    let row = "trace-behavior\tpanic-warm-reset\t" + hostedPanicVerdict(holds)
    return holds
      ? .passed(
        "the production panic sequence's record crossed the warm reset and was collected whole",
        rows: rows + [row])
      : .failed("the hosted panic-warm-reset chain broke", rows: rows + [row])
  }
}
