import Foundation
import PlatformDevices
import RealTimeClockDriver
import TarwinDeviceKit
import XCTest

/// A QEMU machine: its own firmware description is the reference input, and
/// under the qtest accelerator its device models answer at the addresses the
/// enumeration reports.
final class Machine: @unchecked Sendable {
  struct Failure: Error { let reason: String }
  private let process = Process(), input = Pipe(), output = Pipe()

  static func locate(_ name: String, variable: String) throws -> String {
    let environment = ProcessInfo.processInfo.environment
    if let chosen = environment[variable] { return chosen }
    for folder in (environment["PATH"] ?? "").split(separator: ":") {
      let candidate = String(folder) + "/" + name
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    throw XCTSkip("\(name) is not installed; set \(variable)")
  }

  /// The device tree QEMU generates for `machine`.
  static func deviceTree(binary: String, machine: String) throws -> [UInt8] {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      "platform-\(UUID().uuidString).dtb")
    defer { try? FileManager.default.removeItem(at: file) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments = ["-machine", "\(machine),dumpdtb=\(file.path)", "-display", "none"]
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard let data = try? Data(contentsOf: file) else {
      throw XCTSkip("\(binary) cannot dump the \(machine) device tree")
    }
    return Array(data)
  }

  init(binary: String, arguments: [String]) throws {
    process.executableURL = URL(fileURLWithPath: binary)
    process.arguments =
      arguments + [
        "-accel", "qtest", "-display", "none", "-nodefaults", "-monitor", "none", "-serial", "none",
        "-qtest", "stdio", "-qtest-log", "none", "-rtc", "clock=vm",
      ]
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    guard (try? command("clock_step 0")) != nil else {
      stop()
      throw XCTSkip("\(binary) has no qtest accelerator")
    }
  }
  deinit { stop() }
  func stop() {
    if process.isRunning {
      process.terminate()
      process.waitUntilExit()
    }
  }

  @discardableResult func command(_ line: String) throws -> String {
    try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
    var bytes = [UInt8]()
    while bytes.count < 4096 {
      guard let byte = try output.fileHandleForReading.read(upToCount: 1)?.first else {
        throw Failure(reason: "qtest closed during: " + line)
      }
      if byte == 10 {
        let reply = String(decoding: bytes, as: UTF8.self)
        if reply == "OK" { return "" }
        guard reply.hasPrefix("OK ") else { throw Failure(reason: line + ": " + reply) }
        return String(reply.dropFirst(3))
      }
      bytes.append(byte)
    }
    throw Failure(reason: "unterminated qtest reply")
  }
  func number(_ line: String) throws -> UInt64 {
    let reply = try command(line)
    guard reply.hasPrefix("0x"), let value = UInt64(reply.dropFirst(2), radix: 16) else {
      throw Failure(reason: "not a number: " + reply)
    }
    return value
  }

  /// A file of the PC firmware-configuration device, read through its ports.
  func firmwareFile(_ name: String) throws -> [UInt8] {
    func bytes(_ count: Int) throws -> [UInt8] {
      try (0..<count).map { _ in UInt8(try number("inb 0x511")) }
    }
    func big(_ bytes: ArraySlice<UInt8>) -> Int { bytes.reduce(0) { $0 << 8 | Int($1) } }
    try command("outw 0x510 0x19")
    let count = big(try bytes(4)[...])
    for _ in 0..<min(count, 256) {
      let entry = try bytes(64)
      let label = String(decoding: entry[8...].prefix { $0 != 0 }, as: UTF8.self)
      if label == name {
        try command("outw 0x510 \(big(entry[4..<6]))")
        return try bytes(big(entry[0..<4]))
      }
    }
    throw Failure(reason: "no firmware file " + name)
  }
}

struct MachineRegisters: MmioRegisterBackend {
  let machine: Machine
  let base: UInt64
  let byteCount: UInt64
  func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering) -> Result<
    UInt64, DriverError
  > {
    let verb = [1: "readb", 2: "readw", 4: "readl", 8: "readq"][width.rawValue]!
    guard let value = try? machine.number("\(verb) \(base + offset)") else {
      return .failure(.deviceRemoved)
    }
    return .success(value)
  }
  func store(offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering)
    -> Result<Void, DriverError>
  {
    let verb = [1: "writeb", 2: "writew", 4: "writel", 8: "writeq"][width.rawValue]!
    guard (try? machine.command("\(verb) \(base + offset) \(value)")) != nil else {
      return .failure(.deviceRemoved)
    }
    return .success(())
  }
}

