import TarwinBlockWire
import TarwinIPC
import XCTest

@testable import UFSDriver

/// A register-accurate polled UFSHCI power fixture. UIC commands complete
/// synchronously unless a test defers their final power effect; UTP behavior
/// is only needed here to prove whether block submission rings a doorbell.
private class PowerModel: UFSAccess {
  enum PowerEffect {
    case complete, commandOnly, refuse(UInt8), terminal(UInt8)
  }

  var barBytes: UInt64 = 0xa0
  var clock: UInt64 = 1
  var regs: [UInt32: UInt32] = [
    Reg.cap: (1 << 24) | (1 << 23),
    Reg.host: 0xb,
    Reg.run: 1,
    Reg.version: 0x410,
  ]
  var mem = [UInt64: [UInt8]]()
  var events = [String]()
  var commands = [(opcode: UInt32, argument1: UInt32, argument3: UInt32)]()
  var localMib = [UInt32: UInt32]()
  var peerMib = [UInt32: UInt32]()
  var powerEffect = PowerEffect.complete
  var hibern8 = false
  var bells = 0

  func register(_ at: UInt32) -> UInt32 { regs[at] ?? 0 }

  func setHostPowerStatus(_ status: UInt32) {
    regs[Reg.host] = (register(Reg.host) & ~(7 << 8)) | (status << 8)
  }

  private func completePowerCommand(_ opcode: UInt32) {
    switch powerEffect {
    case .complete:
      regs[Reg.uicArgument2] = 0
      regs[Reg.status] = register(Reg.status) | InterruptStatus.uicCommandComplete
      if opcode == UICCommand.hibernateEnter {
        hibern8 = true
        regs[Reg.status] = register(Reg.status) | InterruptStatus.hibernateEnter
      } else if opcode == UICCommand.hibernateExit {
        hibern8 = false
        regs[Reg.status] = register(Reg.status) | InterruptStatus.hibernateExit
      } else {
        regs[Reg.status] = register(Reg.status) | InterruptStatus.powerMode
      }
      setHostPowerStatus(1)
    case .commandOnly:
      regs[Reg.uicArgument2] = 0
      regs[Reg.status] = register(Reg.status) | InterruptStatus.uicCommandComplete
    case .refuse(let result):
      regs[Reg.uicArgument2] = result
      regs[Reg.status] = register(Reg.status) | InterruptStatus.uicCommandComplete
    case .terminal(let status):
      regs[Reg.uicArgument2] = 0
      regs[Reg.status] = register(Reg.status) | InterruptStatus.uicCommandComplete
      if opcode == UICCommand.hibernateEnter {
        regs[Reg.status] = register(Reg.status) | InterruptStatus.hibernateEnter
      } else if opcode == UICCommand.hibernateExit {
        regs[Reg.status] = register(Reg.status) | InterruptStatus.hibernateExit
      } else {
        regs[Reg.status] = register(Reg.status) | InterruptStatus.powerMode
      }
      setHostPowerStatus(status)
    }
  }

  func setRegister(_ at: UInt32, _ value: UInt32) {
    if at == Reg.status || at == Reg.completed {
      regs[at] = register(at) & ~value
      return
    }
    if at == Reg.bell {
      bells += 1
      regs[at] = register(at) | value
      return
    }
    regs[at] = value
    guard at == Reg.uic else { return }
    let command = (
      opcode: value, argument1: register(Reg.uicArgument1),
      argument3: register(Reg.uicArgument3)
    )
    commands.append(command)
    events.append("uic")
    switch value {
    case UICCommand.dmeGet:
      regs[Reg.uicArgument2] = 0
      regs[Reg.uicArgument3] = localMib[command.argument1] ?? 0
      regs[Reg.status] = register(Reg.status) | InterruptStatus.uicCommandComplete
    case UICCommand.dmePeerGet:
      regs[Reg.uicArgument2] = 0
      regs[Reg.uicArgument3] = peerMib[command.argument1] ?? 0
      regs[Reg.status] = register(Reg.status) | InterruptStatus.uicCommandComplete
    case UICCommand.dmeSet:
      if command.argument1 == (UFSMibAttribute.paPowerMode << 16) {
        completePowerCommand(value)
      } else {
        localMib[command.argument1] = command.argument3
        regs[Reg.uicArgument2] = 0
        regs[Reg.status] = register(Reg.status) | InterruptStatus.uicCommandComplete
      }
    case UICCommand.hibernateEnter, UICCommand.hibernateExit:
      completePowerCommand(value)
    default:
      regs[Reg.uicArgument2] = 1
      regs[Reg.status] = register(Reg.status) | InterruptStatus.uicCommandComplete
    }
  }

