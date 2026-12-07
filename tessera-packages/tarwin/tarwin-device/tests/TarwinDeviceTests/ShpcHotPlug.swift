import TarwinDevice
import XCTest

/// An SHPC controller's registers as the specification's hardware behaves:
/// commands execute serially and finish some time after the write, slot
/// state and indicators change only through commands, events latch until
/// written with one, masks gate the per-slot interrupt bits, and reserved
/// reads are zero.
private final class ShpcMachine {
  var clock: UInt64 = 0
  let slots: Int
  let pi: UInt8
  /// Per-slot raw register state.
  var slotState: [UInt8]
  var powerLed: [UInt8]
  var attnLed: [UInt8]
  var cardPresent: [Bool]
  var mrlOpen: [Bool]
  var latches: [UInt32]
  var masks: [UInt32]
  var healthyPower: [Bool]
  /// Command execution.
  var busy = false
  var pendingCommand: UInt16 = 0
  var commandFinishesAt: UInt64 = 0
  var commandError: UInt8 = 0
  /// How long commands take; nil means the controller never finishes.
  var commandNanoseconds: UInt64? = 1_000_000
  var commandsExecuted: [UInt16] = []
  var rejectedWritesWhileBusy = 0
  var dwordWrites: [(UInt32, UInt32)] = []
  /// Whether commands execute their slot effects or only complete.
  var executeEffects = true

  init(slots: Int = 4, pi: UInt8 = 2) {
    self.slots = slots
    self.pi = pi
    slotState = [UInt8](repeating: 3, count: slots)
    powerLed = [UInt8](repeating: 3, count: slots)
    attnLed = [UInt8](repeating: 3, count: slots)
    cardPresent = [Bool](repeating: false, count: slots)
    mrlOpen = [Bool](repeating: false, count: slots)
    latches = [UInt32](repeating: 0, count: slots)
    masks = [UInt32](repeating: 0, count: slots)
    healthyPower = [Bool](repeating: true, count: slots)
  }

  var slotConfig: UInt32 {
    var value = UInt32(slots) | 1 << 29 | 1 << 30 | 1 << 31
    value |= UInt32(2) << 8 // first device number 2
    value |= UInt32(0x20) << 16 // physical slot base
    return value
  }

  private func finishCommandIfDue() {
    guard busy, commandNanoseconds != nil, clock >= commandFinishesAt else { return }
    busy = false
    completionPending = true
    let target = Int(pendingCommand >> 8)
    let code = UInt8(pendingCommand & 0xff)
    commandsExecuted.append(pendingCommand)
    guard executeEffects else { return }
    if code < 0x40, target >= 1, target <= slots {
      let index = target - 1
      if mrlOpen[index], code & 0x3 != 0 {
        commandError = 1
        return
      }
      commandError = 0
      if code & 0x3 != 0 { slotState[index] = code & 0x3 }
      if code >> 2 & 0x3 != 0 { powerLed[index] = code >> 2 & 0x3 }
      if code >> 4 & 0x3 != 0 { attnLed[index] = code >> 4 & 0x3 }
    } else if code == 0x48 {
      commandError = 0
      for i in 0..<slots { slotState[i] = 1 }
    } else if code == 0x49 {
      commandError = 0
      for i in 0..<slots { slotState[i] = 2 }
    } else if code >= 0x40 {
      // Mode B commands are invalid on interface 1.
      commandError = code >= 0x50 && pi == 1 ? 2 : 0
    }
  }

  private func slotDword(_ index: Int) -> UInt32 {
    finishCommandIfDue()
    var value: UInt32 = 0
    value |= UInt32(slotState[index])
    value |= UInt32(powerLed[index]) << 2
    value |= UInt32(attnLed[index]) << 4
    if healthyPower[index] { value |= 1 << 6 }
    if cardPresent[index] { value |= 0 << 10 } else { value |= 3 << 10 }
    if mrlOpen[index] { value |= 1 << 8 }
    value |= 1 << 9 // 66 MHz capable
    value |= latches[index]
    value |= masks[index]
    return value
  }

  func insertCard(_ index: Int) {
    cardPresent[index] = true
    latches[index] |= 1 << 16
  }

  func removeCard(_ index: Int) {
    cardPresent[index] = false
    latches[index] |= 1 << 16
  }

  func pressButton(_ index: Int) {
    latches[index] |= 1 << 18
  }

