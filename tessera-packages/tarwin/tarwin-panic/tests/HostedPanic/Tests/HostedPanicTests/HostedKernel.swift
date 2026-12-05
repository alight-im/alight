import Foundation
import KCore
import TarwinArchHostedMachine
import TarwinArchHostedTrace
import TarwinPanic
import TarwinPanicRecord
import TarwinTrace
import XCTest

/// What a CPU's loop does on each pass.
enum Work: Equatable {
  /// Take interrupts and make a scheduling decision.
  case schedule
  /// Mask interrupts and never schedule again: only an NMI reaches it.
  case stallMasked
  /// Take interrupts but never schedule.
  case spin
  /// Fail a kernel assertion.
  case fail
}

/// One boot of a small kernel on the hosted machine: a loop per CPU that
/// stands in for the scheduler, a timer interrupt per CPU that drives the
/// lockup detector, the watchdog serviced from CPU 0's loop, and a
/// `PanicPlatform` made of the hosted machine's panic hardware, this
/// kernel's capture and the section 28.4 record writer over the reset
/// domain's reserved region.
///
/// The counter is manual: the test moves time and the CPUs follow it, so
/// the section 30.2 intervals are the specified ones and nothing depends on
/// how fast the host runs.
final class HostedKernel: @unchecked Sendable {
  static let registerBytes: UInt32 = 24
  static let frameLimit: UInt32 = 16
  static let ringRecords: UInt64 = 64
  static let tick: UInt64 = 1_000_000_000

  let machine: HostedMachine
  let domain: HostedResetDomain
  /// The machine's panic stores as the hosted kernel ports compose them.
  let panicStores: HostedPanicStores
  /// The firmware's persistent error store, on a machine that has one.
  var errorStore: HostedFirmwarePanicStore? { panicStores.firmware }
  let cpuCount: UInt32
  let state: UnsafeMutablePointer<PanicState>
  let area: UnsafeMutablePointer<PanicCaptureArea>
  let detector: UnsafeMutablePointer<LockupDetector>
  private let areaStorage: UnsafeMutableRawBufferPointer
  private let slots: UnsafeMutableBufferPointer<LockupSlot>
  private let bitmap: UnsafeMutableBufferPointer<KernelAtomicUInt64>
  private var servicer: WatchdogServicer<HostedWatchdog>
  private var threads: [HostedCPUThread] = []

  private let lock = NSLock()
  private var work: [Work]
  private var seen: [UInt64]
  private var halted: [Bool]
  private var masked: [Bool]
  private var quit = false
  private var dispatches: UInt64 = 0
  /// The record's log tail: the cause as one kernel log record. This
  /// machine keeps no log ring, so the record is the whole tail.
  /// The kernel log and the per-CPU trace rings, in page-aligned storage.
  private let log: UnsafeMutablePointer<KernelLog>
  private let trace: UnsafeMutablePointer<KernelTraceRings>
  private let ringStorage: [UnsafeMutableRawBufferPointer]
  /// The time the panic sequence published its cause at.
  private var panicTime: UInt64 = 0
  private var services: [UInt64] = []
  private var results: [(cpu: UInt32, outcome: PanicOutcome)] = []
  private var backtraces: [UInt32: [UInt64]] = [:]
  /// When the watchdog was started and serviced.
  var serviceTimes: [UInt64] { lock.withLock { services } }
  /// What each CPU that entered the panic sequence was told when it returned.
  var outcomes: [(cpu: UInt32, outcome: PanicOutcome)] { lock.withLock { results } }
  /// The return addresses each CPU handed to the capture area.
  var capturedFrames: [UInt32: [UInt64]] { lock.withLock { backtraces } }

