import TarwinABI
import TarwinDevice
import TarwinObject
import TarwinSyscall
import XCTest

private struct PowerHardware: DevicePowerHardware {
  var events: [String] = []
  var state: DevicePowerState = .d0
  var uncertainDomain = 0
  var uncertainRead = 0
  var updateOnWrite = true
  var readBusPowerOverride: DevicePowerRead?

  mutating func configurePowerDomain(for target: DevicePowerState) -> DeviceControlCompletion {
    events.append("domain-\(target.rawValue)")
    if uncertainDomain > 0 {
      uncertainDomain -= 1
      return .uncertain
    }
    return .complete
  }
  mutating func writeBusPower(_ target: DevicePowerState) -> DeviceControlCompletion {
    events.append("write-\(target.rawValue)")
    if updateOnWrite { state = target }
    return .complete
  }
  mutating func readBusPower() -> DevicePowerRead {
    events.append("read")
    if uncertainRead > 0 {
      uncertainRead -= 1
      return .uncertain
    }
    return readBusPowerOverride ?? .state(state)
  }
}

private struct ResetHardware: DeviceResetHardware {
  var events: [String] = []
  var startUncertain = false
  var pollsBeforeDone = 0

  mutating func startReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    events.append("start-\(kind.rawValue)")
    return startUncertain ? .uncertain : .complete
  }
  mutating func pollReset(_ kind: DeviceResetKind) -> DeviceControlCompletion {
    events.append("poll-\(kind.rawValue)")
    if pollsBeforeDone > 0 {
      pollsBeforeDone -= 1
      return .uncertain
    }
    return .complete
  }
}

private struct PowerContext: SlotPowerContext {
  let table: HandleReadView
  let header: UnsafePointer<ObjectHeader>
  var process: UInt64 = 7
  var epoch: UInt64 = 1
  var slot = DeviceSlotState(group: 9)
  var supported: UInt8 = DevicePowerState.d0.bit | DevicePowerState.d3hot.bit
    | DevicePowerState.d3cold.bit
  var controller = DevicePowerController(
    supported: DevicePowerState.d0.bit | DevicePowerState.d3hot.bit | DevicePowerState.d3cold.bit)!
  var hardware = PowerHardware()
  var disconnected = false

  func pinCaller(_ visit: (UInt64, HandleReadView) -> PinResult) -> PinResult {
    visit(process, table)
  }
  mutating func retire(_ header: UnsafePointer<ObjectHeader>) { XCTFail("slot still owned") }
  mutating func withPower(
    _ header: UnsafePointer<ObjectHeader>,
    _ visit: (UInt64, DeviceSlotState, UInt8, inout DevicePowerController, inout PowerHardware)
      -> DeviceControlReply
  ) -> DeviceControlReply {
    guard !disconnected, header == self.header else { return .fault }
    return visit(epoch, slot, supported, &controller, &hardware)
  }
}

private struct ResetContext: SlotResetContext {
  let table: HandleReadView
  let header: UnsafePointer<ObjectHeader>
  var process: UInt64 = 7
  var epoch: UInt64 = 1
  var slot = DeviceSlotState(group: 9)
  var controller = DeviceResetController()
  var hardware = ResetHardware()
  var disconnected = false

  func pinCaller(_ visit: (UInt64, HandleReadView) -> PinResult) -> PinResult {
    visit(process, table)
  }
  mutating func retire(_ header: UnsafePointer<ObjectHeader>) { XCTFail("slot still owned") }
  mutating func withReset(
    _ header: UnsafePointer<ObjectHeader>,
    _ visit: (UInt64, DeviceSlotState, inout DeviceResetController, inout ResetHardware)
      -> DeviceControlReply
  ) -> DeviceControlReply {
    guard !disconnected, header == self.header else { return .fault }
    return visit(epoch, slot, &controller, &hardware)
  }
}

final class PowerResetTests: XCTestCase {
  func testPowerTransitionOrderingAndUncertainRetry() {
    var hardware = PowerHardware()
    var controller = DevicePowerController(
      supported: DevicePowerState.d0.bit | DevicePowerState.d3hot.bit
        | DevicePowerState.d3cold.bit)!

    hardware.uncertainDomain = 1
    XCTAssertEqual(controller.transition(to: .d3cold, hardware: &hardware), .uncertain)
    XCTAssertEqual(controller.pendingTarget, .d3cold)
    XCTAssertEqual(controller.transition(to: .d3hot, hardware: &hardware), .busy)
    hardware.uncertainRead = 1
    XCTAssertEqual(controller.transition(to: .d3cold, hardware: &hardware), .uncertain)
    XCTAssertEqual(controller.transition(to: .d3cold, hardware: &hardware), .complete)
    XCTAssertEqual(controller.current, .d3cold)
    XCTAssertEqual(hardware.events, ["write-4", "domain-4", "domain-4", "read", "read"])

    hardware.events.removeAll()
    XCTAssertEqual(controller.transition(to: .d0, hardware: &hardware), .complete)
    XCTAssertEqual(hardware.events, ["domain-0", "write-0", "read"])
    XCTAssertEqual(controller.transition(to: .d1, hardware: &hardware), .unsupported)
  }

