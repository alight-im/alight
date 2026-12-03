import TarwinABI
import TarwinDevice
import TarwinObserveSites
import TarwinPanic
import TarwinSyscall
import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A kernel log in test storage and the logger service reading its ring.
private final class Log {
  let storage: UnsafeMutableRawBufferPointer
  let log: KernelLog
  let view: KernelLogRingView
  var drain: KernelLogDrain
  var clock: UInt64 = 0

  init?(capacity: UInt64 = 64, filter: KernelLogFilter = KernelLogFilter(defaultLevel: .trace)) {
    guard let bytes = KernelLog.storageBytes(capacity: capacity) else { return nil }
    storage = .allocate(byteCount: Int(bytes), alignment: 4096)
    guard let log = KernelLog(storage: storage, capacity: capacity, filter: filter),
      let view = KernelLogRingView(mapping: log.ringRegion),
      let drain = KernelLogDrain(capacity: view.capacity)
    else {
      storage.deallocate()
      return nil
    }
    self.log = log
    self.view = view
    self.drain = drain
  }
  deinit { storage.deallocate() }

  // Forwarders: test macros cannot capture a noncopyable value.
  func tick() -> UInt64 {
    clock += 1
    return clock
  }
  func report(_ diagnostic: DeviceDiagnostic, cpu: UInt64 = 0) -> KernelLogWriteResult {
    log.report(diagnostic, cpu: cpu, at: tick)
  }
  func report(_ result: DispatchResult, process: UInt64, pc: UInt64) -> KernelLogWriteResult? {
    log.report(result, process: process, pc: pc, cpu: 1, at: tick)
  }
  func report(_ cause: PanicCause) -> KernelLogWriteResult {
    log.report(cause, cpu: UInt64(cause.cpu), at: tick)
  }

  /// Every entry the logger service takes from the ring now.
  func take() -> [Taken] {
    var entries = [Taken]()
    while true {
      let result = drain.step(
        head: view.head(), copyByte: { view.copyByte($0, $1) },
        sink: { entry in
          entries.append(
            Taken(
              report: entry.diagnosticReport,
              text: (0..<Int(entry.length)).map { entry.bytes[$0] }))
          return true
        },
        releaseTail: { view.releaseTail($0) })
      if result != .progress { return entries }
    }
  }
}

private struct Taken {
  let report: TarwinDiagnosticReport?
  let text: [UInt8]
}

/// A device whose teardown always completes.
private struct Device: DriverRestartPlatform {
  mutating func preserveOutstandingRequests() -> Bool { true }
  mutating func quiesceInterrupts() -> Bool { true }
  mutating func revokeMmio() -> Bool { true }
  mutating func retireDma() -> Bool { true }
  mutating func resetDevice() -> Bool { true }
  mutating func replayBlockRequests() -> Bool { true }
  mutating func resumeNetworkQueues() -> Bool { true }
  mutating func signalStreamOverrun() -> Bool { true }
  mutating func completeDeviceRemoved() {}
}

/// What the logger service reads after the device package restarts a driver
/// for `failure`.
private func restartReports(_ failure: DriverFailure, group: UInt64) throws
  -> [TarwinDiagnosticReport?]
{
  let box = try #require(Log())
  var coordinator = try #require(
    DeviceRestartCoordinator(group: group, epoch: 4, budget: .storage))
  var device = Device()
  var results = [KernelLogWriteResult]()
  coordinator.begin(failure: failure, at: 10, platform: &device) {
    results.append(box.report($0))
  }
  #expect(results == [.stored])
  return box.take().map(\.report)
}

// Sections 19.6 and 35: a driver restart reaches the log as TARWIN-D0002
// carrying why the driver was restarted.
@Test func aDriverRestartIsLoggedWithTheCauseTheDevicePackageSaw() throws {
  let terminated = try restartReports(.terminated, group: 0x51)
  #expect(terminated == [.driverRestart(device: 0x51, cause: .processTerminated)])
  let hung = try restartReports(.hung, group: 0x52)
  #expect(hung == [.driverRestart(device: 0x52, cause: .watchdogHung)])
}

// Section 35: TARWIN-D0003 is a DMA fault and the driver is restarted, so the
// log holds the fault and then the restart it caused.
@Test func aDMAFaultIsLoggedAsTheFaultAndThenTheRestartItCaused() throws {
  let reports = try restartReports(.dmaFault, group: 0x77)
  #expect(reports.count == 2)
  #expect(reports.first??.diagnostic == .dmaFault)
  #expect(reports.first??.subject == 0x77)
  #expect(reports.last == .driverRestart(device: 0x77, cause: .dmaFault))
}

@Test func aDeviceWithoutIommuCoverageIsLoggedAboutItsGroup() throws {
  let box = try #require(Log())
  let result = box.report(DeviceDiagnostic(code: .deviceWithoutIommuCoverage, group: 9, epoch: 1))
  #expect(result == .stored)
  let taken = box.take()
  #expect(taken.count == 1)
  #expect(taken.first?.report?.diagnostic == .deviceWithoutIommuCoverage)
  #expect(taken.first?.report?.subject == 9)
}

// TARWIN-D0002 is reported "with cause": a restart nobody explains is not
// logged as one.
@Test func aRestartWithoutACauseIsNotLogged() throws {
  let box = try #require(Log())
  #expect(box.report(DeviceDiagnostic(code: .driverRestart, group: 9, epoch: 1)) == .filtered)
  #expect(box.take().isEmpty)
}

