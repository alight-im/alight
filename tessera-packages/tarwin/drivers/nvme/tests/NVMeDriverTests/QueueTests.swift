import TarwinBlockWire
import XCTest

@testable import NVMeDriver

private class Memory: NVMeAccess {
  var barBytes: UInt64 = 0x2000, words = [UInt64: UInt32](), registers = [UInt64: UInt32]()
  var clock: UInt64 = 0
  var events = [String]()
  func nowNs() -> UInt64 { clock }
  func pause() { clock += 500_000_000 }
  func load(_ addr: UInt64) -> UInt32 { words[addr] ?? 0 }
  func store(_ addr: UInt64, _ value: UInt32) { words[addr] = value }
  func register(_ at: UInt64) -> UInt32 { registers[at] ?? 0 }
  func setRegister(_ at: UInt64, _ v: UInt32) {
    registers[at] = v
    events.append("db")
  }
  func release() { events.append("release") }
  func acquire() { events.append("acquire") }
  func cqe(_ i: Int, head: Int, id: Int, phase: Int, status: Int = 0) {
    let at = UInt64(0x2000 + i * 16)
    store(at + 8, 1 << 16 | UInt32(head))
    store(at + 12, UInt32(status << 17 | phase << 16 | id))
  }
}
private final class IdentifyDisk: Memory {
  let oncs: UInt32, nvmStatus: UInt32, readOnly: Bool, wzsl: UInt32, diskBlocks: UInt64
  let blockShift: UInt32, namespaceFeatures: UInt32, nawupf: UInt32, nabspf: UInt32, nabo: UInt32
  let controllerAWUPF: UInt32
  var nvmQueries = 0
  init(
    oncs: UInt32, nvmStatus: UInt32, readOnly: Bool, wzsl: UInt32 = 0,
    diskBlocks: UInt64 = 4096, blockShift: UInt32 = 9, namespaceFeatures: UInt32 = 0,
    nawupf: UInt32 = 0, nabspf: UInt32 = 0, nabo: UInt32 = 0, controllerAWUPF: UInt32 = 0
  ) {
    self.oncs = oncs
    self.nvmStatus = nvmStatus
    self.readOnly = readOnly
    self.wzsl = wzsl
    self.diskBlocks = diskBlocks
    self.blockShift = blockShift
    self.namespaceFeatures = namespaceFeatures
    self.nawupf = nawupf
    self.nabspf = nabspf
    self.nabo = nabo
    self.controllerAWUPF = controllerAWUPF
    super.init()
    registers = [0: 7, 4: 32, 8: 0x10400]
  }
  override func setRegister(_ at: UInt64, _ v: UInt32) {
    super.setRegister(at, v)
    if at == 20 { registers[28] = 1 }
    guard at == 0x1000 else { return }
    let i = UInt64((v + 7) % 8)
    let sq = 0x1000 + i * 64
    let cq = 0x2000 + i * 16
    var status: UInt32 = 0
    if load(sq) & 255 == 6 {
      for j in stride(from: UInt64(0), to: 4096, by: 4) { store(0x5000 + j, 0) }
      switch load(sq + 40) {
      case 1:
        store(0x5200, 0x4466)
        store(0x5204, 1)
        store(0x5208, oncs)
        store(0x5210, controllerAWUPF)
      case 6:
        nvmQueries += 1
        status = nvmStatus
        store(0x5000, 1 << 24 | wzsl << 8)
        store(0x5004, 32)
        store(0x5008, 7)
      case 2: store(0x5000, 3)
      case 0:
        store(0x5000, UInt32(truncatingIfNeeded: diskBlocks))
        store(0x5004, UInt32(diskBlocks >> 32))
        store(0x5008, UInt32(truncatingIfNeeded: diskBlocks))
        store(0x500c, UInt32(diskBlocks >> 32))
        store(0x5018, namespaceFeatures)
        store(0x5024, nawupf)
        store(0x5028, (nabo & 0xffff) << 16)
        store(0x502c, nabspf)
        store(0x5080, blockShift << 16)
        store(0x5060, readOnly ? 1 << 24 : 0)
      default: XCTFail()
      }
    }
    store(cq + 8, v)
    store(cq + 12, (load(sq) >> 16) | (1 << 16) | (status << 17))
  }
}
final class QueueTests: XCTestCase {
  func testDiscardCapabilityLimitsAndNoPublicationOnRefusal() throws {
    for (cap, list, status, ro, limit): (UInt32, Bool, UInt32, Bool, UInt32) in [
      (8, true, 0, false, 0), (4, false, 0, false, 0), (4, true, 0, false, 7),
      (4, true, 0x4002, false, 1), (4, true, 0, true, 7),
    ] {
      let m = IdentifyDisk(oncs: cap, nvmStatus: status, readOnly: ro)
      let pages = NVMePages(
        adminSubmission: 0x1000, adminCompletion: 0x2000, submission: 0x3000,
        completion: 0x4000, identify: 0x5000, prpLists: list ? [0x6000] : [])!
      var driver = try NVMeController.start(m, pages: pages, depth: 8, epoch: 1) { $0.first }
      XCTAssertEqual(m.nvmQueries, 1)
      XCTAssertEqual(driver.maxDiscardBlocks, limit)
      XCTAssertEqual(driver.limits.discard, limit != 0)
      func submit(_ lba: UInt64, _ blocks: UInt64) throws {
        let r = BlockRequest(
          id: 1, epoch: 1, lba: lba, blocks: blocks, queue: 0, op: .discard, qos: .standard,
          payload: .init())!
        try driver.submit(
          r.record(),
          allows: { _, _, _ in
            XCTFail()
            return false
          },
          readVector: { _ in
            XCTFail()
            return nil
          })
      }
      let before = m.events.count
      XCTAssertThrowsError(try submit(0, UInt64(limit) + 1))
      XCTAssertThrowsError(try submit(4096, 1))
      if ro { XCTAssertThrowsError(try submit(2, 1)) }
      XCTAssertEqual(before, m.events.count)
      if limit > 0 && !ro {
        try submit(4096 - UInt64(limit), UInt64(limit))
        XCTAssertEqual(m.load(0x3000), 9)
        XCTAssertEqual(m.load(0x3004), 3)
        XCTAssertEqual(m.load(0x3018), 0x6000)
        XCTAssertEqual(m.load(0x3020), 0)
        XCTAssertEqual(m.load(0x3028), 0)
        XCTAssertEqual(m.load(0x302c), 4)
        XCTAssertEqual(m.load(0x3030), 0)
        XCTAssertEqual(m.load(0x6004), limit)
      }
    }
  }

