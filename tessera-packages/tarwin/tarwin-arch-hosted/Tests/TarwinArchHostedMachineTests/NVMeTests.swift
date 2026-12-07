import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Aligned host memory for the driver side of a controller test: queue
/// rings, identify buffers, data pages and PRP lists, zeroed.
final class NVMeMemory {
  let base: UnsafeMutableRawPointer
  let pageBytes = 4096
  let count: Int
  let byteCount: Int

  /// `alignment` is the translation granule of the IOMMU the memory is
  /// mapped through: the base is aligned to it and the size rounded up to
  /// a whole number of its pages, so one contiguous map covers every
  /// 4 KiB page whatever the host's page size is.
  init(_ count: Int, alignment: Int = 4096) {
    self.count = count
    byteCount = (count * pageBytes + alignment - 1) / alignment * alignment
    base = UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: alignment)
    base.initializeMemory(as: UInt8.self, repeating: 0, count: byteCount)
  }

  deinit { base.deallocate() }

  func page(_ index: Int) -> UnsafeMutableRawPointer { base + index * pageBytes }

  func put32(_ offset: Int, _ value: UInt32) {
    for index in 0..<4 {
      base.storeBytes(of: UInt8(truncatingIfNeeded: value >> (8 * UInt32(index))),
        toByteOffset: offset + index, as: UInt8.self)
    }
  }

  func put64(_ offset: Int, _ value: UInt64) {
    for index in 0..<8 {
      base.storeBytes(of: UInt8(truncatingIfNeeded: value >> (8 * UInt32(index))),
        toByteOffset: offset + index, as: UInt8.self)
    }
  }

  func dword(_ offset: Int) -> UInt32 {
    var value: UInt32 = 0
    for index in 0..<4 {
      value |= UInt32(base.load(fromByteOffset: offset + index, as: UInt8.self)) << (8 * UInt32(index))
    }
    return value
  }

  func byte(_ offset: Int) -> UInt8 { base.load(fromByteOffset: offset, as: UInt8.self) }

  func fill(_ offset: Int, _ count: Int, _ value: UInt8) {
    for index in 0..<count {
      base.storeBytes(of: value, toByteOffset: offset + index, as: UInt8.self)
    }
  }
}

/// A controller wired the way a driver meets it: admin and one I/O queue
/// pair in memory the unit maps for the device, driven through its
/// register block alone.
private final class NVMeRig {
  let machine: HostedMachine
  let unit: HostedIOMMU
  let controller: HostedNVMeController
  let domain: HostedDMADomain
  let memory: NVMeMemory
  var mapping: HostedDeviceMapping!
  let device: UInt64 = 42

  /// The first I/O virtual address of the contiguously mapped memory,
  /// aligned to the unit's translation granule.
  let iovaBase: UInt64

  // Memory layout, one page each: 0 admin SQ, 1 admin CQ, 2 I/O SQ,
  // 3 I/O CQ, 4 identify/data, 5 data, 6 PRP list, 7 dataset ranges.
  func iova(_ page: Int) -> UInt64 { iovaBase + UInt64(page) * 4096 }

  init?(
    blocks: UInt64 = 256, queueCapacity: Int = 4, executionTicks: UInt64 = 1_000,
    namespaceCount: Int = 1
  ) {
    guard namespaceCount >= 1,
      let machine = HostedMachine(cpuCount: 1, counter: .manual(start: 10_000)),
      let unit = HostedIOMMU(),
      let controller = HostedNVMeController(
        machine: machine, memoryAccess: unit,
        namespaces: (0..<namespaceCount).map { _ in HostedNVMeNamespaceDescription(blocks: blocks)! },
        queueCapacity: queueCapacity, executionTicks: executionTicks, standaloneDevice: device),
      let domain = unit.createDomain()
    else { return nil }
    self.machine = machine
    self.unit = unit
    self.controller = controller
    self.domain = domain
    // The unit's granule follows the host's page size, which is larger
    // than the controller's 4 KiB pages on some hosts: the memory is one
    // aligned, granule-rounded allocation mapped contiguously, so the
    // dense 4 KiB layout is identical on every host.
    memory = NVMeMemory(16, alignment: unit.pageBytes)
    let granule = UInt64(unit.pageBytes)
    iovaBase = (UInt64(16 * 4096) + granule - 1) / granule * granule
    guard unit.attach(device: device, to: domain) else { return nil }
    guard unit.map(domain, address: iovaBase, host: memory.base,
      pageCount: memory.byteCount / unit.pageBytes,
      access: [.deviceRead, .deviceWrite]),
      let mapping = machine.mapDeviceMemory(controller, byteCount: HostedNVMeController.registerBytes)
    else { return nil }
    self.mapping = mapping
  }

