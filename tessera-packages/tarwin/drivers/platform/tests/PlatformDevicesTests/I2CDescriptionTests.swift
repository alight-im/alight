import Dispatch
import PlatformDevices
import TarwinDeviceKit
import XCTest

/// Devices on an I2C bus as firmware describes them: the controller, address
/// and speed, an interrupt that is a GPIO pin, and for HID over I2C the
/// register the HID descriptor is read from.
final class I2CDescriptionTests: XCTestCase {
  private static func little(_ value: UInt64, _ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(value >> UInt64($0 * 8) & 0xff) }
  }

  /// An `I2cSerialBus` descriptor (or, with another `type`, the same shape
  /// for a bus this package does not describe).
  static func serialBus(
    _ source: String, address: UInt16, hertz: UInt32, tenBit: Bool = false, type: UInt8 = 1,
    vendor: [UInt8] = []
  ) -> [UInt8] {
    let specific = little(UInt64(hertz), 4) + little(UInt64(address), 2) + vendor
    let body =
      [1, 0, type, 0x02, tenBit ? 1 : 0, 0, 1] + little(UInt64(specific.count), 2) + specific
      + Array(source.utf8) + [0]
    return [0x8e] + little(UInt64(body.count), 2) + body
  }

  /// A `GpioInt` (or, with `connection` 1, `GpioIo`) descriptor.
  static func gpio(
    _ source: String, pins: [UInt16], flags: UInt16, connection: UInt8 = 0, vendor: [UInt8] = []
  ) -> [UInt8] {
    let name = 23 + 2 * pins.count
    let vendorAt = name + source.utf8.count + 1
    let body =
      [1, connection, 0, 0] + little(UInt64(flags), 2) + [0, 0, 0, 0, 0] + little(23, 2) + [0]
      + little(UInt64(name), 2) + little(UInt64(vendorAt), 2) + little(UInt64(vendor.count), 2)
      + pins.flatMap { little(UInt64($0), 2) } + Array(source.utf8) + [0] + vendor
    return [0x8c] + little(UInt64(body.count), 2) + body
  }

  static let end: [UInt8] = [0x79, 0x00]
  static let interface: [UInt8] = [
    0xf7, 0xf6, 0xdf, 0x3c, 0x67, 0x42, 0x55, 0x45, 0xad, 0x05, 0xb3, 0x0a, 0x3d, 0x89, 0x38, 0xde,
  ]

  /// The `_DSM` laptops ship: the register for function 1 of the HID
  /// interface, a one-byte buffer for anything else.
  static func method(register: AML.Code) -> AML.Code {
    AML.method(
      "_DSM", arguments: 4,
      [
        AML.if(
          AML.equal(AML.argument(0), AML.buffer(interface)),
          [AML.if(AML.equal(AML.argument(2), AML.integer(1)), [AML.return(register)])]),
        AML.return(AML.buffer([0])),
      ])
  }

  private func table() -> [UInt8] {
    AML.table([
      AML.scope(
        "\\_SB_",
        [
          AML.device("GPO0", [AML.name("_HID", AML.string("ACME0A00"))]),
          AML.device(
            "PCI0",
            [
              AML.name("_HID", AML.eisa("PNP0A08")),
              AML.device(
                "I2C1",
                [
                  AML.name("_HID", AML.string("ACME0B00")),
                  AML.device(
                    "TPD0",
                    [
                      AML.name("_HID", AML.string("ACME0900")),
                      AML.name("_CID", AML.eisa("PNP0C50")),
                      AML.name(
                        "_CRS",
                        AML.buffer(
                          Self.serialBus("\\_SB.PCI0.I2C1", address: 0x2c, hertz: 400_000)
                            + Self.gpio("\\_SB.GPO0", pins: [0x55], flags: 0x12) + Self.end)),
                      Self.method(register: AML.integer(0x20)),
                    ]),
                  // The same interface on a device that is not HID: not asked.
                  AML.device(
                    "SNS0",
                    [
                      AML.name("_HID", AML.string("ACME0901")),
                      AML.name(
                        "_CRS",
                        AML.buffer(
                          Self.serialBus("_SB.PCI0.I2C1", address: 0x1a3, hertz: 100_000, tenBit: true)
                            + Self.end)),
                      Self.method(register: AML.integer(0x30)),
                    ]),
                  // A HID device whose firmware answers with the wrong type.
                  AML.device(
                    "TSC0",
                    [
                      AML.name("_HID", AML.eisa("PNP0C50")),
                      AML.name(
                        "_CRS",
                        AML.buffer(
                          Self.serialBus("\\_SB.PCI0.I2C1", address: 0x10, hertz: 400_000)
                            + Self.gpio("\\_SB.GPO0", pins: [3], flags: 0x01) + Self.end)),
                      Self.method(register: AML.string("no")),
                    ]),
                  // And one whose firmware does not say.
                  AML.device(
                    "KBD0",
                    [
                      AML.name("_HID", AML.string("ACPI0C50")),
                      AML.name(
                        "_CRS",
                        AML.buffer(
                          Self.serialBus("\\_SB.PCI0.I2C1", address: 0x3a, hertz: 400_000) + Self.end)),
                    ]),
                ]),
            ]),
        ])
    ])
  }

  func testAnACPITouchpadIsDescribedWithItsBusItsPinAndItsDescriptorRegister() throws {
    let inventory = try platformInventory(.acpi(definitionBlocks: [table()])).get()
    let controller = "\\_SB_.PCI0.I2C1"
    XCTAssertNotNil(inventory.node(at: controller))
    let pad = try XCTUnwrap(inventory.node(at: controller + ".TPD0"))
    XCTAssertEqual(
      pad.resources,
      [
        .i2c(controller: controller, address: 0x2c, tenBit: false, hertz: 400_000),
        .gpioInterrupt(
          controller: "\\_SB_.GPO0", pin: 0x55, trigger: .level, activeLow: true, shared: false),
      ])
    // The controllers the resources name are nodes of the same inventory.
    XCTAssertNotNil(inventory.node(at: "\\_SB_.GPO0"))
    XCTAssertEqual(pad.hidDescriptorRegister, 0x20)
    XCTAssertEqual(pad.description.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(pad.parentPath, controller)
    // The class driver's match (by compatible ID) finds it, as a fallback.
    let generic = try XCTUnwrap(
      MatchDictionary(forms: [("acpi.cid", .anyOf([.string("PNP0C50"), .string("ACPI0C50")]))], score: 400))
    let own = try XCTUnwrap(
      MatchDictionary(forms: [("acpi.hid", .anyOf([.string("PNP0C50"), .string("ACPI0C50")]))], score: 400))
    XCTAssertEqual(pad.matchRank(generic), 1)
    XCTAssertEqual(
      Set(inventory.candidates(for: own).map(\.node.path)), [controller + ".TSC0", controller + ".KBD0"])

    let sensor = try XCTUnwrap(inventory.node(at: controller + ".SNS0"))
    XCTAssertEqual(
      sensor.resources, [.i2c(controller: controller, address: 0x1a3, tenBit: true, hertz: 100_000)])
    XCTAssertNil(sensor.hidDescriptorRegister)
    XCTAssertEqual(sensor.description.properties["power.wakeCapable"], .bool(false))

    let screen = try XCTUnwrap(inventory.node(at: controller + ".TSC0"))
    XCTAssertEqual(
      screen.resources.last,
      .gpioInterrupt(controller: "\\_SB_.GPO0", pin: 3, trigger: .edge, activeLow: false, shared: false))
    XCTAssertNil(screen.hidDescriptorRegister)
    XCTAssertTrue(inventory.diagnostics.contains { $0.subject.contains("TSC0") })
    XCTAssertFalse(inventory.diagnostics.contains { $0.subject.contains("TPD0") })

    let keyboard = try XCTUnwrap(inventory.node(at: controller + ".KBD0"))
    XCTAssertNil(keyboard.hidDescriptorRegister)
    XCTAssertFalse(inventory.diagnostics.contains { $0.subject.contains("KBD0") })
  }

  func testConnectionDescriptorsAreDecodedSkippedOrRefused() {
    let bus = Self.serialBus("\\_SB.I2C0", address: 0x48, hertz: 1_000_000, vendor: [9, 9, 9])
    let pins = Self.gpio("GPO1", pins: [7, 300], flags: 0x09, vendor: [1, 2])
    let decoded = acpiResources(
      Self.serialBus("\\_SB.CSI0", address: 1, hertz: 1, type: 4) + bus
        + Self.gpio("\\_SB.GPO1", pins: [1], flags: 0, connection: 1) + pins + Self.end)
    XCTAssertEqual(
      decoded?.resources,
      [
        .i2c(controller: "\\_SB_.I2C0", address: 0x48, tenBit: false, hertz: 1_000_000),
        .gpioLine(controller: "\\_SB_.GPO1", pin: 1, input: true, output: true),
        .gpioInterrupt(controller: "\\GPO1", pin: 7, trigger: .edge, activeLow: false, shared: true),
        .gpioInterrupt(controller: "\\GPO1", pin: 300, trigger: .edge, activeLow: false, shared: true),
      ])
    XCTAssertEqual(decoded?.wake, false)

    // A controller that is not an absolute name, and an address the bus
    // cannot carry, describe nothing.
    for skipped in [
      Self.serialBus("^I2C0", address: 0x48, hertz: 1), Self.serialBus("", address: 0x48, hertz: 1),
      Self.serialBus("\\_SB.TOOLONG", address: 0x48, hertz: 1),
      Self.serialBus("\\_SB.I2C0", address: 0x80, hertz: 1),
      Self.serialBus("\\_SB.I2C0", address: 0x400, hertz: 1, tenBit: true),
      Self.gpio("^GPO1", pins: [1], flags: 0),
      Self.gpio("^GPO1", pins: [1], flags: 0, connection: 1),
    ] {
      XCTAssertEqual(acpiResources(skipped + Self.end)?.resources, [])
    }

    // A descriptor whose own lengths and offsets do not hold is refused.
    var short = bus
    short[10] = 0xff  // the bus-specific length runs past the descriptor
    XCTAssertNil(acpiResources(short + Self.end))
    var tiny = Self.serialBus("\\_SB.I2C0", address: 0x48, hertz: 1)
    tiny[10] = 2  // too short to hold a speed and an address
    XCTAssertNil(acpiResources(tiny + Self.end))
    for (offset, value) in [(14, UInt8(5)), (14, 0xf0), (17, 0xf0), (17, 24)] {
      var broken = pins
      broken[offset] = value
      XCTAssertNil(acpiResources(broken + Self.end), "offset \(offset) = \(value)")
    }
    XCTAssertNil(acpiResources(Array(bus.dropLast(4)) + Self.end))

    // Whatever else is in the bytes, decoding ends without a trap, and a
    // decoded connection is one the bus could carry.
    var generator = Generator(state: 77)
    let whole = bus + pins + Self.end
    for _ in 0..<40_000 {
      var bytes = whole
      for _ in 0..<Int.random(in: 1...4, using: &generator) {
        bytes[Int.random(in: 0..<bytes.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
      }
      if Bool.random(using: &generator) {
        bytes.removeLast(Int.random(in: 0..<bytes.count, using: &generator))
      }
      for resource in acpiResources(bytes)?.resources ?? [] {
        switch resource {
        case .i2c(let controller, let address, let tenBit, _):
          XCTAssertTrue(controller.hasPrefix("\\"))
          XCTAssertLessThanOrEqual(address, tenBit ? 0x3ff : 0x7f)
        case .gpioInterrupt(let controller, _, _, _, _): XCTAssertTrue(controller.hasPrefix("\\"))
        case .gpioLine(let controller, _, _, _): XCTAssertTrue(controller.hasPrefix("\\"))
        default: break
        }
      }
    }
  }

  func testGpioIoDirectionRestrictionsAndPinOrderAreExact() {
    let decoded = acpiResources(
      Self.gpio("\\_SB.GPO0", pins: [3, 4], flags: 0, connection: 1)
        + Self.gpio("\\_SB.GPO0", pins: [5], flags: 1, connection: 1)
        + Self.gpio("\\_SB.GPO0", pins: [6], flags: 2, connection: 1)
        + Self.gpio("\\_SB.GPO0", pins: [7], flags: 3, connection: 1)
        + Self.gpio("\\_SB.GPO0", pins: [], flags: 0, connection: 1) + Self.end)
    XCTAssertEqual(
      decoded?.resources,
      [
        .gpioLine(controller: "\\_SB_.GPO0", pin: 3, input: true, output: true),
        .gpioLine(controller: "\\_SB_.GPO0", pin: 4, input: true, output: true),
        .gpioLine(controller: "\\_SB_.GPO0", pin: 5, input: true, output: false),
        .gpioLine(controller: "\\_SB_.GPO0", pin: 6, input: false, output: true),
        .gpioLine(controller: "\\_SB_.GPO0", pin: 7, input: true, output: true),
      ])
    XCTAssertEqual(decoded?.wake, false)
  }

  private func tree(devices: [TreeNode]) -> TreeNode {
    TreeNode(
      name: "",
      properties: [
        ("compatible", TreeNode.strings(["acme,board"])), ("#address-cells", TreeNode.cells([2])),
        ("#size-cells", TreeNode.cells([2])),
      ],
      children: [
        TreeNode(
          name: "gpio@9000000",
          properties: [
            ("compatible", TreeNode.strings(["acme,gpio"])), ("phandle", TreeNode.cells([5])),
            ("gpio-controller", []), ("#interrupt-cells", TreeNode.cells([2])),
            ("reg", TreeNode.cells([0, 0x900_0000, 0, 0x1000])),
          ]),
        TreeNode(
          name: "i2c@a000000",
          properties: [
            ("compatible", TreeNode.strings(["acme,i2c"])), ("reg", TreeNode.cells([0, 0xa00_0000, 0, 0x1000])),
            ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([0])),
            ("clock-frequency", TreeNode.cells([400_000])),
          ], children: devices),
        TreeNode(
          name: "i2c-1",
          properties: [
            ("compatible", TreeNode.strings(["i2c-gpio"])), ("#address-cells", TreeNode.cells([1])),
            ("#size-cells", TreeNode.cells([0])),
          ],
          children: [
            TreeNode(
              name: "sensor@48",
              properties: [("compatible", TreeNode.strings(["acme,sensor"])), ("reg", TreeNode.cells([0x48]))])
          ]),
        // Addressed the same way, but not an I2C bus.
        TreeNode(
          name: "mdio@b000000",
          properties: [
            ("compatible", TreeNode.strings(["acme,mdio"])), ("#address-cells", TreeNode.cells([1])),
            ("#size-cells", TreeNode.cells([0])),
          ],
          children: [
            TreeNode(
              name: "phy@1",
              properties: [("compatible", TreeNode.strings(["acme,phy"])), ("reg", TreeNode.cells([1]))])
          ]),
      ])
  }

  func testADeviceTreeTouchpadIsDescribedWithItsBusAndItsDescriptorRegister() throws {
    let board = tree(devices: [
      TreeNode(
        name: "touchpad@2c",
        properties: [
          ("compatible", TreeNode.strings(["acme,pad", "hid-over-i2c"])), ("reg", TreeNode.cells([0x2c])),
          ("hid-descr-addr", TreeNode.cells([0x20])), ("interrupts-extended", TreeNode.cells([5, 17, 8])),
          ("wakeup-source", []),
        ]),
      TreeNode(
        name: "wide@1a3",
        properties: [
          ("compatible", TreeNode.strings(["acme,wide"])), ("reg", TreeNode.cells([0x8000_01a3])),
          // Not a HID device: the property means nothing here.
          ("hid-descr-addr", TreeNode.cells([0x20])),
        ]),
      // The address the board itself answers at is not a device to reach.
      TreeNode(
        name: "self@30",
        properties: [("compatible", TreeNode.strings(["acme,self"])), ("reg", TreeNode.cells([0x4000_0030]))]),
      TreeNode(
        name: "far@90",
        properties: [("compatible", TreeNode.strings(["hid-over-i2c"])), ("reg", TreeNode.cells([0x90]))]),
      TreeNode(
        name: "odd@10",
        properties: [
          ("compatible", TreeNode.strings(["hid-over-i2c"])), ("reg", TreeNode.cells([0x10])),
          ("hid-descr-addr", TreeNode.cells([0x1_0000])),
        ]),
    ])
    let inventory = try platformInventory(.deviceTree(board.flattened())).get()
    let controller = "/i2c@a000000"
    let pad = try XCTUnwrap(inventory.node(at: controller + "/touchpad@2c"))
    XCTAssertEqual(
      pad.resources,
      [
        .i2c(controller: controller, address: 0x2c, tenBit: false, hertz: 400_000),
        .gpioInterrupt(
          controller: "/gpio@9000000", pin: 17, trigger: .level, activeLow: true, shared: false),
      ])
    XCTAssertEqual(pad.hidDescriptorRegister, 0x20)
    XCTAssertEqual(pad.parentPath, controller)
    XCTAssertEqual(pad.description.properties["power.wakeCapable"], .bool(true))
    let generic = try XCTUnwrap(
      MatchDictionary(forms: [("dt.compatible", .scalar(.string("hid-over-i2c")))], score: 400))
    XCTAssertEqual(pad.matchRank(generic), 1)

    let wide = try XCTUnwrap(inventory.node(at: controller + "/wide@1a3"))
    XCTAssertEqual(wide.resources, [.i2c(controller: controller, address: 0x1a3, tenBit: true, hertz: 400_000)])
    XCTAssertNil(wide.hidDescriptorRegister)
    XCTAssertEqual(inventory.node(at: controller + "/self@30")?.resources, [])
    XCTAssertEqual(inventory.node(at: controller + "/far@90")?.resources, [])
    XCTAssertNil(inventory.node(at: controller + "/far@90")?.hidDescriptorRegister)
    XCTAssertNil(inventory.node(at: controller + "/odd@10")?.hidDescriptorRegister)

    // A bus that names no speed runs at the standard one, which is slower
    // than the fast bus above.
    guard case .i2c(let other, 0x48, false, let hertz)? = inventory.node(at: "/i2c-1/sensor@48")?.resources.first
    else { return XCTFail("the second bus's device has no bus resource") }
    XCTAssertEqual(other, "/i2c-1")
    XCTAssertLessThan(hertz, 400_000)
    XCTAssertEqual(inventory.node(at: "/mdio@b000000/phy@1")?.resources, [])
  }

  /// Describing the devices of a bus costs the same per device however many
  /// the firmware lists.
  func testDescribingBusDevicesCostsTheSamePerDevice() throws {
    func machine(_ count: Int) -> (tree: [UInt8], table: [UInt8]) {
      var nodes: [TreeNode] = []
      var devices: [AML.Code] = [AML.name("_HID", AML.string("ACME0B00"))]
      for index in 0..<count {
        nodes.append(
          TreeNode(
            name: "pad@\(index)",
            properties: [
              ("compatible", TreeNode.strings(["acme,pad\(index)", "hid-over-i2c"])),
              ("reg", TreeNode.cells([UInt32(index % 0x78)])),
              ("hid-descr-addr", TreeNode.cells([UInt32(index % 200 + 1)])),
              ("interrupts-extended", TreeNode.cells([5, UInt32(index), 8])),
            ]))
        let name = "T" + String(String(index + 0x1000, radix: 16).uppercased().suffix(3))
        devices.append(
          AML.device(
            name,
            [
              AML.name("_HID", AML.eisa("PNP0C50")), AML.name("_UID", AML.integer(UInt64(index))),
              AML.name(
                "_CRS",
                AML.buffer(
                  Self.serialBus("\\_SB.I2C1", address: UInt16(index % 0x78), hertz: 400_000)
                    + Self.gpio("\\_SB.GPO0", pins: [UInt16(index)], flags: 0x02) + Self.end)),
              Self.method(register: AML.integer(UInt64(index % 200 + 1))),
            ]))
      }
      return (
        tree(devices: nodes).flattened(),
        AML.table([
          AML.scope(
            "\\_SB_",
            [AML.device("GPO0", [AML.name("_HID", AML.string("ACME0A00"))]), AML.device("I2C1", devices)])
        ])
      )
    }
    func seconds(_ body: () throws -> Void) rethrows -> Double {
      // The best of several runs: the machine is shared.
      var best = Double.infinity
      for _ in 0..<6 {
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
      }
      return best
    }
    func described(_ inventory: PlatformInventory) -> Int {
      inventory.nodes.count {
        guard let register = $0.hidDescriptorRegister, case .i2c? = $0.resources.first else { return false }
        return register > 0 && $0.resources.count == 2
      }
    }
    let small = machine(400), large = machine(3200)
    var counts: [Int] = []
    let treeSmall = try seconds { counts.append(described(try platformInventory(.deviceTree(small.tree)).get())) }
    let treeLarge = try seconds { counts.append(described(try platformInventory(.deviceTree(large.tree)).get())) }
    let tableSmall = try seconds {
      counts.append(described(try platformInventory(.acpi(definitionBlocks: [small.table])).get()))
    }
    let tableLarge = try seconds {
      counts.append(described(try platformInventory(.acpi(definitionBlocks: [large.table])).get()))
    }
    XCTAssertEqual(Set(counts), [400, 3200])
    print(
      "bus devices, device tree: \(treeSmall / 400 * 1e6) then \(treeLarge / 3200 * 1e6) microseconds a device;",
      "ACPI: \(tableSmall / 400 * 1e6) then \(tableLarge / 3200 * 1e6) microseconds a device")
    XCTAssertLessThan(treeLarge / 3200, treeSmall / 400 * 3)
    XCTAssertLessThan(tableLarge / 3200, tableSmall / 400 * 3)
  }
}