  func copyToDMA(_ a: UInt64, _ bytes: [UInt8]) -> Bool {
    mem[a] = bytes
    return true
  }
  func copyFromDMA(_ a: UInt64, count: Int) -> [UInt8]? { mem[a] }
  func acquire() {}
  func release() { events.append("release") }
  func nowNs() -> UInt64 { clock }
  func pause() { clock += 1 }
}

final class UFSPowerPrimitiveTests: XCTestCase {
  private let pages = UFSPages(transferList: 0x2000, command: 0x5000)!

  func testHibern8RoundTripSuspendsUTPUntilFinalExit() throws {
    let model = PowerModel()
    let transfer = Transfer(model, pages, 10)

    try transfer.enterHibern8()
    XCTAssertTrue(transfer.linkHibern8)
    XCTAssertEqual(model.commands.map { $0.opcode }, [UICCommand.hibernateEnter])
    XCTAssertEqual(model.register(Reg.host) >> 8 & 7, 1)

    let request = scsiRequest(lun: 0, cdb: .init(repeating: 0, count: 16))
    let bells = model.bells
    XCTAssertThrowsError(try transfer.submit(request, expect: 0x21)) {
      XCTAssertEqual($0 as? UFSError, .suspended)
    }
    XCTAssertEqual(model.bells, bells)

    try transfer.exitHibern8()
    XCTAssertFalse(transfer.linkHibern8)
    XCTAssertEqual(model.commands.map { $0.opcode }, [
      UICCommand.hibernateEnter, UICCommand.hibernateExit,
    ])
    XCTAssertNoThrow(try transfer.submit(request, expect: 0x21))
    XCTAssertEqual(model.bells, bells + 1)
  }

  func testPowerCommandCompletionWithoutFinalEffectIsNotSuccess() {
    let model = PowerModel()
    model.powerEffect = .commandOnly
    let transfer = Transfer(model, pages, 4)
    XCTAssertThrowsError(try transfer.enterHibern8()) {
      XCTAssertEqual($0 as? UFSError, .timeout)
    }
    XCTAssertTrue(transfer.stopped)
    XCTAssertFalse(transfer.linkHibern8)
  }

  func testArchitecturalPowerRefusalLeavesPreviousLinkUsable() throws {
    let model = PowerModel()
    model.powerEffect = .refuse(9)
    let transfer = Transfer(model, pages, 4)
    XCTAssertThrowsError(try transfer.enterHibern8()) {
      XCTAssertEqual($0 as? UFSError, .command)
    }
    XCTAssertFalse(transfer.stopped)
    XCTAssertFalse(transfer.linkHibern8)

    model.powerEffect = .complete
    let argument = try mibArgument(UFSMibAttribute.connectedRxDataLanes)
    model.localMib[argument] = 2
    XCTAssertEqual(try transfer.dmeGet(UFSMibAttribute.connectedRxDataLanes), 2)
  }

  func testTerminalPowerStatusClosesTransportAfterObservedEffect() {
    let model = PowerModel()
    model.powerEffect = .terminal(5)
    let transfer = Transfer(model, pages, 4)
    XCTAssertThrowsError(try transfer.enterHibern8()) {
      XCTAssertEqual($0 as? UFSError, .device)
    }
    XCTAssertTrue(transfer.stopped)
    XCTAssertFalse(transfer.linkHibern8)
  }