  func testWriteZeroLimitDiscoveryAndNoPublicationOnRefusal() throws {
    for (oncs, wzsl, diskBlocks, blockShift, expected): (UInt32, UInt32, UInt64, UInt32, UInt32) in [
      (8, 0, 4096, 9, 8), (8, 1, 4096, 9, 16), (8, 3, 4096, 9, 64),
      (8, 13, 70_000, 9, 65_536), (8, 255, 70_000, 9, 65_536),
      (8, 14, 70_000, 12, 16_384), (8, 16, 70_000, 12, 65_536),
      (0, 1, 4096, 9, 16),
    ] {
      let m = IdentifyDisk(
        oncs: oncs, nvmStatus: 0, readOnly: false, wzsl: wzsl, diskBlocks: diskBlocks,
        blockShift: blockShift)
      let pages = NVMePages(
        adminSubmission: 0x1000, adminCompletion: 0x2000, submission: 0x3000,
        completion: 0x4000, identify: 0x5000)!
      var driver = try NVMeController.start(m, pages: pages, depth: 8, epoch: 1) { $0.first }
      XCTAssertEqual(m.nvmQueries, 1)
      XCTAssertEqual(driver.maxZeroBlocks, expected)
      XCTAssertTrue(driver.limits.zero)
      func submit(_ blocks: UInt64) throws {
        let r = BlockRequest(
          id: 1, epoch: 1, lba: 0, blocks: blocks, queue: 0, op: .zero, qos: .standard,
          payload: .init())!
        try driver.submit(
          r.record(),
          allows: { _, _, _ in
            XCTFail()
            return false
          },
          readVector: { _ in
            XCTFail()
            return nil
          })
      }
      let accepted = min(UInt64(expected), diskBlocks)
      if accepted < diskBlocks {
        let before = m.events.count
        XCTAssertThrowsError(try submit(accepted + 1))
        XCTAssertEqual(before, m.events.count)
      }
      try submit(accepted)
      XCTAssertEqual(m.load(0x3000), 8)
      XCTAssertEqual(m.load(0x3018), 0)
      XCTAssertEqual(m.load(0x3020), 0)
      XCTAssertEqual(m.load(0x3028), 0)
      XCTAssertEqual(m.load(0x302c), 0)
      XCTAssertEqual(m.load(0x3030), UInt32(accepted - 1))
    }
  }