  func testPowerReadbackMismatchIsDefiniteHardwareState() {
    var hardware = PowerHardware()
    var controller = DevicePowerController(
      supported: DevicePowerState.d0.bit | DevicePowerState.d3hot.bit)!
    hardware.updateOnWrite = false
    XCTAssertEqual(controller.transition(to: .d3hot, hardware: &hardware), .fault)
    XCTAssertEqual(controller.current, .d0)
    XCTAssertNil(controller.pendingTarget)
    XCTAssertEqual(hardware.events, ["write-3", "domain-3", "read"])
  }

  func testResetDoesNotSubstituteKindAndRetriesCompletion() {
    var hardware = ResetHardware()
    hardware.startUncertain = true
    hardware.pollsBeforeDone = 1
    var controller = DeviceResetController()
    XCTAssertEqual(controller.reset(.function, hardware: &hardware), .uncertain)
    XCTAssertEqual(controller.reset(.bus, hardware: &hardware), .busy)
    XCTAssertEqual(controller.reset(.function, hardware: &hardware), .uncertain)
    XCTAssertEqual(controller.reset(.function, hardware: &hardware), .complete)
    XCTAssertEqual(hardware.events, ["start-1", "poll-1", "poll-1"])
    hardware.events.removeAll()
    hardware.startUncertain = false
    XCTAssertEqual(controller.reset(.platform, hardware: &hardware), .complete)
    XCTAssertEqual(hardware.events, ["start-3"])
  }

  func testPowerAndResetCallsEnforceSlotOwnershipAndRights() {
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 3)
    let h = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
    var table = HandleTable(storage: cells, salt: 91)!
    let ids = KoidSource()
    for (i, k) in [TarwinKind.deviceSlot, TarwinKind.port].enumerated() {
      (h + i).initialize(to: ObjectHeader(source: ids, ownerJob: 1, kind: k, maximumRights: 516)!)
    }
    defer {
      table.drain { _ in XCTFail() }
      for i in 0..<2 { XCTAssertEqual((h + i).pointee.release(), .destroy) }
      h.deinitialize(count: 2)
      h.deallocate()
      cells.deinitialize()
      cells.deallocate()
    }
    guard case .installed(let slotName) = table.install(h, rights: 516),
      case .installed(let readOnly) = table.install(h, rights: 4),
      case .installed(let portName) = table.install(h + 1, rights: 516)
    else { return XCTFail() }

    var power = DevicePowerCall(PowerContext(table: table.reader, header: UnsafePointer(h)))
    var reset = DeviceResetCall(ResetContext(table: table.reader, header: UnsafePointer(h)))
    XCTAssertTrue(power.context.slot.assign(true, 7, { _, _ in true }))
    XCTAssertTrue(reset.context.slot.assign(true, 7, { _, _ in true }))

    func invoke<P: CallProvider>(_ provider: inout P, _ number: UInt64, _ values: [UInt64])
      -> CallResult
    {
      values.withUnsafeBufferPointer { provider.invoke(number: number, words: $0) }
    }

    XCTAssertEqual(
      invoke(&power, TarwinCall.deviceSlotSetPowerState, [slotName, 4]).code, 0)
    XCTAssertEqual(power.context.controller.current, .d3cold)
    XCTAssertEqual(
      invoke(&power, TarwinCall.deviceSlotSetPowerState, [slotName, 1]).code, 10)
    XCTAssertEqual(
      invoke(&power, TarwinCall.deviceSlotSetPowerState, [readOnly, 0]).code, 4)
    XCTAssertEqual(
      invoke(&power, TarwinCall.deviceSlotSetPowerState, [portName, 0]).code, 3)
    power.context.process = 8
    XCTAssertEqual(
      invoke(&power, TarwinCall.deviceSlotSetPowerState, [slotName, 0]).code, 4)
    power.context.process = 7

    power.context.hardware.state = .d3cold
    XCTAssertEqual(
      invoke(&power, TarwinCall.deviceSlotSetPowerState, [slotName, 0]).code, 0)
    XCTAssertEqual(power.context.hardware.events.suffix(3), ["domain-0", "write-0", "read"])

    reset.context.hardware.startUncertain = true
    XCTAssertEqual(invoke(&reset, TarwinCall.deviceSlotReset, [slotName, 1]).code, 24)
    reset.context.hardware.startUncertain = false
    XCTAssertEqual(invoke(&reset, TarwinCall.deviceSlotReset, [slotName, 1]).code, 0)
    XCTAssertEqual(reset.context.hardware.events, ["start-1", "poll-1"])
    XCTAssertEqual(invoke(&reset, TarwinCall.deviceSlotReset, [slotName, 0]).code, 1)
    XCTAssertEqual(invoke(&reset, TarwinCall.deviceSlotConfigRead, [slotName, 1]).code, 10)

    XCTAssertTrue(power.context.slot.revoke(false, { true }, { true }, { true }, { true }))
    XCTAssertTrue(power.context.slot.assign(true, 7, { _, _ in true }))
    XCTAssertEqual(
      invoke(&power, TarwinCall.deviceSlotSetPowerState, [slotName, 4]).code, 4)
    power.context.disconnected = true
    XCTAssertEqual(
      invoke(&power, TarwinCall.deviceSlotSetPowerState, [slotName, 4]).code, 70)
  }
}
