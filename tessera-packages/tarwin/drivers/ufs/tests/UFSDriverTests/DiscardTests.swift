import TarwinBlockWire
import TarwinIPC
import XCTest

@testable import UFSDriver

private enum Provisioning {
  case absent, illegalInquiry, wrongPage, zeroLimits, writeSameOpcode, writeSameProvisioning
  case supported(unmap: UInt32, writeSame: UInt32)
}

/// Emulates the full discovery exchange of a one-LU UFS device: NOP, device
/// init flag set and clear, device and unit descriptors, REPORT LUNS, TEST
/// UNIT READY, READ CAPACITY(16), MODE SENSE(10) and INQUIRY VPD 0xB0.
private final class DiscoveryModel: UFSAccess {
  var barBytes: UInt64 = 0xa0
  var clock: UInt64 = 1
  var regs: [UInt32: UInt32] = [Reg.cap: 1 << 24, Reg.host: 11, Reg.version: 0x410]
  var mem = [UInt64: [UInt8]]()
  let pages: UFSPages
  let provisioning: Provisioning, readOnly: Bool, queueDepth: UInt8
  var inquiries = 0, bells = 0
  var deferCompletion = false
  init(
    _ provisioning: Provisioning, readOnly: Bool = false, queueDepth: UInt8 = 0,
    pages: UFSPages
  ) {
    self.provisioning = provisioning
    self.readOnly = readOnly
    self.queueDepth = queueDepth
    self.pages = pages
  }
  func register(_ at: UInt32) -> UInt32 { regs[at] ?? 0 }
  func copyToDMA(_ a: UInt64, _ b: [UInt8]) -> Bool {
    mem[a] = b
    return true
  }
  func copyFromDMA(_ a: UInt64, count: Int) -> [UInt8]? { mem[a] }
  func acquire() {}
  func release() {}
  func nowNs() -> UInt64 { clock }
  func pause() { clock += 1 }
  private func descriptor(id: UInt8, lun: UInt8) -> [UInt8] {
    if id == 0 {
      var d = [UInt8](repeating: 0, count: 32)
      d[0] = 32
      d[1] = 0
      d[6] = 1  // one logical unit
      d[16] = 4  // specification version 4.x
      return d
    }
    var d = [UInt8](repeating: 0, count: 45)
    d[0] = 45
    d[1] = 2
    d[2] = lun
    d[3] = 1
    d[5] = readOnly ? 2 : 0
    d[6] = queueDepth
    d[10] = 12
    d.field(11, 0x1_0000, 8, big: true)
    return d
  }
  private func answerSCSI(_ reply: inout [UInt8], _ cdb: [UInt8], bytes: Int, command: UInt64) {
    reply[0] = 0x21
    switch cdb[0] {
    case 0x00: break  // TEST UNIT READY
    case 0x9e:  // READ CAPACITY(16)
      var data = [UInt8](repeating: 0, count: bytes)
      data.field(0, 0x1_0000 - 1, 8, big: true)
      data.field(8, 4096, 4, big: true)
      if case .absent = provisioning {} else if case .writeSameOpcode = provisioning {} else { data[14] = 0x80 }
      mem[command + 2048] = data
    case 0x5a:  // MODE SENSE(10)
      var data = [UInt8](repeating: 0, count: bytes)
      data[1] = 6
      mem[command + 2048] = data
    case 0xa0:  // REPORT LUNS, one unit at LUN 0; underflow is normal
      var data = [UInt8](repeating: 0, count: bytes)
      data.field(0, 8, 4, big: true)
      data[9] = 0
      mem[command + 2048] = data
      reply[1] = 0x20
      reply.field(12, UInt64(bytes - 16), 4, big: true)
    case 0x12:  // INQUIRY EVPD Block Limits or Logical Block Provisioning
      inquiries += 1
      if cdb[2] == 0xb2 {
        guard case .writeSameProvisioning = provisioning else {
          sense(reply: &reply, key: 5)
          return
        }
        var data = [UInt8](repeating: 0, count: bytes)
        data[1] = 0xb2
        data.field(2, 4, 2, big: true)
        data[5] = 0x40  // WRITE SAME(16) with UNMAP, hence WRITE SAME(16)
        mem[command + 2048] = data
        return
      }
      switch provisioning {
      case .illegalInquiry:
        sense(reply: &reply, key: 5)
        return
      case .wrongPage:
        var data = [UInt8](repeating: 0, count: bytes)
        data[1] = 0x80
        data.field(2, 60, 2, big: true)
        mem[command + 2048] = data
      case .zeroLimits:
        var data = [UInt8](repeating: 0, count: bytes)
        data[1] = 0xb0
        data.field(2, 16, 2, big: true)
        mem[command + 2048] = data
        // An old short Block Limits page is a valid underflow, not failure.
        reply[1] = 0x20
        reply.field(12, UInt64(bytes - 20), 4, big: true)
      case .absent, .writeSameOpcode, .writeSameProvisioning, .supported:
        var data = [UInt8](repeating: 0, count: bytes)
        data[1] = 0xb0
        data.field(2, 60, 2, big: true)
        if case .supported(let unmap, let writeSame) = provisioning {
          data.field(20, UInt64(unmap), 4, big: true)
          data.field(24, 16, 4, big: true)
          data.field(36, UInt64(writeSame), 8, big: true)
        }
        mem[command + 2048] = data
      }
    case 0xa3:  // REPORT SUPPORTED OPERATION CODES
      guard case .writeSameOpcode = provisioning else {
        sense(reply: &reply, key: 5)
        return
      }
      var data = [UInt8](repeating: 0, count: bytes)
      data[1] = 3
      data.field(2, 16, 2, big: true)
      data[4] = 0x93
      mem[command + 2048] = data
    default: break
    }
  }
  private func sense(reply: inout [UInt8], key: UInt8) {
    reply[7] = 2
    reply.field(10, 20, 2, big: true)
    reply.field(32, 18, 2, big: true)
    reply[34] = 0x70
    reply[36] = key
  }
  func complete(_ slot: Int) {
    let bit = UInt32(1) << UInt32(slot)
    let command = pages.commandSlots[slot]
    let req = mem[command] ?? [UInt8](repeating: 0, count: 32)
    var reply = [UInt8](repeating: 0, count: 512)
    reply[3] = req[3]
    if req[0] == 0 {
      reply[0] = 0x20
    } else if req[0] == 0x16 {
      reply[0] = 0x36
      reply[5] = req[5]
      reply.replaceSubrange(12..<16, with: req[12..<16])
      if req[12] == 1 {
        let d = descriptor(id: req[13], lun: 0)
        reply.replaceSubrange(32..<32 + d.count, with: d)
        reply.field(10, UInt64(d.count), 2, big: true)
        reply.field(18, UInt64(d.count), 2, big: true)
      }
    } else if req[0] == 1 {
      reply[2] = req[2]
      answerSCSI(&reply, Array(req[16..<32]), bytes: Int(req.be(12, 4)), command: command)
    }
    mem[pages.list + UInt64(slot * 32) + 8] = [0, 0, 0, 0]
    mem[command + 512] = reply
    regs[Reg.bell] = register(Reg.bell) & ~bit
    regs[Reg.completed] = register(Reg.completed) | bit
  }
  func setRegister(_ at: UInt32, _ value: UInt32) {
    if at == Reg.status || at == Reg.completed {
      regs[at] = register(at) & ~value
      return
    }
    if at == Reg.bell {
      bells += 1
      regs[at] = register(at) | value
      var pending = value
      while pending != 0 {
        let slot = pending.trailingZeroBitCount
        if !deferCompletion { complete(slot) }
        pending &= pending - 1
      }
      return
    }
    regs[at] = value
    if at == Reg.uic { regs[Reg.status] = 1 << 10 }
  }
}

