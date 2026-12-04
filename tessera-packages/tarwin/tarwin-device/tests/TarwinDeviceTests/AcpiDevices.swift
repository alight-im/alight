import TarwinFirmware
import TarwinDevice
import XCTest

/// Section 19.1: the firmware-described devices of an ACPI namespace, with
/// identity, resources, power capabilities and parent.
final class AcpiDeviceTests: XCTestCase {
  private let platform: UInt64 = 0xfed4_0000

  private func machine(uartPresent: Bool) -> TestAcpi {
    var acpi = acpiLoaded(acpiMachineTable)
    if uartPresent { acpi.host.poke(space: AcpiRegionSpace.systemMemory, platform, 1) }
    return acpi
  }

  private func device(_ devices: [AcpiDevice], _ path: String) -> AcpiDevice? {
    devices.first { $0.path == acpiText(path) }
  }

  func testInventoryListsPresentAndFunctioningDevicesParentsFirst() {
    var acpi = machine(uartPresent: true)
    let devices = acpi.devices()
    XCTAssertEqual(
      devices.map { String(decoding: $0.path, as: UTF8.self) },
      [
        "\\_SB_.PCI0", "\\_SB_.PCI0.NIC0", "\\_SB_.PCI0.BRG0", "\\_SB_.PCI0.BRG0.SSD0",
        "\\_SB_.UAR0", "\\_SB_.HPET", "\\_SB_.VIO0", "\\_SB_.BUS0", "\\_SB_.BUS0.KID1",
        "\\_SB_.BAD0", "\\_SB_.BADP",
      ])
    // The status method reads hardware: without the UART it is not listed.
    var without = machine(uartPresent: false)
    XCTAssertNil(device(without.devices(), "\\_SB_.UAR0"))
  }