  func testLinkPowerModeUsesCompleteAttributeSequenceBeforeFinalMode() throws {
    let model = PowerModel()
    let transfer = Transfer(model, pages, 10)
    let mode = UFSLinkPowerMode(
      receiveGear: 4, transmitGear: 3, receiveLanes: 2, transmitLanes: 2,
      receivePower: .fast, transmitPower: .fastAuto, highSpeedSeries: .b)!
    try transfer.changeLinkPowerMode(mode)

    XCTAssertEqual(model.commands.count, 17)
    let written = model.commands.dropLast().map { ($0.argument1 >> 16, $0.argument3) }
    XCTAssertEqual(Array(written.prefix(7).map { $0.0 }), [
      UFSMibAttribute.rxGear, UFSMibAttribute.activeRxDataLanes,
      UFSMibAttribute.rxTermination, UFSMibAttribute.txGear,
      UFSMibAttribute.activeTxDataLanes, UFSMibAttribute.txTermination,
      UFSMibAttribute.hsSeries,
    ])
    XCTAssertEqual(Array(written.prefix(7).map { $0.1 }), [4, 2, 1, 3, 2, 1, 2])
    XCTAssertEqual(Set(written.dropFirst(7).map { $0.0 }), [
      UFSMibAttribute.powerModeUserData0, UFSMibAttribute.powerModeUserData1,
      UFSMibAttribute.powerModeUserData2, UFSMibAttribute.powerModeUserData3,
      UFSMibAttribute.powerModeUserData4, UFSMibAttribute.powerModeUserData5,
      UFSMibAttribute.localFC0ProtectionTimeout, UFSMibAttribute.localTC0ReplayTimeout,
      UFSMibAttribute.localAFC0RequestTimeout,
    ])
    let final = model.commands.last
    XCTAssertEqual(final?.opcode, UICCommand.dmeSet)
    XCTAssertEqual(final?.argument1, UFSMibAttribute.paPowerMode << 16)
    XCTAssertEqual(final?.argument3, 0x14)
    XCTAssertEqual(model.register(Reg.host) >> 8 & 7, 1)
  }

  func testPowerModeConstructionRejectsPartialOrMeaninglessShapes() {
    XCTAssertNotNil(
      UFSLinkPowerMode(
        receiveGear: 7, transmitGear: 7, receiveLanes: 1, transmitLanes: 1,
        receivePower: .slow, transmitPower: .slowAuto, highSpeedSeries: nil))
    XCTAssertNil(
      UFSLinkPowerMode(
        receiveGear: 7, transmitGear: 1, receiveLanes: 1, transmitLanes: 1,
        receivePower: .fast, transmitPower: .fast, highSpeedSeries: .a))
    XCTAssertNil(
      UFSLinkPowerMode(
        receiveGear: 1, transmitGear: 1, receiveLanes: 1, transmitLanes: 1,
        receivePower: .slow, transmitPower: .slow, highSpeedSeries: .a))
    XCTAssertNil(
      UFSLinkPowerMode(
        receiveGear: 1, transmitGear: 1, receiveLanes: 3, transmitLanes: 1,
        receivePower: .fast, transmitPower: .fast, highSpeedSeries: .a))
  }

  func testMaximumModeProbeFollowsEndpointReceiveDirectionOwnership() throws {
    let model = PowerModel()
    let transfer = Transfer(model, pages, 10)
    func mib(_ attribute: UInt32) -> UInt32 { attribute << 16 }
    model.localMib[mib(UFSMibAttribute.connectedRxDataLanes)] = 2
    model.localMib[mib(UFSMibAttribute.connectedTxDataLanes)] = 2
    model.localMib[mib(UFSMibAttribute.maxRxHsGear)] = 4
    model.peerMib[mib(UFSMibAttribute.maxRxHsGear)] = 3

    let mode = try transfer.probeMaximumLinkPowerMode()
    XCTAssertEqual(mode.receiveGear, 4)
    XCTAssertEqual(mode.transmitGear, 3)
    XCTAssertEqual(mode.receiveLanes, 2)
    XCTAssertEqual(mode.transmitLanes, 2)
    XCTAssertEqual(mode.receivePower, .fast)
    XCTAssertEqual(mode.transmitPower, .fast)
    XCTAssertEqual(mode.highSpeedSeries, .b)
    XCTAssertEqual(model.commands.map { $0.opcode }, [
      UICCommand.dmeGet, UICCommand.dmeGet, UICCommand.dmeGet, UICCommand.dmePeerGet,
    ])
  }