  func testAtomicWriteUnitDiscoveryAndSubmission() throws {
    for (features, nawupf, controllerAWUPF, nabspf, nabo, diskBlocks, expected): (
      UInt32, UInt32, UInt32, UInt32, UInt32, UInt64, UInt32
    ) in [
      (0, 7, 0, 0, 0, 4096, 1),
      (0, 0, 7, 0, 0, 4096, 8),
      (2, 0, 7, 0, 0, 4096, 8),
      (2, 7, 1, 0, 0, 4096, 8),
      (2, 7, 0, 15, 0, 4096, 8),
      (2, 7, 0, 11, 0, 4096, 6),
      (2, 7, 0, 3, 0, 4096, 1),
      (2, 7, 0, 15, 1, 4096, 1),
      (2, 7, 3, 15, 1, 4096, 4),
      (2, 7, 0, 0, 0, 4, 4),
      (2, 3, 7, 0, 0, 4096, 8),
    ] {
      let m = IdentifyDisk(
        oncs: 0, nvmStatus: 0, readOnly: false, diskBlocks: diskBlocks,
        namespaceFeatures: features, nawupf: nawupf, nabspf: nabspf, nabo: nabo,
        controllerAWUPF: controllerAWUPF)
      let pages = NVMePages(
        adminSubmission: 0x1000, adminCompletion: 0x2000, submission: 0x3000,
        completion: 0x4000, identify: 0x5000)!
      var driver = try NVMeController.start(m, pages: pages, depth: 8, epoch: 1) { $0.first }
      XCTAssertEqual(driver.limits.atomicUnit, expected)
      let unit = UInt64(expected)
      var vectorRead = false
      func atomic(_ lba: UInt64, _ blocks: UInt64) throws {
        let r = BlockRequest(
          id: 1, epoch: 1, lba: lba, blocks: blocks, queue: 0, op: .atomic, qos: .standard,
          payload: .init(list: 0x20000, vectors: 1))!
        try driver.submit(
          r.record(),
          allows: { _, _, _ in true },
          readVector: { _ in
            vectorRead = true
            return BlockDmaVector(address: 0x30000, bytes: UInt32(blocks * 512))
          })
      }
      let wrongSize = unit == 1 ? UInt64(2) : unit - 1
      let before = m.events.count
      XCTAssertThrowsError(try atomic(0, wrongSize))
      if unit > 1 { XCTAssertThrowsError(try atomic(1, unit)) }
      XCTAssertFalse(vectorRead)
      XCTAssertEqual(m.events.count, before)

      try atomic(0, unit)
      XCTAssertTrue(vectorRead)
      XCTAssertEqual(m.load(0x3000), 1)
      XCTAssertEqual(m.load(0x3004), 3)
      XCTAssertEqual(m.load(0x3018), 0x30000)
      XCTAssertEqual(m.load(0x3028), 0)
      XCTAssertEqual(m.load(0x302c), 0)
      XCTAssertEqual(m.load(0x3030), UInt32(unit - 1))
    }
  }