final class DiscardTests: XCTestCase {
  private let pages = UFSPages(transferList: 0x2000, command: 0x5000)!
  private func start(
    _ provisioning: Provisioning, readOnly: Bool = false
  ) throws -> (UFSController, DiscoveryModel) {
    let model = DiscoveryModel(provisioning, readOnly: readOnly, pages: pages)
    let controller = try UFSController.start(model, pages: pages, lun: 0, epoch: 7, timeoutNs: 50)
    return (controller, model)
  }
  func testDiscardAdvertisedOnlyWithProvisioningEvidence() throws {
    XCTAssertFalse(try start(.absent).0.limits.discard)
    XCTAssertEqual(try start(.absent).1.inquiries, 1)
    XCTAssertFalse(try start(.illegalInquiry).0.limits.discard)
    XCTAssertFalse(try start(.zeroLimits).0.limits.discard)
    XCTAssertFalse(try start(.absent).0.limits.zero)
    XCTAssertFalse(try start(.illegalInquiry).0.limits.zero)
    XCTAssertFalse(try start(.zeroLimits).0.limits.zero)
    let (provisioned, model) = try start(.supported(unmap: 8192, writeSame: 0))
    XCTAssertTrue(provisioned.limits.discard)
    XCTAssertEqual(provisioned.maxDiscardBlocks, 8192)
    XCTAssertFalse(provisioned.limits.zero)
    XCTAssertEqual(model.inquiries, 2)
    let zeroing = try start(.supported(unmap: 0, writeSame: 4096)).0
    XCTAssertFalse(zeroing.limits.discard)
    XCTAssertTrue(zeroing.limits.zero)
    XCTAssertEqual(zeroing.maxZeroBlocks, 4096)
  }
  func testWrongVPDPageQuarantinesStartup() {
    let model = DiscoveryModel(.wrongPage, pages: pages)
    XCTAssertThrowsError(
      try UFSController.start(model, pages: pages, lun: 0, epoch: 7, timeoutNs: 50)
    ) { error in
      guard let quarantine = error as? UFSStartupQuarantine else {
        return XCTFail("Expected quarantine")
      }
      XCTAssertEqual(quarantine.cause, .malformed)
    }
    XCTAssertEqual(model.register(Reg.run), 1)
  }
  func testUnmapWireEncoding() {
    let unmap = unmapPayload(lba: 0x0102_0304_0506_0708, blocks: 0x0102_0304)
    XCTAssertEqual(unmap.cdb[0], 0x42)
    XCTAssertEqual(Array(unmap.cdb[7..<9]), [0, 24])
    XCTAssertEqual(unmap.cdb[1], 0)
    XCTAssertEqual(unmap.list.count, 24)
    XCTAssertEqual(Array(unmap.list[0..<4]), [0, 22, 0, 16])
    XCTAssertEqual(unmap.list.be(8, 8), 0x0102_0304_0506_0708)
    XCTAssertEqual(unmap.list.be(16, 4), 0x0102_0304)
    XCTAssertEqual(unmap.list.be(20, 4), 0)
  }

