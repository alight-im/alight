import TarwinBlockQos
import TarwinBlockQosKernel
import TarwinObject
import TarwinSched
import TarwinSchedKernel
import TarwinTime
import XCTest

private struct NoopMachine: SchedulerMachine {
  mutating func save(thread: UInt64) {}
  mutating func restore(thread: UInt64) {}
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

private enum TestPlatform: KernelSchedulerPlatform {
  typealias Machine = NoopMachine

  nonisolated(unsafe) static var records: UnsafeMutablePointer<KernelSchedulerThread>?
  nonisolated(unsafe) static var counter: UInt64 = 0

  static func counterTicks() -> UInt64 { counter }
  static func maskInterrupts() -> UInt64 { 0 }
  static func restoreInterrupts(_ state: UInt64) {}
  static func enableInterrupts() {}
  static func currentCPU() -> Int { 0 }
  static func setDeadline(_ monotonic: UInt64?) -> Bool { true }
  static func switchThread(from: UInt64, to: UInt64, on cpu: Int) {}
  static func sendReschedule(to cpu: Int) -> Bool { true }
  static func spinHint() {}
  static func waitForInterrupt() {}

  static func record(of thread: UInt64) -> UnsafeMutablePointer<KernelSchedulerThread>? {
    guard thread > 0, thread <= 8, let records else { return nil }
    return unsafe records.advanced(by: Int(thread))
  }

  static func placement(of thread: UInt64) -> SchedulerThreadPlacement {
    SchedulerThreadPlacement(
      job: 1, requiredFeatures: .max, demand: 0,
      jobUsedPpb: 0, jobLimitPpb: .max, entitled: true)
  }

  static func fault(_ fault: KernelSchedulerFault) -> Never {
    fatalError("scheduler fault \(fault)")
  }
}

private final class SchedulerFixture {
  let records: UnsafeMutablePointer<KernelSchedulerThread>
  let clocks: UnsafeMutablePointer<SystemClocks>
  let memory: UnsafeMutableRawBufferPointer
  let scheduler: KernelScheduler<TestPlatform>

  init?() {
    let recordPointer = UnsafeMutablePointer<KernelSchedulerThread>.allocate(capacity: 9)
    unsafe recordPointer.initialize(repeating: KernelSchedulerThread(), count: 9)
    let clockPointer = UnsafeMutablePointer<SystemClocks>.allocate(capacity: 1)
    guard let systemClocks = SystemClocks(frequency: 1_000_000_000, counter: 0) else { return nil }
    unsafe clockPointer.initialize(to: systemClocks)
    guard let bytes = KernelScheduler<TestPlatform>.storageBytes(
      cpus: 1, threadsPerCPU: 8, timerSlots: 4)
    else { return nil }
    let allocation = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 64)
    TestPlatform.records = recordPointer
    TestPlatform.counter = 0
    let description = [
      KernelSchedulerCPU(
        cluster: 0, features: .max, capacity: 1_000, energy: 1, efficiency: false)
    ]
    guard let scheduler = description.withUnsafeBufferPointer({ cpus in
      unsafe KernelScheduler<TestPlatform>.compose(
        in: allocation, cpus: cpus, clocks: UnsafePointer(clockPointer),
        threadsPerCPU: 8, timerSlots: 4, now: 0,
        machine: { _ in NoopMachine() })
    }) else { return nil }
    records = recordPointer
    clocks = clockPointer
    memory = allocation
    self.scheduler = scheduler
  }

  deinit {
    memory.deallocate()
    unsafe clocks.deinitialize(count: 1)
    clocks.deallocate()
    unsafe records.deinitialize(count: 9)
    records.deallocate()
    TestPlatform.records = nil
  }
}

private final class CeilingStorage {
  let slots: UnsafeMutableBufferPointer<BlockQosCeilingSlot>
  let buckets: UnsafeMutableBufferPointer<Int32>

