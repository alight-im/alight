import Foundation
import XCTest
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class ProcessLifecycleTests: XCTestCase {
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

  private func outcome(
    _ kernel: Tarwind, _ process: TarwindProcessID,
    _ number: UInt64, _ arguments: [UInt64] = []
  ) -> CallOutcome {
    var words = arguments
    words.append(contentsOf: repeatElement(0, count: max(0, 6 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5]))
    return kernel.gate.call(process: process, registers: &registers)
  }

  private func installRootJobHandle(_ kernel: Tarwind, _ process: TarwindProcessID) -> UInt64 {
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      switch record.withHandlesWriter({ table in
        table.install(UnsafePointer(kernel.state.rootJobHeader), rights: TarwinRights.defaultCreated)
      })
      {
      case .installed(let name): return name
      case .invalidHandle, .accessDenied, .limit: return 0
      }
    }
  }

  private func writePolicy(
    _ buffer: TarwindKernelBuffer, processes: UInt32, threads: UInt32,
    handles: UInt32, footprint: UInt64, cpu: UInt32, qos: UInt32, flags: UInt32 = 0
  ) {
    buffer.withUnsafeMutableBytes { raw in
      raw.storeBytes(of: UInt64(processes) | UInt64(threads) << 32, toByteOffset: 0, as: UInt64.self)
      raw.storeBytes(of: UInt64(handles), toByteOffset: 8, as: UInt64.self)
      raw.storeBytes(of: footprint, toByteOffset: 16, as: UInt64.self)
      raw.storeBytes(of: UInt64(cpu) | UInt64(qos) << 32, toByteOffset: 24, as: UInt64.self)
      raw.storeBytes(of: UInt64(flags), toByteOffset: 32, as: UInt64.self)
      for offset in stride(from: 40, to: 64, by: 8) {
        raw.storeBytes(of: UInt64(0), toByteOffset: offset, as: UInt64.self)
      }
    }
  }

  func testProcessExitTerminatesOnceAndReleasesJobAccounting() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "exit")
    XCTAssertTrue(kernel.containsProcess(process))
    let rootUsage = kernel.state.lock.withLock {
      kernel.state.jobTree.pointee.usage(kernel.state.jobTree.pointee.root)
    }
    XCTAssertEqual(rootUsage?.processes, 1)

    let first = outcome(kernel, process, TarwinCall.processExit, [33])
    guard case .stopped = first else { return XCTFail("Process.exit must stop the caller") }
    XCTAssertFalse(kernel.containsProcess(process))
    let after = kernel.state.lock.withLock {
      kernel.state.jobTree.pointee.usage(kernel.state.jobTree.pointee.root)
    }
    XCTAssertEqual(after?.processes, 0)

    // Once the process record is gone the gate fails closed rather than
    // replaying termination or charging the tree again.
    let replay = outcome(kernel, process, TarwinCall.processExit, [34])
    guard case .completed(let result) = replay else { return XCTFail() }
    XCTAssertEqual(result.code, 2)
    let finalUsage = kernel.state.lock.withLock {
      kernel.state.jobTree.pointee.usage(kernel.state.jobTree.pointee.root)
    }
    XCTAssertEqual(finalUsage?.processes, 0)
  }

  func testJobCreateSetPolicyAndKillUseSpecWireAndTreeCeiling() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "jobs")
    let rootHandle = installRootJobHandle(kernel, process)
    XCTAssertNotEqual(rootHandle, 0)
    guard let memory = kernel.allocateKernelBuffer(process: process, count: 4096)
    else { return XCTFail("kernel buffer unavailable") }
    let address = memory.address

    writePolicy(memory, processes: 2, threads: 4, handles: 16,
      footprint: 64 * 1024, cpu: 500, qos: 2)
    guard case .completed(let tightened) = outcome(
      kernel, process, TarwinCall.jobSetPolicy, [rootHandle, address])
    else { return XCTFail() }
    XCTAssertEqual(tightened.status, 0)

    writePolicy(memory, processes: 1, threads: 2, handles: 8,
      footprint: 32 * 1024, cpu: 250, qos: 3)
    guard case .completed(let loosened) = outcome(
      kernel, process, TarwinCall.jobCreate, [rootHandle, address])
    else { return XCTFail() }
    XCTAssertEqual(loosened.code, 4)

    writePolicy(memory, processes: 1, threads: 2, handles: 8,
      footprint: 32 * 1024, cpu: 250, qos: 2)
    guard case .completed(let created) = outcome(
      kernel, process, TarwinCall.jobCreate, [rootHandle, address])
    else { return XCTFail() }
    XCTAssertEqual(created.status, 0)
    XCTAssertNotEqual(created.first, 0)

    guard case .completed(let killed) = outcome(
      kernel, process, TarwinCall.jobKill, [created.first])
    else { return XCTFail() }
    XCTAssertEqual(killed.status, 0)
  }


  func testEmptyJobIsRemovedOnlyAfterItsLastHandleCloses() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "job-close")
    let rootHandle = installRootJobHandle(kernel, process)
    guard let memory = kernel.allocateKernelBuffer(process: process, count: 4096)
    else { return XCTFail("kernel buffer unavailable") }
    writePolicy(memory, processes: 1, threads: 2, handles: 8,
      footprint: 32 * 1024, cpu: 250, qos: 2)
    guard case .completed(let created) = outcome(
      kernel, process, TarwinCall.jobCreate, [rootHandle, memory.address])
    else { return XCTFail() }
    XCTAssertEqual(created.status, 0)
    let first = created.first
    guard case .completed(let info) = outcome(
      kernel, process, TarwinCall.handleInfo, [first, memory.address])
    else { return XCTFail() }
    XCTAssertEqual(info.status, 0)
    var jobKoid: UInt64 = 0
    memory.withUnsafeMutableBytes { raw in
      jobKoid = raw.load(fromByteOffset: 16, as: UInt64.self)
    }
    XCTAssertNotEqual(jobKoid, 0)
    func registered() -> Bool {
      kernel.state.lock.withLock {
        kernel.state.jobTree.pointee.key(ofKoid: jobKoid) != nil
      }
    }
    XCTAssertTrue(registered())

    guard case .completed(let duplicated) = outcome(
      kernel, process, TarwinCall.handleDuplicate, [first, UInt64.max])
    else { return XCTFail() }
    XCTAssertEqual(duplicated.status, 0)
    guard case .completed(let closeFirst) = outcome(
      kernel, process, TarwinCall.handleClose, [first])
    else { return XCTFail() }
    XCTAssertEqual(closeFirst.status, 0)
    XCTAssertTrue(registered(), "a duplicate handle must keep the registration alive")

    guard case .completed(let closeLast) = outcome(
      kernel, process, TarwinCall.handleClose, [duplicated.first])
    else { return XCTFail() }
    XCTAssertEqual(closeLast.status, 0)
    XCTAssertFalse(registered(), "an empty job must be removed when its last handle closes")
  }


  func testJobNodeMetadataChargesSoleLiveFamilyAndReleasesAtFinalClose() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "job-node-footprint")
    let rootHandle = installRootJobHandle(kernel, process)
    guard let memory = kernel.allocateKernelBuffer(process: process, count: 4096)
    else { return XCTFail("kernel buffer unavailable") }
    writePolicy(memory, processes: 1, threads: 2, handles: 8,
      footprint: 32 * 1024, cpu: 250, qos: 2)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    guard case .completed(let created) = outcome(
      kernel, process, TarwinCall.jobCreate, [rootHandle, memory.address])
    else { return XCTFail() }
    XCTAssertEqual(created.status, 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    let bytes = UInt64(MemoryLayout<JobNode>.stride)
    var charges = kernel.state.lock.withLock { kernel.state.jobNodeMetadataFootprints() }
    XCTAssertEqual(charges[process], bytes, "sole handle family owns the live job node")

    guard case .completed(let closed) = outcome(
      kernel, process, TarwinCall.handleClose, [created.first])
    else { return XCTFail() }
    XCTAssertEqual(closed.status, 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.jobNodeMetadataFootprints() }
    XCTAssertNil(charges[process], "empty unreachable job is removed and releases the charge")
  }

  func testProcessCapacityIsJobAccountingNotOnlyRegistryCapacity() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    var live: [TarwindProcessID] = []
    for i in 0..<64 {
      let process = kernel.createKernelProcess(name: "p\(i)")
      XCTAssertNotEqual(process.value, 0)
      live.append(process)
    }
    XCTAssertEqual(kernel.createKernelProcess(name: "overflow").value, 0)
    XCTAssertTrue(kernel.state.lock.withLock {
      kernel.state.requestProcessExit(live[0], cause: TaskExit(.exited, code: 0))
    })
    let replacement = kernel.createKernelProcess(name: "replacement")
    XCTAssertNotEqual(replacement.value, 0)
  }
}
