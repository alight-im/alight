import Foundation
import XCTest
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

/// Object.info and Object.setName: versioned topic production with the size
/// negotiation the spec contracts, per-kind truth from the owning lane.
final class ObjectPropertyTests: XCTestCase {
  var directory: URL!
  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

  private func boot() throws -> Tarwind {
    try Tarwind.boot(.init(
      diskPath: directory.appendingPathComponent("disk").path,
      systemImagePath: directory.appendingPathComponent("system").path,
      panicRecordPath: "panic", taskExecutablePath: "task"), host: RecordingHost())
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

  private func seedThread(_ kernel: Tarwind, _ process: TarwindProcessID, qos: UInt32 = 2)
    -> (thread: UInt64, handle: UInt64)?
  {
    kernel.state.lock.withLock {
      let state = kernel.state
      guard let record = state.processes[process],
        let header = ObjectHeader(
          source: state.source, ownerJob: record.execution.pointee.job.id,
          kind: TarwinKind.thread, maximumRights: TarwinRights.defaultCreated)
      else { return nil }
      let stored = state.arena.store(consume header)
      state.headers.append(stored)
      let koid = stored.pointee.koid
      var installed: UInt64 = 0
      switch record.withHandlesWriter({ table in
        table.install(UnsafePointer(stored), rights: TarwinRights.defaultCreated)
      }) {
      case .installed(let handle): installed = handle
      default: return nil
      }
      guard let executionValue = ThreadExecution(
        header: UnsafePointer(stored), process: record.execution.pointee.member,
        job: record.execution.pointee.job)
      else { return nil }
      let threadExecution = state.arena.store(consume executionValue)
      guard case .added = record.execution.pointee.join(
        threadExecution, qos: UInt8(qos), realtimeEntitled: record.hasRealtimeSchedulingGrant,
        tree: state.jobTree.pointee)
      else { return nil }
      guard state.schedulerHeart.create(id: koid, qos: UInt8(qos)),
        state.schedulerHeart.wake(koid, now: state.now().monotonic) != nil,
        record.execution.pointee.start(koid, tree: state.jobTree.pointee)
      else { return nil }
      let registration = HostedThreadRegistration(header: stored, process: process)
      registration.qos = qos
      registration.processKoid = record.processHeader.pointee.koid
      state.threadObjects[koid] = registration
      return (koid, installed)
    }
  }

  private func field64(_ buffer: TarwindKernelBuffer, _ offset: Int) -> UInt64 {
    buffer.withUnsafeMutableBytes { bytes in
      bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
    }
  }
  private func field32(_ buffer: TarwindKernelBuffer, _ offset: Int) -> UInt32 {
    buffer.withUnsafeMutableBytes { bytes in
      bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
    }
  }

  func testThreadInfoRoundTripsLaneTruth() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "info-thread")
    let seeded = try XCTUnwrap(seedThread(kernel, process, qos: 3))
    let out = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    let result = call(kernel, process, TarwinCall.objectInfo,
      [seeded.handle, UInt64(TarwinKind.thread), 1, out.address, 48])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 48)
    XCTAssertEqual(field64(out, 0), seeded.thread)
    // The process identity is the process object's koid.
    let processKoid = kernel.state.lock.withLock {
      kernel.state.processes[process]?.processHeader.pointee.koid
    }
    XCTAssertEqual(field64(out, 8), processKoid)
    // A started, unblocked thread reports Running; qos is the seeded class.
    XCTAssertEqual(field32(out, 16), 1)
    XCTAssertEqual(field32(out, 20), 3)
    XCTAssertEqual(field64(out, 24), 0)
  }

  func testThreadInfoSurvivesOwningProcessRetirement() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "info-owner")
    let observer = kernel.createKernelProcess(name: "info-observer")
    let seeded = try XCTUnwrap(seedThread(kernel, owner))
    let processKoid = try XCTUnwrap(kernel.state.lock.withLock {
      kernel.state.processes[owner]?.processHeader.pointee.koid
    })
    let observerHandle = try XCTUnwrap(kernel.state.lock.withLock { () -> UInt64? in
      guard let record = kernel.state.processes[observer],
        let thread = kernel.state.threadObjects[seeded.thread] else { return nil }
      guard case .installed(let handle) = record.withHandlesWriter({ table in
        table.install(UnsafePointer(thread.header), rights: TarwinRights.defaultCreated)
      }) else { return nil }
      return handle
    })
    XCTAssertEqual(call(kernel, owner, TarwinCall.threadKill, [seeded.handle]).status, 0)
    XCTAssertNil(kernel.state.lock.withLock { kernel.state.processes[owner] })

    let out = try XCTUnwrap(kernel.allocateKernelBuffer(process: observer, count: 48))
    let result = call(kernel, observer, TarwinCall.objectInfo,
      [observerHandle, UInt64(TarwinKind.thread), 1, out.address, 48])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(field64(out, 0), seeded.thread)
    XCTAssertEqual(field64(out, 8), processKoid)
    XCTAssertEqual(field32(out, 16), 3)
  }

  func testMemoryInfoComesFromTheLaneComposition() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "info-memory")
    let page: UInt64 = 16384
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    XCTAssertNotEqual(memory, 0)
    let out = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    let result = call(kernel, process, TarwinCall.objectInfo,
      [memory, UInt64(TarwinKind.memory), 1, out.address, 48])
    XCTAssertEqual(result.status, 0)
    XCTAssertEqual(result.first, 48)
    XCTAssertEqual(field64(out, 0), page)
    // objectId is the memory object's binding koid — nonzero and distinct.
    XCTAssertNotEqual(field64(out, 24), 0)
    // Not a slice: no parent.
    XCTAssertEqual(field64(out, 32), 0)
  }

  func testInfoSizeNegotiationAndUnsupported() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "info-neg")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    let out = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    // Too small: error 7 carries the required size in detail.
    let small = call(kernel, process, TarwinCall.objectInfo,
      [seeded.handle, UInt64(TarwinKind.thread), 1, out.address, 16])
    XCTAssertEqual(small.code, 7)
    XCTAssertEqual(small.detail, 48)
    // Unknown versions are unsupported, not shape failures.
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [seeded.handle, UInt64(TarwinKind.thread), 2, out.address, 48]).code, 10)
    // A topic naming another type is unsupported on this object.
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [seeded.handle, UInt64(TarwinKind.memory), 1, out.address, 48]).code, 10)
    // Kinds with no production yet are honestly unsupported.
    let pair = call(kernel, process, TarwinCall.channelCreate, [0])
    if pair.status == 0 {
      XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
        [pair.first, UInt64(TarwinKind.channel), 1, out.address, 96]).code, 10)
    }
    // Inspect is required: unknown handles are invalid.
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [9999, UInt64(TarwinKind.thread), 1, out.address, 48]).code, 2)
  }

  func testSetNameValidatesAndStores() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "info-name")
    let seeded = try XCTUnwrap(seedThread(kernel, process))
    let name = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    let text = Array("worker-7".utf8)
    name.withUnsafeMutableBytes { bytes in
      for (i, b) in text.enumerated() { bytes[i] = b }
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSetName,
      [seeded.handle, name.address, UInt64(text.count)]).status, 0)
    // Over 64 bytes is invalid; invalid UTF-8 is invalid.
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSetName,
      [seeded.handle, name.address, 65]).code, 1)
    name.withUnsafeMutableBytes { bytes in bytes[0] = 0xff }
    XCTAssertEqual(call(kernel, process, TarwinCall.objectSetName,
      [seeded.handle, name.address, 4]).code, 1)
  }
}