  init?(domain: HostedResetDomain, cpus: UInt32, bootedAt start: UInt64) {
    guard let machine = HostedMachine(
      cpuCount: Int(cpus), counter: .manual(start: start), resetDomain: domain)
    else { return nil }
    self.machine = machine
    // Boot: compose the reserved region and the platform's table once; a
    // machine whose table is absent or unusable has no firmware store.
    panicStores = HostedPanicStores(machine: machine)
    self.domain = domain
    cpuCount = cpus
    let bytes = PanicCaptureArea.bytesRequired(
      cpuCount: cpus, registerCapacity: Self.registerBytes, frameCapacity: Self.frameLimit)!
    areaStorage = .allocate(byteCount: bytes, alignment: 8)
    state = .allocate(capacity: 1)
    state.initialize(to: PanicState())
    area = .allocate(capacity: 1)
    area.initialize(
      to: PanicCaptureArea(
        storage: areaStorage, cpuCount: cpus, registerCapacity: Self.registerBytes,
        frameCapacity: Self.frameLimit)!)
    guard let logBytes = KernelLog.storageBytes(capacity: Self.ringRecords),
      let traceBytes = KernelTraceRings.storageBytes(
        cpus: UInt64(cpus), capacity: Self.ringRecords)
    else { return nil }
    let logStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(logBytes), alignment: 16384)
    let traceStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(traceBytes), alignment: 16384)
    logStorage.initializeMemory(as: UInt8.self, repeating: 0)
    traceStorage.initializeMemory(as: UInt8.self, repeating: 0)
    ringStorage = [logStorage, traceStorage]
    log = .allocate(capacity: 1)
    trace = .allocate(capacity: 1)
    log.initialize(
      to: KernelLog(
        storage: logStorage, capacity: Self.ringRecords,
        filter: KernelLogFilter(defaultLevel: .info))!)
    trace.initialize(
      to: KernelTraceRings(
        storage: traceStorage, cpus: UInt64(cpus), capacity: Self.ringRecords)!)
    _ = trace.pointee.gate.set(.contextSwitch, enabled: true)
    _ = log.pointee.log(.boot, .notice, cpu: 0, at: { start }, "hosted kernel")
    slots = .allocate(capacity: Int(cpus))
    bitmap = .allocate(capacity: LockupDetector.bitmapWords(cpuCount: cpus))
    detector = .allocate(capacity: 1)
    detector.initialize(
      to: LockupDetector(slots: slots, bitmap: bitmap, cpuCount: cpus, image: .release)!)
    guard var servicer = WatchdogServicer(hardware: HostedWatchdog(machine: machine)),
      servicer.arm(now: start, dispatches: 0)
    else { return nil }
    self.servicer = servicer
    work = Array(repeating: .schedule, count: Int(cpus))
    seen = Array(repeating: 0, count: Int(cpus))
    halted = Array(repeating: false, count: Int(cpus))
    masked = Array(repeating: false, count: Int(cpus))
    services = [start]
    machine.setInterruptHandler { [unowned self] in self.interrupt($0) }
    for cpu in 0..<cpus {
      guard let thread = machine.start(cpu: Int(cpu), { [unowned self] in self.run(cpu) }) else {
        return nil
      }
      threads.append(thread)
    }
  }

  /// Ends the boot: lets a reset machine's halted CPUs go, or tells a
  /// running one's loops to finish, and waits for every CPU's thread.
  func shutDown() {
    // A panic's owner waits on the clock; let it finish.
    if state.pointee.isPanicking, !machine.isReset { finishPanic() }
    lock.withLock { quit = true }
    machine.powerOff()
    for thread in threads { thread.join() }
    threads = []
    machine.setInterruptHandler(nil)
    // No CPU can be inside a firmware operation once its thread has joined.
    _ = panicStores.close()
  }

  deinit {
    detector.deinitialize(count: 1)
    detector.deallocate()
    bitmap.deallocate()
    slots.deallocate()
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
  /// interrupts by the time this returns, so the stall starts at a known
  /// time rather than whenever the loop comes round.
  func set(_ cpus: [UInt32], _ new: Work) {
    lock.withLock { for cpu in cpus { work[Int(cpu)] = new } }
    guard new == .stallMasked else { return }
    let giveUp = Date().addingTimeInterval(60)
    while !(lock.withLock { cpus.allSatisfy { masked[Int($0)] } }), Date() < giveUp { usleep(50) }
  }
  func set(_ cpu: UInt32, _ new: Work) { set([cpu], new) }
  func currentWork(_ cpu: UInt32) -> Work { lock.withLock { work[Int(cpu)] } }
  var policy: WatchdogPolicy { servicer.policy }

  // MARK: CPUs

  private func run(_ cpu: UInt32) {
    let start = machine.counter()
    detector.pointee.cpuOnline(cpu, now: start)
    machine.armDeadline(start + Self.tick)
    machine.restoreInterrupts(0)
    while !machine.isReset, !(lock.withLock { quit || halted[Int(cpu)] }) {
      let entered = machine.counter()
      machine.pollInterrupts()
      if machine.isReset || lock.withLock({ halted[Int(cpu)] }) { break }
      switch currentWork(cpu) {
      case .schedule:
        let now = machine.counter()
        detector.pointee.noteScheduled(cpu: cpu, now: now)
        // The pass is a dispatch. Nothing drains this machine's rings: a
        // full one refuses, and the record holds what it kept.
        _ = trace.pointee.emit(
          .contextSwitch, cpu: UInt64(cpu), at: { now },
          event: { .contextSwitch(previousThread: 0, nextThread: UInt64(cpu) + 1) })
        let decisions = lock.withLock { () -> UInt64 in
          dispatches += 1
          return dispatches
        }
        // CPU 0's loop is also the watchdog thread: it runs only while the
        // scheduler does.
        if cpu == 0,
          servicer.service(now: now, dispatches: decisions, panic: state.pointee) == .serviced
        {
          lock.withLock { services.append(now) }
        }
      case .stallMasked:
        _ = machine.maskInterrupts()
        lock.withLock { masked[Int(cpu)] = true }
      case .spin:
        break
      case .fail:
        panic(.assertion(cpu: cpu, pc: 0x1000 + UInt64(cpu), site: 7), on: cpu)
      }
      lock.withLock { seen[Int(cpu)] = entered }
      usleep(20)
    }
  }

  /// The kernel's panic entry. It returns so that the caller halts.
  func panic(_ cause: PanicCause, on cpu: UInt32) {
    var platform = Platform(kernel: self, hardware: HostedPanicHardware(machine: machine))
    let outcome = state.pointee.run(
      cause, cpu: cpu, image: .release, area: area.pointee, platform: &platform)
    lock.withLock {
      results.append((cpu, outcome))
      halted[Int(cpu)] = true
    }
  }

  private func interrupt(_ interrupt: HostedInterrupt) {
    let cpu = UInt32(interrupt.cpu)
    switch interrupt.source {
    case .stop:
      var platform = Platform(kernel: self, hardware: HostedPanicHardware(machine: machine))
      _ = state.pointee.handleStop(
        cpu: cpu, source: interrupt.nonMaskable ? .nonMaskable : .interrupt, area: area.pointee,
        platform: &platform)
    case .timer:
      let now = machine.counter()
      machine.armDeadline(now + Self.tick)
      if case .panic(let report) = detector.pointee.timerInterrupt(cpu: cpu, now: now) {
        panic(report.cause, on: cpu)
      }
    default:
      break
    }
  }

  // MARK: The test's side: time

  /// Moves time one tick at a time for `seconds`, each time waiting until
  /// every CPU that still takes interrupts has run a pass at the new time.
  /// Once a panic begins the clock keeps moving in small steps until the
  /// machine has reset. Returns false when the machine reset on the way.
  @discardableResult
  func advance(seconds: UInt64, file: StaticString = #filePath, line: UInt = #line) -> Bool {
    let giveUp = Date().addingTimeInterval(60)
    var elapsed: UInt64 = 0
    while elapsed < seconds {
      if machine.isReset { return false }
      machine.advanceCounter(by: Self.tick)
      elapsed += 1
      // The hardware watchdog counts whether or not any CPU runs.
      _ = machine.watchdogResetCount
      let now = machine.counter()
      while !machine.isReset, !state.pointee.isPanicking {
        let behind = lock.withLock {
          (0..<Int(cpuCount)).contains { work[$0] != .stallMasked && seen[$0] < now }
        }
        if !behind { break }
        guard Date() < giveUp else {
          XCTFail("the CPUs did not follow the clock", file: file, line: line)
          return false
        }
        usleep(50)
      }
      if state.pointee.isPanicking { return finishPanic(file: file, line: line) }
    }
    return !machine.isReset
  }

  /// A panic is in progress or about to be: keep the clock and the watchdog
  /// moving until the machine has reset.
  @discardableResult
  func finishPanic(file: StaticString = #filePath, line: UInt = #line) -> Bool {
    let giveUp = Date().addingTimeInterval(60)
    // Until the machine has reset and, when it was a panic that reset it,
    // the owner has returned from the sequence.
    while !machine.isReset
      || (state.pointee.isPanicking
        && !(lock.withLock { results.contains { $0.outcome.role == .owner } }))
    {
      machine.advanceCounter(by: Self.tick / 100)
      _ = machine.watchdogResetCount
      guard Date() < giveUp else {
        XCTFail("the machine did not reset", file: file, line: line)
        return false
      }
      usleep(100)
    }
    return false
  }

  // MARK: PanicPlatform

  struct Platform: PanicPlatform {
    let kernel: HostedKernel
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
    /// time of its last pass, then the host thread's return addresses.
    mutating func capture(cpu: UInt32, into area: borrowing PanicCaptureArea) {
      let (doing, pass) = kernel.lock.withLock { (kernel.work[Int(cpu)], kernel.seen[Int(cpu)]) }
      let code: UInt64
      switch doing {
      case .schedule: code = 0
      case .stallMasked: code = 1
      case .spin: code = 2
      case .fail: code = 3
      }
      for (index, word) in [UInt64(cpu), code, pass].enumerated() {
        for byte in 0..<8 {
          _ = area.putRegisterByte(
            cpu: cpu, offset: UInt32(index * 8 + byte),
            UInt8(truncatingIfNeeded: word >> UInt64(byte * 8)))
        }
      }
      var frames: [UInt64] = []
      for address in Thread.callStackReturnAddresses.prefix(Int(HostedKernel.frameLimit)) {
        let pc = address.uint64Value
        if area.appendFrame(cpu: cpu, pc) { frames.append(pc) }
      }
      kernel.lock.withLock { kernel.backtraces[cpu] = frames }
    }

    /// The log and the record are the record module's (`TarwinPanicRecord`).
    mutating func publish(_ cause: PanicCause, time: UInt64) {
      kernel.lock.withLock { kernel.panicTime = time }
      reportPanicCause(
        cause, time: time, cpu: UInt32(kernel.machine.currentCPU ?? 0), to: kernel.log.pointee)
    }

    mutating func writeRecord(_ cause: PanicCause, from area: borrowing PanicCaptureArea)
      -> PanicRecordOutcome
    {
      let region = kernel.domain.reservedRegion
      return writePanicRecord(
        cause, time: kernel.lock.withLock { kernel.panicTime }, area: area,
        log: kernel.log.pointee, trace: kernel.trace.pointee, capacity: UInt64(region.count),
        put: { region[Int($0)] = $1 }, persist: {},
        // §28.4 rule 2: the committed record, read back from the region.
        mirrorCommitted: { length in
          kernel.errorStore?.mirrorPanic(length: length) { region[Int($0)] } ?? false
        })
    }
  }
}