  func testDiscardDescriptorCannotBeReusedByAnotherPendingCommand() throws {
    let m = Memory()
    let page: UInt64 = 0x1_0000_9000
    var q = Queue(id: 1, depth: 4, sq: 0x1000, cq: 0x2000, stride: 4, lists: [page])
    var discard = Command(9)
    discard.d11 = 4
    let range = PrivatePayload.deallocate(lba: 0x1_2345_6780, blocks: 8)
    try q.submit(discard, 1, m, payload: range)
    XCTAssertEqual((0..<4).map { m.load(page + UInt64($0 * 4)) }, [0, 8, 0x2345_6780, 1])
    XCTAssertEqual(m.load(0x101c), 1)
    try q.submit(Command(0), 2, m)
    m.cqe(0, head: 2, id: 1, phase: 1)
    XCTAssertEqual(try q.poll(m)?.token, 2)
    var write = Command(1)
    write.prp1 = 0x4000
    let list = PrivatePayload.prpList([0x5000, 0x6000])
    XCTAssertThrowsError(try q.submit(write, 3, m, payload: list)) {
      XCTAssertEqual($0 as? NVMeError, .busy)
    }
    XCTAssertEqual(m.load(page + 4), 8)
    m.cqe(1, head: 2, id: 0, phase: 1)
    XCTAssertEqual(try q.poll(m)?.token, 1)
    try q.submit(write, 3, m, payload: list)
    XCTAssertEqual(m.load(page), 0x5000)
    XCTAssertThrowsError(try q.submit(discard, 4, m, payload: range)) {
      XCTAssertEqual($0 as? NVMeError, .busy)
    }
    XCTAssertEqual(m.load(page), 0x5000)
  }
  func testCommandTimeoutIsTerminalWithoutTouchingController() throws {
    let m = Memory()
    var q = Queue(
      id: 1, depth: 4, sq: 0x1000, cq: 0x2000, stride: 4, commandTimeoutNs: 10)
    try q.submit(Command(0), 1, m)
    m.clock = 10
    let events = m.events
    XCTAssertThrowsError(try q.poll(m)) { XCTAssertEqual($0 as? NVMeError, .timeout) }
    XCTAssertEqual(m.events, events)
    XCTAssertThrowsError(try q.submit(Command(0), 2, m)) {
      XCTAssertEqual($0 as? NVMeError, .timeout)
    }
    XCTAssertThrowsError(try q.poll(m)) { XCTAssertEqual($0 as? NVMeError, .timeout) }
    XCTAssertEqual(m.events, events)
  }

  func testVisibleCompletionWinsTimeoutRace() throws {
    let m = Memory()
    var q = Queue(
      id: 1, depth: 4, sq: 0x1000, cq: 0x2000, stride: 4, commandTimeoutNs: 10)
    try q.submit(Command(0), 7, m)
    m.cqe(0, head: 1, id: 0, phase: 1)
    m.clock = 10
    XCTAssertEqual(try q.poll(m)?.token, 7)
    XCTAssertFalse(q.timedOut)
  }

  func testAdmissionReapsCompletionBeforeJudgingTimeout() throws {
    let m = Memory()
    var q = Queue(
      id: 1, depth: 4, sq: 0x1000, cq: 0x2000, stride: 4, commandTimeoutNs: 10)
    try q.submit(Command(0), 1, m)
    try q.submit(Command(0), 2, m)
    m.cqe(0, head: 2, id: 1, phase: 1)
    m.clock = 10
    XCTAssertThrowsError(try q.submit(Command(0), 3, m)) {
      XCTAssertEqual($0 as? NVMeError, .timeout)
    }
    XCTAssertEqual(try q.poll(m)?.token, 2)
    let events = m.events
    XCTAssertThrowsError(try q.poll(m)) { XCTAssertEqual($0 as? NVMeError, .timeout) }
    XCTAssertEqual(m.events, events)
  }

  func testUnrelatedCompletionDoesNotStarveTimeoutDetection() throws {
    let m = Memory()
    var q = Queue(
      id: 1, depth: 4, sq: 0x1000, cq: 0x2000, stride: 4, commandTimeoutNs: 10)
    try q.submit(Command(0), 1, m)
    try q.submit(Command(0), 2, m)
    m.cqe(0, head: 2, id: 1, phase: 1)
    m.clock = 10
    XCTAssertThrowsError(try q.poll(m)) { XCTAssertEqual($0 as? NVMeError, .timeout) }
    XCTAssertEqual(try q.poll(m)?.token, 2)
  }

  func testValidatedCompletionBeforeProtocolFaultDrainsWithoutDeviceAccess() throws {
    let m = Memory()
    var q = Queue(id: 1, depth: 4, sq: 0x1000, cq: 0x2000, stride: 4)
    try q.submit(Command(0), 1, m)
    try q.submit(Command(0), 2, m)
    m.cqe(0, head: 2, id: 1, phase: 1)
    m.cqe(1, head: 2, id: 3, phase: 1)
    XCTAssertThrowsError(try q.submit(Command(0), 3, m)) {
      XCTAssertEqual($0 as? NVMeError, .protocolFault)
    }
    XCTAssertEqual(try q.poll(m)?.token, 2)
    let events = m.events
    XCTAssertThrowsError(try q.poll(m)) { XCTAssertEqual($0 as? NVMeError, .protocolFault) }
    XCTAssertEqual(m.events, events)
  }