  func testProvisioningLimitsUseTheirVPDOffsets() throws {
    var data = [UInt8](repeating: 0, count: 64)
    data[1] = 0xb0
    data.field(2, 60, 2, big: true)
    data.field(20, 0x0102_0304, 4, big: true)
    data.field(24, 0x0506_0708, 4, big: true)
    data.field(36, 0x0100_0000_0000, 8, big: true)
    let limits = try provisioningLimits(data)
    XCTAssertEqual(limits.unmapBlocks, 0x0102_0304)
    // The eight-byte WRITE SAME maximum is clamped to the command's
    // thirty-two-bit block-count field.
    XCTAssertEqual(limits.writeSameBlocks, UInt32.max)
    data.field(36, 12345, 8, big: true)
    XCTAssertEqual(try provisioningLimits(data).writeSameBlocks, 12345)
    data.field(24, 0, 4, big: true)
    XCTAssertEqual(try provisioningLimits(data).unmapBlocks, 0)
    data.field(2, 16, 2, big: true)
    let short = try provisioningLimits(Array(data.prefix(20)))
    XCTAssertEqual(short, ProvisioningLimits())
    data.field(2, 60, 2, big: true)
    XCTAssertThrowsError(try provisioningLimits(Array(data.prefix(20)))) {
      XCTAssertEqual($0 as? UFSError, .malformed)
    }
    data[1] = 0x80
    XCTAssertThrowsError(try provisioningLimits(data)) {
      XCTAssertEqual($0 as? UFSError, .malformed)
    }
  }

  func testUnboundedWriteSameRequiresOpcodeEvidence() throws {
    let byOpcode = try start(.writeSameOpcode).0
    XCTAssertTrue(byOpcode.limits.zero)
    XCTAssertEqual(byOpcode.maxZeroBlocks, 0xffff)
    let byProvisioning = try start(.writeSameProvisioning).0
    XCTAssertTrue(byProvisioning.limits.zero)
    XCTAssertEqual(byProvisioning.maxZeroBlocks, 0xffff)
  }