  func testMaximumModeProbeFallsBackToPWMPerDirection() throws {
    let model = PowerModel()
    let transfer = Transfer(model, pages, 10)
    func mib(_ attribute: UInt32) -> UInt32 { attribute << 16 }
    model.localMib[mib(UFSMibAttribute.connectedRxDataLanes)] = 1
    model.localMib[mib(UFSMibAttribute.connectedTxDataLanes)] = 1
    model.localMib[mib(UFSMibAttribute.maxRxPwmGear)] = 7
    model.peerMib[mib(UFSMibAttribute.maxRxHsGear)] = 2

    let mode = try transfer.probeMaximumLinkPowerMode()
    XCTAssertEqual(mode.receivePower, .slow)
    XCTAssertEqual(mode.receiveGear, 7)
    XCTAssertEqual(mode.transmitPower, .fast)
    XCTAssertEqual(mode.transmitGear, 2)
    XCTAssertEqual(mode.highSpeedSeries, .b)
  }

  func testAsymmetricOrMissingLaneEvidenceIsMalformed() {
    let model = PowerModel()
    let transfer = Transfer(model, pages, 10)
    func mib(_ attribute: UInt32) -> UInt32 { attribute << 16 }
    model.localMib[mib(UFSMibAttribute.connectedRxDataLanes)] = 2
    model.localMib[mib(UFSMibAttribute.connectedTxDataLanes)] = 1
    XCTAssertThrowsError(try transfer.probeMaximumLinkPowerMode()) {
      XCTAssertEqual($0 as? UFSError, .malformed)
    }
  }

  func testAutoHibern8ProgrammingIsExactAndCapabilityGated() throws {
    let model = PowerModel()
    let transfer = Transfer(model, pages, 10)
    let setting = UFSAutoHibern8(microseconds: 150_000)!
    XCTAssertEqual(setting.timer, 150)
    XCTAssertEqual(setting.scale, 3)
    try transfer.configureAutoHibern8(setting)
    XCTAssertEqual(model.register(Reg.autoHibernate), 150 | 3 << 10)

    try transfer.configureAutoHibern8(.disabled)
    XCTAssertEqual(model.register(Reg.autoHibernate), 0)
    model.regs[Reg.cap] = 1 << 24
    XCTAssertThrowsError(try transfer.configureAutoHibern8(setting)) {
      XCTAssertEqual($0 as? UFSError, .configuration)
    }
    XCTAssertEqual(model.register(Reg.autoHibernate), 0)
  }

  func testAutoHibern8EncodingRoundsUpNeverEarly() {
    XCTAssertNil(UFSAutoHibern8(timer: 1024, scale: 0))
    XCTAssertNil(UFSAutoHibern8(timer: 1, scale: 6))
    XCTAssertNil(UFSAutoHibern8(microseconds: 102_300_001))
    XCTAssertNil(UFSAutoHibern8(microseconds: UInt64.max))
    XCTAssertEqual(UFSAutoHibern8(microseconds: 1)?.microseconds, 1)
    XCTAssertEqual(UFSAutoHibern8(microseconds: 1_001)?.microseconds, 1_010)
    XCTAssertEqual(UFSAutoHibern8(microseconds: 102_300_000)?.microseconds, 102_300_000)
  }

  func testAutomaticEntryEvidenceSuspendsBeforeTheNextDoorbell() throws {
    let model = PowerModel()
    let transfer = Transfer(model, pages, 10)
    model.regs[Reg.status] = InterruptStatus.hibernateEnter
    let request = scsiRequest(lun: 0, cdb: .init(repeating: 0, count: 16))
    XCTAssertThrowsError(try transfer.submit(request, expect: 0x21)) {
      XCTAssertEqual($0 as? UFSError, .suspended)
    }
    XCTAssertTrue(transfer.linkHibern8)
    XCTAssertEqual(model.bells, 0)

    try transfer.exitHibern8()
    XCTAssertFalse(transfer.linkHibern8)
    XCTAssertNoThrow(try transfer.submit(request, expect: 0x21))
  }