  func load(_ offset: UInt64) -> UInt64 {
    machine.mmioLoad(mapping.base + offset, width: 4)!
  }

  func store(_ offset: UInt64, _ value: UInt64, width: Int = 4) {
    XCTAssertTrue(machine.mmioStore(value, to: mapping.base + offset, width: width))
  }

  /// Enables the controller with a 64-entry admin queue pair and waits
  /// out the ready transition.
  func enable() {
    store(0x24, UInt64(63 << 16 | 63)) // AQA: both queues 64 entries
    store(0x28, iova(0), width: 8) // ASQ
    store(0x30, iova(1), width: 8) // ACQ
    store(0x14, 1 | 6 << 16 | 4 << 20) // CC.EN, 64-byte entries, 16-byte completions
    _ = machine.advanceCounter(by: 600)
  }

  var ready: Bool { load(0x1C) & 1 != 0 }

  /// Writes one 64-byte command at `slot` of queue `qid`'s submission
  /// ring. Queue 0's ring is memory page 0, queue 1's page 2.
  func submit(
    qid: Int, slot: Int, opcode: UInt8, cid: UInt16, nsid: UInt32 = 0,
    prp1: UInt64 = 0, prp2: UInt64 = 0, dwords: [Int: UInt32] = [:]
  ) {
    let ringPage = qid == 0 ? 0 : 2
    let offset = ringPage * 4096 + slot * 64
    memory.fill(offset, 64, 0)
    memory.put32(offset, UInt32(opcode) | UInt32(cid) << 16)
    memory.put32(offset + 4, nsid)
    memory.put64(offset + 24, prp1)
    memory.put64(offset + 32, prp2)
    for (dword, value) in dwords {
      memory.put32(offset + dword * 4, value)
    }
  }

  /// Rings the submission tail of queue `qid` to `tail`.
  func ringSubmission(_ qid: Int, tail: Int) {
    store(UInt64(0x1000 + 8 * qid), UInt64(tail))
  }

  /// Rings the completion head of queue `qid` to `head`.
  func ringCompletionHead(_ qid: Int, head: Int) {
    store(UInt64(0x1000 + 8 * qid + 4), UInt64(head))
  }

  /// Completion entry `slot` of queue `qid`'s completion ring, as the
  /// driver reads it: result, submission head and queue, command
  /// identifier, the decoded status value and the phase.
  func completion(qid: Int, slot: Int) -> (
    result: UInt32, sqHead: Int, sqid: Int, cid: Int, status: UInt32, phase: Int
  ) {
    let ringPage = qid == 0 ? 1 : 3
    let offset = ringPage * 4096 + slot * 16
    let result = memory.dword(offset)
    let dw2 = memory.dword(offset + 8)
    let dw3 = memory.dword(offset + 12)
    let status16 = dw3 >> 16
    return (
      result, Int(dw2 & 0xFFFF), Int(dw2 >> 16), Int(dw3 & 0xFFFF), status16 >> 1,
      Int(status16 & 1))
  }

  /// Lets every executing command finish. No register access belongs here:
  /// machine time itself must make the completion and its interrupt edge.
  func settle() {
    _ = machine.advanceCounter(by: 2_000)
  }
}

final class NVMeTests: XCTestCase {

