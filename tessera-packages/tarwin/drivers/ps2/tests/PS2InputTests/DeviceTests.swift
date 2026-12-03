import HIDInput
import PS2Input
import TarwinDeviceKit
import TarwinIPC
import XCTest

/// The driver against QEMU's 8042, keyboard and mouse.
final class DeviceTests: XCTestCase {
  private var clock: UInt64 = 0

  /// Moves every waiting byte to its driver until the controller is quiet.
  private func pump(
    _ machine: Machine, _ controller: I8042Controller, _ keyboard: inout PS2HIDDriver,
    _ mouse: inout PS2HIDDriver
  ) throws -> [PS2ByteOutcome] {
    var outcomes: [PS2ByteOutcome] = []
    var quiet = 0
    while quiet < 3 {
      let bytes = try controller.poll().get()
      quiet = bytes.isEmpty ? quiet + 1 : 0
      for (port, byte) in bytes {
        clock += 1000
        let outcome =
          port == keyboard.port
          ? try keyboard.received(byte, timestampNanoseconds: clock).get()
          : try mouse.received(byte, timestampNanoseconds: clock).get()
        if outcome != .absorbed { outcomes.append(outcome) }
      }
      machine.wait(microseconds: 2000)
    }
    return outcomes
  }

  func testBothDevicesArePresentedAsHID() throws {
    let machine = try Machine()
    defer { machine.stop() }
    let controller = try I8042Controller(ports: machine, delay: machine)
    XCTAssertEqual(controller.devices[.first], .keyboard)
    guard case .mouse(wheel: true, _)? = controller.devices[.second] else {
      return XCTFail("no wheel mouse on the second port: \(controller.devices)")
    }
    var keys = Listener()
    var pointer = Listener()
    var keyboard = try PS2HIDDriver(
      controller: controller, port: .first, writer: keys.memory.writer(device: 1))
    var mouse = try PS2HIDDriver(
      controller: controller, port: .second, writer: pointer.memory.writer(device: 2))
    XCTAssertEqual(keyboard.device.descriptor.applications.first, HIDUsage(page: 1, id: 6))
    XCTAssertEqual(mouse.device.descriptor.applications.first, HIDUsage(page: 1, id: 2))
    let layout = keyboard.device.descriptor

    // Keys of every encoding the keyboard has: plain, prefixed, the
    // invented shifts around navigation keys, and Pause's long sequence.
    let typed: [(String, UInt32)] = [
      ("a", 0x04), ("z", 0x1d), ("1", 0x1e), ("0", 0x27), ("ret", 0x28), ("esc", 0x29),
      ("spc", 0x2c), ("f1", 0x3a), ("f7", 0x40), ("f12", 0x45), ("shift", 0xe1),
      ("shift_r", 0xe5), ("ctrl", 0xe0), ("ctrl_r", 0xe4), ("alt", 0xe2), ("alt_r", 0xe6),
      ("meta_l", 0xe3), ("meta_r", 0xe7), ("up", 0x52), ("down", 0x51), ("left", 0x50),
      ("right", 0x4f), ("home", 0x4a), ("end", 0x4d), ("pgup", 0x4b), ("pgdn", 0x4e),
      ("insert", 0x49), ("delete", 0x4c), ("kp_enter", 0x58), ("kp_divide", 0x54),
      ("kp_multiply", 0x55), ("kp_5", 0x5d), ("num_lock", 0x53), ("caps_lock", 0x39),
      ("scroll_lock", 0x47), ("print", 0x46), ("pause", 0x48), ("compose", 0x65),
      ("backslash", 0x31), ("less", 0x64), ("grave_accent", 0x35), ("tab", 0x2b),
      ("backspace", 0x2a), ("minus", 0x2d), ("equal", 0x2e), ("semicolon", 0x33),
    ]
    for (code, usage) in typed {
      try machine.key(code, down: true)
      _ = try pump(machine, controller, &keyboard, &mouse)
      try machine.key(code, down: false)
      _ = try pump(machine, controller, &keyboard, &mouse)
      let reports = try keys.events().map { try keysDown($0.report, layout) }
      XCTAssertEqual(reports.first, [usage], code)
      XCTAssertEqual(reports.last, [], code)
      XCTAssertGreaterThanOrEqual(reports.count, 2, code)
    }

    // Eight keys held at once are all reported, and a key that repeats
    // while held is one press.
    let chord = ["a", "s", "d", "f", "j", "k", "l", "shift"]
    for code in chord { try machine.key(code, down: true) }
    try machine.key("a", down: true)
    _ = try pump(machine, controller, &keyboard, &mouse)
    let held = try keys.events().map { try keysDown($0.report, layout) }
    XCTAssertEqual(held.count, chord.count)
    XCTAssertEqual(held.last, [0x04, 0x16, 0x07, 0x09, 0x0d, 0x0e, 0x0f, 0xe1])
    for code in chord { try machine.key(code, down: false) }
    _ = try pump(machine, controller, &keyboard, &mouse)
    XCTAssertEqual(try keys.events().last.map { try keysDown($0.report, layout) }, [])
    XCTAssertTrue(pointer.events().isEmpty)

    // The mouse: motion with screen-down positive, buttons, and the wheel
    // with away-from-the-user positive.
    let shape = mouse.device.descriptor
    func motion(_ event: InputEvent) throws -> [UInt32: Int64] {
      let report = try HIDReport(event.report, kind: .input, descriptor: shape)
      var values: [UInt32: Int64] = [:]
      report.forEachControl(in: shape) { usage, value, _ in values[usage.rawValue] = Int64(value) }
      return values
    }
    let x = HIDUsage(page: 1, id: 0x30).rawValue, y = HIDUsage(page: 1, id: 0x31).rawValue
    let wheel = HIDUsage(page: 1, id: 0x38).rawValue
    func button(_ number: UInt16) -> UInt32 { HIDUsage(page: 9, id: number).rawValue }
    try machine.pointer(dx: 9, dy: -4)
    _ = try pump(machine, controller, &keyboard, &mouse)
    var moved = try pointer.events().map(motion)
    XCTAssertEqual(moved.reduce(0) { $0 + ($1[x] ?? 0) }, 9)
    XCTAssertEqual(moved.reduce(0) { $0 + ($1[y] ?? 0) }, -4)
    try machine.pointer(dx: -300, dy: 200)
    _ = try pump(machine, controller, &keyboard, &mouse)
    moved = try pointer.events().map(motion)
    XCTAssertEqual(moved.reduce(0) { $0 + ($1[x] ?? 0) }, -300)
    XCTAssertEqual(moved.reduce(0) { $0 + ($1[y] ?? 0) }, 200)
    for (name, number) in [("left", 1), ("right", 2), ("middle", 3)] as [(String, UInt16)] {
      try machine.button(name, down: true)
      _ = try pump(machine, controller, &keyboard, &mouse)
      let down = try XCTUnwrap(try pointer.events().map(motion).last)
      XCTAssertEqual((1...5).filter { down[button($0)] == 1 }, [number], name)
      try machine.button(name, down: false)
      _ = try pump(machine, controller, &keyboard, &mouse)
      let up = try XCTUnwrap(try pointer.events().map(motion).last)
      XCTAssertEqual((1...5).filter { up[button($0)] == 1 }, [], name)
    }
    try machine.button("wheel-up", down: true)
    _ = try pump(machine, controller, &keyboard, &mouse)
    XCTAssertEqual(try pointer.events().map(motion).reduce(0) { $0 + ($1[wheel] ?? 0) }, 1)
    try machine.button("wheel-down", down: true)
    try machine.button("wheel-down", down: true)
    _ = try pump(machine, controller, &keyboard, &mouse)
    XCTAssertEqual(try pointer.events().map(motion).reduce(0) { $0 + ($1[wheel] ?? 0) }, -2)
    XCTAssertTrue(keys.events().isEmpty)

    // Lights are accepted while keys keep arriving, and read back.
    var lights = try XCTUnwrap(HIDReportBuilder(.output, reportID: 0, descriptor: layout))
    try lights.set(HIDUsage(page: 8, id: 2), to: 1, descriptor: layout)
    try machine.key("q", down: true)
    try keyboard.device.send(lights.bytes).get()
    XCTAssertEqual(try keyboard.device.read(.output, reportID: 0).get(), lights.bytes)
    _ = try pump(machine, controller, &keyboard, &mouse)
    XCTAssertEqual(try keys.events().map { try keysDown($0.report, layout) }, [[0x14]])
    guard case .failure = mouse.device.send([1]) else {
      return XCTFail("a mouse took an output report")
    }
  }