  func testControllerCommandTimeoutStopsAdmission() throws {
    let m = IdentifyDisk(oncs: 0, nvmStatus: 0, readOnly: false)
    let pages = NVMePages(
      adminSubmission: 0x1000, adminCompletion: 0x2000, submission: 0x3000,
      completion: 0x4000, identify: 0x5000)!
    var driver = try NVMeController.start(
      m, pages: pages, depth: 8, epoch: 1, commandTimeoutNs: 10) { $0.first }
    let first = BlockRequest(
      id: 1, epoch: 1, lba: 0, blocks: 0, queue: 0, op: .flush, qos: .standard,
      payload: .init())!.record()
    try driver.submit(first, allows: { _, _, _ in false }, readVector: { _ in nil })
    m.clock = 10
    let events = m.events
    XCTAssertThrowsError(try driver.poll()) { XCTAssertEqual($0 as? NVMeError, .timeout) }
    let second = BlockRequest(
      id: 2, epoch: 1, lba: 0, blocks: 0, queue: 0, op: .flush, qos: .standard,
      payload: .init())!.record()
    XCTAssertThrowsError(try driver.submit(
      second, allows: { _, _, _ in false }, readVector: { _ in nil })) {
      XCTAssertEqual($0 as? NVMeError, .timeout)
    }
    XCTAssertEqual(m.events, events)
  }

  func testPhaseWrapOutOfOrderAndCredit() throws {
    let m = Memory()
    var q = Queue(id: 1, depth: 3, sq: 0x1000, cq: 0x2000, stride: 4)
    XCTAssertNil(try q.poll(m))
    try q.submit(Command(1), 3, m)
    XCTAssertThrowsError(try q.submit(Command(1), 3, m))
    try q.submit(Command(2), 4, m)
    XCTAssertThrowsError(try q.submit(Command(2), 5, m))
    XCTAssertEqual(m.events, ["release", "db", "release", "db"])
    m.cqe(0, head: 2, id: 1, phase: 1)
    XCTAssertEqual(try q.poll(m)?.token, 4)
    XCTAssertEqual(m.events.suffix(3), ["acquire", "release", "db"])
    try q.submit(Command(0), 5, m)
    XCTAssertEqual(m.registers[0x1008], 0)
    m.cqe(1, head: 0, id: 0, phase: 1, status: 2)
    let fail = try q.poll(m)
    XCTAssertEqual(fail?.token, 3)
    XCTAssertEqual(fail?.status, 2)
    m.cqe(2, head: 0, id: 2, phase: 1)
    XCTAssertEqual(try q.poll(m)?.token, 5)
    XCTAssertTrue(q.idle)
    XCTAssertNil(try q.poll(m))
    try q.submit(Command(1), 6, m)
    m.cqe(0, head: 1, id: 3, phase: 0)
    XCTAssertEqual(try q.poll(m)?.token, 6)
  }
  func testMalformedCompletionFreezesWithoutReturningPins() throws {
    for (head, cid) in [(0, 0), (2, 0), (1, 1)] {
      let m = Memory()
      var q = Queue(id: 1, depth: 3, sq: 0x1000, cq: 0x2000, stride: 4)
      try q.submit(Command(2), 9, m)
      m.cqe(0, head: head, id: cid, phase: 1)
      XCTAssertThrowsError(try q.poll(m))
      XCTAssertTrue(q.poisoned)
      XCTAssertFalse(q.idle)
      XCTAssertThrowsError(try q.submit(Command(1), 11, m))
      XCTAssertNil(m.registers[0x100c])
    }
  }
  func testDirectPageCoverage() {
    func p(_ a: UInt64, _ n: UInt32, _ b: UInt64 = 0, _ m: UInt32 = 0) -> (UInt64, UInt64)? {
      var s = [BlockDmaVector(address: a, bytes: n)]
      if b != 0 { s.append(BlockDmaVector(address: b, bytes: m)) }
      return pagePointers(s, maxPages: 2).map { ($0[0], $0.count == 2 ? $0[1] : 0) }
    }
    XCTAssertEqual(p(0x1ffc, 4)?.1, 0)
    XCTAssertEqual(p(0x1ffc, 8)?.1, 0x2000)
    XCTAssertEqual(p(0x1ffc, 4, 0xc000, 4096)?.1, 0xc000)
    XCTAssertNil(p(0x1001, 4))
    XCTAssertNil(p(0x1000, 8193))
    XCTAssertNil(p(.max - 3, 8))
    XCTAssertNil(p(0x1ffc, 4, 0x1000, 4))
    XCTAssertNil(p(0x1ff8, 4, 0x3000, 4))
    XCTAssertNil(p(0x1000, 4096, 0x3004, 512))
  }
  func testFreshControllerAndTimeoutRetainPages() {
    let m = Memory()
    let pages = NVMePages(
      adminSubmission: 0x1000, adminCompletion: 0x2000, submission: 0x3000, completion: 0x4000,
      identify: 0x5000)!
    XCTAssertNil(
      NVMePages(
        adminSubmission: 0x1000, adminCompletion: 0x1000, submission: 0x3000, completion: 0x4000,
        identify: 0x5000))
    XCTAssertFalse(pages.disjoint(0xffc, 8))
    XCTAssertFalse(pages.disjoint(0x5fff, 1))
    XCTAssertTrue(pages.disjoint(0x6000, 4096))
    m.registers = [0: 63, 4: 32, 8: 0x10400, 20: 1]
    func start() -> NVMeError? {
      do {
        _ = try NVMeController.start(m, pages: pages, depth: 8, epoch: 1) { $0.first }
        return nil
      } catch { return error as? NVMeError }
    }
    XCTAssertEqual(start(), .configuration)
    XCTAssertTrue(m.events.isEmpty)
    m.registers[20] = 0
    XCTAssertEqual(start(), .timeout)
    XCTAssertEqual(m.registers[40], 0x1000)
    XCTAssertEqual(m.registers[20], 0x46_0001)
  }

