#if os(Linux)
import Foundation
import XCTest
import TarwinArchHosted
import TarwinMM
import TarwinMMHosted
import TarwinObject
import TarwinSyscall
import TarwinTaskProtocol
@testable import TarwindKernel
@testable import TarwinTaskTransport

final class MemoryPressureTests: XCTestCase {
  var directory: URL!
  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

  private func boot(_ host: RecordingHost = RecordingHost()) throws -> Tarwind {
    try Tarwind.boot(.init(
      diskPath: directory.appendingPathComponent("disk").path,
      systemImagePath: directory.appendingPathComponent("system").path,
      panicRecordPath: "panic", taskExecutablePath: "task"), host: host)
  }

  private func attachHosted(_ kernel: Tarwind, _ process: TarwindProcessID) throws -> HostedTaskInstance {
    let task = SpawnedTask(pid: 1, ports: KernelTaskPorts(commandSend: 0, gateReceive: 0, taskControl: 0))
    let mappings = HostedTaskCommandMappings { _, _ in TaskCommandReply(status: 0) }
    return try kernel.state.lock.withLock {
      let record = try XCTUnwrap(kernel.state.processes[process])
      let hosted = try HostedTaskInstance(task: task, mappings: mappings)
      record.hosted = hosted
      return hosted
    }
  }

  private func makeRootCached(_ kernel: Tarwind) {
    kernel.state.lock.withLock {
      var policy = kernel.state.jobTree.pointee.policy(kernel.state.jobTree.pointee.root)!
      policy.jetsamBand = 0
      XCTAssertTrue(kernel.state.jobTree.pointee.tighten(kernel.state.jobTree.pointee.root, to: policy))
    }
  }

  private func mapAnonymous(_ hosted: HostedTaskInstance, pages: UInt64 = 1) throws {
    let size = pages * hostedPageSize
    let memory = try HostedMemoryEntry.anonymous(size: size)
    try hosted.space.map(try HostedMapCommand(
      address: hosted.space.window.lowerBound, size: size, entry: memory,
      protection: [.read, .write]))
  }

  private func servicePressure(_ kernel: Tarwind, _ level: HostPressureLevel) {
    kernel.injectHostMemoryPressure(level)
    kernel.state.lock.withLock { kernel.state.serviceMemoryPressure() }
  }

  private var handleTableBytes: UInt64 {
    UInt64(256 * MemoryLayout<HandleCell>.stride)
  }
  private var objectHeaderBytes: UInt64 {
    UInt64(MemoryLayout<ObjectHeader>.stride)
  }
  private var processMetadataBytes: UInt64 {
    UInt64(256 * MemoryLayout<ThreadSlot>.stride) + UInt64(MemoryLayout<ProcessExecution>.stride)
      + UInt64(MemoryLayout<JobMember>.stride) + UInt64(MemoryLayout<UserAddressSpace>.stride)
      + UInt64(128 * MemoryLayout<MappingRecord>.stride)
      + UInt64(32 * MemoryLayout<ReservationRecord>.stride)
  }
  private var fixedProcessBytes: UInt64 { handleTableBytes + processMetadataBytes }
  private func memoryObjectKernelBytes(pages: UInt64) -> UInt64 {
    UInt64(MemoryLayout<MemoryObjectRecord>.stride)
      + pages * UInt64(MemoryLayout<MemoryObjectPage>.stride)
      + UInt64(MemoryLayout<MemoryComposition.Binding>.stride)
  }


  private func call(_ kernel: Tarwind, _ process: TarwindProcessID,
    _ number: UInt64, _ arguments: [UInt64] = []) -> CallResult {
    var words = arguments
    words.append(contentsOf: repeatElement(0, count: max(0, 6 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5]))
    guard case .completed(let result) = kernel.gate.call(process: process, registers: &registers)
    else { XCTFail("call unexpectedly blocked"); return CallResult(status: .max) }
    return result
  }

  func testInjectedWarningIsServicedByKernelWorker() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    makeRootCached(kernel)
    let process = kernel.createKernelProcess(name: "pressure-worker")
    _ = try attachHosted(kernel, process)