struct MachinePorts: PortIoBackend {
  let machine: Machine
  func load8(port: UInt16) -> Result<UInt8, DriverError> {
    guard let value = try? machine.number("inb \(port)") else { return .failure(.deviceRemoved) }
    return .success(UInt8(value))
  }
  func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError> {
    guard (try? machine.command("outb \(port) \(value)")) != nil else {
      return .failure(.deviceRemoved)
    }
    return .success(())
  }
}

/// The machine as ACPI methods see it: memory and ports. PCI configuration
/// space is refused, so whatever depends on it shows up as a diagnostic.
struct MachineHost: AMLHost {
  let machine: Machine
  func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? {
    let verbs: [Int: String] =
      space == 0
      ? [1: "readb", 2: "readw", 4: "readl", 8: "readq"] : [1: "inb", 2: "inw", 4: "inl"]
    guard space <= 1, let verb = verbs[bytes] else { return nil }
    return try? machine.number("\(verb) \(address)")
  }
  func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64) -> Bool {
    let verbs: [Int: String] =
      space == 0
      ? [1: "writeb", 2: "writew", 4: "writel", 8: "writeq"] : [1: "outb", 2: "outw", 4: "outl"]
    guard space <= 1, let verb = verbs[bytes] else { return false }
    return (try? machine.command("\(verb) \(address) \(value)")) != nil
  }
  func supportsInterface(_ name: [UInt8]) -> Bool { false }
  func wait(microseconds: UInt64) -> Bool {
    let (nanoseconds, overflow) = microseconds.multipliedReportingOverflow(by: 1000)
    guard !overflow else { return false }
    return (try? machine.command("clock_step \(nanoseconds)")) != nil
  }
}

final class MachineTests: XCTestCase {
  private func identity(_ value: String) -> MatchDictionary {
    MatchDictionary(forms: [("dt.compatible", .scalar(.string(value)))], score: 100)!
  }
  private func memory(_ node: PlatformNode) throws -> (base: UInt64, length: UInt64) {
    for case .memory(let base, let length) in node.resources { return (base, length) }
    throw XCTSkip("node has no register block")
  }

  func testTheArmVirtualBoardsTreeLeadsToAWorkingClock() throws {
    let binary = try Machine.locate("qemu-system-aarch64", variable: "TARWIN_QEMU_AARCH64")
    let blob = try Machine.deviceTree(binary: binary, machine: "virt")
    let inventory = try platformInventory(.deviceTree(blob)).get()
    let found = inventory.candidates(for: identity(PL031Clock.deviceTreeCompatible))
    XCTAssertEqual(found.count, 1)
    let clock = try XCTUnwrap(found.first)
    // The board lists the PrimeCell fallback after the device's own name.
    XCTAssertEqual(clock.rank, 0)
    XCTAssertEqual(inventory.candidates(for: identity("arm,primecell")).first { $0.node.path == clock.node.path }?.rank, 1)
    XCTAssertTrue(clock.node.resources.contains { if case .interruptCells = $0 { true } else { false } })
    let transports = inventory.nodes(answeringTo: "virtio,mmio")
    XCTAssertGreaterThan(transports.count, 1)
    XCTAssertEqual(Set(transports.map(\.path)).count, transports.count)

    // The device models answer where the enumeration says they are.
    let machine = try Machine(binary: binary, arguments: ["-machine", "virt", "-cpu", "cortex-a57"])
    for transport in transports {
      let block = try memory(transport)
      XCTAssertEqual(try machine.number("readl \(block.base)"), 0x7472_6976, transport.path)
    }
    let block = try memory(clock.node)
    var driver = try XCTUnwrap(
      PL031Clock(backend: MachineRegisters(machine: machine, base: block.base, byteCount: block.length)))
    let before = try driver.now().get()
    try machine.command("clock_step 5000000000")
    let after = try driver.now().get()
    XCTAssertEqual(after.seconds - before.seconds, 5)
  }