/// The panic record a previous boot left in the reserved region, as the
/// next boot reads it.
struct LeftRecord {
  let region: UnsafeMutableRawBufferPointer
  var capacity: UInt64 { UInt64(region.count) }
  var get: (UInt64) -> UInt8 { { region[Int($0)] } }
  var length: UInt64 { panicSize(capacity, get) }
  var diagnostic: TarwinDiagnostic? { panicRecordCause(capacity, get) }

  /// The payload of the `index`th section of `kind`.
  func section(_ kind: UInt8, _ index: Int) -> [UInt8]? {
    let length = Int(self.length)
    var at = Int(PanicLayout.header)
    var found = 0
    while at + 5 <= length {
      var size = 0
      for i in 0..<4 { size |= Int(region[at + 1 + i]) << (i * 8) }
      guard at + 5 + size <= length else { return nil }
      if region[at] == kind {
        if found == index { return Array(region[(at + 5)..<(at + 5 + size)]) }
        found += 1
      }
      at += 5 + size
    }
    return nil
  }

  /// The cause the record's log tail ends with: its newest log entry.
  var cause: PanicCause? {
    guard let log = section(3, 0),
      let last = panicLogTailEntry(
        length: UInt64(log.count), fromNewest: 0, byte: { log[Int($0)] }),
      last.category == .panic
    else { return nil }
    return PanicCauseEncoding.decode(byteCount: Int(last.length)) { last.bytes[$0] }?.cause
  }