  func testAKeyWakesTheSystemAndIsNotLost() throws {
    let machine = try Machine()
    defer { machine.stop() }
    let controller = try I8042Controller(ports: machine, delay: machine)
    var keys = Listener()
    var pointer = Listener()
    var keyboard = try PS2HIDDriver(
      controller: controller, port: .first, writer: keys.memory.writer(device: 1))
    var mouse = try PS2HIDDriver(
      controller: controller, port: .second, writer: pointer.memory.writer(device: 2))
    let layout = keyboard.device.descriptor
    try machine.key("shift", down: true)
    _ = try pump(machine, controller, &keyboard, &mouse)
    XCTAssertEqual(keys.events().count, 1)

    // Asleep with only the keyboard armed: the mouse is switched off.
    try controller.suspend(wake: [.first]).get()
    guard case .failure(.invalidRequest) = controller.replugged(.second) else {
      return XCTFail("a sleeping controller took a request")
    }
    try machine.key("shift", down: false)
    try machine.key("w", down: true)
    machine.wait(microseconds: 50_000)

    XCTAssertEqual(try controller.resume().get(), [])
    // What was held before the sleep is let go, then the wake key arrives.
    XCTAssertNotEqual(keyboard.resumed(timestampNanoseconds: clock), .absorbed)
    _ = mouse.resumed(timestampNanoseconds: clock)
    _ = try pump(machine, controller, &keyboard, &mouse)
    let woke = try keys.events().map { try keysDown($0.report, layout) }
    XCTAssertEqual(woke.first, [])
    XCTAssertEqual(woke.last, [0x1a])
    // Both devices work as before.
    try machine.pointer(dx: 5, dy: 5)
    try machine.key("w", down: false)
    _ = try pump(machine, controller, &keyboard, &mouse)
    XCTAssertEqual(try keys.events().last.map { try keysDown($0.report, layout) }, [])
    XCTAssertFalse(pointer.events().isEmpty)
  }

  /// Benchmark: the port accesses a key costs do not grow with the number
  /// of keys typed before it.
  func testKeyCostStaysFlat() throws {
    let machine = try Machine()
    defer { machine.stop() }
    let controller = try I8042Controller(ports: machine, delay: machine)
    var keys = Listener()
    var pointer = Listener()
    var keyboard = try PS2HIDDriver(
      controller: controller, port: .first, writer: keys.memory.writer(device: 1))
    var mouse = try PS2HIDDriver(
      controller: controller, port: .second, writer: pointer.memory.writer(device: 2))
    var costs: [Int] = []
    for round in 0..<400 {
      let before = machine.exchanges
      try machine.key(round % 2 == 0 ? "a" : "up", down: true)
      _ = try pump(machine, controller, &keyboard, &mouse)
      try machine.key(round % 2 == 0 ? "a" : "up", down: false)
      _ = try pump(machine, controller, &keyboard, &mouse)
      costs.append(machine.exchanges - before)
      XCTAssertEqual(keys.events().count, 2)
    }
    let early = costs[..<100].reduce(0, +), late = costs[300...].reduce(0, +)
    print("a key press and release: \(late / 100) port accesses and waits")
    XCTAssertLessThanOrEqual(late * 10, early * 11)
  }
}