  func testSimultaneousAutomaticEntryAndExitEvidenceIsAmbiguous() {
    let model = PowerModel()
    let transfer = Transfer(model, pages, 10)
    model.regs[Reg.status] = InterruptStatus.hibernateEnter | InterruptStatus.hibernateExit
    let request = scsiRequest(lun: 0, cdb: .init(repeating: 0, count: 16))
    XCTAssertThrowsError(try transfer.submit(request, expect: 0x21)) {
      XCTAssertEqual($0 as? UFSError, .malformed)
    }
    XCTAssertTrue(transfer.stopped)
  }
}

/// Enough of the normal discovery device to construct the public controller
/// and then observe exact power commands. The UIC behavior is inherited from
/// `PowerModel`; UTP query and SCSI replies complete synchronously.
private final class PowerDiscoveryModel: PowerModel {
  let pages: UFSPages
  var powerMode: UInt32 = 1
  var deviceInitReads = 0
  var powerCommands = [UInt8]()
  var inquiryCount = 0
  var autoComplete = true
  var honorClear = true
  var publishedLbas = [UInt64]()
  var clearWrites = [UInt32]()
  var enableWrites = [UInt32]()

  init(pages: UFSPages) {
    self.pages = pages
    super.init()
    regs[Reg.cap] = (1 << 24) | (1 << 23) | 7
    regs[Reg.run] = 0
    regs[Reg.host] = 0xb
  }

  private func sense(_ reply: inout [UInt8], key: UInt8) {
    reply[7] = 2
    reply.field(10, 20, 2, big: true)
    reply.field(32, 18, 2, big: true)
    reply[34] = 0x70
    reply[36] = key
  }

  private func answerQuery(_ req: [UInt8], reply: inout [UInt8]) {
    reply[0] = 0x36
    reply[5] = req[5]
    reply.replaceSubrange(12..<16, with: req[12..<16])
    switch (req[12], req[13]) {
    case (6, 1):
      break
    case (5, 1):
      deviceInitReads += 1
      if deviceInitReads == 1 { reply.field(20, 1, 4, big: true) }
    case (1, 0):
      var device = [UInt8](repeating: 0, count: 32)
      device[0] = 32
      device[1] = 0
      device[6] = 1
      device[16] = 4
      reply.replaceSubrange(32..<64, with: device)
      reply.field(10, 32, 2, big: true)
      reply.field(18, 32, 2, big: true)
    case (1, 2):
      var unit = [UInt8](repeating: 0, count: 45)
      unit[0] = 45
      unit[1] = 2
      unit[2] = req[14]
      unit[3] = 1
      unit[10] = 12
      unit.field(11, 0x1_0000, 8, big: true)
      reply.replaceSubrange(32..<77, with: unit)
      reply.field(10, 45, 2, big: true)
      reply.field(18, 45, 2, big: true)
    case (3, 2):
      reply.field(20, UInt64(powerMode), 4, big: true)
    default:
      reply[6] = 1
    }
  }

  private func answerSCSI(_ req: [UInt8], reply: inout [UInt8], command: UInt64) {
    reply[0] = 0x21
    reply[2] = req[2]
    let cdb = Array(req[16..<32])
    switch cdb[0] {
    case 0x00, 0x28, 0x2a, 0x35, 0x88, 0x8a:
      break
    case 0x1b:
      powerCommands.append(cdb[4] >> 4)
      powerMode = UInt32(cdb[4] >> 4)
    case 0x9e:
      var data = [UInt8](repeating: 0, count: Int(req.be(12, 4)))
      data.field(0, 0x1_0000 - 1, 8, big: true)
      data.field(8, 4096, 4, big: true)
      mem[command + 2048] = data
    case 0x5a:
      var data = [UInt8](repeating: 0, count: Int(req.be(12, 4)))
      data[1] = 6
      mem[command + 2048] = data
    case 0xa0:
      var data = [UInt8](repeating: 0, count: Int(req.be(12, 4)))
      data.field(0, 8, 4, big: true)
      mem[command + 2048] = data
      reply[1] = 0x20
      reply.field(12, UInt64(data.count - 16), 4, big: true)
    case 0x12:
      inquiryCount += 1
      sense(&reply, key: 5)
    default:
      sense(&reply, key: 5)
    }
  }