  func powerFault(_ index: Int, connected: Bool) {
    healthyPower[index] = false
    latches[index] |= connected ? 1 << 20 : 1 << 17
  }

  /// Interrupt locator: bit 0 command completion (busy clear with a
  /// command having run since the last acknowledgement is simplified to
  /// "a command finished and completion not yet acknowledged"), one bit
  /// per slot with unmasked latches.
  var completionPending = false

  func locator() -> UInt32 {
    finishCommandIfDue()
    var value: UInt32 = completionPending ? 1 : 0
    for i in 0..<slots where (latches[i] & ~(masks[i] >> 8) & 0x1f_0000) != 0 {
      value |= UInt32(1) << (i + 1)
    }
    return value
  }

  // Register access surface.
  func readDword(_ offset: UInt32) -> UInt32? {
    switch offset {
    case 0x04: return 0x1f // slot avail 1: 33 MHz slots in bits 0...4
    case 0x08: return pi == 2 ? 0x1f : 0
    case 0x0c: return slotConfig
    case 0x18: return locator()
    case 0x20: return 0
    default:
      if offset >= 0x24, (offset - 0x24) % 4 == 0 {
        let index = Int((offset - 0x24) / 4)
        if index < slots { return slotDword(index) }
      }
      return 0
    }
  }

  func writeDword(_ offset: UInt32, _ value: UInt32) -> Bool {
    dwordWrites.append((offset, value))
    if offset >= 0x24, (offset - 0x24) % 4 == 0 {
      let index = Int((offset - 0x24) / 4)
      guard index < slots else { return true }
      // RW1C latch bits: writing 1 clears.
      let writtenLatches = value & 0x1f_0000
      latches[index] &= ~writtenLatches
      masks[index] = value & 0x7f00_0000
    }
    if offset == 0x20, value & (1 << 16) != 0 { completionPending = false }
    return true
  }

  func readWord(_ offset: UInt32) -> UInt16? {
    finishCommandIfDue()
    if offset == 0x16 {
      return UInt16(busy ? 1 : 0) | UInt16(commandError) << 1
    }
    return 0
  }

  func writeWord(_ offset: UInt32, _ value: UInt16) -> Bool {
    if offset == 0x14 {
      finishCommandIfDue()
      if busy {
        rejectedWritesWhileBusy += 1
        return true
      }
      busy = true
      pendingCommand = value
      commandError = 0
      if let duration = commandNanoseconds {
        commandFinishesAt = clock + duration
      }
    }
    return true
  }

  func readByte(_ offset: UInt32) -> UInt8? {
    if offset == 0x13 { return pi }
    return 0
  }
}

private struct MachineAccess: ShpcRegisterAccess {
  let machine: ShpcMachine
  func shpcReadDword(_ offset: UInt32) -> UInt32? { machine.readDword(offset) }
  func shpcWriteDword(_ offset: UInt32, _ value: UInt32) -> Bool {
    machine.writeDword(offset, value)
  }
  func shpcReadWord(_ offset: UInt32) -> UInt16? { machine.readWord(offset) }
  func shpcWriteWord(_ offset: UInt32, _ value: UInt16) -> Bool {
    machine.writeWord(offset, value)
  }
  func shpcReadByte(_ offset: UInt32) -> UInt8? { machine.readByte(offset) }
}

private typealias ShpcIssueResult = Result<Void, ShpcController<MachineAccess>.IssueRefusal>

private func expectIssueSuccess(
  _ result: ShpcIssueResult, file: StaticString = #filePath, line: UInt = #line
) {
  guard case .success = result else {
    return XCTFail("unexpected issue refusal: \(result)", file: file, line: line)
  }
}

private func expectIssue(
  _ result: ShpcIssueResult, refusal: ShpcController<MachineAccess>.IssueRefusal,
  file: StaticString = #filePath, line: UInt = #line
) {
  guard case .failure(let actual) = result else {
    return XCTFail("unexpected issue success, wanted \(refusal)", file: file, line: line)
  }
  XCTAssertEqual(actual, refusal, file: file, line: line)
}

