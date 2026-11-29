import Foundation
import KCore
import TarwinDevice
import TarwinFirmware
import XCTest

private struct Blob: ByteSource {
  let bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ p: UInt64) -> UInt8 { bytes[Int(p)] }
}

private func cells(_ values: UInt32...) -> [UInt8] {
  values.flatMap { v in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) } }
}

private func strings(_ values: String...) -> [UInt8] { values.flatMap { Array($0.utf8) + [0] } }

/// A flattened device tree written node by node.
private struct Tree {
  var body: [UInt8] = [], names: [UInt8] = []
  mutating func pad() { while body.count % 4 != 0 { body.append(0) } }
  mutating func begin(_ name: String, _ properties: [(String, [UInt8])] = []) {
    body += cells(1) + name.utf8 + [0]
    pad()
    for (name, value) in properties { prop(name, value) }
  }
  mutating func end() { body += cells(2) }
  mutating func prop(_ name: String, _ value: [UInt8]) {
    body += cells(3, UInt32(value.count), UInt32(names.count)) + value
    names += Array(name.utf8) + [0]
    pad()
  }
  mutating func node(_ name: String, _ properties: [(String, [UInt8])]) {
    begin(name, properties)
    end()
  }
  func blob() -> Blob {
    let structure = body + cells(9)
    let stringsAt = 56 + structure.count
    return Blob(
      bytes: cells(
        0xd00d_feed, UInt32(stringsAt + names.count), 56, UInt32(stringsAt), 40, 17, 16, 0,
        UInt32(names.count), UInt32(structure.count)) + Array(repeating: 0, count: 16) + structure
        + names)
  }
}

/// Device trees shaped like the ones boards really carry (Tarwin.md section
/// 19.1): buses whose children are not memory, a controller that is a bus,
/// processors. The inventory has to describe such a machine, not refuse it.
final class FirmwareBoardTreeTests: XCTestCase {
  private func root() -> Tree {
    var t = Tree()
    t.begin(
      "",
      [
        ("#address-cells", cells(2)), ("#size-cells", cells(2)),
        ("compatible", strings("acme,board")), ("interrupt-parent", cells(7)),
      ])
    return t
  }

  private func named(_ nodes: [FirmwarePlatformNode]?, _ path: String) -> FirmwarePlatformNode? {
    nodes?.first { $0.path == Array(path.utf8) }
  }

  func testProcessorsAreInventoriedWithoutRegistersAndBelongToTheKernel() throws {
    var t = root()
    t.begin("cpus", [("#address-cells", cells(1)), ("#size-cells", cells(0))])
    for cpu in 0..<2 as Range<UInt32> {
      t.node(
        "cpu@\(cpu)",
        [
          ("device_type", strings("cpu")), ("compatible", strings("arm,cortex-a57")),
          ("reg", cells(cpu)),
        ])
    }
    t.end()
    t.node("uart@9000000", [("compatible", strings("arm,pl011")), ("reg", cells(0, 0x900_0000, 0, 0x1000))])
    t.end()
    let blob = t.blob()
    let nodes = try XCTUnwrap(firmwarePlatformNodes(blob))
    XCTAssertEqual(nodes.count, 3)
    let cpu = try XCTUnwrap(named(nodes, "/cpus/cpu@1"))
    XCTAssertTrue(cpu.isProcessor)
    XCTAssertEqual(cpu.registers, [])
    let uart = try XCTUnwrap(named(nodes, "/uart@9000000"))
    XCTAssertFalse(uart.isProcessor)
    XCTAssertEqual(uart.registers, [DeviceRange(base: 0x900_0000, length: 0x1000)])
    let controllers = try XCTUnwrap(firmwareInterruptControllers(blob, nodes))
    let interruptMaps = try XCTUnwrap(FirmwareInterruptMapSet(blob))
    XCTAssertTrue(
      MachineFirmwareDevice(
        deviceTree: cpu, source: blob, controllers: controllers, interruptMaps: interruptMaps)
        .kernelOwned)
    XCTAssertFalse(
      MachineFirmwareDevice(
        deviceTree: uart, source: blob, controllers: controllers, interruptMaps: interruptMaps)
        .kernelOwned)
  }