  private func completeTransfer(_ slot: Int) {
    let bit = UInt32(1) << UInt32(slot)
    let command = pages.commandSlots[slot]
    let req = mem[command] ?? [UInt8](repeating: 0, count: 32)
    var reply = [UInt8](repeating: 0, count: 512)
    reply[3] = req[3]
    if req[0] == 0 {
      reply[0] = 0x20
    } else if req[0] == 0x16 {
      answerQuery(req, reply: &reply)
    } else if req[0] == 1 {
      answerSCSI(req, reply: &reply, command: command)
    }
    mem[pages.list + UInt64(slot * 32) + 8] = [0, 0, 0, 0]
    mem[command + 512] = reply
    regs[Reg.bell] = register(Reg.bell) & ~bit
    regs[Reg.completed] = register(Reg.completed) | bit
  }

  override func setRegister(_ at: UInt32, _ value: UInt32) {
    if at == Reg.listClear {
      clearWrites.append(value)
      // UTRLCLR has inverted bit semantics: a zero selects a slot for
      // clearing and a one leaves it unchanged. This model drops the selected
      // in-flight command without a completion, one legal abort outcome.
      for slot in 0..<8 {
        let bit = UInt32(1) << UInt32(slot)
        if honorClear, value & bit == 0 { regs[Reg.bell] = register(Reg.bell) & ~bit }
      }
      return
    }
    if at == Reg.enable {
      enableWrites.append(value)
      regs[at] = value
      if value & 1 == 0 {
        // The host-controller reset clears fault and transfer completion
        // evidence while the medium and endpoint identity survive.
        regs[Reg.status] = register(Reg.status) & ~Reg.faults
        regs[Reg.completed] = 0
        regs[Reg.bell] = 0
      }
      return
    }
    if at == Reg.bell {
      bells += 1
      regs[at] = register(at) | value
      var pending = value
      while pending != 0 {
        let slot = pending.trailingZeroBitCount
        let command = pages.commandSlots[slot]
        if let request = mem[command], request[0] == 1,
          request[16] == 0x28 || request[16] == 0x2a
        {
          publishedLbas.append(request.be(18, 4))
        }
        if autoComplete { completeTransfer(slot) }
        pending &= pending - 1
      }
      events.append("utp")
      return
    }
    if at == Reg.uic, value == 0x16 {
      regs[at] = value
      regs[Reg.status] = register(Reg.status) | InterruptStatus.linkStartup
      return
    }
    super.setRegister(at, value)
  }
}

final class UFSPowerControllerTests: XCTestCase {
  private let pages = UFSPages(
    transferList: 0x2000, command: 0x5000,
    additionalCommandPages: (1...7).map { 0x5000 + UInt64($0) * 0x1000 })!

  private func start() throws -> (UFSController, PowerDiscoveryModel) {
    let model = PowerDiscoveryModel(pages: pages)
    let controller = try UFSController.start(model, pages: pages, lun: 0, epoch: 3, timeoutNs: 50)
    return (controller, model)
  }

  func testStartStopPowerCommandUsesDeviceWellKnownUnitSynchronously() throws {
    let (controller, model) = try start()
    let events = model.events.count
    try controller.setDevicePowerMode(.sleep)
    XCTAssertEqual(model.powerCommands, [2])
    let request = model.mem[pages.command] ?? []
    XCTAssertEqual(request[2], 0xd0)
    XCTAssertEqual(request.be(12, 4), 0)
    XCTAssertEqual(Array(request[16..<22]), [0x1b, 0, 0, 0, 0x20, 0])
    XCTAssertEqual(Array(model.events.dropFirst(events)), ["utp"])
    XCTAssertEqual(try controller.readDevicePowerMode(), .sleep)
    try controller.stop()
  }