  func testInventoryCarriesIdentityResourcesPowerAndParent() throws {
    var acpi = machine(uartPresent: true)
    let devices = acpi.devices()

    let root = try XCTUnwrap(device(devices, "\\_SB_.PCI0"))
    XCTAssertEqual(root.hardwareID, acpiText("PNP0A08"))
    XCTAssertEqual(root.compatibleIDs, [acpiText("PNP0A03")])
    XCTAssertEqual(root.pciRoot, AcpiPciRoot(segment: 1, bus: 0x20))
    XCTAssertEqual(root.dmaCoherent, true)
    XCTAssertNil(root.parent)
    XCTAssertFalse(root.faulted)
    XCTAssertEqual(
      root.resources,
      [
        .address(kind: .bus, base: 0x20, length: 0x20, translation: 0, produced: true),
        .io(base: 0xcf8, length: 8),
        .address(kind: .io, base: 0x1000, length: 0xf000, translation: 0, produced: true),
        .address(
          kind: .memory, base: 0xc000_0000, length: 0x3ec0_0000, translation: 0, produced: true),
        .address(
          kind: .memory, base: 0x8_0000_0000, length: 0x8_0000_0000, translation: 0,
          produced: true),
      ])
    // Windows a bridge forwards are not memory the bridge itself decodes.
    XCTAssertTrue(root.memory.isEmpty)

    let nic = try XCTUnwrap(device(devices, "\\_SB_.PCI0.NIC0"))
    XCTAssertEqual(nic.parent, root.node)
    XCTAssertEqual(nic.address, 0x0003_0001)
    XCTAssertTrue(nic.wakeCapable)
    XCTAssertEqual(nic.powerStates, 0b1001)
    XCTAssertNil(nic.resources)
    XCTAssertNil(nic.pciRoot)

    let uart = try XCTUnwrap(device(devices, "\\_SB_.UAR0"))
    XCTAssertEqual(uart.hardwareID, acpiText("PNP0501"))
    XCTAssertEqual(uart.uniqueID, acpiText("3"))
    XCTAssertEqual(
      uart.resources,
      [
        .io(base: 0x3f8, length: 8),
        .interrupt(
          AcpiInterruptResource(
            number: 4, levelTriggered: false, activeLow: false, shared: false, wakeCapable: false)
        ),
      ])
    XCTAssertFalse(uart.wakeCapable)
    XCTAssertEqual(uart.powerStates, 0b0001)

    // The resource template is built by a method at evaluation time.
    let timer = try XCTUnwrap(device(devices, "\\_SB_.HPET"))
    XCTAssertEqual(timer.memory.map { [$0.base, $0.length] }, [[0xfed0_0000, 0x400]])
    XCTAssertEqual(timer.interrupts.map(\.number), [0x28, 0x29])
    XCTAssertTrue(timer.interrupts.allSatisfy { $0.levelTriggered && $0.activeLow && $0.shared })

    let console = try XCTUnwrap(device(devices, "\\_SB_.VIO0"))
    XCTAssertEqual(console.hardwareID, acpiText("LNRO0005"))
    XCTAssertEqual(console.uniqueID, acpiText("virtio-console"))
    XCTAssertEqual(console.dmaCoherent, false)
    XCTAssertEqual(console.memory.map { [$0.base, $0.length] }, [[0x100_0000_0000, 0x1000]])
    XCTAssertEqual(console.interrupts.map(\.number), [0x30])
    XCTAssertEqual(console.powerStates, 0b0101)
    XCTAssertEqual(
      console.properties,
      [
        AcpiDeviceProperty(key: acpiText("clock-frequency"), value: .integer(1_000_000)),
        AcpiDeviceProperty(key: acpiText("pin-count"), value: .integer(4)),
        AcpiDeviceProperty(key: acpiText("blob"), value: .buffer([0xaa, 0x55])),
        AcpiDeviceProperty(
          key: acpiText("nested"),
          value: .package([.integer(1), .string(acpiText("x")), .buffer([0])])),
        AcpiDeviceProperty(key: acpiText("self-reference"), value: .reference(console.node)),
      ])
    // A descriptor the inventory does not interpret is kept, not dropped.
    XCTAssertEqual(console.resources?.last, .other(large: true, type: 0x0c))

    let child = try XCTUnwrap(device(devices, "\\_SB_.BUS0.KID1"))
    XCTAssertEqual(child.parent, device(devices, "\\_SB_.BUS0")?.node)
    XCTAssertFalse(try XCTUnwrap(device(devices, "\\_SB_.BUS0")).status.present)
  }

  func testDeviceWithFailingDescriptionIsMarkedAndHasNoResources() throws {
    var acpi = machine(uartPresent: false)
    let devices = acpi.devices()
    let broken = try XCTUnwrap(device(devices, "\\_SB_.BAD0"))
    XCTAssertTrue(broken.faulted)
    XCTAssertNil(broken.resources)
    XCTAssertEqual(broken.hardwareID, acpiText("TEST0005"))
    XCTAssertEqual(devices.filter(\.faulted).count, 2)

    let malformed = try XCTUnwrap(device(devices, "\\_SB_.BADP"))
    XCTAssertTrue(malformed.faulted)
    XCTAssertTrue(malformed.properties.isEmpty)
    XCTAssertEqual(malformed.hardwareID, acpiText("TEST0006"))
  }

  func testInitializationRunsEachPresentDeviceOnceInTreeOrder() throws {
    var acpi = machine(uartPresent: true)
    XCTAssertEqual(acpi.initialize(), 0)
    let order = try XCTUnwrap(acpi.lookup(acpiText("\\ORDR")))
    // \_SB, the PCI root, the UART, and the child of the functioning bus;
    // never the absent device, its child, or the absent-but-functioning bus.
    XCTAssertEqual(acpiRender(&acpi, acpi.evaluate(order)), "sSPUC")
  }

