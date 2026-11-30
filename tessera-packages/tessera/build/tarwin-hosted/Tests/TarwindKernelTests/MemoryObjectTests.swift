import Foundation
import XCTest
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinMM
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class MemoryObjectTests: XCTestCase {
  var directory: URL!
  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

  private var diskPath: String { directory.appendingPathComponent("disk").path }

  private func boot() throws -> Tarwind {
    try Tarwind.boot(.init(
      diskPath: diskPath,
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

  private let page: UInt64 = 16384

  private func installMemoryHandle(
    _ kernel: Tarwind, named name: UInt64, from owner: TarwindProcessID, in peer: TarwindProcessID
  ) -> UInt64 {
    kernel.state.lock.withLock {
      guard let ownerRecord = kernel.state.processes[owner],
        let peerRecord = kernel.state.processes[peer]
      else { return 0 }
      guard case .found(let grant) = ownerRecord.handleReader.pinWithinEpoch(
        name, kind: TarwinKind.memory, need: TarwinRights.duplicate)
      else { return 0 }
      let result = peerRecord.withHandlesWriter { table in
        table.install(grant.header, rights: grant.rights)
      }
      grant.drop { kernel.state.retired.append($0) }
      if case .installed(let installed) = result { return installed }
      return 0
    }
  }

  private func installTimerHandle(
    _ kernel: Tarwind, named name: UInt64, from owner: TarwindProcessID, in peer: TarwindProcessID
  ) -> UInt64 {
    kernel.state.lock.withLock {
      guard let ownerRecord = kernel.state.processes[owner],
        let peerRecord = kernel.state.processes[peer]
      else { return 0 }
      guard case .found(let grant) = ownerRecord.handleReader.pinWithinEpoch(
        name, kind: TarwinKind.timer, need: TarwinRights.duplicate)
      else { return 0 }
      let result = peerRecord.withHandlesWriter { table in
        table.install(grant.header, rights: grant.rights)
      }
      grant.drop { kernel.state.retired.append($0) }
      if case .installed(let installed) = result { return installed }
      return 0
    }
  }

  private func installEventHandle(
    _ kernel: Tarwind, named name: UInt64, from owner: TarwindProcessID, in peer: TarwindProcessID
  ) -> UInt64 {
    kernel.state.lock.withLock {
      guard let ownerRecord = kernel.state.processes[owner],
        let peerRecord = kernel.state.processes[peer]
      else { return 0 }
      guard case .found(let grant) = ownerRecord.handleReader.pinWithinEpoch(
        name, kind: TarwinKind.event, need: TarwinRights.duplicate)
      else { return 0 }
      let result = peerRecord.withHandlesWriter { table in
        table.install(grant.header, rights: grant.rights)
      }
      grant.drop { kernel.state.retired.append($0) }
      if case .installed(let installed) = result { return installed }
      return 0
    }
  }

  private func installPortHandle(
    _ kernel: Tarwind, named name: UInt64, from owner: TarwindProcessID, in peer: TarwindProcessID
  ) -> UInt64 {
    kernel.state.lock.withLock {
      guard let ownerRecord = kernel.state.processes[owner],
        let peerRecord = kernel.state.processes[peer]
      else { return 0 }
      guard case .found(let grant) = ownerRecord.handleReader.pinWithinEpoch(
        name, kind: TarwinKind.port, need: TarwinRights.duplicate)
      else { return 0 }
      let result = peerRecord.withHandlesWriter { table in
        table.install(grant.header, rights: grant.rights)
      }
      grant.drop { kernel.state.retired.append($0) }
      if case .installed(let installed) = result { return installed }
      return 0
    }
  }

  private func installChannelHandle(
    _ kernel: Tarwind, named name: UInt64, from owner: TarwindProcessID, in peer: TarwindProcessID
  ) -> UInt64 {
    kernel.state.lock.withLock {
      guard let ownerRecord = kernel.state.processes[owner],
        let peerRecord = kernel.state.processes[peer]
      else { return 0 }
      guard case .found(let grant) = ownerRecord.handleReader.pinWithinEpoch(
        name, kind: TarwinKind.channel, need: TarwinRights.duplicate)
      else { return 0 }
      let result = peerRecord.withHandlesWriter { table in
        table.install(grant.header, rights: grant.rights)
      }
      grant.drop { kernel.state.retired.append($0) }
      if case .installed(let installed) = result { return installed }
      return 0
    }
  }

  private func memoryKoid(_ kernel: Tarwind, _ process: TarwindProcessID, _ handle: UInt64) -> UInt64? {
    kernel.state.lock.withLock {
      guard let record = kernel.state.processes[process] else { return nil }
      switch record.handleReader.pinWithinEpoch(handle, kind: TarwinKind.memory, need: 0) {
      case .found(let grant):
        let koid = grant.header.pointee.koid
        grant.drop { kernel.state.retired.append($0) }
        return koid
      case .invalidHandle:
        return nil
      case .wrongType:
        return nil
      case .accessDenied:
        return nil
      }
    }
  }

  private func rootFootprint(_ kernel: Tarwind) -> UInt64 {
    kernel.state.lock.withLock {
      kernel.state.jobTree.pointee.usage(kernel.state.jobTree.pointee.root)?.footprint ?? 0
    }
  }

  private var handleTableBytes: UInt64 {
    UInt64(256 * MemoryLayout<HandleCell>.stride)
  }
  private var objectHeaderBytes: UInt64 {
    UInt64(MemoryLayout<ObjectHeader>.stride)
  }
  private var memoryObjectKernelBytes: UInt64 {
    UInt64(MemoryLayout<MemoryObjectRecord>.stride)
      + UInt64(MemoryLayout<MemoryObjectPage>.stride)
      + UInt64(MemoryLayout<MemoryComposition.Binding>.stride)
  }
  private var processMetadataBytes: UInt64 {
    UInt64(256 * MemoryLayout<ThreadSlot>.stride) + UInt64(MemoryLayout<ProcessExecution>.stride)
      + UInt64(MemoryLayout<JobMember>.stride) + UInt64(MemoryLayout<UserAddressSpace>.stride)
      + UInt64(128 * MemoryLayout<MappingRecord>.stride)
      + UInt64(32 * MemoryLayout<ReservationRecord>.stride)
  }
  private var fixedProcessBytes: UInt64 { handleTableBytes + processMetadataBytes }
  private var channelPairBytes: UInt64 {
    UInt64(MemoryLayout<ChannelPair>.stride)
  }
  private var portBytes: UInt64 {
    UInt64(MemoryLayout<PortObject>.stride) + UInt64(256 * MemoryLayout<PortSlot>.stride)
  }
  private var eventBytes: UInt64 {
    UInt64(MemoryLayout<EventEndpoints>.stride)
  }
  private var timerSlotBytes: UInt64 {
    UInt64(MemoryLayout<TarwinIPCObservers.TimerSlot>.stride)
  }
  private var observerBytes: UInt64 {
    TarwinIPCObservers.SignalRegistry.metadataBytesPerObject
  }


  func testFixedHandleAndObjectMetadataFollowLiveFamily() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "metadata-footprint-owner")
    let peer = kernel.createKernelProcess(name: "metadata-footprint-peer")
    XCTAssertEqual(rootFootprint(kernel), 2 * fixedProcessBytes)
    var handleCharges = kernel.state.lock.withLock { kernel.state.handleMetadataFootprints() }
    XCTAssertEqual(handleCharges[owner], handleTableBytes)
    XCTAssertEqual(handleCharges[peer], handleTableBytes)
    let processCharges = kernel.state.lock.withLock { kernel.state.processMetadataFootprints() }
    XCTAssertEqual(processCharges[owner], processMetadataBytes)
    XCTAssertEqual(processCharges[peer], processMetadataBytes)

    let memory = call(kernel, owner, TarwinCall.memoryCreate, [page, 0]).first
    var objectCharges = kernel.state.lock.withLock { kernel.state.objectMetadataFootprints() }
    XCTAssertEqual(objectCharges[owner], objectHeaderBytes)
    XCTAssertNil(objectCharges[peer])
    XCTAssertEqual(rootFootprint(kernel), 2 * fixedProcessBytes + objectHeaderBytes + memoryObjectKernelBytes)

    XCTAssertNotEqual(installMemoryHandle(kernel, named: memory, from: owner, in: peer), 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    objectCharges = kernel.state.lock.withLock { kernel.state.objectMetadataFootprints() }
    XCTAssertNil(objectCharges[owner])
    XCTAssertNil(objectCharges[peer])
    XCTAssertEqual(rootFootprint(kernel), 2 * fixedProcessBytes)

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [memory]).code, 0)
    objectCharges = kernel.state.lock.withLock { kernel.state.objectMetadataFootprints() }
    XCTAssertNil(objectCharges[owner])
    XCTAssertEqual(objectCharges[peer], objectHeaderBytes)
    XCTAssertEqual(rootFootprint(kernel), 2 * fixedProcessBytes + objectHeaderBytes + memoryObjectKernelBytes)
    handleCharges = kernel.state.lock.withLock { kernel.state.handleMetadataFootprints() }
    XCTAssertEqual(handleCharges[owner], handleTableBytes)
    XCTAssertEqual(handleCharges[peer], handleTableBytes)
  }

  func testJobMemberMetadataIsChargedPerLiveProcessAndReleasedAtExit() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "job-member-footprint-owner")
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes)
    var charges = kernel.state.lock.withLock { kernel.state.processMetadataFootprints() }
    XCTAssertEqual(charges[owner], processMetadataBytes)

    XCTAssertTrue(kernel.state.lock.withLock {
      kernel.state.requestProcessExit(owner, cause: TaskExit(.exited, code: 0))
    })
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.processMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertEqual(rootFootprint(kernel), 0)
  }

  func testObserverMetadataFollowsObservedObjectFamilyAndLifetime() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "observer-footprint-owner")
    let peer = kernel.createKernelProcess(name: "observer-footprint-peer")
    let event = call(kernel, owner, TarwinCall.eventCreate, [0]).first
    let port = call(kernel, owner, TarwinCall.portCreate, [0]).first
    XCTAssertNotEqual(event, 0)
    XCTAssertNotEqual(port, 0)
    var charges = kernel.state.lock.withLock { kernel.state.observerMetadataFootprints() }
    XCTAssertNil(charges[owner])

    XCTAssertEqual(call(kernel, owner, TarwinCall.objectWaitAsync,
      [event, 0x1000000, 0, port, 92]).status, 0)
    charges = kernel.state.lock.withLock { kernel.state.observerMetadataFootprints() }
    XCTAssertEqual(charges[owner], observerBytes)
    XCTAssertNil(charges[peer])

    let peerEvent = installEventHandle(kernel, named: event, from: owner, in: peer)
    XCTAssertNotEqual(peerEvent, 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.observerMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertNil(charges[peer])

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [event]).code, 0)
    charges = kernel.state.lock.withLock { kernel.state.observerMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertEqual(charges[peer], observerBytes)

    XCTAssertEqual(call(kernel, peer, TarwinCall.handleClose, [peerEvent]).code, 0)
    charges = kernel.state.lock.withLock { kernel.state.observerMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertNil(charges[peer])
  }

  func testTimerSlotMetadataFollowsTimerHandleNotDestinationPort() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "timer-footprint-owner")
    let peer = kernel.createKernelProcess(name: "timer-footprint-peer")
    let timer = call(kernel, owner, TarwinCall.timerCreate, [0]).first
    let port = call(kernel, owner, TarwinCall.portCreate, [0]).first
    XCTAssertNotEqual(timer, 0)
    XCTAssertNotEqual(port, 0)
    let deadline = kernel.state.lock.withLock { kernel.state.now().monotonic + 120_000_000 }
    XCTAssertEqual(call(kernel, owner, TarwinCall.timerSet,
      [timer, deadline, 0, 0, port, 91]).status, 0)
    var charges = kernel.state.lock.withLock { kernel.state.timerMetadataFootprints() }
    XCTAssertEqual(charges[owner], timerSlotBytes)
    XCTAssertNil(charges[peer])

    XCTAssertNotEqual(installTimerHandle(kernel, named: timer, from: owner, in: peer), 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.timerMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertNil(charges[peer])

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [timer]).code, 0)
    charges = kernel.state.lock.withLock { kernel.state.timerMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertEqual(charges[peer], timerSlotBytes)
  }

  func testTimerSlotMetadataIsExternalWhileHandleIsQueuedInIpc() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "timer-footprint-transit")
    let timer = call(kernel, process, TarwinCall.timerCreate, [0]).first
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    XCTAssertEqual(pair.code, 0)
    XCTAssertEqual(
      kernel.state.lock.withLock { kernel.state.timerMetadataFootprints()[process] }, timerSlotBytes)
    let duplicate = call(kernel, process, TarwinCall.handleDuplicate, [timer, UInt64.max]).first
    XCTAssertNotEqual(duplicate, 0)
    let names = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 8))
    names.withUnsafeMutableBytes { $0.storeBytes(of: duplicate, as: UInt64.self) }

    XCTAssertEqual(call(kernel, process, TarwinCall.channelWrite,
      [pair.second, 0, 0, names.address, 1]).code, 0)
    let charges = kernel.state.lock.withLock { kernel.state.timerMetadataFootprints() }
    XCTAssertNil(charges[process])
  }

  func testEventMetadataFollowsLiveHandleFamily() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "event-footprint-owner")
    let peer = kernel.createKernelProcess(name: "event-footprint-peer")
    let event = call(kernel, owner, TarwinCall.eventCreate, [0]).first
    XCTAssertNotEqual(event, 0)
    var charges = kernel.state.lock.withLock { kernel.state.eventMetadataFootprints() }
    XCTAssertEqual(charges[owner], eventBytes)
    XCTAssertNil(charges[peer])

    XCTAssertNotEqual(installEventHandle(kernel, named: event, from: owner, in: peer), 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.eventMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertNil(charges[peer])

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [event]).code, 0)
    charges = kernel.state.lock.withLock { kernel.state.eventMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertEqual(charges[peer], eventBytes)
  }

  func testEventMetadataIsExternalWhileHandleIsQueuedInIpc() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "event-footprint-transit")
    let event = call(kernel, process, TarwinCall.eventCreate, [0]).first
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    XCTAssertEqual(pair.code, 0)
    XCTAssertEqual(
      kernel.state.lock.withLock { kernel.state.eventMetadataFootprints()[process] }, eventBytes)
    let duplicate = call(kernel, process, TarwinCall.handleDuplicate, [event, UInt64.max]).first
    XCTAssertNotEqual(duplicate, 0)
    let names = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 8))
    names.withUnsafeMutableBytes { $0.storeBytes(of: duplicate, as: UInt64.self) }

    XCTAssertEqual(call(kernel, process, TarwinCall.channelWrite,
      [pair.second, 0, 0, names.address, 1]).code, 0)
    let charges = kernel.state.lock.withLock { kernel.state.eventMetadataFootprints() }
    XCTAssertNil(charges[process])
  }

  func testPortMetadataFollowsLiveHandleFamily() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "port-footprint-owner")
    let peer = kernel.createKernelProcess(name: "port-footprint-peer")
    let port = call(kernel, owner, TarwinCall.portCreate, [0]).first
    XCTAssertNotEqual(port, 0)
    var charges = kernel.state.lock.withLock { kernel.state.portMetadataFootprints() }
    XCTAssertEqual(charges[owner], portBytes)
    XCTAssertNil(charges[peer])

    XCTAssertNotEqual(installPortHandle(kernel, named: port, from: owner, in: peer), 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.portMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertNil(charges[peer])

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [port]).code, 0)
    charges = kernel.state.lock.withLock { kernel.state.portMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertEqual(charges[peer], portBytes)
  }

  func testPortMetadataIsExternalWhileHandleIsQueuedInIpc() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "port-footprint-transit")
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    XCTAssertEqual(pair.code, 0)
    XCTAssertEqual(
      kernel.state.lock.withLock { kernel.state.portMetadataFootprints()[process] }, portBytes)
    let duplicate = call(kernel, process, TarwinCall.handleDuplicate, [port, UInt64.max]).first
    XCTAssertNotEqual(duplicate, 0)
    let names = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 8))
    names.withUnsafeMutableBytes { $0.storeBytes(of: duplicate, as: UInt64.self) }

    XCTAssertEqual(call(kernel, process, TarwinCall.channelWrite,
      [pair.second, 0, 0, names.address, 1]).code, 0)
    let charges = kernel.state.lock.withLock { kernel.state.portMetadataFootprints() }
    XCTAssertNil(charges[process])
  }

  func testChannelPairMetadataFollowsUnionOfLiveEndpointFamilies() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "pair-footprint-owner")
    let peer = kernel.createKernelProcess(name: "pair-footprint-peer")
    let pair = call(kernel, owner, TarwinCall.channelCreate, [])
    XCTAssertEqual(pair.code, 0)
    var charges = kernel.state.lock.withLock { kernel.state.channelPairMetadataFootprints() }
    XCTAssertEqual(charges[owner], channelPairBytes)
    XCTAssertNil(charges[peer])

    XCTAssertNotEqual(installChannelHandle(kernel, named: pair.first, from: owner, in: peer), 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.channelPairMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertNil(charges[peer])

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [pair.first]).code, 0)
    charges = kernel.state.lock.withLock { kernel.state.channelPairMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertNil(charges[peer])

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [pair.second]).code, 0)
    charges = kernel.state.lock.withLock { kernel.state.channelPairMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertEqual(charges[peer], channelPairBytes)
  }

  func testChannelReceiveBuffersChargeSoleEndpointOwnerFamily() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "ipc-footprint-owner")
    let peer = kernel.createKernelProcess(name: "ipc-footprint-peer")
    let pair = call(kernel, owner, TarwinCall.channelCreate, [])
    XCTAssertEqual(pair.code, 0)
    var charges = kernel.state.lock.withLock { kernel.state.ipcBufferFootprints() }
    let ipcInitial = try XCTUnwrap(charges[owner])
    XCTAssertGreaterThan(ipcInitial, 2 * 65536)
    XCTAssertEqual(
      rootFootprint(kernel),
      2 * fixedProcessBytes + 2 * objectHeaderBytes + ipcInitial + channelPairBytes)

    XCTAssertNotEqual(installChannelHandle(kernel, named: pair.first, from: owner, in: peer), 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.ipcBufferFootprints() }
    XCTAssertEqual(charges[owner], ipcInitial / 2)
    XCTAssertEqual(
      rootFootprint(kernel), 2 * fixedProcessBytes + objectHeaderBytes + ipcInitial / 2)

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [pair.first]).code, 0)
    charges = kernel.state.lock.withLock { kernel.state.ipcBufferFootprints() }
    XCTAssertEqual(charges[owner], ipcInitial / 2)
    XCTAssertEqual(charges[peer], ipcInitial / 2)
    XCTAssertEqual(rootFootprint(kernel), 2 * fixedProcessBytes + 2 * objectHeaderBytes + ipcInitial)
  }

  func testChannelEndpointQueuedInIpcIsExternalUntilDropped() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "ipc-footprint-transit")
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    XCTAssertEqual(pair.code, 0)
    let ipcInitial = kernel.state.lock.withLock {
      kernel.state.ipcBufferFootprints()[process] ?? 0
    }
    XCTAssertEqual(
      rootFootprint(kernel),
      fixedProcessBytes + 2 * objectHeaderBytes + ipcInitial + channelPairBytes)
    let duplicate = call(kernel, process, TarwinCall.handleDuplicate, [pair.first, UInt64.max]).first
    XCTAssertNotEqual(duplicate, 0)
    let names = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 8))
    names.withUnsafeMutableBytes { $0.storeBytes(of: duplicate, as: UInt64.self) }

    XCTAssertEqual(call(kernel, process, TarwinCall.channelWrite,
      [pair.second, 0, 0, names.address, 1]).code, 0)
    let charges = kernel.state.lock.withLock { kernel.state.ipcBufferFootprints() }
    XCTAssertEqual(charges[process], ipcInitial / 2)
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes + objectHeaderBytes + ipcInitial / 2)
    let pairCharges = kernel.state.lock.withLock { kernel.state.channelPairMetadataFootprints() }
    XCTAssertNil(pairCharges[process])
  }


  func testMemoryObjectKernelMetadataChargesSoleFamilyAndReleasesAtDestroy() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "memory-metadata-owner")
    let peer = kernel.createKernelProcess(name: "memory-metadata-peer")
    let memory = call(kernel, owner, TarwinCall.memoryCreate, [page, 0]).first
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    var charges = kernel.state.lock.withLock { kernel.state.memoryObjectKernelMetadataFootprints() }
    XCTAssertEqual(charges[owner], memoryObjectKernelBytes)
    XCTAssertNil(charges[peer])

    let peerHandle = installMemoryHandle(kernel, named: memory, from: owner, in: peer)
    XCTAssertNotEqual(peerHandle, 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.memoryObjectKernelMetadataFootprints() }
    XCTAssertNil(charges[owner], "shared family makes the records external")
    XCTAssertNil(charges[peer])

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [memory]).code, 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.memoryObjectKernelMetadataFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertEqual(charges[peer], memoryObjectKernelBytes,
      "the surviving sole family owns record, page entries and binding")

    XCTAssertEqual(call(kernel, peer, TarwinCall.handleClose, [peerHandle]).code, 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    charges = kernel.state.lock.withLock { kernel.state.memoryObjectKernelMetadataFootprints() }
    XCTAssertNil(charges[peer], "destroying the object releases its kernel metadata")
  }

  func testWrittenMemoryObjectChargesSoleOwnerFamily() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-footprint-owner")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    let input = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    input.withUnsafeMutableBytes { $0[0] = 1 }

    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [memory, 0, input.address, 1]).code, 0)
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes + objectHeaderBytes + page + memoryObjectKernelBytes)
    let charges = kernel.state.lock.withLock { kernel.state.memoryObjectFootprints() }
    XCTAssertEqual(charges[process], page)
  }

  func testSharedMemoryObjectIsNotPrivateUntilFamilyShrinks() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "memory-footprint-shared-owner")
    let peer = kernel.createKernelProcess(name: "memory-footprint-shared-peer")
    let memory = call(kernel, owner, TarwinCall.memoryCreate, [page, 0]).first
    let input = try XCTUnwrap(kernel.allocateKernelBuffer(process: owner, count: 1))
    input.withUnsafeMutableBytes { $0[0] = 1 }
    XCTAssertEqual(call(kernel, owner, TarwinCall.memoryWrite, [memory, 0, input.address, 1]).code, 0)
    XCTAssertEqual(rootFootprint(kernel), 2 * fixedProcessBytes + objectHeaderBytes + page + memoryObjectKernelBytes)

    XCTAssertNotEqual(installMemoryHandle(kernel, named: memory, from: owner, in: peer), 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    XCTAssertEqual(rootFootprint(kernel), 2 * fixedProcessBytes)

    XCTAssertEqual(call(kernel, owner, TarwinCall.handleClose, [memory]).code, 0)
    XCTAssertEqual(rootFootprint(kernel), 2 * fixedProcessBytes + objectHeaderBytes + page + memoryObjectKernelBytes)
    let charges = kernel.state.lock.withLock { kernel.state.memoryObjectFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertEqual(charges[peer], page)
  }

  func testDeadCreatorDoesNotRemainMemoryOwner() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "memory-footprint-dead-owner")
    let peer = kernel.createKernelProcess(name: "memory-footprint-live-peer")
    let memory = call(kernel, owner, TarwinCall.memoryCreate, [page, 0]).first
    let input = try XCTUnwrap(kernel.allocateKernelBuffer(process: owner, count: 1))
    input.withUnsafeMutableBytes { $0[0] = 1 }
    XCTAssertEqual(call(kernel, owner, TarwinCall.memoryWrite, [memory, 0, input.address, 1]).code, 0)
    XCTAssertNotEqual(installMemoryHandle(kernel, named: memory, from: owner, in: peer), 0)
    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    XCTAssertEqual(rootFootprint(kernel), 2 * fixedProcessBytes)

    kernel.state.lock.withLock {
      _ = kernel.state.requestProcessExit(owner, cause: TaskExit(.exited, code: 0))
    }
    XCTAssertFalse(kernel.containsProcess(owner))
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes + objectHeaderBytes + page + memoryObjectKernelBytes)
    let charges = kernel.state.lock.withLock { kernel.state.memoryObjectFootprints() }
    XCTAssertNil(charges[owner])
    XCTAssertEqual(charges[peer], page)
  }

  func testQueuedHandleIsExternalUntilDropped() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-footprint-transit")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    let input = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 8))
    input.withUnsafeMutableBytes { $0[0] = 1 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [memory, 0, input.address, 1]).code, 0)
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes + objectHeaderBytes + page + memoryObjectKernelBytes)

    let duplicate = call(kernel, process, TarwinCall.handleDuplicate, [memory, UInt64.max]).first
    XCTAssertNotEqual(duplicate, 0)
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    let names = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 8))
    names.withUnsafeMutableBytes { $0.storeBytes(of: duplicate, as: UInt64.self) }
    XCTAssertEqual(call(kernel, process, TarwinCall.channelWrite,
      [pair.first, 0, 0, names.address, 1]).code, 0)
    let ipcInitial = kernel.state.lock.withLock {
      kernel.state.ipcBufferFootprints()[process] ?? 0
    }
    XCTAssertEqual(
      rootFootprint(kernel),
      fixedProcessBytes + 2 * objectHeaderBytes + ipcInitial + channelPairBytes)
    let charges = kernel.state.lock.withLock { kernel.state.memoryObjectFootprints() }
    XCTAssertNil(charges[process])

    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [pair.second]).code, 0)
    XCTAssertEqual(
      rootFootprint(kernel),
      fixedProcessBytes + 2 * objectHeaderBytes + page + ipcInitial / 2 + channelPairBytes + memoryObjectKernelBytes)
  }

  func testCopyOnWriteAliasesInOneFamilyChargeSharedFrameOnce() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-footprint-cow")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    let input = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    input.withUnsafeMutableBytes { $0[0] = 1 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [parent, 0, input.address, 1]).code, 0)
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes + objectHeaderBytes + page + memoryObjectKernelBytes)

    let slice = call(kernel, process, TarwinCall.memorySlice, [parent, 0, page, 1])
    XCTAssertEqual(slice.code, 0)
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes + 2 * objectHeaderBytes + page + 2 * memoryObjectKernelBytes)
    let charges = kernel.state.lock.withLock { kernel.state.memoryObjectFootprints() }
    XCTAssertEqual(charges[process], page)
  }

  func testLiveMappingKeepsObjectInFamilyAfterHandleClose() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-footprint-mapping")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    let input = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    input.withUnsafeMutableBytes { $0[0] = 1 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [memory, 0, input.address, 1]).code, 0)
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes + objectHeaderBytes + page + memoryObjectKernelBytes)
    let mapped = call(kernel, process, TarwinCall.memoryMap, [memory, 0, page, 1, 0, UInt64(1) << 43])
    XCTAssertEqual(mapped.code, 0)

    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [memory]).code, 0)
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes + page + memoryObjectKernelBytes)
    let charges = kernel.state.lock.withLock { kernel.state.memoryObjectFootprints() }
    XCTAssertEqual(charges[process], page)

    XCTAssertEqual(call(kernel, process, TarwinCall.memoryUnmap, [mapped.first, page]).code, 0)
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes)
  }

  func testCompressedMemoryObjectChargesStoredBytes() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-footprint-compressed")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(memory.code, 0)
    let info = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 48))
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [memory.first, UInt64(TarwinKind.memory), 1, info.address, 48]).code, 0)
    let koid = info.withUnsafeMutableBytes { $0.load(fromByteOffset: 24, as: UInt64.self) }
    let object = try XCTUnwrap(kernel.state.lock.withLock {
      kernel.state.memoryComposition.object(forKoid: koid)
    })
    let input = [UInt8](repeating: 0x61, count: Int(page))
    XCTAssertTrue(kernel.state.lock.withLock {
      input.withUnsafeBytes { kernel.state.memoryComposition.objects.write(object, offset: 0, from: $0) }
    })

    var compressedBytes: UInt64 = 0
    var poolBytes = [UInt8](repeating: 0, count: Int(page))
    var slots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
    var scratchBytes = [UInt8](repeating: 0, count: Int(page))
    var matches = [UInt16](repeating: 0, count: 4096)
    poolBytes.withUnsafeMutableBufferPointer { poolStorage in
      slots.withUnsafeMutableBufferPointer { slotStorage in
        scratchBytes.withUnsafeMutableBufferPointer { scratch in
          matches.withUnsafeMutableBufferPointer { matchStorage in
            guard var pool = CompressedSegment(identity: 977, storage: poolStorage, slots: slotStorage),
              var table = PageMatchTable(matchStorage)
            else {
              XCTFail("compression setup")
              return
            }
            kernel.state.lock.withLock {
              XCTAssertTrue(kernel.state.memoryComposition.objects.compressPage(
                object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table))
              compressedBytes = kernel.state.memoryComposition.objects
                .compressedReference(object, page: 0)?.storedBytes ?? 0
            }
          }
        }
      }
    }
    XCTAssertNotEqual(compressedBytes, 0)

    kernel.state.lock.withLock { kernel.state.synchronizeAllFootprints() }
    XCTAssertEqual(rootFootprint(kernel), fixedProcessBytes + objectHeaderBytes + compressedBytes + memoryObjectKernelBytes)
    let charges = kernel.state.lock.withLock { kernel.state.memoryObjectFootprints() }
    XCTAssertEqual(charges[process], compressedBytes)
  }

  func testCreateValidatesWireShape() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-wire")
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [0, 0]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [4096, 0]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [page, 0x20]).code, 1)
    // Every non-contiguous option bit is valid. Contiguous backing composes
    // through the lane now, but the hosted harness wires no contiguous
    // reserve, so the honest answer is the backing failure (30), never a
    // fabricated object.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [page, 0x1d]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [page, 0x2]).code, 30)
    let created = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(created.code, 0)
    XCTAssertNotEqual(created.first, 0)
  }

  func testCreateBeyondObjectCapacityFails() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-capacity")
    let oversize = page * 1025
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [oversize, 0]).code, 30)
  }

  func testWriteThenReadRoundTrips() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-roundtrip")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    XCTAssertNotEqual(memory, 0)
    let source = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let target = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    source.withUnsafeMutableBytes { bytes in
      for i in 0..<4096 { bytes[i] = UInt8(i % 251) }
    }
    target.withUnsafeMutableBytes { bytes in
      for i in 0..<4096 { bytes[i] = 0 }
    }
    // Byte-granular: an unaligned offset inside the object is valid.
    let written = call(kernel, process, TarwinCall.memoryWrite,
      [memory, 137, source.address, 4096])
    XCTAssertEqual(written.code, 0)
    let read = call(kernel, process, TarwinCall.memoryRead,
      [memory, 137, target.address, 4096])
    XCTAssertEqual(read.code, 0)
    target.withUnsafeMutableBytes { bytes in
      for i in 0..<4096 { XCTAssertEqual(bytes[i], UInt8(i % 251), "byte \(i)") }
    }
    // Untouched object bytes are zero.
    let zero = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    zero.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0xff } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory, 0, zero.address, 64]).code, 0)
    zero.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0) }
    }
  }

  func testLargeReadWriteWithoutArtificialLimit() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-large-copy")
    let count = 1024 * 1024 + Int(page)
    let memory = call(kernel, process, TarwinCall.memoryCreate, [UInt64(count), 0]).first
    XCTAssertNotEqual(memory, 0)
    let source = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: count))
    let output = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: count))
    source.withUnsafeMutableBytes { bytes in
      for i in bytes.indices { bytes[i] = UInt8(truncatingIfNeeded: i * 31 + i / 257) }
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, 0, source.address, UInt64(count)]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
      [memory, 0, output.address, UInt64(count)]).code, 0)
    source.withUnsafeMutableBytes { input in
      output.withUnsafeMutableBytes { result in
        XCTAssertTrue(input.elementsEqual(result))
      }
    }
    source.withUnsafeMutableBytes { $0[0] = 0xff }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, 1, source.address, UInt64(count)]).code, 6)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory, 1, output.address, 1]).code, 0)
    output.withUnsafeMutableBytes { XCTAssertEqual($0[0], 31) }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
      [memory, 0, UInt64.max - 1, 4]).code, 1)
  }

  func testLargeWriteReportsFaultAfterCompletedChunks() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-copy-fault")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [5 * page, 0]).first
    let input = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64 * 1024))
    let output = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    input.withUnsafeMutableBytes { bytes in
      for i in bytes.indices { bytes[i] = 0x5a }
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, 0, input.address, 5 * page]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory, 0, output.address, 1]).code, 0)
    output.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0x5a) }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
      [memory, 4 * page, output.address, 1]).code, 0)
    output.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0) }
  }

  func testReadWriteRangesAndRights() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-range")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    // Beyond the object end is OutOfRange; exactly at the end is valid.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, page - 4095, buffer.address, 4096]).code, 6)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, page - 4096, buffer.address, 4096]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
      [memory, page, buffer.address, 1]).code, 6)
    // An empty copy at the object end succeeds.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory, page, buffer.address, 0]).code, 0)
    // A port handle is the wrong type.
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [port, 0, buffer.address, 1]).code, 3)
    // A closed handle dies.
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [memory]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory, 0, buffer.address, 1]).code, 2)
  }

  func testClosedMemoryRetainsBackingForMappingsAndSlices() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-retire")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [2 * page, 0]).first
    let child = call(kernel, process, TarwinCall.memorySlice, [parent, 0, page, 0]).first
    XCTAssertNotEqual(parent, 0)
    XCTAssertNotEqual(child, 0)
    let koids = kernel.state.lock.withLock { () -> (UInt64, UInt64)? in
      guard let record = kernel.state.processes[process] else { return nil }
      func koid(_ handle: UInt64) -> UInt64? {
        switch record.handleReader.pinWithinEpoch(handle, kind: TarwinKind.memory, need: 0) {
        case .found(let grant):
          let result = grant.header.pointee.koid
          grant.drop { kernel.state.retired.append($0) }
          return result
        default:
          return nil
        }
      }
      guard let parentID = koid(parent), let childID = koid(child) else { return nil }
      return (parentID, childID)
    }
    let (parentID, childID) = try XCTUnwrap(koids)
    let mapping = call(kernel, process, TarwinCall.memoryMap,
      [parent, 0, 2 * page, 3, 0, UInt64(1) << 43])
    XCTAssertEqual(mapping.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [parent]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCommit, [mapping.first, 2 * page]).code, 0)
    let out = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 56))
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [mapping.first, out.address, 56]).code, 0)
    out.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 24, as: UInt64.self), parentID)
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 40, as: UInt64.self), 2 * page)
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryUnmap, [mapping.first, page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery,
      [mapping.first + page, out.address, 56]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryUnmap, [mapping.first + page, page]).code, 0)
    let parentStillAlive = kernel.state.lock.withLock {
      kernel.state.memoryComposition.object(forKoid: parentID) != nil
    }
    XCTAssertTrue(parentStillAlive)
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [child]).code, 0)
    let bothReclaimed = kernel.state.lock.withLock {
      kernel.state.memoryComposition.object(forKoid: parentID) == nil
        && kernel.state.memoryComposition.object(forKoid: childID) == nil
    }
    XCTAssertTrue(bothReclaimed)
  }

  func testProcessExitReleasesMemoryMappings() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-exit")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    XCTAssertNotEqual(memory, 0)
    let info = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 48))
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [memory, UInt64(TarwinKind.memory), 1, info.address, 48]).code, 0)
    let koid = info.withUnsafeMutableBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt64.self) }
    let base: UInt64 = 1 << 43
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap, [memory, 0, page, 3, 0, base]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [memory, 0, page, 3, 2, base + page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [memory]).code, 0)
    var registers = TarwinCallRegisters(number: TarwinCall.processExit, arguments: CallRegisters())
    guard case .stopped = kernel.gate.call(process: process, registers: &registers) else {
      return XCTFail("Process.exit must stop the caller")
    }
    let released = kernel.state.lock.withLock {
      kernel.state.memoryComposition.object(forKoid: koid) == nil
        && kernel.state.memoryComposition.internalObjectStates().isEmpty
    }
    XCTAssertTrue(released)
  }

  func testRepeatedCreateAndCloseReusesMemoryCapacity() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-reuse")
    for _ in 0..<260 {
      let created = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
      XCTAssertEqual(created.code, 0)
      guard created.code == 0 else { return }
      XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [created.first]).code, 0)
    }
  }

  func testBindingExhaustionDoesNotLeakMemoryHandles() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-binding-limit")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    XCTAssertNotEqual(parent, 0)
    let parentKoid = try XCTUnwrap(memoryKoid(kernel, process, parent))
    let baseline = try kernel.state.lock.withLock {
      let record = try XCTUnwrap(kernel.state.processes[process])
      let dummy = try XCTUnwrap(kernel.state.memoryComposition.object(forKoid: parentKoid))
      for index in 0..<(KernelState.memoryBindingCapacity - 1) {
        XCTAssertTrue(kernel.state.memoryComposition.bind(
          koid: 10_000 + UInt64(index), object: dummy, options: 0))
      }
      return record.withHandlesWriter { $0.count }
    }
    for _ in 0..<4 {
      XCTAssertEqual(call(kernel, process, TarwinCall.memoryCreate, [page, 0]).code, 32)
      XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, 0, page, 0]).code, 32)
      try kernel.state.lock.withLock {
        let record = try XCTUnwrap(kernel.state.processes[process])
        XCTAssertEqual(record.withHandlesWriter { $0.count }, baseline)
      }
    }
  }

  func testPrivateNoCommitMappingOutlivesSource() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-private-no-commit")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 16]).first
    let mapping = call(kernel, process, TarwinCall.memoryMap,
      [memory, 0, page, 3, 2, UInt64(1) << 43])
    XCTAssertEqual(mapping.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [memory]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCommit, [mapping.first, page]).code, 23)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryDecommit, [mapping.first, page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryUnmap, [mapping.first, page]).code, 0)
  }

  func testMapAndProtectNoAccess() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-no-access")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    let mapped = call(kernel, process, TarwinCall.memoryMap,
      [memory, 0, page, 0, 0, UInt64(1) << 43])
    XCTAssertEqual(mapped.code, 0)
    let output = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 56))
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [mapped.first, output.address, 56]).code, 0)
    output.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 16, as: UInt32.self), 0)
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryProtect, [mapped.first, page, 1]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryProtect, [mapped.first, page, 0]).code, 0)
    let inaccessible = kernel.state.lock.withLock {
      guard let record = kernel.state.processes[process], let space = record.userSpace else { return false }
      return space.space.pointee.lookup(mapped.first, write: false, execute: false) == nil
    }
    XCTAssertTrue(inaccessible)
  }

  func testResizeChecksMappingsInOtherProcesses() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let owner = kernel.createKernelProcess(name: "memory-owner")
    let peer = kernel.createKernelProcess(name: "memory-peer")
    let parent = call(kernel, owner, TarwinCall.memoryCreate, [3 * page, 1]).first
    XCTAssertNotEqual(parent, 0)
    let peerHandle: UInt64 = kernel.state.lock.withLock {
      guard let ownerRecord = kernel.state.processes[owner],
        let peerRecord = kernel.state.processes[peer]
      else { return 0 }
      guard case .found(let grant) = ownerRecord.handleReader.pinWithinEpoch(
        parent, kind: TarwinKind.memory, need: TarwinRights.duplicate)
      else { return 0 }
      let result = peerRecord.withHandlesWriter { table in
        table.install(grant.header, rights: grant.rights)
      }
      grant.drop { kernel.state.retired.append($0) }
      if case .installed(let name) = result { return name }
      return 0
    }
    XCTAssertNotEqual(peerHandle, 0)
    let mapped = call(kernel, peer, TarwinCall.memoryMap,
      [peerHandle, page, page, 3, 0, UInt64(1) << 43])
    XCTAssertEqual(mapped.code, 0)
    // The unmapped last page may go, but the peer's mapped page may not.
    XCTAssertEqual(call(kernel, owner, TarwinCall.memoryResize, [parent, 2 * page]).code, 0)
    XCTAssertEqual(call(kernel, owner, TarwinCall.memoryResize, [parent, page]).code, 22)
    XCTAssertEqual(call(kernel, peer, TarwinCall.memoryUnmap, [mapped.first, page]).code, 0)
    XCTAssertEqual(call(kernel, owner, TarwinCall.memoryResize, [parent, page]).code, 0)
  }

  func testResizeGrowsAndShrinks() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-resize")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 1]).first
    XCTAssertNotEqual(memory, 0)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    buffer.withUnsafeMutableBytes { bytes in for i in 0..<4096 { bytes[i] = 0xAB } }
    // Growth makes the new range writable; shrinking discards it.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [memory, page * 2]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, page, buffer.address, 4096]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [memory, page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [memory, page, buffer.address, 4096]).code, 6)
    // Unaligned resize is a wire-shape failure.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [memory, 4096]).code, 1)
    // A non-resizable object refuses resize.
    let fixed = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [fixed, page * 2]).code, 1)
  }

  func testZeroLengthMemoryCopies() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-empty-copy")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(memory.code, 0)
    for number in [TarwinCall.memoryRead, TarwinCall.memoryWrite] {
      XCTAssertEqual(call(kernel, process, number, [memory.first, 0, 0, 0]).code, 0)
      XCTAssertEqual(call(kernel, process, number, [memory.first, page, UInt64.max, 0]).code, 0)
      XCTAssertEqual(call(kernel, process, number, [memory.first, page + 1, 0, 0]).code, 6)
      XCTAssertEqual(call(kernel, process, number, [0, 0, 0, 0]).code, 2)
    }
    let readOnly = call(kernel, process, TarwinCall.handleDuplicate, [memory.first, TarwinRights.read])
    XCTAssertEqual(readOnly.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [readOnly.first, 0, 0, 0]).code, 4)
  }

  func testSlicePreservesNarrowedHandleRights() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-slice-rights")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    buffer.withUnsafeMutableBytes { $0[0] = 0x5a }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [parent, 0, buffer.address, 1]).code, 0)
    let rights = TarwinRights.duplicate | TarwinRights.read | TarwinRights.map
    let reduced = call(kernel, process, TarwinCall.handleDuplicate, [parent, rights])
    XCTAssertEqual(reduced.code, 0)
    for option: UInt64 in [0, 1] {
      let child = call(kernel, process, TarwinCall.memorySlice, [reduced.first, 0, page, option])
      XCTAssertEqual(child.code, 0)
      buffer.withUnsafeMutableBytes { $0[0] = 0 }
      XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
        [child.first, 0, buffer.address, 1]).code, 0)
      buffer.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0x5a) }
      XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
        [child.first, 0, buffer.address, 1]).code, 4)
      XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
        [child.first, 0, page, 3, 0, UInt64(1) << 43]).code, 4)
    }
  }

  func testSharedSliceWritesThroughBothWays() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-shared")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page * 2, 0]).first
    // Shared windows alias the parent's pages exactly: a write through either
    // handle is visible through the other, with no copy-on-write divergence.
    let slice = call(kernel, process, TarwinCall.memorySlice, [parent, page, page, 0])
    XCTAssertEqual(slice.code, 0)
    XCTAssertNotEqual(slice.first, 0)
    let write = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    let read = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    write.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0x41 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [parent, page, write.address, 64]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
      [slice.first, 0, read.address, 64]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x41) }
      for i in 0..<64 { bytes[i] = 0x42 }
    }
    // And the reverse direction: writes through the slice alias the parent.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [slice.first, 0, read.address, 64]).code, 0)
    write.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
      [parent, page, write.address, 64]).code, 0)
    write.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x42) }
    }
  }

  func testCopyOnWriteSliceDivergesFromParent() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-cow")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page * 2, 0]).first
    let write = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    let read = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    write.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0x33 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [parent, page, write.address, 64]).code, 0)
    let slice = call(kernel, process, TarwinCall.memorySlice, [parent, page, page, 1]).first
    XCTAssertNotEqual(slice, 0)
    // Pre-slice content is visible through the copy-on-write slice.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [slice, 0, read.address, 64]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x33) }
    }
    // Writes through the slice are private: the parent keeps its bytes.
    write.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0x44 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [slice, 0, write.address, 64]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [parent, page, read.address, 64]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x33) }
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [slice, 0, read.address, 64]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x44) }
    }
  }

  func testCopyOnWriteSliceOutlivesParentHandle() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-lifetime")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    let write = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 32))
    let read = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 32))
    write.withUnsafeMutableBytes { bytes in for i in 0..<32 { bytes[i] = 0x55 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [parent, 0, write.address, 32]).code, 0)
    let slice = call(kernel, process, TarwinCall.memorySlice, [parent, 0, page, 1]).first
    XCTAssertNotEqual(slice, 0)
    // Closing the parent handle must not destroy the bytes the slice still
    // reads copy-on-write.
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [parent]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [slice, 0, read.address, 32]).code, 0)
    read.withUnsafeMutableBytes { bytes in
      for i in 0..<32 { XCTAssertEqual(bytes[i], 0x55) }
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [slice]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [slice, 0, read.address, 32]).code, 2)
  }

  func testSliceIsNeverResizable() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-slice-resize")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page, 1]).first
    let slice = call(kernel, process, TarwinCall.memorySlice, [parent, 0, page, 1]).first
    XCTAssertNotEqual(slice, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [slice, page * 2]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [parent, page * 2]).code, 0)
  }

  func testSharedSliceBlocksParentShrinkUntilClosed() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-shared-shrink")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [3 * page, 1])
    XCTAssertEqual(parent.code, 0)
    let data = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    data.withUnsafeMutableBytes { $0[0] = 0xa5 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [parent.first, 2 * page, data.address, 1]).code, 0)
    let shared = call(kernel, process, TarwinCall.memorySlice, [parent.first, 2 * page, page, 0])
    let snapshot = call(kernel, process, TarwinCall.memorySlice, [parent.first, 2 * page, page, 1])
    XCTAssertEqual(shared.code, 0)
    XCTAssertEqual(snapshot.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [parent.first, 2 * page]).code, 22)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [parent.first, 4 * page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [parent.first, 3 * page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [shared.first]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [parent.first, 2 * page]).code, 0)
    data.withUnsafeMutableBytes { $0[0] = 0 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
      [snapshot.first, 0, data.address, 1]).code, 0)
    data.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0xa5) }
  }

  func testSliceOutOfRangeParent() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-slice-range")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, 0, 0, 1]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, page, page, 1]).code, 6)
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, 0, page * 2, 1]).code, 6)
    // Unaligned slice geometry is a wire-shape failure.
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, 1, page, 1]).code, 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySlice, [parent, 0, page, 2]).code, 1)
  }

  func testReserveFindsExactAlignedHoles() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-aligned-reserve")
    let base = UInt64(1) << 43
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryReserve, [page, page, base + page]).first,
      base + page)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryReserve, [page, page, base + 3 * page]).first,
      base + 3 * page)
    let first = call(kernel, process, TarwinCall.memoryReserve, [page, 2 * page, base])
    let second = call(kernel, process, TarwinCall.memoryReserve, [page, 2 * page, base])
    XCTAssertEqual(first.code, 0)
    XCTAssertEqual(first.first, base)
    XCTAssertEqual(second.code, 0)
    XCTAssertEqual(second.first, base + 2 * page)
  }

  func testCachePolicyFollowsSharedBackingAndSeparatesCowFrames() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-cache-aliases")
    let source = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    let data = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    data.withUnsafeMutableBytes { $0[0] = 0x5a }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [source.first, 0, data.address, 1]).code, 0)
    let shared = call(kernel, process, TarwinCall.memorySlice, [source.first, 0, page, 0])
    let copy = call(kernel, process, TarwinCall.memorySlice, [source.first, 0, page, 1])
    XCTAssertEqual(shared.code, 0)
    XCTAssertEqual(copy.code, 0)
    let copyMap = call(kernel, process, TarwinCall.memoryMap,
      [copy.first, 0, page, 1, 0, (UInt64(1) << 43) + 8 * page])
    XCTAssertEqual(copyMap.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySetCachePolicy, [shared.first, 1]).code, 0)
    let info = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 48))
    for (handle, expected): (UInt64, UInt32) in [
      (source.first, 1), (shared.first, 1), (copy.first, 0)
    ] {
      XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
        [handle, UInt64(TarwinKind.memory), 1, info.address, 48]).code, 0)
      info.withUnsafeMutableBytes { XCTAssertEqual($0.load(fromByteOffset: 20, as: UInt32.self), expected) }
    }
    data.withUnsafeMutableBytes { $0[0] = 0 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [copy.first, 0, data.address, 1]).code, 0)
    data.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0x5a) }
    let mapped = call(kernel, process, TarwinCall.memoryMap, [shared.first, 0, page, 1, 0, UInt64(1) << 43])
    XCTAssertEqual(mapped.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryUnmap, [mapped.first, page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.handleClose, [shared.first]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySetCachePolicy, [source.first, 0]).code, 22)
    let later = call(kernel, process, TarwinCall.memorySlice, [source.first, 0, page, 0])
    XCTAssertEqual(later.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memorySetCachePolicy, [later.first, 0]).code, 22)
  }

  func testDiscardableLockReportsWholeObjectLoss() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-discardable")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [2 * page, 8])
    XCTAssertEqual(memory.code, 0)
    let data = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    data.withUnsafeMutableBytes { $0[0] = 0x5a }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [memory.first, 0, data.address, 1]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [memory.first, page, data.address, 1]).code, 0)
    let info = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 48))
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [memory.first, UInt64(TarwinKind.memory), 1, info.address, 48]).code, 0)
    let koid = info.withUnsafeMutableBytes { $0.load(fromByteOffset: 24, as: UInt64.self) }
    let object = try XCTUnwrap(kernel.state.lock.withLock {
      kernel.state.memoryComposition.object(forKoid: koid)
    })
    let pinned = kernel.state.lock.withLock {
      kernel.state.memoryComposition.objects.pin(object, pageRange: 0..<1)
    }
    XCTAssertTrue(pinned)
    let pinnedDiscard = kernel.state.lock.withLock {
      kernel.state.memoryComposition.objects.discardVolatile(object)
    }
    XCTAssertEqual(pinnedDiscard, 0)
    let survived = call(kernel, process, TarwinCall.memoryLock, [memory.first])
    XCTAssertEqual(survived.code, 0)
    XCTAssertEqual(survived.first, 1)
    data.withUnsafeMutableBytes { $0[0] = 0 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory.first, page, data.address, 1]).code, 0)
    data.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0x5a) }
    let unpinned = kernel.state.lock.withLock {
      kernel.state.memoryComposition.objects.unpin(object, pageRange: 0..<1)
    }
    XCTAssertTrue(unpinned)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryUnlock, [memory.first]).code, 0)
    let discarded = kernel.state.lock.withLock {
      kernel.state.memoryComposition.objects.discardVolatile(object)
    }
    XCTAssertEqual(discarded, 2)
    let lost = call(kernel, process, TarwinCall.memoryLock, [memory.first])
    XCTAssertEqual(lost.code, 0)
    XCTAssertEqual(lost.first, 0)
    for offset in [UInt64(0), page] {
      data.withUnsafeMutableBytes { $0[0] = 0xff }
      XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory.first, offset, data.address, 1]).code, 0)
      data.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0) }
    }
  }

  func testDecommitRequiresBackingWriteAuthority() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-decommit-rights")
    let base = UInt64(1) << 43
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(memory.code, 0)
    let data = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    data.withUnsafeMutableBytes { $0[0] = 0x5a }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [memory.first, 0, data.address, 1]).code, 0)
    let readOnly = call(kernel, process, TarwinCall.handleDuplicate,
      [memory.first, TarwinRights.map | TarwinRights.read])
    XCTAssertEqual(readOnly.code, 0)
    let writableGrant = call(kernel, process, TarwinCall.memoryMap, [memory.first, 0, page, 1, 0, base])
    let readGrant = call(kernel, process, TarwinCall.memoryMap, [readOnly.first, 0, page, 1, 0, base + page])
    XCTAssertEqual(writableGrant.code, 0)
    XCTAssertEqual(readGrant.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryDecommit, [base, 2 * page]).code, 4)
    data.withUnsafeMutableBytes { $0[0] = 0 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory.first, 0, data.address, 1]).code, 0)
    data.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0x5a) }
    let privateMap = call(kernel, process, TarwinCall.memoryMap, [readOnly.first, 0, page, 1, 2, base + 4 * page])
    XCTAssertEqual(privateMap.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryDecommit, [privateMap.first, page]).code, 0)
    data.withUnsafeMutableBytes { $0[0] = 0 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory.first, 0, data.address, 1]).code, 0)
    data.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0x5a) }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryDecommit, [writableGrant.first, page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory.first, 0, data.address, 1]).code, 0)
    data.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0) }
  }

  func testCommitDoesNotClaimCompressedPagesAreResident() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-commit-compressed")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [2 * page, 0])
    let mapped = call(kernel, process, TarwinCall.memoryMap, [memory.first, 0, 2 * page, 1, 0, UInt64(1) << 43])
    XCTAssertEqual(memory.code, 0)
    XCTAssertEqual(mapped.code, 0)
    let info = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 48))
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [memory.first, UInt64(TarwinKind.memory), 1, info.address, 48]).code, 0)
    let koid = info.withUnsafeMutableBytes { $0.load(fromByteOffset: 24, as: UInt64.self) }
    let object = try XCTUnwrap(kernel.state.lock.withLock {
      kernel.state.memoryComposition.object(forKoid: koid)
    })
    let input = [UInt8](repeating: 0x61, count: Int(page))
    let written = kernel.state.lock.withLock {
      input.withUnsafeBytes { kernel.state.memoryComposition.objects.write(object, offset: 0, from: $0) }
    }
    XCTAssertTrue(written)
    var poolBytes = [UInt8](repeating: 0, count: Int(page))
    var slots = [CompressedSlot](repeating: CompressedSlot(), count: 4)
    var scratchBytes = [UInt8](repeating: 0, count: Int(page))
    var matches = [UInt16](repeating: 0, count: 4096)
    poolBytes.withUnsafeMutableBufferPointer { poolStorage in
      slots.withUnsafeMutableBufferPointer { slotStorage in
        scratchBytes.withUnsafeMutableBufferPointer { scratch in
          matches.withUnsafeMutableBufferPointer { matchStorage in
            guard var pool = CompressedSegment(identity: 99, storage: poolStorage, slots: slotStorage),
              var table = PageMatchTable(matchStorage)
            else {
              XCTFail("compression setup")
              return
            }
            let compressed = kernel.state.lock.withLock {
              kernel.state.memoryComposition.objects.compressPage(
                object, page: 0, tagged: false, scratch: scratch, pool: &pool, table: &table)
            }
            XCTAssertTrue(compressed)
            guard compressed else { return }
            XCTAssertEqual(call(kernel, process, TarwinCall.memoryCommit, [mapped.first, 2 * page]).code, 30)
            let bytes = kernel.state.lock.withLock {
              kernel.state.memoryComposition.objects.committedBytes(object, pageRange: 0..<2)
            }
            XCTAssertEqual(bytes, 0)
            let restored = kernel.state.lock.withLock {
              kernel.state.memoryComposition.objects.decompressPage(object, page: 0, scratch: scratch, pool: &pool)
            }
            XCTAssertTrue(restored)
            XCTAssertEqual(call(kernel, process, TarwinCall.memoryCommit, [mapped.first, 2 * page]).code, 0)
          }
        }
      }
    }
  }

  func testCommitAndDecommitPreflightRange() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-commit-preflight")
    let base = UInt64(1) << 43
    let first = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    let noCommit = call(kernel, process, TarwinCall.memoryCreate, [page, 16])
    let sealed = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    for (index, object) in [first, noCommit, sealed].enumerated() {
      XCTAssertEqual(object.code, 0)
      let mapped = call(kernel, process, TarwinCall.memoryMap,
        [object.first, 0, page, 1, 0, base + UInt64(index) * page])
      XCTAssertEqual(mapped.code, 0)
      XCTAssertEqual(mapped.first, base + UInt64(index) * page)
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCommit, [base, 2 * page]).code, 23)
    let mappingInfo = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 56))
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [base, mappingInfo.address, 56]).code, 0)
    mappingInfo.withUnsafeMutableBytes {
      XCTAssertEqual($0.load(fromByteOffset: 40, as: UInt64.self), 0)
    }
    let data = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    data.withUnsafeMutableBytes { $0[0] = 0xa5 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [first.first, 0, data.address, 1]).code, 0)
    let info = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 48))
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [sealed.first, UInt64(TarwinKind.memory), 1, info.address, 48]).code, 0)
    let koid = info.withUnsafeMutableBytes { $0.load(fromByteOffset: 24, as: UInt64.self) }
    try kernel.state.lock.withLock {
      let object = try XCTUnwrap(kernel.state.memoryComposition.object(forKoid: koid))
      XCTAssertTrue(kernel.state.memoryComposition.objects.seal(object))
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryDecommit, [base, 3 * page]).code, 4)
    let isolated = call(kernel, process, TarwinCall.memoryMap, [first.first, 0, page, 1, 0, base + 8 * page])
    XCTAssertEqual(isolated.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryDecommit, [isolated.first, 2 * page]).code, 20)
    data.withUnsafeMutableBytes { $0[0] = 0 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [first.first, 0, data.address, 1]).code, 0)
    data.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0xa5) }
  }

  func testQueryHonorsOutputCapacity() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-query-capacity")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    let mapped = call(kernel, process, TarwinCall.memoryMap, [memory.first, 0, page, 1, 0, UInt64(1) << 43])
    XCTAssertEqual(memory.code, 0)
    XCTAssertEqual(mapped.code, 0)
    let output = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    output.withUnsafeMutableBytes { $0[56] = 0xa5 }
    let tooSmall = call(kernel, process, TarwinCall.memoryQuery, [mapped.first, output.address, 55])
    XCTAssertEqual(tooSmall.code, 7)
    XCTAssertEqual(tooSmall.detail, 56)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [mapped.first, output.address, 64]).code, 0)
    output.withUnsafeMutableBytes { XCTAssertEqual($0[56], 0xa5) }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [mapped.first, UInt64.max, 56]).code, 1)
  }

  func testReserveQueryUnmapLifecycle() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-map")
    // Reserve a 64KiB-aligned window; the decision records hold it.
    let reserved = call(kernel, process, TarwinCall.memoryReserve, [page * 2, page * 4, UInt64(1) << 43])
    XCTAssertEqual(reserved.code, 0)
    XCTAssertNotEqual(reserved.first, 0)
    XCTAssertEqual(reserved.first % (page * 4), 0)
    let out = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    // Query inside the reservation reports its extent with no protection.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [reserved.first, out.address, 56]).code, 0)
    var base: UInt64 = 0, size: UInt64 = 0
    out.withUnsafeMutableBytes { bytes in
      base = bytes.load(as: UInt64.self)
      size = bytes.load(fromByteOffset: 8, as: UInt64.self)
    }
    XCTAssertEqual(base, reserved.first)
    XCTAssertEqual(size, page * 2)
    // Query outside any record is NotFound.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [reserved.first + page * 8, out.address, 56]).code, 20)
    // Unmap covering the reservation releases it.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryUnmap, [reserved.first, page * 2]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [reserved.first, out.address, 56]).code, 20)
  }

  func testPartialUnmapReleasesReservationAndMappedObjects() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-partial-reservation")
    let source = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    let reservation = call(
      kernel, process, TarwinCall.memoryReserve, [6 * page, page, UInt64(1) << 43])
    XCTAssertEqual(source.code, 0)
    XCTAssertEqual(reservation.code, 0)
    let base = reservation.first
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [source.first, 0, page, 3, 1, base + 2 * page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [source.first, 0, page, 3, 3, base + 3 * page]).code, 0)
    let initialInternalCount = kernel.state.lock.withLock {
      kernel.state.memoryComposition.internalObjectStates().count
    }
    XCTAssertGreaterThan(initialInternalCount, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryUnmap, [base + page, 3 * page]).code, 0)
    let out = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 56))
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [base, out.address, 56]).code, 0)
    out.withUnsafeMutableBytes {
      XCTAssertEqual($0.load(as: UInt64.self), base)
      XCTAssertEqual($0.load(fromByteOffset: 8, as: UInt64.self), page)
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery,
      [base + 2 * page, out.address, 56]).code, 20)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery,
      [base + 4 * page, out.address, 56]).code, 0)
    out.withUnsafeMutableBytes {
      XCTAssertEqual($0.load(as: UInt64.self), base + 4 * page)
      XCTAssertEqual($0.load(fromByteOffset: 8, as: UInt64.self), 2 * page)
    }
    kernel.state.lock.withLock {
      XCTAssertEqual(kernel.state.memoryComposition.internalObjectStates().count, initialInternalCount - 1)
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [source.first, 0, page, 1, 1, base + 4 * page]).code, 0)
  }

  func testMapCommitQueryUnmap() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-mapping")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page * 2, 0]).first
    let write = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    write.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0x66 } }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [memory, 0, write.address, 64]).code, 0)
    // Map read-write: the mapping decision records the object window.
    let mapped = call(kernel, process, TarwinCall.memoryMap, [memory, 0, page, 3, 0, UInt64(1) << 43])
    XCTAssertEqual(mapped.code, 0)
    XCTAssertNotEqual(mapped.first, 0)
    let out = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [mapped.first, out.address, 56]).code, 0)
    var protection: UInt32 = 0
    out.withUnsafeMutableBytes { bytes in
      protection = bytes.load(fromByteOffset: 16, as: UInt32.self)
    }
    XCTAssertEqual(protection, 3)
    // Commit the mapping's first page; a hole past the mapping end is NotFound.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCommit, [mapped.first, page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryCommit, [mapped.first + page * 4, page]).code, 20)
    // Protect to read-only retargets the records.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryProtect, [mapped.first, page, 1]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [mapped.first, out.address, 56]).code, 0)
    out.withUnsafeMutableBytes { bytes in
      protection = bytes.load(fromByteOffset: 16, as: UInt32.self)
    }
    XCTAssertEqual(protection, 1)
    // Unmap removes the records; the object itself survives.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryUnmap, [mapped.first, page]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [mapped.first, out.address, 56]).code, 20)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead, [memory, 0, out.address, 64]).code, 0)
    out.withUnsafeMutableBytes { bytes in
      for i in 0..<64 { XCTAssertEqual(bytes[i], 0x66) }
    }
  }


  func testObjectInfoProducesMemoryTopic() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-info")
    let options: UInt64 = 1 | 4 | 8 | 16
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page * 2, options]).first
    XCTAssertNotEqual(memory, 0)
    let out = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 64))
    func readInfo() -> (size: UInt64, committed: UInt64, options: UInt32, policy: UInt32, object: UInt64, parent: UInt64, reserved: UInt64)? {
      out.withUnsafeMutableBytes { bytes in for i in 0..<64 { bytes[i] = 0xff } }
      let result = call(kernel, process, TarwinCall.objectInfo,
        [memory, UInt64(TarwinKind.memory), 1, out.address, 48])
      guard result.code == 0, result.first == 48 else { return nil }
      return out.withUnsafeMutableBytes { bytes in
        (bytes.load(fromByteOffset: 0, as: UInt64.self),
          bytes.load(fromByteOffset: 8, as: UInt64.self),
          bytes.load(fromByteOffset: 16, as: UInt32.self),
          bytes.load(fromByteOffset: 20, as: UInt32.self),
          bytes.load(fromByteOffset: 24, as: UInt64.self),
          bytes.load(fromByteOffset: 32, as: UInt64.self),
          bytes.load(fromByteOffset: 40, as: UInt64.self))
      }
    }
    let initial = try XCTUnwrap(readInfo())
    XCTAssertEqual(initial.size, page * 2)
    XCTAssertEqual(initial.committed, 0)
    XCTAssertEqual(initial.options, UInt32(options))
    XCTAssertEqual(initial.policy, 0)
    XCTAssertNotEqual(initial.object, 0)
    XCTAssertEqual(initial.parent, 0)
    XCTAssertEqual(initial.reserved, 0)

    let input = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    input.withUnsafeMutableBytes { $0[0] = 42 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite, [memory, 0, input.address, 1]).code, 0)
    let committed = try XCTUnwrap(readInfo())
    XCTAssertEqual(committed.committed, page)
    XCTAssertEqual(committed.object, initial.object)

    let slice = call(kernel, process, TarwinCall.memorySlice, [memory, 0, page, 1])
    XCTAssertEqual(slice.code, 0)
    let childOut = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 48))
    let childResult = call(kernel, process, TarwinCall.objectInfo,
      [slice.first, UInt64(TarwinKind.memory), 1, childOut.address, 48])
    XCTAssertEqual(childResult.code, 0)
    childOut.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.load(fromByteOffset: 0, as: UInt64.self), page)
      XCTAssertEqual(bytes.load(fromByteOffset: 16, as: UInt32.self), 4 | 16)
      XCTAssertEqual(bytes.load(fromByteOffset: 32, as: UInt64.self), initial.object)
    }

    let small = call(kernel, process, TarwinCall.objectInfo,
      [memory, UInt64(TarwinKind.memory), 1, out.address, 47])
    XCTAssertEqual(small.code, 7)
    XCTAssertEqual(small.detail, 48)
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [memory, UInt64(TarwinKind.thread), 1, out.address, 48]).code, 10)
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [memory, UInt64(TarwinKind.memory), 2, out.address, 48]).code, 10)
  }

  func testSealedSharedWindowProtectsOnlyItsParentPages() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-sealed-window")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [3 * page, 0])
    let shared = call(kernel, process, TarwinCall.memorySlice, [parent.first, page, page, 0])
    XCTAssertEqual(parent.code, 0)
    XCTAssertEqual(shared.code, 0)
    let data = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    data.withUnsafeMutableBytes { $0[0] = 0xa5 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [parent.first, page, data.address, 1]).code, 0)
    let floor = UInt64(1) << 43
    let mapped = call(kernel, process, TarwinCall.memoryMap, [parent.first, 0, 3 * page, 1, 0, floor])
    XCTAssertEqual(mapped.code, 0)
    let info = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 48))
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [shared.first, UInt64(TarwinKind.memory), 1, info.address, 48]).code, 0)
    let koid = info.withUnsafeMutableBytes { $0.load(fromByteOffset: 24, as: UInt64.self) }
    try kernel.state.lock.withLock {
      let object = try XCTUnwrap(kernel.state.memoryComposition.object(forKoid: koid))
      XCTAssertTrue(kernel.state.memoryComposition.objects.seal(object))
    }
    data.withUnsafeMutableBytes { $0[0] = 0x5a }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [parent.first, page, data.address, 1]).code, 4)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [parent.first, 0, data.address, 1]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryProtect, [mapped.first, page, 3]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryProtect,
      [mapped.first + page, page, 3]).code, 4)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
      [parent.first, page, data.address, 1]).code, 0)
    data.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0xa5) }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [parent.first, page, page, 3, 2, floor + 8 * page]).code, 0)
  }

  func testSealedParentRejectsSharedSliceWrites() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-sealed-shared")
    let parent = call(kernel, process, TarwinCall.memoryCreate, [2 * page, 0])
    let shared = call(kernel, process, TarwinCall.memorySlice, [parent.first, page, page, 0])
    XCTAssertEqual(parent.code, 0)
    XCTAssertEqual(shared.code, 0)
    let data = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 1))
    data.withUnsafeMutableBytes { $0[0] = 0xa5 }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [shared.first, 0, data.address, 1]).code, 0)
    let floor = UInt64(1) << 43
    let mapped = call(kernel, process, TarwinCall.memoryMap, [shared.first, 0, page, 1, 0, floor])
    XCTAssertEqual(mapped.code, 0)
    let info = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 48))
    XCTAssertEqual(call(kernel, process, TarwinCall.objectInfo,
      [parent.first, UInt64(TarwinKind.memory), 1, info.address, 48]).code, 0)
    let parentKoid = info.withUnsafeMutableBytes { $0.load(fromByteOffset: 24, as: UInt64.self) }
    try kernel.state.lock.withLock {
      let object = try XCTUnwrap(kernel.state.memoryComposition.object(forKoid: parentKoid))
      XCTAssertTrue(kernel.state.memoryComposition.objects.seal(object))
    }
    data.withUnsafeMutableBytes { $0[0] = 0x5a }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
      [shared.first, 0, data.address, 1]).code, 4)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryProtect, [mapped.first, page, 3]).code, 4)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [shared.first, 0, page, 3, 0, floor + 4 * page]).code, 4)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryRead,
      [parent.first, page, data.address, 1]).code, 0)
    data.withUnsafeMutableBytes { XCTAssertEqual($0[0], 0xa5) }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [shared.first, 0, page, 3, 2, floor + 8 * page]).code, 0)
  }

  func testSealedMemoryProtectionDenial() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-sealed-protection")
    let source = call(kernel, process, TarwinCall.memoryCreate, [page, 0])
    XCTAssertEqual(source.code, 0)
    let floor = UInt64(1) << 43
    let mapped = call(kernel, process, TarwinCall.memoryMap, [source.first, 0, page, 1, 0, floor])
    XCTAssertEqual(mapped.code, 0)
    let koid = try XCTUnwrap(memoryKoid(kernel, process, source.first))
    try kernel.state.lock.withLock {
      let object = try XCTUnwrap(kernel.state.memoryComposition.object(forKoid: koid))
      XCTAssertTrue(kernel.state.memoryComposition.objects.seal(object))
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryProtect, [mapped.first, page, 3]).code, 4)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [source.first, 0, page, 3, 0, floor + 8 * page]).code, 4)
    let reservation = call(kernel, process, TarwinCall.memoryReserve, [page, page, floor + 16 * page])
    XCTAssertEqual(reservation.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [source.first, 0, page, 3, 1, reservation.first]).code, 4)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [source.first, 0, page, 3, 2, floor + 24 * page]).code, 0)
    let out = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 56))
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryQuery, [mapped.first, out.address, 56]).code, 0)
    out.withUnsafeMutableBytes { XCTAssertEqual($0.load(fromByteOffset: 16, as: UInt32.self), 1) }
  }

  func testMapValidationAndRights() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "memory-maprights")
    let memory = call(kernel, process, TarwinCall.memoryCreate, [page, 0]).first
    // A placement failure must not mask a bad source or out-of-range window.
    let impossibleHint = UInt64.max - (page - 1)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap, [0, 0, page, 1, 0, impossibleHint]).code, 2)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [memory, page, page, 1, 0, impossibleHint]).code, 6)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap,
      [memory, 0, page, 1, 0, impossibleHint]).code, 30)
    // Write|Execute is never satisfiable: NotEntitled.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap, [memory, 0, page, 7, 0, UInt64(1) << 43]).code, 5)
    // Execute without the Execute right is AccessDenied.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap, [memory, 0, page, 5, 0, UInt64(1) << 43]).code, 4)
    // Unaligned geometry is a wire-shape failure.
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryMap, [memory, 0, 4096, 3, 0, UInt64(1) << 43]).code, 1)
    // Resize semantics are exact, not blanket-busy: growth is always legal,
    // and shrinking is Busy only while the truncated tail is still mapped.
    let resizable = call(kernel, process, TarwinCall.memoryCreate, [page * 2, 1]).first
    let mapped = call(kernel, process, TarwinCall.memoryMap, [resizable, 0, page * 2, 3, 0, UInt64(1) << 43])
    XCTAssertEqual(mapped.code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [resizable, page]).code, 22)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [resizable, page * 4]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryUnmap, [mapped.first, page * 2]).code, 0)
    XCTAssertEqual(call(kernel, process, TarwinCall.memoryResize, [resizable, page]).code, 0)
  }
}