  func testWriteSameReportAndProvisioningEvidenceParsing() throws {
    XCTAssertFalse(try writeSame16Reported([UInt8](repeating: 0, count: 4)))
    var report = [UInt8](repeating: 0, count: 20)
    report[1] = 3
    report.field(2, 16, 2, big: true)
    report[4] = 0x93
    XCTAssertTrue(try writeSame16Reported(report))
    report[4] = 0x41
    XCTAssertThrowsError(try writeSame16Reported(report)) {
      XCTAssertEqual($0 as? UFSError, .malformed)
    }
    var provisioning = [UInt8](repeating: 0, count: 8)
    provisioning[1] = 0xb2
    provisioning.field(2, 4, 2, big: true)
    provisioning[5] = 0x40
    XCTAssertTrue(try provisioningWriteSame16(provisioning))
    provisioning[5] = 0x20
    XCTAssertFalse(try provisioningWriteSame16(provisioning))
    let reportCdb = reportWriteSame16Command()
    XCTAssertEqual(Array(reportCdb[0..<4]), [0xa3, 0x0c, 1, 0x93])
    XCTAssertEqual(reportCdb.be(6, 4), 20)
  }

  func testWriteSameZeroWireEncoding() {
    let cdb = writeSameZeroCommand(lba: 0x0102_0304_0506_0708, blocks: 0x0102_0304)
    XCTAssertEqual(cdb[0], 0x93)
    XCTAssertEqual(cdb[1], 1)
    XCTAssertEqual(cdb.be(2, 8), 0x0102_0304_0506_0708)
    XCTAssertEqual(cdb.be(10, 4), 0x0102_0304)
    XCTAssertEqual(cdb.be(14, 2), 0)
  }

  private func discard(id: UInt64, lba: UInt64, blocks: UInt64) -> RingRecord {
    BlockRequest(
      id: id, epoch: 7, lba: lba, blocks: blocks, queue: 0, op: .discard, qos: .standard,
      payload: BlockPayload())!.record()
  }
  func testDiscardSubmissionUsesPrivateParameterList() throws {
    let (controller, model) = try start(.supported(unmap: 8192, writeSame: 0))
    let before = model.bells
    try controller.submit(discard(id: 41, lba: 0x300, blocks: 128), allows: { _, _, _ in true }) {
      _ in nil
    }
    XCTAssertEqual(model.bells, before + 1)
    let request = model.mem[pages.command] ?? []
    XCTAssertEqual(request[0], 1)
    XCTAssertEqual(request[1], 0x20)  // host-to-device data direction
    XCTAssertEqual(request[2], 0)  // LUN
    XCTAssertEqual(request.be(12, 4), 24)
    XCTAssertEqual(Array(request[16..<32])[0], 0x42)
    XCTAssertEqual(model.mem[pages.list]?[3], 0x13)
    let list = model.mem[pages.command + 2048] ?? []
    XCTAssertEqual(list.count, 24)
    XCTAssertEqual(list.be(8, 8), 0x300)
    XCTAssertEqual(list.be(16, 4), 128)
    let completion = try controller.poll()
    XCTAssertEqual(completion?.id, 41)
    XCTAssertEqual(completion?.status, .ok)
    XCTAssertNil(try controller.poll())
    try controller.stop()
  }
  func testDiscardBeyondReportedLimitNeverRingsDoorbell() throws {
    let (controller, model) = try start(.supported(unmap: 8192, writeSame: 0))
    let before = model.bells
    for blocks in [UInt64(8193), 0x1_0000] {
      XCTAssertThrowsError(
        try controller.submit(discard(id: 9, lba: 0, blocks: blocks), allows: { _, _, _ in true })
          { _ in nil }
      ) { XCTAssertEqual($0 as? UFSError, .configuration) }
    }
    // Out-of-media and unsupported shapes are refused before any hardware touch.
    XCTAssertThrowsError(
      try controller.submit(discard(id: 9, lba: 0x1_0000 - 4, blocks: 8), allows: { _, _, _ in true })
        { _ in nil }
    )
    let (unsupported, unsupportedModel) = try start(.absent)
    let unsupportedBells = unsupportedModel.bells
    XCTAssertThrowsError(
      try unsupported.submit(discard(id: 9, lba: 0, blocks: 1), allows: { _, _, _ in true }) {
        _ in nil
      })
    XCTAssertEqual(unsupportedModel.bells, unsupportedBells)
    XCTAssertEqual(model.bells, before)
    // A within-limit discard still completes on the same controller.
    try controller.submit(discard(id: 9, lba: 0, blocks: 8192), allows: { _, _, _ in true }) {
      _ in nil
    }
    XCTAssertEqual(try controller.poll()?.status, .ok)
    try controller.stop()
  }
  func testReadOnlyUnitRejectsDiscardAtValidation() throws {
    let (controller, model) = try start(.supported(unmap: 8192, writeSame: 0), readOnly: true)
    XCTAssertTrue(controller.limits.readOnly)
    XCTAssertTrue(controller.limits.discard)
    let before = model.bells
    XCTAssertThrowsError(
      try controller.submit(discard(id: 9, lba: 0, blocks: 4), allows: { _, _, _ in true }) {
        _ in nil
      })
    XCTAssertEqual(model.bells, before)
  }
  private func zero(id: UInt64, lba: UInt64, blocks: UInt64) -> RingRecord {
    BlockRequest(
      id: id, epoch: 7, lba: lba, blocks: blocks, queue: 0, op: .zero, qos: .standard,
      payload: BlockPayload())!.record()
  }
  private func flush(id: UInt64) -> RingRecord {
    BlockRequest(
      id: id, epoch: 7, lba: 0, blocks: 0, queue: 0, op: .flush, qos: .standard,
      payload: BlockPayload())!.record()
  }