  init() {
    slots = .allocate(capacity: 4)
    for index in slots.indices {
      unsafe slots.baseAddress!.advanced(by: index).initialize(to: BlockQosCeilingSlot())
    }
    buckets = .allocate(capacity: 4)
    buckets.initialize(repeating: -1)
  }

  deinit {
    slots.deinitialize()
    slots.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
  }
}

private struct StaticExecutionContext: BlockQosExecutionContext {
  var report: BlockQosExecutionReport?

  mutating func executionReport() -> BlockQosExecutionReport? { report }
}

final class KernelIntegrationTests: XCTestCase {
  /// The native scheduler reports its internal numbering, whose zero is the
  /// idle context. Block QoS must receive the ABI numbering used by thread
  /// policy and job I/O ceilings; this end-to-end test would stamp Utility as
  /// Standard if the conversion were missing.
  func testSchedulerExecutionReportUsesABIClassScale() throws {
    let fixture = try XCTUnwrap(SchedulerFixture())
    XCTAssertTrue(fixture.scheduler.create(thread: 1, qos: SchedClass.utility))
    XCTAssertTrue(fixture.scheduler.wake(1))

    var execution = BlockQosKernelExecution(scheduler: fixture.scheduler, process: 77)
    let report = try XCTUnwrap(execution.executionReport())
    XCTAssertEqual(report.effectiveClass, BlockThreadClass.utility)
    XCTAssertEqual(report.process, 77)
  }

  /// A job-tree standing is the production lifecycle publication: its I/O
  /// rank reaches the block projection under the process object's identity,
  /// and a terminating gate unauthenticates further mediated client work.
  func testStandingPublicationReachesProcessThreading() throws {
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 4)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 2)
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    defer {
      jobs.deinitialize()
      members.deinitialize()
      jobs.deallocate()
      members.deallocate()
    }
    let source = KoidSource()
    let rootHeader = ObjectHeader(
      source: source, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
    let limits = JobLimits(
      processes: 2, threadsPerProcess: 2, handlesPerProcess: 4,
      footprint: .max, cpuShare: 100, maxQos: 5, jetsamBand: 0,
      ioRank: BlockThreadClass.interactive, entitlements: 0, denials: 0,
      killOnClose: false)
    let tree = JobTree(jobs: jobs, members: members, root: rootHeader, limits: limits)!
    let childHeader = ObjectHeader(
      source: source, ownerJob: rootHeader.koid, kind: TarwinKind.job, maximumRights: 0)!
    let child = try XCTUnwrap(tree.create(childHeader, under: tree.root, policy: limits))
    let processHeader = ObjectHeader(
      source: source, ownerJob: childHeader.koid, kind: TarwinKind.process, maximumRights: 0)!
    let member = try XCTUnwrap(tree.attach(processHeader, to: child))
    let standing = try XCTUnwrap(tree.standing(member))

    let storage = CeilingStorage()
    guard let ceilings = BlockQosProcessCeilings(
      slots: storage.slots, buckets: storage.buckets)
    else {
      XCTFail("process-ceiling projection rejected valid storage")
      return
    }
    let contextReport = BlockQosExecutionReport(
      effectiveClass: BlockThreadClass.initiated, process: processHeader.koid)
    var threading = BlockQosProcessThreading(
      context: StaticExecutionContext(report: contextReport), ceilings: ceilings)

    XCTAssertNil(threading.threadReport())
    XCTAssertTrue(threading.apply(standing: standing, process: processHeader.koid))
    guard let report = threading.threadReport() else {
      XCTFail("standing publication did not reach the execution projection")
      return
    }
    XCTAssertEqual(report.effectiveClass, BlockThreadClass.initiated)
    XCTAssertEqual(report.ioCeiling, BlockThreadClass.interactive)

    XCTAssertTrue(tree.kill(child))
    let terminating = try XCTUnwrap(tree.standing(member))
    XCTAssertTrue(threading.apply(standing: terminating, process: processHeader.koid))
    XCTAssertNil(threading.threadReport())
  }
}