  func testSuspendAndResumeOrderDeviceBeforeLinkAndLinkBeforeDevice() throws {
    let (controller, model) = try start()
    try controller.suspendPower(deviceMode: .powerDown)
    XCTAssertTrue(controller.linkIsHibern8)
    XCTAssertEqual(model.powerCommands, [3])
    XCTAssertEqual(model.commands.map { $0.opcode }, [UICCommand.hibernateEnter])

    let request = BlockRequest(
      id: 1, epoch: 3, lba: 0, blocks: 0, queue: 0, op: .flush, qos: .standard,
      payload: BlockPayload())
    if let request {
      XCTAssertThrowsError(
        try controller.submit(request.record(), allows: { _, _, _ in true }) { _ in nil }
      ) { XCTAssertEqual($0 as? UFSError, .suspended) }
    }

    try controller.resumePower()
    XCTAssertFalse(controller.linkIsHibern8)
    XCTAssertEqual(model.commands.map { $0.opcode }, [
      UICCommand.hibernateEnter, UICCommand.hibernateExit,
    ])
    XCTAssertEqual(model.powerCommands, [3, 1])
    try controller.stop()
  }

  func testSleepWithoutHibern8KeepsLinkAndResumeReactivatesDevice() throws {
    let (controller, model) = try start()
    try controller.suspendPower(deviceMode: .deepSleep, hibern8: false)
    XCTAssertFalse(controller.linkIsHibern8)
    XCTAssertEqual(model.commands.count, 0)
    XCTAssertEqual(model.powerCommands, [4])
    try controller.resumePower()
    XCTAssertEqual(model.powerCommands, [4, 1])
    try controller.stop()
  }

  func testPowerOperationsRefuseLiveBlockOwnershipBeforeHardware() throws {
    let (controller, model) = try start()
    // Make one zero request live by preventing the device-side completion.
    // This package's provisioning fixture did not advertise zeroing, so use
    // a flush: it is valid on every discovered unit and occupies a slot.
    let flush = BlockRequest(
      id: 9, epoch: 3, lba: 0, blocks: 0, queue: 0, op: .flush, qos: .standard,
      payload: BlockPayload())!.record()
    try controller.submit(flush, allows: { _, _, _ in true }) { _ in nil }
    // The fixture completes synchronously, so the operation is still live in
    // the driver until its completion is polled even though hardware is done.
    XCTAssertThrowsError(try controller.setDevicePowerMode(.sleep)) {
      XCTAssertEqual($0 as? UFSError, .busy)
    }
    XCTAssertThrowsError(try controller.enterHibern8()) {
      XCTAssertEqual($0 as? UFSError, .busy)
    }
    XCTAssertTrue(model.powerCommands.isEmpty)
    XCTAssertTrue(model.commands.isEmpty)
    XCTAssertEqual(try controller.poll()?.id, 9)
    try controller.setDevicePowerMode(.sleep)
    XCTAssertEqual(model.powerCommands, [2])
    try controller.stop()
  }

  func testInvalidDevicePowerAttributeIsMalformedNotAGuessedMode() throws {
    let (controller, model) = try start()
    model.powerMode = 9
    XCTAssertThrowsError(try controller.readDevicePowerMode()) {
      XCTAssertEqual($0 as? UFSError, .malformed)
    }
    XCTAssertNil(try controller.poll())
  }

  private func writeRecord(id: UInt64, lba: UInt64, vectorList: UInt64) -> RingRecord {
    BlockRequest(
      id: id, epoch: 3, lba: lba, blocks: 1, queue: 0, op: .write, qos: .standard,
      payload: BlockPayload(list: vectorList, vectors: 1))!.record()
  }