  func testIndependentSlotsAndFlushBarrier() throws {
    let multi = UFSPages(
      transferList: 0x2000, command: 0x5000, additionalCommandPages: [0x6000])!
    let model = DiscoveryModel(.supported(unmap: 0, writeSame: 4096), pages: multi)
    model.regs[Reg.cap] = (1 << 24) | 1  // 64-bit DMA and two legacy slots
    let controller = try UFSController.start(
      model, pages: multi, lun: 0, epoch: 7, timeoutNs: 50)
    model.deferCompletion = true
    try controller.submit(zero(id: 1, lba: 0, blocks: 1), allows: { _, _, _ in true }) { _ in nil }
    try controller.submit(zero(id: 2, lba: 1, blocks: 1), allows: { _, _, _ in true }) { _ in nil }
    XCTAssertEqual(model.register(Reg.bell), 3)
    XCTAssertThrowsError(
      try controller.submit(flush(id: 3), allows: { _, _, _ in true }) { _ in nil }
    ) { XCTAssertEqual($0 as? UFSError, .busy) }

    model.complete(1)
    XCTAssertEqual(try controller.poll()?.id, 2)
    XCTAssertThrowsError(
      try controller.submit(flush(id: 3), allows: { _, _, _ in true }) { _ in nil }
    ) { XCTAssertEqual($0 as? UFSError, .busy) }
    model.complete(0)
    XCTAssertEqual(try controller.poll()?.id, 1)

    try controller.submit(flush(id: 3), allows: { _, _, _ in true }) { _ in nil }
    XCTAssertThrowsError(
      try controller.submit(zero(id: 4, lba: 2, blocks: 1), allows: { _, _, _ in true }) { _ in nil }
    ) { XCTAssertEqual($0 as? UFSError, .busy) }
    model.complete(0)
    XCTAssertEqual(try controller.poll()?.id, 3)
    try controller.submit(zero(id: 4, lba: 2, blocks: 1), allows: { _, _, _ in true }) { _ in nil }
    model.complete(0)
    XCTAssertEqual(try controller.poll()?.id, 4)
    try controller.stop()
  }

  func testHardwareSlotCountClampsComposition() throws {
    let multi = UFSPages(
      transferList: 0x2000, command: 0x5000, additionalCommandPages: [0x6000])!
    let model = DiscoveryModel(.supported(unmap: 0, writeSame: 4096), pages: multi)
    let controller = try UFSController.start(
      model, pages: multi, lun: 0, epoch: 7, timeoutNs: 50)
    model.deferCompletion = true
    try controller.submit(zero(id: 1, lba: 0, blocks: 1), allows: { _, _, _ in true }) { _ in nil }
    XCTAssertThrowsError(
      try controller.submit(zero(id: 2, lba: 1, blocks: 1), allows: { _, _, _ in true }) { _ in nil }
    ) { XCTAssertEqual($0 as? UFSError, .busy) }
    model.complete(0)
    XCTAssertEqual(try controller.poll()?.id, 1)
    try controller.stop()
  }