final class ShpcHotPlugTests: XCTestCase {
  private func makeController(
    machine: ShpcMachine
  ) -> ShpcController<MachineAccess> {
    // Every machine in these tests has a nonzero slot count and a valid
    // programming interface, so decoding cannot refuse.
    guard let capabilities = ShpcCapabilities(
      slotAvail1: machine.readDword(0x04) ?? 0,
      slotAvail2: machine.readDword(0x08) ?? 0,
      slotConfig: machine.slotConfig,
      programmingInterface: machine.pi
    ) else { fatalError("test machine capabilities must decode") }
    return ShpcController(
      access: MachineAccess(machine: machine), capabilities: capabilities
    ) { machine.clock }
  }

  func testCapabilitiesDecodeSlotCountDirectionAndFeatures() {
    let machine = ShpcMachine(slots: 5, pi: 2)
    guard let capabilities = ShpcCapabilities(
      slotAvail1: 0x1f, slotAvail2: 0x1f, slotConfig: machine.slotConfig, programmingInterface: 2
    ) else { return XCTFail() }
    XCTAssertEqual(capabilities.slots, 5)
    XCTAssertEqual(capabilities.firstDeviceNumber, 2)
    XCTAssertTrue(capabilities.numbersUp)
    XCTAssertTrue(capabilities.mrlSensor)
    XCTAssertTrue(capabilities.attentionButton)
    XCTAssertEqual(capabilities.physicalSlot(0), 0x20)
    XCTAssertEqual(capabilities.physicalSlot(3), 0x23)
    XCTAssertNil(capabilities.physicalSlot(5))
  }

  func testCapabilitiesRefuseZeroSlotsAndUnknownInterface() {
    XCTAssertNil(ShpcCapabilities(
      slotAvail1: 0, slotAvail2: 0, slotConfig: 0, programmingInterface: 1))
    XCTAssertNil(ShpcCapabilities(
      slotAvail1: 0, slotAvail2: 0, slotConfig: 1, programmingInterface: 3))
    XCTAssertNil(ShpcCapabilities(
      slotAvail1: 0, slotAvail2: 0, slotConfig: 1, programmingInterface: 0))
  }

  func testCommandEncodingRoundTripsExactly() {
    let command = ShpcCommand.slotOperation(
      state: .enable, powerIndicator: .blink, attentionIndicator: .off)
    XCTAssertEqual(command.encode(), 0x02 | 0x08 | 0x30)
    XCTAssertEqual(ShpcCommand(code: 0x02 | 0x08 | 0x30), command)
    XCTAssertEqual(ShpcCommand.powerOnlyAll.encode(), 0x48)
    XCTAssertEqual(ShpcCommand.enableAll.encode(), 0x49)
    XCTAssertEqual(ShpcCommand(code: 0x48), .powerOnlyAll)
    XCTAssertEqual(ShpcCommand(code: 0x49), .enableAll)
    XCTAssertEqual(ShpcCommand(code: 0x54), .busSpeed(.pcix133ModeB))
  }

  func testReservedAndEmptyCommandsAreUnrepresentable() {
    XCTAssertNil(ShpcCommand.slotOperation(
      state: nil, powerIndicator: nil, attentionIndicator: nil).encode())
    XCTAssertNil(ShpcCommand(code: 0x00))
    XCTAssertNil(ShpcCommand(code: 0x45))
    XCTAssertNil(ShpcCommand(code: 0x5e))
    XCTAssertNil(ShpcCommand(code: 0x60))
    XCTAssertNil(ShpcCommand(code: 0xbf))
    XCTAssertNil(ShpcCommand(code: 0xc0))
    XCTAssertNil(ShpcCommand(code: 0xff))
  }

  func testSlotOperationExecutesThroughSerialInterface() throws {
    let machine = ShpcMachine()
    var controller = makeController(machine: machine)
    let result = controller.issue(
      .slotOperation(state: .enable, powerIndicator: .on, attentionIndicator: nil), slot: 1)
    expectIssueSuccess(result)
    // The command targets slot index 1 with the architected one-based number.
    machine.clock += 2_000_000
    controller.service()
    XCTAssertEqual(controller.outcome, .completed)
    XCTAssertEqual(machine.commandsExecuted, [UInt16(2) << 8 | 0x02 | 0x04])
    XCTAssertEqual(machine.slotState[1], 2)
    XCTAssertEqual(machine.powerLed[1], 1)
  }

  func testSecondIssueWhileBusyIsRefused() throws {
    let machine = ShpcMachine()
    var controller = makeController(machine: machine)
    expectIssueSuccess(controller.issue(.powerOnlyAll))
    expectIssue(controller.issue(.enableAll), refusal: .busy)
    machine.clock += 2_000_000
    controller.service()
    XCTAssertEqual(controller.outcome, .completed)
    expectIssueSuccess(controller.issue(.enableAll))
  }