  func testFatalRecoveryPositiveClearsAllSlotsAndReplaysInPublicationOrder() throws {
    let (controller, model) = try start()
    let vector = BlockDmaVector(address: 0x20000, bytes: 4096)
    let allows: (UInt64, UInt64, Bool) -> Bool = { _, _, _ in true }
    let readVector: (UInt64) -> BlockDmaVector? = { _ in vector }
    model.autoComplete = false

    for index in UInt64(0)..<UInt64(8) {
      try controller.submit(
        writeRecord(id: index + 1, lba: index, vectorList: 0x10000 + index * 0x100),
        allows: allows, readVector: readVector)
    }
    XCTAssertEqual(model.publishedLbas, Array(UInt64(0)..<UInt64(8)))
    XCTAssertEqual(model.register(Reg.bell) & 0xff, 0xff)
    model.regs[Reg.status] = model.register(Reg.status) | Reg.faults
    model.autoComplete = true

    try controller.recoverFromFatalFault(allows: allows, readVector: readVector)

    XCTAssertEqual(model.clearWrites.first, ~UInt32(0xff))
    XCTAssertEqual(Array(model.enableWrites.suffix(2)), [0, 1])
    XCTAssertEqual(model.register(Reg.status) & Reg.faults, 0)
    XCTAssertEqual(model.publishedLbas, Array(UInt64(0)..<UInt64(8)) + Array(UInt64(0)..<UInt64(8)))
    for index in UInt64(0)..<UInt64(8) {
      XCTAssertEqual(try controller.poll()?.id, index + 1)
    }
    XCTAssertNil(try controller.poll())
    try controller.stop()
  }

  func testPartialReplayClosesAndRetryClearsThatGenerationInOrder() throws {
    let (controller, model) = try start()
    let vector = BlockDmaVector(address: 0x20000, bytes: 4096)
    let allows: (UInt64, UInt64, Bool) -> Bool = { _, _, _ in true }
    var vectorReads = 0
    var failAfter: Int?
    let readVector: (UInt64) -> BlockDmaVector? = { _ in
      vectorReads += 1
      if let failAfter, vectorReads > failAfter { return nil }
      return vector
    }
    model.autoComplete = false
    for index in UInt64(0)..<UInt64(8) {
      try controller.submit(
        writeRecord(id: index + 1, lba: index, vectorList: 0x10000 + index * 0x100),
        allows: allows, readVector: readVector)
    }
    model.regs[Reg.status] = model.register(Reg.status) | Reg.faults
    model.autoComplete = true
    vectorReads = 0
    failAfter = 1

    XCTAssertThrowsError(try controller.recoverFromFatalFault(
      allows: allows, readVector: readVector))
    {
      XCTAssertEqual($0 as? UFSError, .configuration)
    }
    XCTAssertEqual(model.publishedLbas, Array(UInt64(0)..<UInt64(8)) + [0])
    XCTAssertThrowsError(try controller.poll()) {
      XCTAssertEqual($0 as? UFSError, .device)
    }

    failAfter = nil
    try controller.recoverFromFatalFault(allows: allows, readVector: readVector)
    XCTAssertEqual(
      model.publishedLbas,
      Array(UInt64(0)..<UInt64(8)) + [0] + Array(UInt64(0)..<UInt64(8)))
    for index in UInt64(0)..<UInt64(8) {
      XCTAssertEqual(try controller.poll()?.id, index + 1)
    }
    try controller.stop()
  }

  func testRecoveryWithoutPositiveSlotClearKeepsOwnershipClosed() throws {
    let (controller, model) = try start()
    let vector = BlockDmaVector(address: 0x20000, bytes: 4096)
    let allows: (UInt64, UInt64, Bool) -> Bool = { _, _, _ in true }
    let readVector: (UInt64) -> BlockDmaVector? = { _ in vector }
    model.autoComplete = false
    model.honorClear = false
    try controller.submit(
      writeRecord(id: 1, lba: 0, vectorList: 0x10000), allows: allows, readVector: readVector)
    model.regs[Reg.status] = model.register(Reg.status) | Reg.faults

    XCTAssertThrowsError(try controller.recoverFromFatalFault(
      allows: allows, readVector: readVector))
    {
      XCTAssertEqual($0 as? UFSError, .timeout)
    }
    XCTAssertThrowsError(try controller.poll()) {
      XCTAssertEqual($0 as? UFSError, .device)
    }
    XCTAssertThrowsError(
      try controller.submit(
        writeRecord(id: 2, lba: 1, vectorList: 0x10100), allows: allows, readVector: readVector)
    ) {
      XCTAssertEqual($0 as? UFSError, .device)
    }
  }
}
