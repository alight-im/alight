import Foundation
import XCTest
import TarwinNet
import TarwinNetHosted
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class EndpointRegistrationTests: XCTestCase {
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

  func testEndpointCreateMintsWaitableEndpointAndEnforcesEntitlement() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "endpoint-create")
    XCTAssertEqual(call(kernel, process, TarwinCall.endpointCreate, [0, 0, 0]).code, 5)
    kernel.state.lock.withLock {
      kernel.state.processes[process]!.networkEntitlements = NetEntitlements(client: true)
    }
    let created = call(kernel, process, TarwinCall.endpointCreate, [0, 0, 0])
    XCTAssertEqual(created.status, 0)
    XCTAssertNotEqual(created.first, 0)
    var pinned = false
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      switch record.handleReader.pinWithinEpoch(
        created.first, kind: TarwinKind.endpoint, need: TarwinRights.wait | TarwinRights.inspect)
      {
      case .found(let grant):
        pinned = true
        grant.drop { _ in }
      case .invalidHandle:
        break
      case .wrongType:
        break
      case .accessDenied:
        break
      }
    }
    XCTAssertTrue(pinned, "created endpoint must carry generic wait/inspect rights")
  }


  func testDatagramConnectPostsNetCompletionThroughPort() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "endpoint-completion")
    kernel.state.lock.withLock {
      kernel.state.processes[process]!.networkEntitlements = NetEntitlements(client: true)
    }
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let endpoint = call(kernel, process, TarwinCall.endpointCreate, [0, 1, 0]).first
    XCTAssertNotEqual(port, 0)
    XCTAssertNotEqual(endpoint, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let address = buffer.address
    let output = buffer.address + 512
    buffer.withUnsafeMutableBytes { bytes in
      bytes[0] = 0  // IPv4
      bytes[4] = 0x30; bytes[5] = 0x39  // port 12336, little endian
      bytes[8] = 127; bytes[9] = 0; bytes[10] = 0; bytes[11] = 1
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.endpointBind, [endpoint, address]).status, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.endpointConnect, [endpoint, address, port, 55]).status, 0)
    kernel.state.lock.withLock { kernel.state.serviceNetwork() }
    let waited = call(kernel, process, TarwinCall.portWait, [port, output, 1, 0])
    XCTAssertEqual(waited.status, 0)
    XCTAssertEqual(waited.first, 1)
    buffer.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 512, as: UInt64.self), 55)
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 512 + 8, as: UInt32.self), 0)
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 512 + 24, as: UInt32.self), 7)
    }
  }

  func testPortPostAndWaitUseSpecCompletionLayout() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "port-wait")
    let created = call(kernel, process, TarwinCall.portCreate, [0])
    XCTAssertEqual(created.status, 0)
    let port = created.first
    XCTAssertNotEqual(port, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let input = buffer.address
    let output = buffer.address + 512
    buffer.withUnsafeMutableBytes { bytes in
      func put(_ index: Int, _ value: UInt64) {
        bytes.storeBytes(of: value.littleEndian, toByteOffset: index * 8, as: UInt64.self)
      }
      put(0, 77)  // key
      put(1, 0)  // packed error
      put(4, 99)  // result0
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.portPost, [port, input]).status, 0)
    let waited = call(kernel, process, TarwinCall.portWait, [port, output, 1, 0])
    XCTAssertEqual(waited.status, 0)
    XCTAssertEqual(waited.first, 1)
    buffer.withUnsafeMutableBytes { bytes in
      let key = bytes.loadUnaligned(fromByteOffset: 512, as: UInt64.self)
      let kind = bytes.loadUnaligned(fromByteOffset: 512 + 24, as: UInt32.self)
      let result0 = bytes.loadUnaligned(fromByteOffset: 512 + 32, as: UInt64.self)
      XCTAssertEqual(key, 77)
      XCTAssertEqual(kind, 0)
      XCTAssertEqual(result0, 99)
    }
  }

  private func installEndpointHandle(
    _ kernel: Tarwind, named name: UInt64, from owner: TarwindProcessID, in peer: TarwindProcessID
  ) -> UInt64 {
    kernel.state.lock.withLock {
      guard let ownerRecord = kernel.state.processes[owner],
        let peerRecord = kernel.state.processes[peer]
      else { return 0 }
      guard case .found(let grant) = ownerRecord.handleReader.pinWithinEpoch(
        name, kind: TarwinKind.endpoint, need: TarwinRights.duplicate)
      else { return 0 }
      let result = peerRecord.withHandlesWriter { table in
        table.install(grant.header, rights: grant.rights)
      }
      grant.drop { kernel.state.retired.append($0) }
      if case .installed(let installed) = result { return installed }
      return 0
    }
  }

  func testEndpointWorkerMetadataFollowsEndpointHandleAndReleasesAtDestroy() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "endpoint-footprint-owner")
    let peer = kernel.createKernelProcess(name: "endpoint-footprint-peer")
    kernel.state.lock.withLock {
      kernel.state.processes[owner]!.networkEntitlements = NetEntitlements(client: true)
    }
    let endpoint = call(kernel, owner, TarwinCall.endpointCreate, [0, 1, 0]).first
    XCTAssertNotEqual(endpoint, 0)
    let bytes = NetWorker.endpointRecordBytes(readShut: false, linger: false)
    var charges = kernel.state.lock.withLock { kernel.state.endpointWorkerMetadataFootprints() }
    XCTAssertEqual(charges[owner], bytes)
    XCTAssertNil(charges[peer])

    let peerHandle = installEndpointHandle(kernel, named: endpoint, from: owner, in: peer)
    XCTAssertNotEqual(peerHandle, 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.endpointWorkerMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertNil(charges[peer])

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [endpoint]).code, 0)
    charges = kernel.state.lock.withLock { kernel.state.endpointWorkerMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertEqual(charges[peer], bytes)

    XCTAssertEqual(call(kernel, peer, TarwinCall.handleClose, [peerHandle]).code, 0)
    kernel.state.lock.withLock {
      kernel.state.drainRetired()
    }
    charges = kernel.state.lock.withLock { kernel.state.endpointWorkerMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertNil(charges[peer])
  }

}