  func testAControllerWithRangesTranslatesItsChildren() throws {
    var t = root()
    t.begin(
      "intc@8000000",
      [
        ("compatible", strings("arm,gic-v3")), ("phandle", cells(7)), ("interrupt-controller", []),
        ("#interrupt-cells", cells(3)), ("#address-cells", cells(2)), ("#size-cells", cells(2)),
        ("ranges", []),
        ("reg", cells(0, 0x800_0000, 0, 0x1_0000, 0, 0x80a_0000, 0, 0xf6_0000)),
      ])
    t.node(
      "its@8080000",
      [("compatible", strings("arm,gic-v3-its")), ("reg", cells(0, 0x808_0000, 0, 0x2_0000))])
    t.end()
    // The same with a real offset, through a bus that is not a simple-bus.
    t.begin(
      "mfd@a000000",
      [
        ("compatible", strings("acme,multi")), ("#address-cells", cells(1)),
        ("#size-cells", cells(1)), ("ranges", cells(0, 0, 0xa00_0000, 0x1_0000)),
      ])
    t.node("timer@100", [("compatible", strings("acme,timer")), ("reg", cells(0x100, 0x40))])
    t.end()
    t.end()
    let nodes = try XCTUnwrap(firmwarePlatformNodes(t.blob()))
    XCTAssertEqual(
      named(nodes, "/intc@8000000/its@8080000")?.registers,
      [DeviceRange(base: 0x808_0000, length: 0x2_0000)])
    XCTAssertEqual(
      named(nodes, "/mfd@a000000/timer@100")?.registers,
      [DeviceRange(base: 0xa00_0100, length: 0x40)])
  }

  func testChildrenOfABusWithoutRangesHaveBusAddressesNotRegisters() throws {
    var t = root()
    t.begin(
      "i2c@9040000",
      [
        ("compatible", strings("acme,i2c")), ("reg", cells(0, 0x904_0000, 0, 0x1000)),
        ("#address-cells", cells(1)), ("#size-cells", cells(0)),
      ])
    t.node("touch@2c", [("compatible", strings("hid-over-i2c")), ("reg", cells(0x2c))])
    t.end()
    // A host bridge's functions are named by three cells and found through
    // configuration space, and a bus that states no mapping maps nothing:
    // an address below it must never be read as a physical one.
    t.begin(
      "pcie@10000000",
      [
        ("compatible", strings("pci-host-ecam-generic")), ("device_type", strings("pci")),
        ("#address-cells", cells(3)), ("#size-cells", cells(2)),
        ("reg", cells(0x40, 0x1000_0000, 0, 0x1000_0000)),
        ("ranges", cells(0x200_0000, 0, 0x1000_0000, 0, 0x1000_0000, 0, 0x2eff_0000)),
      ])
    t.node("nic@1,0", [("compatible", strings("pci1af4,1000")), ("reg", cells(0x800, 0, 0, 0, 0))])
    t.end()
    t.begin(
      "opaque", [("compatible", strings("acme,opaque")), ("#address-cells", cells(2)), ("#size-cells", cells(2))])
    t.node("inner@8000000", [("compatible", strings("acme,inner")), ("reg", cells(0, 0x800_0000, 0, 0x1000))])
    t.end()
    t.end()
    let blob = t.blob()
    let nodes = try XCTUnwrap(firmwarePlatformNodes(blob))
    XCTAssertEqual(named(nodes, "/i2c@9040000")?.registers, [DeviceRange(base: 0x904_0000, length: 0x1000)])
    XCTAssertEqual(named(nodes, "/i2c@9040000/touch@2c")?.registers, [])
    XCTAssertEqual(named(nodes, "/pcie@10000000/nic@1,0")?.registers, [])
    XCTAssertEqual(named(nodes, "/opaque/inner@8000000")?.registers, [])
    // None of them is a virtio transport the kernel may probe.
    XCTAssertEqual(firmwareVirtioMmio(blob)?.count, 0)
  }

  func testABusAddressThatIsNotWholeCellsRejectsTheTree() {
    var t = root()
    t.begin("cpus", [("#address-cells", cells(1)), ("#size-cells", cells(0))])
    t.node("cpu@0", [("device_type", strings("cpu")), ("compatible", strings("riscv")), ("reg", [0, 0])])
    t.end()
    t.end()
    XCTAssertNil(firmwarePlatformNodes(t.blob()))
  }

  func testARegisterBelowAMappedBusThatNoRangeCoversStillRejectsTheTree() {
    var t = root()
    t.begin(
      "mfd@a000000",
      [
        ("compatible", strings("acme,multi")), ("#address-cells", cells(1)),
        ("#size-cells", cells(1)), ("ranges", cells(0, 0, 0xa00_0000, 0x1000)),
      ])
    t.node("timer@2000", [("compatible", strings("acme,timer")), ("reg", cells(0x2000, 0x40))])
    t.end()
    t.end()
    XCTAssertNil(firmwarePlatformNodes(t.blob()))
  }

  // MARK: the trees an emulator generates