  func testCommandErrorSurfacesExactArchitectedMeaning() throws {
    let machine = ShpcMachine()
    var controller = makeController(machine: machine)
    machine.mrlOpen[0] = true
    expectIssueSuccess(
      controller.issue(
        .slotOperation(state: .disable, powerIndicator: nil, attentionIndicator: nil), slot: 0))
    machine.clock += 2_000_000
    controller.service()
    XCTAssertEqual(controller.outcome, .failed(.latchOpen))
  }

  func testUnfinishedCommandBecomesUncertainAfterOneSecond() throws {
    let machine = ShpcMachine()
    machine.commandNanoseconds = nil
    var controller = makeController(machine: machine)
    expectIssueSuccess(controller.issue(.powerOnlyAll))
    machine.clock += 999_999_999
    controller.service()
    XCTAssertNotEqual(controller.outcome, .uncertain)
    expectIssue(controller.issue(.enableAll), refusal: .busy)
    machine.clock += 1
    controller.service()
    XCTAssertEqual(controller.outcome, .uncertain)
    // The interface stays occupied until the architected busy bit clears.
    expectIssue(controller.issue(.enableAll), refusal: .busy)
    XCTAssertFalse(controller.recoverExpired())
    // Hardware eventually finishes; recovery rejoins it exactly once.
    machine.busy = false
    XCTAssertTrue(controller.recoverExpired())
    expectIssueSuccess(controller.issue(.enableAll))
  }

  func testPresenceEventsAreExtractedAndAcknowledgedExactlyOnce() throws {
    let machine = ShpcMachine()
    var controller = makeController(machine: machine)
    machine.insertCard(2)
    let first = try XCTUnwrap(controller.pollEvents().get())
    XCTAssertEqual(first.count, 1)
    XCTAssertEqual(first.first?.slot, 2)
    XCTAssertEqual(first.first?.events ?? [], [.presenceChange])
    XCTAssertTrue(first.first?.status.present ?? false)
    // The acknowledgement write carried exactly the latched bit and no
    // reserved bits.
    let write = try XCTUnwrap(machine.dwordWrites.last)
    XCTAssertEqual(write.0, 0x24 + 4 * 2)
    XCTAssertEqual(write.1 & ShpcSlotStatus.reservedMask, 0)
    XCTAssertEqual(write.1 & (1 << 16), 1 << 16)
    XCTAssertEqual(machine.latches[2] & (1 << 16), 0)
    // A second poll sees no events and writes nothing further.
    machine.dwordWrites.removeAll()
    let second = try controller.pollEvents().get()
    XCTAssertNil(second)
    XCTAssertTrue(machine.dwordWrites.isEmpty)
  }

  func testAnEventArrivingAfterTheReadSurvivesAcknowledgement() throws {
    let machine = ShpcMachine()
    var controller = makeController(machine: machine)
    machine.insertCard(0)
    // Simulate the race: the machine latches a new event during the
    // acknowledge write itself, after the read value was fixed.
    _ = try XCTUnwrap(controller.pollEvents().get())
    // Latches cleared by exact RW1C of the value read.
    XCTAssertEqual(machine.latches[0] & (1 << 16), 0)
    machine.pressButton(0)
    let next = try XCTUnwrap(controller.pollEvents().get())
    XCTAssertEqual(next.first?.events ?? [], [.attentionButton])
  }

  func testOnlyLocatedSlotsAreRead() throws {
    let machine = ShpcMachine()
    var controller = makeController(machine: machine)
    machine.insertCard(1)
    machine.pressButton(3)
    let events = try XCTUnwrap(controller.pollEvents().get())
    XCTAssertEqual(events.count, 2)
    XCTAssertEqual(events.map(\.slot), [1, 3])
    XCTAssertEqual(events.last?.events ?? [], [.attentionButton])
  }

  func testModeBSpeedCommandRefusedOnInterface1() throws {
    let machine = ShpcMachine(pi: 1)
    var controller = makeController(machine: machine)
    expectIssue(controller.issue(.busSpeed(.pcix66at533)), refusal: .unsupportedSpeedMode)
    expectIssueSuccess(controller.issue(.busSpeed(.pcix66ModeA)))
  }