  /// The log tail's entries, oldest first.
  var logEntries: [KernelLogEntry] {
    guard let log = section(3, 0) else { return [] }
    let count = panicLogTailEntries(length: UInt64(log.count))
    return (0..<count).reversed().compactMap {
      panicLogTailEntry(length: UInt64(log.count), fromNewest: $0, byte: { log[Int($0)] })
    }
  }

  /// The CPUs the trace tail holds records of.
  var tracedCPUs: Set<UInt32> {
    guard let trace = section(4, 0) else { return [] }
    let count = panicTraceTailItems(length: UInt64(trace.count))
    return Set(
      (0..<count).compactMap {
        panicTraceTailItem(length: UInt64(trace.count), fromNewest: $0, byte: { trace[Int($0)] })?
          .cpu
      })
  }

  /// How a CPU was stopped, and the register words it saved.
  func registers(_ cpu: UInt32) -> (status: UInt8, words: [UInt64])? {
    guard let payload = section(1, Int(cpu)), payload.count >= 5 else { return nil }
    let bytes = Array(payload.dropFirst(5))
    let words = stride(from: 0, to: bytes.count - bytes.count % 8, by: 8).map { at in
      (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[at + $1]) << UInt64($1 * 8) }
    }
    return (payload[4], words)
  }

  func frames(_ cpu: UInt32) -> [UInt64]? {
    guard let payload = section(2, Int(cpu)), payload.count >= 4 else { return nil }
    let bytes = Array(payload.dropFirst(4))
    return stride(from: 0, to: bytes.count - bytes.count % 8, by: 8).map { at in
      (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[at + $1]) << UInt64($1 * 8) }
    }
  }

  /// Boot-time collection: archives the record and clears the region.
  func collect() -> [UInt8]? {
    var archive: [UInt8] = []
    let expected = length
    guard
      collectPanic(
        capacity, get, beginArchive: { $0 == expected },
        archiveByte: { _, byte in
          archive.append(byte)
          return true
        }, finishArchive: { UInt64(archive.count) == expected },
        { region[Int($0)] = $1 }, {})
    else { return nil }
    return archive
  }
}

// The hosted watchdog has the shape of the panic package's hardware
// protocol without naming it; the kernel that links both states it.
extension HostedWatchdog: @retroactive PlatformWatchdog {}