// A log list that turns the device category off drops device diagnostics like
// any other entry, and says so.
@Test func theLogListDecidesWhetherADeviceDiagnosticIsRecorded() throws {
  var filter = KernelLogFilter(defaultLevel: .trace)
  filter.set(.device, minimum: nil)
  let box = try #require(Log(filter: filter))
  let result = box.report(
    DeviceDiagnostic(code: .dmaFault, group: 3, epoch: 2, failure: .dmaFault))
  #expect(result == .filtered)
  #expect(box.take().isEmpty)
}

// A DMA fault makes two entries; when the ring holds only the first, the
// caller learns the second was lost.
@Test func aDMAFaultThatOnlyHalfFitsReportsTheLoss() throws {
  let box = try #require(Log())
  // Leave room for exactly one more entry.
  for _ in 1..<box.view.capacity {
    #expect(
      box.report(DeviceDiagnostic(code: .driverRestart, group: 1, epoch: 1, failure: .hung))
        == .stored)
  }
  let result = box.report(
    DeviceDiagnostic(code: .dmaFault, group: 3, epoch: 2, failure: .dmaFault))
  #expect(result == .full)
  #expect(box.view.lost == 1)
  let taken = box.take()
  #expect(UInt64(taken.count) == box.view.capacity)
  #expect(taken.last?.report?.diagnostic == .dmaFault)
}

// Sections 12.1 and 35: a call from outside LibTessera's code is logged as
// TARWIN-S0001 about the process being terminated; a dispatched call is not a
// diagnostic.
@Test func onlyACallRefusedForItsOriginIsLoggedAsABadOrigin() throws {
  let box = try #require(Log())
  #expect(box.report(.stopCaller, process: 40, pc: 0x1000) == nil)
  #expect(
    box.report(
      .returned(CallResult(status: 0, detail: 0, first: 0, second: 0)), process: 40, pc: 0x1000)
      == nil)
  #expect(box.take().isEmpty)

  #expect(box.report(.terminateBadOrigin, process: 41, pc: 0x7fff_0000_1234) == .stored)
  let taken = box.take()
  #expect(taken.count == 1)
  #expect(taken.first?.report?.diagnostic == .systemCallOutsideLibTessera)
  #expect(taken.first?.report?.subject == 41)
  #expect(taken.first?.report?.detail == 0x7fff_0000_1234)
}

// Sections 30.1 and 35: every panic cause is logged under the code the panic
// package spells for it, with where it happened.
@Test func aPanicCauseIsLoggedUnderTheCodeThePanicPackageSpells() throws {
  let causes: [PanicCause] = [
    .kernelFault(cpu: 1, pc: 0xffff_8000_0000_1000, address: 0x18, syndrome: 0x9600_0004),
    .assertion(cpu: 0, pc: 0xffff_8000_0000_2000, site: 77),
    .tagCheck(cpu: 2, pc: 0xffff_8000_0000_3000, address: 0xffff_9000_0000_0040, syndrome: 1),
    .criticalProcessExited(cpu: 3, process: 12, terminationReason: 5),
    .uncorrectableMemoryError(cpu: 0, physicalAddress: 0x4000_0000, record: 2),
  ]
  let box = try #require(Log())
  for cause in causes { #expect(box.report(cause) == .stored) }
  let taken = box.take()
  #expect(taken.count == causes.count)
  for (cause, entry) in zip(causes, taken) {
    var spelled = [UInt8](repeating: 0, count: PanicCode.spellingLength)
    cause.code.spell { spelled[$0] = $1 }
    #expect(Array(entry.text.prefix(spelled.count)) == spelled)
    let report = try #require(entry.report)
    #expect(report.diagnostic == TarwinDiagnostic(cause.code))
    #expect(report.subject == cause.pc)
    #expect(report.detail == cause.address)
  }
}

private func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Thread-CPU nanoseconds per logged device diagnostic, best of several
/// batches, in a ring of `capacity` records after `history` earlier reports.
private func reportCost(capacity: UInt64, history: Int) throws -> Double {
  let box = try #require(Log(capacity: capacity))
  let diagnostic = DeviceDiagnostic(code: .dmaFault, group: 3, epoch: 2, failure: .dmaFault)
  var stored = 0
  let site = {
    if box.report(diagnostic, cpu: UInt64(stored & 7)) == .stored { stored += 1 }
    // The logger service keeps up.
    box.view.releaseTail(box.view.head())
  }
  for _ in 0..<history { site() }
  var best = UInt64.max
  for _ in 0..<8 {
    let start = cpuNanoseconds()
    for _ in 0..<5_000 { site() }
    best = min(best, cpuNanoseconds() - start)
  }
  #expect(stored == history + 40_000)
  return Double(best) / 5_000
}

// Reporting a diagnostic costs the same in the largest ring after a long
// history as in the smallest ring at boot.
@Test func reportingADiagnosticCostsTheSameWhateverTheLogHolds() throws {
  let small = try reportCost(capacity: 64, history: 0)
  let large = try reportCost(capacity: 65_536, history: 60_000)
  #expect(
    large <= small * 4 + 400,
    "64 records at boot: \(small) ns, 65,536 after 60,000 reports: \(large) ns")
}