  func testTheRiscVVirtualBoardsTreeLeadsToAWorkingClock() throws {
    let binary = try Machine.locate("qemu-system-riscv64", variable: "TARWIN_QEMU_RV64")
    let blob = try Machine.deviceTree(binary: binary, machine: "virt")
    let inventory = try platformInventory(.deviceTree(blob)).get()
    let found = inventory.candidates(for: identity(GoldfishClock.deviceTreeCompatible))
    XCTAssertEqual(found.count, 1)
    let clock = try XCTUnwrap(found.first?.node)
    XCTAssertNotNil(clock.parentPath)
    let machine = try Machine(binary: binary, arguments: ["-machine", "virt"])
    let block = try memory(clock)
    var driver = try XCTUnwrap(
      GoldfishClock(backend: MachineRegisters(machine: machine, base: block.base, byteCount: block.length)))
    let before = try driver.now().get()
    try machine.command("clock_step 3000000000")
    let after = try driver.now().get()
    XCTAssertEqual(after.seconds - before.seconds, 3)
  }

  /// QEMU hands its ACPI tables to firmware as one file of tables end to end.
  static func definitionBlocks(_ file: [UInt8]) -> [[UInt8]] {
    var blocks: [[UInt8]] = [], others: [[UInt8]] = []
    var at = 0
    while at + 36 <= file.count {
      let length = Int(file[at + 4]) | Int(file[at + 5]) << 8 | Int(file[at + 6]) << 16
      guard length >= 36, at + length <= file.count else { break }
      var table = Array(file[at..<at + length])
      // QEMU leaves the checksums for the firmware's table loader to fill in.
      table[9] = 0
      table[9] = 0 &- table.reduce(0, &+)
      switch String(decoding: table[0..<4], as: UTF8.self) {
      case "DSDT": blocks.insert(table, at: 0)
      case "SSDT": others.append(table)
      default: break
      }
      // Tables are padded to an alignment; skip the zeros between them.
      at += length
      while at < file.count, file[at] == 0 { at += 1 }
    }
    return blocks + others
  }

  private func pcClock(machineType: String) throws {
    let binary = try Machine.locate("qemu-system-x86_64", variable: "TARWIN_QEMU_X64")
    let machine = try Machine(binary: binary, arguments: ["-machine", machineType, "-m", "64"])
    let blocks = Self.definitionBlocks(try machine.firmwareFile("etc/acpi/tables"))
    XCTAssertFalse(blocks.isEmpty)
    let inventory = try platformInventory(
      .acpi(definitionBlocks: blocks), host: MachineHost(machine: machine)
    ).get()
    // Everything the firmware wrote loaded, and the only objects left out
    // are ones that needed PCI configuration space.
    for diagnostic in inventory.diagnostics {
      guard case .regionRefused = diagnostic.error else {
        XCTFail("\(diagnostic.subject): \(diagnostic.error)")
        continue
      }
    }
    let dictionary = MatchDictionary(
      forms: [("acpi.hid", .scalar(.string(MC146818Clock.acpiHardwareID)))], score: 100)!
    let found = inventory.candidates(for: dictionary)
    XCTAssertEqual(found.count, 1)
    let clock = try XCTUnwrap(found.first?.node)
    // The clock hangs below the PCI host bridge the same tables describe.
    var ancestor = clock.parentPath
    var bridges = 0
    while let path = ancestor, let node = inventory.node(at: path) {
      if node.identities.contains("PNP0A03") { bridges += 1 }
      ancestor = node.parentPath
    }
    XCTAssertEqual(bridges, 1)
    var base: UInt16?
    for case .ports(let first, let length) in clock.resources where length >= 2 { base = first }
    XCTAssertTrue(clock.resources.contains { if case .interrupt(8, _, _, _) = $0 { true } else { false } })
    let index = try XCTUnwrap(base)
    var driver = try XCTUnwrap(
      MC146818Clock(
        ports: MachinePorts(machine: machine), indexPort: index, dataPort: index + 1,
        centuryRegister: nil))
    let before = try driver.now().get()
    try machine.command("clock_step 4000000000")
    let after = try driver.now().get()
    XCTAssertEqual(after.seconds - before.seconds, 4)
  }

  func testThePCsNamespaceLeadsToAWorkingClock() throws { try pcClock(machineType: "pc") }
  func testTheQ35NamespaceLeadsToAWorkingClock() throws { try pcClock(machineType: "q35") }
}