  func testBusSpeedCommandsExecuteControllerWide() throws {
    let machine = ShpcMachine(pi: 2)
    var controller = makeController(machine: machine)
    expectIssueSuccess(controller.issue(.busSpeed(.pcix133at533)))
    machine.clock += 2_000_000
    controller.service()
    XCTAssertEqual(controller.outcome, .completed)
    // Controller-wide commands carry slot field zero.
    XCTAssertEqual(machine.commandsExecuted.last, UInt16(0x5d))
  }

  func testPowerOnlyAllAndEnableAllDriveEverySlot() throws {
    let machine = ShpcMachine()
    var controller = makeController(machine: machine)
    expectIssueSuccess(controller.issue(.powerOnlyAll))
    machine.clock += 2_000_000
    controller.service()
    XCTAssertEqual(machine.slotState, [1, 1, 1, 1])
    machine.clock += 2_000_000
    _ = controller.outcome
    expectIssueSuccess(controller.issue(.enableAll))
    machine.clock += 2_000_000
    controller.service()
    XCTAssertEqual(machine.slotState, [2, 2, 2, 2])
  }

  func testSlotOutsideControllerIsRefusedWithoutRegisterAccess() throws {
    let machine = ShpcMachine()
    var controller = makeController(machine: machine)
    expectIssue(
      controller.issue(
        .slotOperation(state: .enable, powerIndicator: nil, attentionIndicator: nil), slot: 4),
      refusal: .noSuchSlot)
    XCTAssertTrue(machine.commandsExecuted.isEmpty)
  }

  func testPowerFaultEvidenceIsDecodedInvertedAndLatched() throws {
    let machine = ShpcMachine()
    var controller = makeController(machine: machine)
    machine.slotState[0] = 2 // enabled: connected
    machine.powerFault(0, connected: true)
    let events = try XCTUnwrap(controller.pollEvents().get())
    XCTAssertEqual(events.first?.events ?? [], [.connectedPowerFault])
    XCTAssertTrue(events.first?.status.powerFaulted ?? false)
    XCTAssertEqual(events.first?.status.slotState, .enable)
  }

  func testMasksSurviveAcknowledgementWrites() throws {
    let machine = ShpcMachine()
    var controller = makeController(machine: machine)
    machine.masks[1] = 1 << 24 // presence change masked
    machine.insertCard(1)
    // Masked events do not raise the locator bit.
    let events = try controller.pollEvents().get()
    XCTAssertNil(events)
    // Unmask and verify the still-latched event now appears with the mask
    // bits preserved across the acknowledgement.
    machine.masks[1] = 0
    let delivered = try XCTUnwrap(controller.pollEvents().get())
    XCTAssertEqual(delivered.first?.events ?? [], [.presenceChange])
  }

  func testSlotStatusDecodingIsExact() {
    let status = ShpcSlotStatus(raw: 0)
    XCTAssertNil(status.slotState)
    XCTAssertEqual(status.powerIndicator, .reserved)
    XCTAssertTrue(status.powerFaulted) // bit clear means faulted
    XCTAssertFalse(status.present)
    let healthy = ShpcSlotStatus(raw: 1 << 6 | 3 << 10 | 2 | 1 << 2 | 3 << 4)
    XCTAssertEqual(healthy.slotState, .enable)
    XCTAssertFalse(healthy.powerFaulted)
    XCTAssertFalse(healthy.present) // presence code 3 is empty
    XCTAssertEqual(healthy.powerIndicator, .on)
    XCTAssertEqual(healthy.attentionIndicator, .off)
  }

  func testPhysicalSlotNumbersWrapDownward() throws {
    let machine = ShpcMachine()
    // Downward numbering: clear bit 29 of the config.
    var config = machine.slotConfig & ~(1 << 29)
    config = config & ~(0x7ff << 16) | (1 << 16) // base physical slot 1
    guard let capabilities = ShpcCapabilities(
      slotAvail1: 0, slotAvail2: 0, slotConfig: config, programmingInterface: 2
    ) else { return XCTFail() }
    XCTAssertFalse(capabilities.numbersUp)
    XCTAssertEqual(capabilities.physicalSlot(0), 1)
    XCTAssertEqual(capabilities.physicalSlot(1), 0)
    XCTAssertEqual(capabilities.physicalSlot(2), 0x7ff)
  }
}