  func testPciConfigRegionAddressesTheFunctionTheNamespaceDescribes() throws {
    var acpi = machine(uartPresent: false)
    func function(_ bus: UInt32, _ device: UInt32, _ function: UInt32) -> UInt32 {
      1 << 16 | bus << 8 | device << 3 | function
    }
    let config = AcpiRegionSpace.pciConfig
    // NIC0 is device 3 function 1 on the root's base bus of segment 1.
    acpi.host.poke(space: config, function: function(0x20, 3, 1), 0, 0xf4)
    acpi.host.poke(space: config, function: function(0x20, 3, 1), 1, 0x1a)
    let vendor = try XCTUnwrap(acpi.lookup(acpiText("\\_SB.PCI0.NIC0.VEND")))
    XCTAssertEqual(acpiRender(&acpi, acpi.evaluate(vendor)), "i1af4")

    // SSD0 sits behind BRG0 (device 0x1c): its bus is the bridge's
    // secondary bus, read from the bridge's own configuration space.
    let behind = try XCTUnwrap(acpi.lookup(acpiText("\\_SB.PCI0.BRG0.SSD0.IDS1")))
    XCTAssertEqual(
      acpiRender(&acpi, acpi.evaluate(behind)), "e", "a non-bridge has no bus behind it")
    acpi.host.poke(space: config, function: function(0x20, 0x1c, 0), 0x0e, 0x01)
    acpi.host.poke(space: config, function: function(0x20, 0x1c, 0), 0x19, 0x21)
    acpi.host.poke(space: config, function: function(0x21, 0, 0), 0, 0x86)
    acpi.host.poke(space: config, function: function(0x21, 0, 0), 1, 0x80)
    XCTAssertEqual(acpiRender(&acpi, acpi.evaluate(behind)), "i8086")

    // A region in the root bridge is the host bridge function.
    acpi.host.poke(space: config, function: function(0x20, 0, 0), 0x40, 0x5c)
    let host = try XCTUnwrap(acpi.lookup(acpiText("\\_SB.PCI0.HB40")))
    XCTAssertEqual(acpiRender(&acpi, acpi.evaluate(host)), "i5c")
  }

  func testFirmwareServiceRunsMethodWithScalarContract() throws {
    var acpi = machine(uartPresent: false)
    func call(_ path: String, _ input: [UInt64]) -> FirmwareInvocation {
      guard let node = acpi.lookup(acpiText(path)) else { return .unsupported }
      return input.withUnsafeBufferPointer { acpi.firmwareService(node, $0) }
    }
    XCTAssertEqual(call("\\_SB.VIO0.PWON", [7]), .completed([7]))
    // The method wrote the platform register it names.
    XCTAssertEqual(
      acpi.host.cells[
        AcpiTestHost.Cell(
          space: AcpiRegionSpace.systemMemory, function: 0, address: platform + 1)], 7)
    XCTAssertEqual(call("\\_SB.VIO0.PAIR", [6, 7]), .completed([13, 42]))
    XCTAssertEqual(call("\\_SB.VIO0.VOID", []), .completed([]))
    XCTAssertEqual(call("\\_SB.VIO0.TEXT", []), .fault)
    XCTAssertEqual(call("\\_SB.VIO0.PAIR", [6]), .fault)
    XCTAssertEqual(call("\\_SB.VIO0", []), .unsupported)
    XCTAssertEqual(call("\\_SB.NONE", []), .unsupported)
    // A method that fails after it may have touched hardware is uncertain.
    acpi.host.refuseRegions = true
    XCTAssertEqual(call("\\_SB.VIO0.PWON", [1]), .uncertain)
  }

  func testResourceTemplateIsDecodedWholeOrNotAtAll() throws {
    var acpi = machine(uartPresent: false)
    let node = try XCTUnwrap(acpi.lookup(acpiText("\\_SB.VIO0._CRS")))
    guard case .success(.buffer(let template)) = acpi.evaluate(node) else {
      return XCTFail("no template")
    }
    XCTAssertNotNil(acpiResources(template.bytes))
    // Every truncation loses the end tag or cuts a descriptor.
    for length in 0..<template.bytes.count {
      XCTAssertNil(acpiResources(Array(template.bytes[0..<length])), "length \(length)")
    }
    // A range that wraps the address space is refused.
    var wrapped = template.bytes
    for i in 14..<22 { wrapped[i] = 0xff }
    XCTAssertNil(acpiResources(wrapped))
  }
}