  func testSingleListCoverageAndIdentifyLimits() {
    func plan(_ spans: [(UInt64, UInt32)]) -> [UInt64]? {
      pagePointers(spans.map { BlockDmaVector(address: $0.0, bytes: $0.1) }, maxPages: 513)
    }
    XCTAssertEqual(
      plan([(0x1ffc, 4), (0xb000, 3), (0xb003, 8189), (0xa000, 1)]),
      [0x1ffc, 0xb000, 0xc000, 0xa000])
    XCTAssertEqual(plan([(0x1ffc, 2 << 20)])?.count, 513)
    XCTAssertNil(plan([(0x1ffc, (2 << 20) + 5)]))
    XCTAssertNil(plan([(0x1ffc, 4), (0xb000, 8192), (0xc000, 8)]))
    XCTAssertNil(plan([(0x1ffc, 4), (0xb000, 3), (0xb004, 8188)]))
    XCTAssertEqual(transferLimit(mdts: 0, listPages: 1, blockShift: 9), 2 << 20)
    XCTAssertEqual(transferLimit(mdts: 1, listPages: 1, blockShift: 9), 8192)
    XCTAssertEqual(transferLimit(mdts: 3, listPages: 1, blockShift: 9), 32768)
    XCTAssertEqual(transferLimit(mdts: 255, listPages: 1, blockShift: 9), 2 << 20)
    XCTAssertEqual(transferLimit(mdts: 8, listPages: 0, blockShift: 9), 8192)
    XCTAssertEqual(transferLimit(mdts: 0, listPages: 2, blockShift: 9), 4 << 20)
    XCTAssertEqual(transferLimit(mdts: 0, listPages: 4, blockShift: 9), 4 << 20)
    XCTAssertEqual(transferLimit(mdts: 0, listPages: 5, blockShift: 9), 8 << 20)
    XCTAssertEqual(transferLimit(mdts: 0, listPages: 63, blockShift: 9), 32 << 20)
    XCTAssertEqual(transferLimit(mdts: 0, listPages: 63, blockShift: 12), 64 << 20)
    XCTAssertNil(
      NVMePages(
        adminSubmission: 4096, adminCompletion: 8192,
        submission: 12288, completion: 16384, identify: 20480, prpLists: [20480]))
    let pages = NVMePages(
      adminSubmission: 4096, adminCompletion: 8192,
      submission: 12288, completion: 16384, identify: 20480, prpLists: [24576])!
    XCTAssertFalse(pages.disjoint(24575, 2))
  }