  private func emulatorTree(_ binary: String, _ machine: String, _ more: [String] = []) throws -> Blob {
    let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
    guard
      let path = folders.map({ String($0) + "/" + binary }).first(where: {
        FileManager.default.isExecutableFile(atPath: $0)
      })
    else { throw XCTSkip("\(binary) is not installed") }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-device-\(UUID().uuidString).dtb")
    defer { try? FileManager.default.removeItem(at: file) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["-machine", "\(machine),dumpdtb=\(file.path)", "-display", "none"] + more
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    guard let data = try? Data(contentsOf: file) else {
      throw XCTSkip("\(binary) cannot dump the \(machine) device tree")
    }
    // The dump is padded to a megabyte; the tree says how long it is.
    let bytes = Array(data)
    guard bytes.count >= 8 else { throw XCTSkip("\(binary) wrote no tree") }
    let total = bytes[4..<8].reduce(0) { $0 << 8 | Int($1) }
    return Blob(bytes: Array(bytes.prefix(max(total, 8))))
  }

  /// The machine's devices as the registry would take them: every serial
  /// port, clock and virtio transport usable with decoded interrupts,
  /// processors and interrupt controllers the kernel's.
  private func machine(_ blob: Blob) throws -> [(path: String, device: MachineFirmwareDevice)] {
    let nodes = try XCTUnwrap(firmwarePlatformNodes(blob), "the inventory refuses the tree")
    let controllers = try XCTUnwrap(firmwareInterruptControllers(blob, nodes))
    let interruptMaps = try XCTUnwrap(FirmwareInterruptMapSet(blob))
    return nodes.map {
      (
        String(decoding: $0.path, as: UTF8.self),
        MachineFirmwareDevice(
          deviceTree: $0, source: blob, controllers: controllers, interruptMaps: interruptMaps)
      )
    }
  }

  private func checkArm(_ blob: Blob) throws {
    let devices = try machine(blob)
    let transports = try XCTUnwrap(firmwareVirtioMmio(blob))
    XCTAssertEqual(transports.count, devices.filter { $0.path.hasPrefix("/virtio_mmio@") }.count)
    XCTAssertGreaterThan(transports.count, 0)
    for (path, device) in devices where path.hasPrefix("/virtio_mmio@") || path.hasPrefix("/pl0") {
      XCTAssertFalse(device.kernelOwned || device.unusable, path)
      XCTAssertEqual(device.memory.count, 1, path)
      XCTAssertEqual(device.interrupts.count, 1, path)
    }
    let controller = try XCTUnwrap(devices.first { $0.path.hasPrefix("/intc@") })
    XCTAssertTrue(controller.device.kernelOwned)
    // The controller's child (the MSI frame or the ITS) lies in the
    // controller's own aperture space, translated to a physical range.
    let child = try XCTUnwrap(devices.first { $0.path.hasPrefix("/intc@") && $0.path.dropFirst(6).contains("/") })
    XCTAssertEqual(child.device.memory.count, 1)
    let cpus = devices.filter { $0.path.hasPrefix("/cpus/cpu@") }
    XCTAssertGreaterThan(cpus.count, 0)
    for cpu in cpus {
      XCTAssertTrue(cpu.device.kernelOwned)
      XCTAssertEqual(cpu.device.memory, [])
    }
    let bridge = try XCTUnwrap(devices.first { $0.path.hasPrefix("/pcie@") })
    XCTAssertEqual(bridge.device.memory.count, 1)
  }

  func testTheArmVirtualBoardsTreeIsInventoried() throws {
    try checkArm(try emulatorTree("qemu-system-aarch64", "virt"))
  }

  func testTheArmVirtualBoardsTreeWithAGICv3IsInventoried() throws {
    try checkArm(
      try emulatorTree("qemu-system-aarch64", "virt,gic-version=3", ["-cpu", "cortex-a57", "-smp", "4"]))
  }

  func testTheRiscVVirtualBoardsTreeIsInventoried() throws {
    let blob = try emulatorTree("qemu-system-riscv64", "virt", ["-smp", "2"])
    let devices = try machine(blob)
    let transports = try XCTUnwrap(firmwareVirtioMmio(blob))
    XCTAssertGreaterThan(transports.count, 0)
    for (path, device) in devices
    where path.hasPrefix("/soc/virtio_mmio@") || path.hasPrefix("/soc/uart@") || path.hasPrefix("/soc/rtc@") {
      XCTAssertFalse(device.kernelOwned || device.unusable, path)
      XCTAssertEqual(device.memory.count, 1, path)
      XCTAssertEqual(device.interrupts.count, 1, path)
    }
    let cpus = devices.filter { $0.path.hasPrefix("/cpus/cpu@") && !$0.path.hasSuffix("/interrupt-controller") }
    XCTAssertEqual(cpus.count, 2)
    for cpu in cpus { XCTAssertTrue(cpu.device.kernelOwned) }
    XCTAssertTrue(try XCTUnwrap(devices.first { $0.path.hasPrefix("/soc/plic@") }).device.kernelOwned)
  }
}