  func testLogicalUnitQueueDepthClampsConcurrentSlots() throws {
    let multi = UFSPages(
      transferList: 0x2000, command: 0x5000, additionalCommandPages: [0x6000])!
    let model = DiscoveryModel(
      .supported(unmap: 0, writeSame: 4096), queueDepth: 1, pages: multi)
    model.regs[Reg.cap] = (1 << 24) | 1
    let controller = try UFSController.start(
      model, pages: multi, lun: 0, epoch: 7, timeoutNs: 50)
    model.deferCompletion = true
    try controller.submit(zero(id: 1, lba: 0, blocks: 1), allows: { _, _, _ in true }) { _ in nil }
    XCTAssertThrowsError(
      try controller.submit(zero(id: 2, lba: 1, blocks: 1), allows: { _, _, _ in true }) { _ in nil }
    ) { XCTAssertEqual($0 as? UFSError, .busy) }
    model.complete(0)
    XCTAssertEqual(try controller.poll()?.id, 1)
    try controller.stop()
  }

  func testZeroSubmissionUsesWriteSameNDOBWithoutData() throws {
    let (controller, model) = try start(.supported(unmap: 0, writeSame: 4096))
    let before = model.bells
    try controller.submit(zero(id: 42, lba: 0x300, blocks: 128), allows: { _, _, _ in true }) {
      _ in nil
    }
    XCTAssertEqual(model.bells, before + 1)
    let request = model.mem[pages.command] ?? []
    XCTAssertEqual(request[0], 1)
    XCTAssertEqual(request[1], 0)  // NDOB: no data direction and no transfer bytes
    XCTAssertEqual(request[2], 0)  // LUN
    XCTAssertEqual(request.be(12, 4), 0)
    let cdb = Array(request[16..<32])
    XCTAssertEqual(cdb[0], 0x93)
    XCTAssertEqual(cdb[1], 1)
    XCTAssertEqual(cdb.be(2, 8), 0x300)
    XCTAssertEqual(cdb.be(10, 4), 128)
    XCTAssertEqual(model.mem[pages.list]?[3], 0x11)
    XCTAssertEqual(model.mem[pages.list]?.be(28, 2), 0)  // no PRD entries
    let completion = try controller.poll()
    XCTAssertEqual(completion?.id, 42)
    XCTAssertEqual(completion?.status, .ok)
    XCTAssertNil(try controller.poll())
    try controller.stop()
  }

  func testZeroBeyondReportedLimitNeverRingsDoorbell() throws {
    let (controller, model) = try start(.supported(unmap: 0, writeSame: 4096))
    let before = model.bells
    for blocks in [UInt64(4097), 0x1_0000] {
      XCTAssertThrowsError(
        try controller.submit(zero(id: 9, lba: 0, blocks: blocks), allows: { _, _, _ in true }) {
          _ in nil
        }
      ) { XCTAssertEqual($0 as? UFSError, .configuration) }
    }
    XCTAssertThrowsError(
      try controller.submit(zero(id: 9, lba: 0x1_0000 - 4, blocks: 8), allows: { _, _, _ in true }) {
        _ in nil
      })
    let (unsupported, unsupportedModel) = try start(.absent)
    let unsupportedBells = unsupportedModel.bells
    XCTAssertThrowsError(
      try unsupported.submit(zero(id: 9, lba: 0, blocks: 1), allows: { _, _, _ in true }) {
        _ in nil
      })
    XCTAssertEqual(unsupportedModel.bells, unsupportedBells)
    XCTAssertEqual(model.bells, before)
    try controller.submit(zero(id: 9, lba: 0, blocks: 4096), allows: { _, _, _ in true }) {
      _ in nil
    }
    XCTAssertEqual(try controller.poll()?.status, .ok)
    try controller.stop()
  }

  func testReadOnlyUnitRejectsZeroAtValidation() throws {
    let (controller, model) = try start(.supported(unmap: 0, writeSame: 4096), readOnly: true)
    XCTAssertTrue(controller.limits.readOnly)
    XCTAssertTrue(controller.limits.zero)
    let before = model.bells
    XCTAssertThrowsError(
      try controller.submit(zero(id: 9, lba: 0, blocks: 4), allows: { _, _, _ in true }) {
        _ in nil
      })
    XCTAssertEqual(model.bells, before)
  }

}