  func testChainedPRPListPagesAreLinkedOwnedAndReleasedTogether() throws {
    XCTAssertEqual(prpListEntryCapacity(listPages: 1), 512)
    XCTAssertEqual(prpListEntryCapacity(listPages: 2), 1023)
    XCTAssertEqual(prpListEntryCapacity(listPages: 3), 1534)
    XCTAssertEqual(prpDataPageCapacity(listPages: 2), 1024)
    XCTAssertEqual(prpListPagesNeeded(entries: 512), 1)
    XCTAssertEqual(prpListPagesNeeded(entries: 513), 2)
    XCTAssertEqual(prpListPagesNeeded(entries: 1023), 2)
    XCTAssertEqual(prpListPagesNeeded(entries: 1024), 3)

    let m = Memory()
    var q = Queue(
      id: 1, depth: 4, sq: 0x1000, cq: 0x2000, stride: 4,
      lists: [0x9000, 0xa000, 0xb000])
    var cmd = Command(1)
    cmd.prp1 = 0xab00
    let entries = (0..<1023).map { UInt64(0x1_0000_0000) + UInt64($0) * 0x1000 }
    try q.submit(cmd, 1, m, payload: .prpList(entries[...]))
    XCTAssertEqual(m.load(0x1020), 0x9000)
    XCTAssertEqual(m.load(0x9000 + 511 * 8), 0xa000)
    XCTAssertEqual(m.load(0x9000 + 511 * 8 + 4), 0)
    XCTAssertEqual(m.load(0xa000), UInt32(truncatingIfNeeded: entries[511]))
    XCTAssertEqual(m.load(0xa004), UInt32(entries[511] >> 32))
    XCTAssertEqual(m.load(0xa008), UInt32(truncatingIfNeeded: entries[512]))
    XCTAssertEqual(m.load(0xa000 + 511 * 8), UInt32(truncatingIfNeeded: entries[1022]))
    XCTAssertEqual(m.load(0xb000), 0)

    // Two list pages are owned by the live command. The one page left in
    // the pool cannot carry another command of this size, and the attempt
    // must not overwrite either owned page or publish another command.
    let doorbells = m.registers[0x1008]
    XCTAssertThrowsError(try q.submit(cmd, 2, m, payload: .prpList(entries[...]))) {
      XCTAssertEqual($0 as? NVMeError, .busy)
    }
    XCTAssertEqual(m.registers[0x1008], doorbells)
    XCTAssertEqual(m.load(0x9000 + 511 * 8), 0xa000)
    XCTAssertEqual(m.load(0xa000), UInt32(truncatingIfNeeded: entries[511]))

    m.cqe(0, head: 1, id: 0, phase: 1)
    XCTAssertEqual(try q.poll(m)?.token, 1)
    let longer = entries + [UInt64(0x1_0000_0000) + UInt64(1023) * 0x1000]
    try q.submit(cmd, 2, m, payload: .prpList(longer[...]))
    XCTAssertEqual(m.load(0x1020 + 64), 0x9000)
    XCTAssertEqual(m.load(0x9000 + 511 * 8), 0xa000)
    XCTAssertEqual(m.load(0xa000 + 511 * 8), 0xb000)
    XCTAssertEqual(m.load(0xb000), UInt32(truncatingIfNeeded: longer[1022]))
    XCTAssertEqual(m.load(0xb008), UInt32(truncatingIfNeeded: longer[1023]))
  }

  func testOnlyMatchingCompletionReleasesPrivateList() throws {
    let m = Memory()
    var q = Queue(id: 1, depth: 4, sq: 0x1000, cq: 0x2000, stride: 4, lists: [0x9000])
    var cmd = Command(1)
    cmd.prp1 = 0xab00
    try q.submit(cmd, 1, m, payload: .prpList([0x1_0000_b000, 0xc000]))
    XCTAssertEqual(m.load(0x1020), 0x9000)
    XCTAssertEqual(m.load(0x9000), 0xb000)
    XCTAssertEqual(m.load(0x9004), 1)
    try q.submit(Command(0), 2, m)
    m.cqe(0, head: 2, id: 1, phase: 1)
    XCTAssertEqual(try q.poll(m)?.token, 2)
    XCTAssertThrowsError(try q.submit(cmd, 3, m, payload: .prpList([0xd000, 0xe000]))) {
      XCTAssertEqual($0 as? NVMeError, .busy)
    }
    XCTAssertEqual(m.load(0x9000), 0xb000)
    m.cqe(1, head: 2, id: 0, phase: 1)
    XCTAssertEqual(try q.poll(m)?.token, 1)
    try q.submit(cmd, 3, m, payload: .prpList([0xd000, 0xe000]))
    XCTAssertEqual(m.load(0x9000), 0xd000)
    XCTAssertEqual(m.load(0x9008), 0xe000)
  }
}