    kernel.injectHostMemoryPressure(.warning)
    let deadline = Date().addingTimeInterval(1)
    var notice: HostPressureLevel?
    while notice != .warning && Date() < deadline {
      Thread.sleep(forTimeInterval: 0.005)
      notice = kernel.state.lock.withLock { kernel.state.processes[process]?.lastPressureNotice }
    }
    XCTAssertEqual(notice, .warning)
  }

  func testCriticalVictimFootprintIncludesMemoryObjectsAfterVolatileReclaim() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    makeRootCached(kernel)
    let process = kernel.createKernelProcess(name: "pressure-memory-object-footprint")
    let objectPage: UInt64 = 16384
    let memory = call(kernel, process, TarwinCall.memoryCreate, [2 * objectPage, 0]).first
    let input = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    input.withUnsafeMutableBytes { $0[0] = 1 }
    for page in 0..<2 {
      XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
        [memory, UInt64(page) * objectPage, input.address, 1]).code, 0)
    }

    let hosted = try attachHosted(kernel, process)
    let purgeable = try HostedPurgeableMemory(size: hostedPageSize)
    try purgeable.makeVolatile()
    try hosted.space.map(try HostedMapCommand(
      address: hosted.space.window.lowerBound, size: hostedPageSize, entry: purgeable.entry,
      protection: [.read, .write]))

    var terminated: [UInt64] = []
    kernel.state.lock.withLock {
      kernel.state.pressureTerminationHandler = { event, _ in terminated.append(event.process) }
    }
    servicePressure(kernel, .critical)

    XCTAssertEqual(hosted.space.footprint, 0)
    XCTAssertEqual(terminated.count, 1)
    let event = kernel.state.lock.withLock { kernel.state.jetsamLedger.pointee.event(1) }
    XCTAssertEqual(event?.bytes,
      2 * objectPage + fixedProcessBytes + objectHeaderBytes + memoryObjectKernelBytes(pages: 2))
  }

  func testWarningSignalsProcessAndReclaimsVolatileMemoryWithoutJetsam() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    makeRootCached(kernel)
    let process = kernel.createKernelProcess(name: "pressure-warning")
    let hosted = try attachHosted(kernel, process)
    let purgeable = try HostedPurgeableMemory(size: hostedPageSize)
    try purgeable.makeVolatile()
    try hosted.space.map(try HostedMapCommand(
      address: hosted.space.window.lowerBound, size: hostedPageSize, entry: purgeable.entry,
      protection: [.read, .write]))
    XCTAssertEqual(hosted.space.footprint, hostedPageSize)

    var notices: [(UInt64, HostPressureLevel)] = []
    var terminated: [UInt64] = []
    kernel.state.lock.withLock {
      kernel.state.pressureNoticeSink = { notices.append(($0, $1)) }
      kernel.state.pressureTerminationHandler = { event, _ in terminated.append(event.process) }
    }
    servicePressure(kernel, .warning)

    let koid = kernel.state.lock.withLock { kernel.state.processes[process]?.processHeader.pointee.koid }
    XCTAssertEqual(notices.count, 1)
    XCTAssertEqual(notices.first?.0, koid)
    XCTAssertEqual(notices.first?.1, .warning)
    XCTAssertEqual(hosted.space.footprint, 0)
    XCTAssertEqual(try purgeable.state(), .empty)
    XCTAssertTrue(terminated.isEmpty)
    XCTAssertEqual(kernel.state.lock.withLock { kernel.state.jetsamLedger.pointee.count() }, 0)
    XCTAssertEqual(
      kernel.state.lock.withLock { kernel.state.processes[process]?.lastPressureNotice }, .warning)
  }

  func testCriticalTerminatesLowestBandVictimAndRecordsJetsamEvent() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    makeRootCached(kernel)
    let process = kernel.createKernelProcess(name: "pressure-critical")
    let hosted = try attachHosted(kernel, process)
    try mapAnonymous(hosted)
    XCTAssertEqual(hosted.space.footprint, hostedPageSize)

    var terminated: [(UInt64, TarwindProcessID)] = []
    kernel.state.lock.withLock {
      kernel.state.pressureTerminationHandler = { event, process in terminated.append((event.process, process)) }
    }
    servicePressure(kernel, .critical)

    let koid = kernel.state.lock.withLock { kernel.state.processes[process]?.processHeader.pointee.koid }
    XCTAssertEqual(terminated.count, 1)
    XCTAssertEqual(terminated.first?.0, koid)
    XCTAssertEqual(terminated.first?.1, process)
    let event = kernel.state.lock.withLock { kernel.state.jetsamLedger.pointee.event(1) }
    XCTAssertEqual(event?.koid, koid)
    XCTAssertEqual(event?.band, 0)
    XCTAssertEqual(event?.bytes, hostedPageSize + fixedProcessBytes)
    XCTAssertEqual(event?.reason, .memoryPressure)
  }


  func testCriticalReclaimsSystemCriticalMemoryThenPanicsOnUnreclaimableFootprint() throws {
    let host = RecordingHost()
    let kernel = try boot(host)
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "pressure-system-reclaim")
    let hosted = try attachHosted(kernel, process)
    let purgeable = try HostedPurgeableMemory(size: hostedPageSize)
    try purgeable.makeVolatile()
    try hosted.space.map(try HostedMapCommand(
      address: hosted.space.window.lowerBound, size: hostedPageSize, entry: purgeable.entry,
      protection: [.read, .write]))
    XCTAssertEqual(hosted.space.footprint, hostedPageSize)

    servicePressure(kernel, .critical)
    XCTAssertEqual(hosted.space.footprint, 0)
    XCTAssertEqual(host.lock.withLock { host.panics }, 1)
    XCTAssertTrue(kernel.state.lock.withLock { kernel.state.stopped })
  }

  func testCriticalWithoutNoncriticalVictimPanics() throws {
    let host = RecordingHost()
    let kernel = try boot(host)
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "pressure-system-critical")
    let hosted = try attachHosted(kernel, process)
    try mapAnonymous(hosted)

    servicePressure(kernel, .critical)
    XCTAssertEqual(host.lock.withLock { host.panics }, 1)
    XCTAssertTrue(kernel.state.lock.withLock { kernel.state.stopped })
  }
  func testExactFootprintAboveLimitJetsamsProcess() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    makeRootCached(kernel)
    kernel.state.lock.withLock {
      var policy = kernel.state.jobTree.pointee.policy(kernel.state.jobTree.pointee.root)!
      policy.footprint = hostedPageSize + fixedProcessBytes
      XCTAssertTrue(kernel.state.jobTree.pointee.tighten(kernel.state.jobTree.pointee.root, to: policy))
    }
    let process = kernel.createKernelProcess(name: "footprint-limit")
    let hosted = try attachHosted(kernel, process)
    try mapAnonymous(hosted, pages: 2)
    XCTAssertEqual(hosted.space.footprint, 2 * hostedPageSize)

    let record = try XCTUnwrap(kernel.state.lock.withLock { kernel.state.processes[process] })
    var terminated: [(UInt64, TarwindProcessID)] = []
    kernel.state.lock.withLock {
      kernel.state.pressureTerminationHandler = { event, process in terminated.append((event.process, process)) }
      kernel.state.synchronizeFootprint(record)
    }

    let koid = kernel.state.lock.withLock { kernel.state.processes[process]?.processHeader.pointee.koid }
    XCTAssertEqual(terminated.count, 1)
    XCTAssertEqual(terminated.first?.0, koid)
    XCTAssertEqual(terminated.first?.1, process)
    let event = kernel.state.lock.withLock { kernel.state.jetsamLedger.pointee.event(1) }
    XCTAssertEqual(event?.koid, koid)
    XCTAssertEqual(event?.band, 0)
    XCTAssertEqual(event?.bytes, 2 * hostedPageSize + fixedProcessBytes)
    XCTAssertEqual(event?.reason, .footprintLimit)
    XCTAssertFalse(kernel.state.lock.withLock { kernel.state.stopped })
  }

  func testExactFootprintAtLimitSynchronizesWithoutJetsam() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    makeRootCached(kernel)
    kernel.state.lock.withLock {
      var policy = kernel.state.jobTree.pointee.policy(kernel.state.jobTree.pointee.root)!
      policy.footprint = hostedPageSize + fixedProcessBytes
      XCTAssertTrue(kernel.state.jobTree.pointee.tighten(kernel.state.jobTree.pointee.root, to: policy))
    }
    let process = kernel.createKernelProcess(name: "footprint-at-limit")
    let hosted = try attachHosted(kernel, process)
    try mapAnonymous(hosted)

    let record = try XCTUnwrap(kernel.state.lock.withLock { kernel.state.processes[process] })
    var terminated: [UInt64] = []
    kernel.state.lock.withLock {
      kernel.state.pressureTerminationHandler = { event, _ in terminated.append(event.process) }
      kernel.state.synchronizeFootprint(record)
      XCTAssertEqual(
        kernel.state.jobTree.pointee.usage(kernel.state.jobTree.pointee.root)?.footprint,
        hostedPageSize + fixedProcessBytes)
    }
    XCTAssertTrue(terminated.isEmpty)
    XCTAssertFalse(kernel.state.lock.withLock { kernel.state.stopped })
  }

}
#endif