  func testCapabilitiesAndVersionAreNVMe14() throws {
    let rig = try XCTUnwrap(NVMeRig())
    let low = rig.load(0x00)
    XCTAssertEqual(low & 0xFFFF, UInt64(HostedNVMeController.maximumQueueEntries - 1))
    XCTAssertEqual(low & 1 << 16, 1 << 16, "contiguous queues are required")
    XCTAssertNotEqual(rig.load(0x04) & 1 << (36 - 32), 0, "subsystem reset is offered")
    XCTAssertEqual(rig.load(0x08), 0x0001_0400, "version 1.4")
    XCTAssertEqual(rig.load(0x1C) & 1, 0, "not ready before enable")
  }

  func testEnableRaisesReadyAfterItsTimeAndDisableDropsIt() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(rig.ready)
    rig.store(0x14, 6 << 16 | 4 << 20) // CC.EN low
    _ = rig.machine.advanceCounter(by: 600)
    XCTAssertEqual(rig.load(0x1C) & 1, 0, "ready falls with the enable bit")
  }

  func testAWrongEntrySizeFaultsTheController() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.store(0x24, 63 << 16 | 63)
    rig.store(0x28, rig.iova(0), width: 8)
    rig.store(0x30, rig.iova(1), width: 8)
    rig.store(0x14, 1 | 5 << 16 | 4 << 20) // a submission entry size that is not 64 bytes
    _ = rig.machine.advanceCounter(by: 600)
    let status = rig.load(0x1C)
    XCTAssertEqual(status & 1, 0, "never ready")
    XCTAssertNotEqual(status & 2, 0, "the fault status is set")
  }

  func testMachineTimeCompletesACommandWithoutARegisterPoll() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    rig.submit(qid: 0, slot: 0, opcode: 0x06, cid: 19, prp1: rig.iova(4), dwords: [10: 1])
    rig.ringSubmission(0, tail: 1)
    // Nothing below reads a controller register. If device time only ran
    // when a register was touched, the completion memory would stay zero.
    _ = rig.machine.advanceCounter(by: 2_000)
    let completion = rig.completion(qid: 0, slot: 0)
    XCTAssertEqual(completion.cid, 19)
    XCTAssertEqual(completion.status, HostedNVMeStatus.success)
    XCTAssertEqual(completion.phase, 1)
  }

  func testIdentifyControllerReachesMemoryThroughDMA() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(rig.ready)
    rig.submit(qid: 0, slot: 0, opcode: 0x06, cid: 7, prp1: rig.iova(4), dwords: [10: 1])
    rig.ringSubmission(0, tail: 1)
    rig.settle()
    let completion = rig.completion(qid: 0, slot: 0)
    XCTAssertEqual(completion.cid, 7)
    XCTAssertEqual(completion.status, HostedNVMeStatus.success)
    XCTAssertEqual(completion.phase, 1, "the first completion carries phase one")
    XCTAssertEqual(completion.sqHead, 1, "the submission head moved past the command")
    // The identify data is in the page the command named.
    let page4 = 4 * 4096
    XCTAssertEqual(rig.memory.byte(page4), 0xF4, "vendor low byte")
    XCTAssertEqual(rig.memory.byte(page4 + 1), 0x1A)
    XCTAssertEqual(rig.memory.dword(page4 + 80), 0x0001_0400, "version in the identify data")
    XCTAssertEqual(rig.memory.dword(page4 + 516), 1, "one namespace")
    XCTAssertEqual(rig.memory.byte(page4 + 77), 6, "MDTS as the controller reports it")
    let submissionEntry = rig.memory.byte(page4 + 512)
    let completionEntry = rig.memory.byte(page4 + 513)
    XCTAssertLessThanOrEqual(submissionEntry & 0xF, 6, "64-byte submission entries are admitted")
    XCTAssertGreaterThanOrEqual(submissionEntry >> 4, 6, "64-byte submission entries are implemented")
    XCTAssertLessThanOrEqual(completionEntry & 0xF, 4, "16-byte completion entries are admitted")
    XCTAssertGreaterThanOrEqual(completionEntry >> 4, 4, "16-byte completion entries are implemented")
    XCTAssertEqual(rig.memory.dword(page4 + 520) & 0xC, 0xC, "dataset management and write zeroes")
    XCTAssertEqual(rig.memory.byte(page4 + 525) & 1, 0,
      "no volatile cache: a completed write is already on the medium")
  }

  func testCommandSetIdentifyAnswersNvmLimitsAndRefusesAnotherCommandSet() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    rig.submit(qid: 0, slot: 0, opcode: 0x06, cid: 8, prp1: rig.iova(4), dwords: [10: 6])
    rig.ringSubmission(0, tail: 1)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 0, slot: 0).status, HostedNVMeStatus.success)
    let page4 = 4 * 4096
    XCTAssertNotEqual(rig.memory.byte(page4 + 1), 0, "Write Zeroes has a command-set limit")
    XCTAssertNotEqual(rig.memory.dword(page4 + 4), 0, "a discard range limit is reported")
    XCTAssertNotEqual(
      rig.memory.dword(page4 + 8) | rig.memory.dword(page4 + 12), 0,
      "a discard total limit is reported")

    rig.submit(
      qid: 0, slot: 1, opcode: 0x06, cid: 9, prp1: rig.iova(4),
      dwords: [10: 6, 11: 1 << 24])
    rig.ringSubmission(0, tail: 2)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 0, slot: 1).status, HostedNVMeStatus.invalidField)
  }

  func testIdentifyNamespaceReportsTheMedium() throws {
    let rig = try XCTUnwrap(NVMeRig(blocks: 512))
    rig.enable()
    rig.submit(qid: 0, slot: 0, opcode: 0x06, cid: 3, nsid: 1, prp1: rig.iova(4), dwords: [10: 0])
    rig.ringSubmission(0, tail: 1)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 0, slot: 0).status, HostedNVMeStatus.success)
    let page4 = 4 * 4096
    XCTAssertEqual(rig.memory.dword(page4), 512, "NSZE low")
    XCTAssertEqual(rig.memory.dword(page4 + 8), 512, "NCAP low")
    XCTAssertEqual(rig.memory.byte(page4 + 130), 12, "the 4 KiB format")
    // A namespace the controller does not have is refused.
    rig.submit(qid: 0, slot: 1, opcode: 0x06, cid: 4, nsid: 9, prp1: rig.iova(4), dwords: [10: 0])
    rig.ringSubmission(0, tail: 2)
    rig.settle()
    let completion = rig.completion(qid: 0, slot: 1)
    XCTAssertEqual(completion.status, HostedNVMeStatus.invalidNamespace)
  }

  func testAnUnknownOpcodeIsInvalid() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    rig.submit(qid: 0, slot: 0, opcode: 0x7E, cid: 1)
    rig.ringSubmission(0, tail: 1)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 0, slot: 0).status, HostedNVMeStatus.invalidOpcode)
  }

  /// Creates the I/O queue pair of the rig; returns false when a command
  /// failed, with the completions checked as a driver would.
  private func createIOQueues(_ rig: NVMeRig) -> Bool {
    rig.submit(qid: 0, slot: 0, opcode: 0x05, cid: 10, prp1: rig.iova(3),
      dwords: [10: UInt32(1 | 63 << 16), 11: UInt32(1 << 16 | 0x2)])
    rig.submit(qid: 0, slot: 1, opcode: 0x01, cid: 11, prp1: rig.iova(2),
      dwords: [10: UInt32(1 | 63 << 16), 11: 1 << 16])
    rig.ringSubmission(0, tail: 2)
    rig.settle()
    let createCQ = rig.completion(qid: 0, slot: 0)
    let createSQ = rig.completion(qid: 0, slot: 1)
    return createCQ.status == HostedNVMeStatus.success
      && createSQ.status == HostedNVMeStatus.success
  }

  func testWriteThenReadRoundTripsThroughTheMedium() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(createIOQueues(rig), "queue creation succeeds")

    // Write one block from memory page 4 to block 5.
    rig.memory.fill(4 * 4096, 4096, 0xA7)
    rig.submit(qid: 1, slot: 0, opcode: 0x01, cid: 20, nsid: 1, prp1: rig.iova(4),
      dwords: [10: 5, 11: 0, 12: 0])
    rig.ringSubmission(1, tail: 1)
    rig.settle()
    let written = rig.completion(qid: 1, slot: 0)
    XCTAssertEqual(written.status, HostedNVMeStatus.success)
    XCTAssertEqual(written.cid, 20)
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 5, byte: 0), 0xA7)
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 5, byte: 4095), 0xA7)
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 1)

    // Read it back into page 5 and compare in memory.
    rig.submit(qid: 1, slot: 1, opcode: 0x02, cid: 21, nsid: 1, prp1: rig.iova(5),
      dwords: [10: 5, 11: 0, 12: 0])
    rig.ringSubmission(1, tail: 2)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 1, slot: 1).status, HostedNVMeStatus.success)
    XCTAssertEqual(rig.memory.byte(5 * 4096), 0xA7)
    XCTAssertEqual(rig.memory.byte(5 * 4096 + 4095), 0xA7)
  }

  func testAnUnwrittenBlockReadsAsZeroAndTheReadReachesMemory() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(createIOQueues(rig))
    rig.memory.fill(5 * 4096, 4096, 0xFF)
    rig.submit(qid: 1, slot: 0, opcode: 0x02, cid: 1, nsid: 1, prp1: rig.iova(5),
      dwords: [10: 100, 11: 0, 12: 0])
    rig.ringSubmission(1, tail: 1)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 1, slot: 0).status, HostedNVMeStatus.success)
    XCTAssertEqual(rig.memory.byte(5 * 4096), 0)
    XCTAssertEqual(rig.memory.byte(5 * 4096 + 2048), 0)
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 0, "a read allocates no medium")
  }

  func testOutOfRangeAndUnknownNamespacesAreRefused() throws {
    let rig = try XCTUnwrap(NVMeRig(blocks: 64))
    rig.enable()
    XCTAssertTrue(createIOQueues(rig))
    rig.submit(qid: 1, slot: 0, opcode: 0x02, cid: 1, nsid: 1, prp1: rig.iova(5),
      dwords: [10: 64, 11: 0, 12: 0])
    rig.submit(qid: 1, slot: 1, opcode: 0x02, cid: 2, nsid: 4, prp1: rig.iova(5),
      dwords: [10: 0, 11: 0, 12: 0])
    rig.ringSubmission(1, tail: 2)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 1, slot: 0).status, HostedNVMeStatus.lbaOutOfRange)
    XCTAssertEqual(rig.completion(qid: 1, slot: 1).status, HostedNVMeStatus.invalidNamespace)
  }

  func testAMultiBlockWriteReachesTheMediumThroughAPRPList() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(createIOQueues(rig))
    // Two blocks (8,192 bytes) with the first address 8 into page 4: the
    // stream crosses three memory pages, the second and third through
    // the PRP list in page 6.
    rig.memory.fill(4 * 4096 + 8, 4088, 0x11)
    rig.memory.fill(5 * 4096, 4096, 0x22)
    rig.memory.put64(6 * 4096, rig.iova(5))
    rig.memory.put64(6 * 4096 + 8, rig.iova(7))
    rig.memory.fill(7 * 4096, 4096, 0x44)
    rig.submit(qid: 1, slot: 0, opcode: 0x01, cid: 30, nsid: 1,
      prp1: rig.iova(4) + 8, prp2: rig.iova(6), dwords: [10: 0, 11: 0, 12: 1])
    rig.ringSubmission(1, tail: 1)
    rig.settle()
    let completion = rig.completion(qid: 1, slot: 0)
    XCTAssertEqual(completion.status, HostedNVMeStatus.success)
    // Block 0: bytes 8..4095 of page 4, then the first 8 bytes of page 5.
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 0, byte: 0), 0x11)
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 0, byte: 4087), 0x11)
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 0, byte: 4088), 0x22)
    // Block 1: the rest of page 5, then the first 8 bytes of page 7.
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 1, byte: 0), 0x22)
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 1, byte: 4087), 0x22)
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 1, byte: 4088), 0x44)
  }

  func testWriteZeroesClearsTheMediumWithoutData() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(createIOQueues(rig))
    rig.memory.fill(4 * 4096, 4096, 0x5A)
    rig.submit(qid: 1, slot: 0, opcode: 0x01, cid: 1, nsid: 1, prp1: rig.iova(4),
      dwords: [10: 3, 11: 0, 12: 0])
    rig.ringSubmission(1, tail: 1)
    rig.settle()
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 3, byte: 9), 0x5A)
    rig.submit(qid: 1, slot: 1, opcode: 0x08, cid: 2, nsid: 1, dwords: [10: 3, 11: 0, 12: 0])
    rig.ringSubmission(1, tail: 2)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 1, slot: 1).status, HostedNVMeStatus.success)
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 3, byte: 9), 0)
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 1,
      "the block stays written; zero is what it holds")
  }

  func testFormatErasesOneNamespaceAndAllNamespacesOnlyWhenValid() throws {
    let rig = try XCTUnwrap(NVMeRig(namespaceCount: 2))
    rig.enable()
    XCTAssertTrue(createIOQueues(rig))

    // Put one written block in each of two namespaces.
    rig.memory.fill(4 * 4096, 4096, 0x91)
    rig.submit(qid: 1, slot: 0, opcode: 0x01, cid: 1, nsid: 1, prp1: rig.iova(4),
      dwords: [10: 3, 11: 0, 12: 0])
    rig.submit(qid: 1, slot: 1, opcode: 0x01, cid: 2, nsid: 2, prp1: rig.iova(4),
      dwords: [10: 4, 11: 0, 12: 0])
    rig.ringSubmission(1, tail: 2)
    rig.settle()
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 1)
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 2), 1)

    // Format namespace 1 in the controller's one format. Namespace 2 is untouched.
    rig.submit(qid: 0, slot: 2, opcode: 0x80, cid: 30, nsid: 1, dwords: [10: 0])
    rig.ringSubmission(0, tail: 3)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 0, slot: 2).status, HostedNVMeStatus.success)
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 0)
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 2), 1)

    // Another format number is not this controller's: the refusal changes nothing.
    rig.submit(qid: 0, slot: 3, opcode: 0x80, cid: 31, nsid: 2, dwords: [10: 1])
    rig.ringSubmission(0, tail: 4)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 0, slot: 3).status, HostedNVMeStatus.invalidField)
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 2), 1)

    // A cryptographic erase of every namespace uses the all-namespaces NSID.
    rig.submit(qid: 0, slot: 4, opcode: 0x80, cid: 32, nsid: 0xFFFF_FFFF, dwords: [10: 0x400])
    rig.ringSubmission(0, tail: 5)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 0, slot: 4).status, HostedNVMeStatus.success)
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 0)
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 2), 0)
  }

  func testDatasetManagementDeallocatesAndTheBlocksReadAsZero() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(createIOQueues(rig))
    rig.memory.fill(4 * 4096, 4096, 0xC3)
    rig.submit(qid: 1, slot: 0, opcode: 0x01, cid: 1, nsid: 1, prp1: rig.iova(4),
      dwords: [10: 7, 11: 0, 12: 0]) // block 7
    rig.submit(qid: 1, slot: 1, opcode: 0x01, cid: 3, nsid: 1, prp1: rig.iova(4),
      dwords: [10: 8, 11: 0, 12: 0]) // block 8
    rig.ringSubmission(1, tail: 2)
    rig.settle()
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 2)
    // One range: length 2 from block 7, deallocate attribute set.
    let ranges = 7 * 4096
    rig.memory.fill(ranges, 16, 0)
    rig.memory.put32(ranges + 4, 2)
    rig.memory.put32(ranges + 8, 7)
    rig.memory.put32(ranges + 12, 0)
    rig.submit(qid: 1, slot: 2, opcode: 0x09, cid: 2, nsid: 1, prp1: rig.iova(7),
      dwords: [10: 0, 11: 0x4])
    rig.ringSubmission(1, tail: 3)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 1, slot: 2).status, HostedNVMeStatus.success)
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 0, "deallocated blocks leave the medium")
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 7, byte: 0), 0)
  }

  func testFlushTakesItsTimeAndCompletes() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(createIOQueues(rig))
    rig.submit(qid: 1, slot: 0, opcode: 0x00, cid: 9, nsid: 1)
    rig.ringSubmission(1, tail: 1)
    // Not yet: the command is executing for its ticks.
    XCTAssertEqual(rig.completion(qid: 1, slot: 0).cid, 0, "no completion before its time")
    rig.settle()
    let completion = rig.completion(qid: 1, slot: 0)
    XCTAssertEqual(completion.cid, 9)
    XCTAssertEqual(completion.status, HostedNVMeStatus.success)
  }

  func testCompletionsCarryThePhaseOfTheirLap() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(createIOQueues(rig))
    // Run two commands; both complete in lap one of the completion ring.
    for slot in 0..<2 {
      rig.submit(qid: 1, slot: slot, opcode: 0x00, cid: UInt16(40 + slot), nsid: 1)
    }
    rig.ringSubmission(1, tail: 2)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 1, slot: 0).phase, 1)
    XCTAssertEqual(rig.completion(qid: 1, slot: 1).phase, 1)
    XCTAssertEqual(rig.completion(qid: 1, slot: 1).cid, 41)
  }

  func testMemoryTheUnitDoesNotMapIsADataTransferError() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(createIOQueues(rig))
    // Detach the device's right to the data page by unmapping: the unit's
    // granule is the smallest mapping that can be removed, which covers
    // the page on every host.
    let granule = UInt64(rig.unit.pageBytes)
    let target = rig.iova(5) & ~(granule - 1)
    XCTAssertNotNil(rig.unit.unmap(rig.domain, address: target, pageCount: 1))
    rig.submit(qid: 1, slot: 0, opcode: 0x01, cid: 1, nsid: 1, prp1: rig.iova(5),
      dwords: [10: 0, 11: 0, 12: 0])
    rig.ringSubmission(1, tail: 1)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 1, slot: 0).status, HostedNVMeStatus.dataTransferError)
    XCTAssertNotNil(rig.unit.takeFault(), "the unit recorded what the device tried")
    XCTAssertEqual(rig.controller.mediumByte(nsid: 1, block: 0, byte: 0), 0,
      "no data reached the block")
  }

  func testANVMSubsystemResetClearsTheQueuesAndAdminRegistersButKeepsTheMedium() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    XCTAssertTrue(createIOQueues(rig))
    rig.memory.fill(4 * 4096, 4096, 0x77)
    rig.submit(qid: 1, slot: 0, opcode: 0x01, cid: 1, nsid: 1, prp1: rig.iova(4),
      dwords: [10: 2, 11: 0, 12: 0])
    rig.ringSubmission(1, tail: 1)
    rig.settle()
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 1)
    // An NVM subsystem reset write.
    rig.store(0x20, 0x4E56_4D65)
    XCTAssertEqual(rig.load(0x1C) & 1, 0, "not ready after the reset")
    XCTAssertNotEqual(rig.load(0x1C) & 0x10, 0, "the occurrence is latched")
    XCTAssertEqual(rig.load(0x24), 0, "AQA is reset")
    XCTAssertEqual(rig.load(0x28), 0, "ASQ is reset")
    XCTAssertEqual(rig.load(0x30), 0, "ACQ is reset")
    rig.store(0x1C, 0x10)
    XCTAssertEqual(rig.load(0x1C) & 0x10, 0, "cleared by writing one")
    XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 1, "the medium survives")
    // The queues are gone: enable again and the ring state starts over.
    rig.enable()
    XCTAssertTrue(rig.ready)
  }

  func testAControllerResetPreservesTheAdminQueueRegisters() throws {
    let rig = try XCTUnwrap(NVMeRig())
    rig.enable()
    let attributes = rig.load(0x24)
    let submission = rig.load(0x28)
    let completion = rig.load(0x30)
    XCTAssertNotEqual(attributes, 0)
    XCTAssertNotEqual(submission, 0)
    XCTAssertNotEqual(completion, 0)

    // CC.EN falling is a controller reset: the queues reset, but AQA,
    // ASQ and ACQ do not. The host may therefore re-enable without
    // programming them again.
    rig.store(0x14, 0)
    XCTAssertFalse(rig.ready)
    XCTAssertEqual(rig.load(0x24), attributes)
    XCTAssertEqual(rig.load(0x28), submission)
    XCTAssertEqual(rig.load(0x30), completion)
    rig.store(0x14, 1 | 6 << 16 | 4 << 20)
    _ = rig.machine.advanceCounter(by: 600)
    XCTAssertTrue(rig.ready)

    // The reset admin queue is live at its preserved addresses: an
    // identify command at slot zero completes there.
    rig.submit(qid: 0, slot: 0, opcode: 0x06, cid: 9, nsid: 1, prp1: rig.iova(4),
      dwords: [10: 1])
    rig.ringSubmission(0, tail: 1)
    rig.settle()
    XCTAssertEqual(rig.completion(qid: 0, slot: 0).cid, 9)
    XCTAssertEqual(rig.completion(qid: 0, slot: 0).status, HostedNVMeStatus.success)
  }

  func testFormatCostDoesNotGrowWithNamespaceSize() throws {
    // The erase's cost follows the blocks the medium actually holds, not
    // the namespace's logical size. Measure only the doorbell that executes
    // the format; queue creation, writes and completion waits are outside.
    func formatCost(_ blocks: UInt64) throws -> UInt64 {
      let rig = try XCTUnwrap(NVMeRig(blocks: blocks))
      rig.enable()
      XCTAssertTrue(createIOQueues(rig))
      var total: UInt64 = 0
      for iteration in 0..<24 {
        rig.memory.fill(4 * 4096, 4096, 0x10)
        rig.submit(qid: 1, slot: iteration, opcode: 0x01, cid: UInt16(iteration), nsid: 1,
          prp1: rig.iova(4), dwords: [10: UInt32(iteration + 1), 11: 0, 12: 0])
        rig.ringSubmission(1, tail: iteration + 1)
        rig.settle()
        XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 1)
        rig.submit(qid: 0, slot: iteration + 2, opcode: 0x80, cid: UInt16(100 + iteration),
          nsid: 1, dwords: [10: 0])
        let clock = ContinuousClock()
        let start = clock.now
        rig.ringSubmission(0, tail: iteration + 3)
        let elapsed = start.duration(to: clock.now)
        total += UInt64(elapsed.components.seconds) * 1_000_000_000
          + UInt64(elapsed.components.attoseconds / 1_000_000_000)
        rig.settle()
        XCTAssertEqual(rig.controller.mediumBlocks(nsid: 1), 0)
      }
      return total
    }
    let small = try formatCost(256)
    let large = try formatCost(1 << 24)
    XCTAssertLessThan(large, small * 5 + 2_000_000,
      "format cost follows written blocks, not namespace capacity")
  }

  func testCommandCostDoesNotGrowWithTheMedium() throws {
    // The same write on a small and a large namespace: the cost is the
    // transfer's, not the medium's. Evidence is wall-clock on a small
    // sample, as the hosted benchmarks take it.
    func writeCost(_ blocks: UInt64) throws -> UInt64 {
      let rig = try XCTUnwrap(NVMeRig(blocks: blocks))
      rig.enable()
      XCTAssertTrue(createIOQueues(rig))
      let clock = ContinuousClock()
      let start = clock.now
      for slot in 0..<64 {
        rig.memory.fill(4 * 4096, 4096, 0x10)
        rig.submit(qid: 1, slot: slot % 60, opcode: 0x01, cid: UInt16(slot), nsid: 1,
          prp1: rig.iova(4), dwords: [10: UInt32(slot * 2), 11: 0, 12: 1])
        rig.ringSubmission(1, tail: (slot % 60) + 1)
        rig.settle()
        // Consume the completion so the ring never wraps on itself.
        rig.ringCompletionHead(1, head: (slot % 60) + 1)
      }
      let elapsed = start.duration(to: clock.now)
      return UInt64(elapsed.components.seconds) * 1_000_000_000
        + UInt64(elapsed.components.attoseconds / 1_000_000_000)
    }
    let small = try writeCost(256)
    let large = try writeCost(1 << 24)
    XCTAssertLessThan(large, small * 5 + 2_000_000,
      "the cost of a command does not grow with the namespace")
  }
}
