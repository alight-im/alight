import PlatformDevices
import TarwinDeviceKit
import XCTest

final class EnumerationTests: XCTestCase {
  private func tree() -> TreeNode {
    TreeNode(
      name: "",
      properties: [
        ("compatible", TreeNode.strings(["acme,board"])), ("model", TreeNode.strings(["Acme One"])),
        ("#address-cells", TreeNode.cells([2])), ("#size-cells", TreeNode.cells([2])),
        ("interrupt-parent", TreeNode.cells([7])),
      ],
      children: [
        TreeNode(
          name: "intc@8000000",
          properties: [
            ("compatible", TreeNode.strings(["acme,intc"])), ("phandle", TreeNode.cells([7])),
            ("#interrupt-cells", TreeNode.cells([3])),
            ("reg", TreeNode.cells([0, 0x800_0000, 0, 0x1_0000])),
          ]),
        TreeNode(
          name: "pic@9000000",
          properties: [
            ("compatible", TreeNode.strings(["acme,pic"])), ("phandle", TreeNode.cells([9])),
            ("#interrupt-cells", TreeNode.cells([1])),
          ]),
        TreeNode(
          name: "soc",
          properties: [
            ("compatible", TreeNode.strings(["simple-bus"])),
            ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1])),
            // Child 0x1000_0000.. sits at CPU 0x4_0000_0000..
            ("ranges", TreeNode.cells([0x1000_0000, 4, 0, 0x100_0000])),
          ],
          children: [
            TreeNode(
              name: "rtc@10001000",
              properties: [
                ("compatible", TreeNode.strings(["acme,rtc-v2", "arm,pl031", "arm,primecell"])),
                ("reg", TreeNode.cells([0x1000_1000, 0x1000])),
                ("interrupts", TreeNode.cells([0, 2, 4])), ("wakeup-source", []),
              ]),
            TreeNode(
              name: "bridge@10100000",
              properties: [
                ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1])),
                ("ranges", TreeNode.cells([0, 0x1010_0000, 0x1000])),
              ],
              children: [
                TreeNode(
                  name: "uart@100",
                  properties: [
                    ("compatible", TreeNode.strings(["ns16550a"])),
                    ("reg", TreeNode.cells([0x100, 0x100])),
                    ("interrupts-extended", TreeNode.cells([9, 5, 7, 0, 3, 1])),
                  ])
              ]),
            TreeNode(
              name: "outside@20000000",
              properties: [
                ("compatible", TreeNode.strings(["acme,unmapped"])),
                ("reg", TreeNode.cells([0x2000_0000, 0x1000])),
              ]),
            TreeNode(
              name: "i2c@10002000",
              properties: [
                ("compatible", TreeNode.strings(["acme,i2c"])),
                ("reg", TreeNode.cells([0x1000_2000, 0x100])),
                ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([0])),
              ],
              children: [
                TreeNode(
                  name: "sensor@48",
                  properties: [
                    ("compatible", TreeNode.strings(["acme,thermo"])), ("reg", TreeNode.cells([0x48])),
                  ])
              ]),
            TreeNode(
              name: "dead@10003000",
              properties: [
                ("compatible", TreeNode.strings(["acme,dead"])),
                ("status", TreeNode.strings(["disabled"])),
              ],
              children: [
                TreeNode(name: "child", properties: [("compatible", TreeNode.strings(["acme,orphan"]))])
              ]),
          ]),
      ])
  }

  func testDeviceTreeNodesCarryTranslatedResourcesAndTheirIdentities() throws {
    let inventory = try platformInventory(.deviceTree(tree().flattened())).get()
    XCTAssertEqual(
      inventory.nodes.map(\.path),
      [
        "/", "/intc@8000000", "/pic@9000000", "/soc", "/soc/rtc@10001000",
        "/soc/bridge@10100000/uart@100", "/soc/outside@20000000", "/soc/i2c@10002000",
        "/soc/i2c@10002000/sensor@48",
      ])
    let clock = try XCTUnwrap(inventory.node(at: "/soc/rtc@10001000"))
    XCTAssertEqual(
      clock.resources,
      [
        .memory(base: 0x4_0000_1000, length: 0x1000),
        .interruptCells(parent: 7, cells: [0, 2, 4]),
      ])
    XCTAssertEqual(clock.parentPath, "/soc")
    XCTAssertEqual(clock.description.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(clock.description.properties["dt.path"], .string("/soc/rtc@10001000"))
    XCTAssertEqual(inventory.node(at: "/")?.description.properties["dt.model"], .string("Acme One"))
    // Two levels of ranges, and interrupts on two controllers with their own
    // specifier widths. The node's nearest listed ancestor is the bus above
    // the undescribed bridge.
    let serial = try XCTUnwrap(inventory.node(at: "/soc/bridge@10100000/uart@100"))
    XCTAssertEqual(
      serial.resources,
      [
        .memory(base: 0x4_0010_0100, length: 0x100), .interruptCells(parent: 9, cells: [5]),
        .interruptCells(parent: 7, cells: [0, 3, 1]),
      ])
    XCTAssertEqual(serial.parentPath, "/soc")
    XCTAssertEqual(inventory.children(of: "/soc").map(\.description.name).first, "rtc@10001000")
    // An address the bus does not map, and an address on a bus that is not
    // memory at all, are not register blocks.
    XCTAssertEqual(inventory.node(at: "/soc/outside@20000000")?.resources, [])
    XCTAssertEqual(
      inventory.node(at: "/soc/i2c@10002000/sensor@48")?.resources.contains {
        if case .memory = $0 { return true }
        return false
      }, false)
    XCTAssertNil(inventory.node(at: "/soc/dead@10003000/child"))

    // A driver naming a fallback identity matches, less specifically than
    // one naming the device itself.
    func rank(_ identity: String) -> Int? {
      let dictionary = MatchDictionary(
        forms: [("dt.compatible", .scalar(.string(identity)))], score: 100)!
      let found = inventory.candidates(for: dictionary)
      XCTAssertLessThanOrEqual(found.count, 1)
      XCTAssertEqual(found.first?.node.path, found.isEmpty ? nil : "/soc/rtc@10001000")
      return found.first?.rank
    }
    XCTAssertEqual(rank("acme,rtc-v2"), 0)
    XCTAssertEqual(rank("arm,pl031"), 1)
    XCTAssertEqual(rank("arm,primecell"), 2)
    XCTAssertNil(rank("arm,pl011"))
    let family = MatchDictionary(forms: [("dt.compatible", .prefix("acme,"))], score: 1)!
    XCTAssertEqual(inventory.candidates(for: family).count, 7)
    XCTAssertEqual(inventory.nodes(answeringTo: "ns16550a").map(\.path), [serial.path])
  }

  func testDeviceTreeInterruptMapsTranslateThroughNexusNodes() throws {
    func mappedTree(trailingMapCell: Bool = false) -> TreeNode {
      var outerMap: [UInt32] = [
        // child address, child specifier, middle, middle unit, middle specifier
        0x8800, 1, 9, 4, 1,
        // child address, child specifier, gic, gic specifier (the gic has no unit address)
        0x8800, 2, 7, 0, 34, 4,
      ]
      if trailingMapCell { outerMap.append(0) }
      return TreeNode(
        name: "",
        properties: [
          ("compatible", TreeNode.strings(["acme,board"])), ("interrupt-parent", TreeNode.cells([7])),
          ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1])),
        ],
        children: [
          TreeNode(
            name: "gic",
            properties: [
              ("compatible", TreeNode.strings(["acme,gic"])), ("phandle", TreeNode.cells([7])),
              ("interrupt-controller", []), ("#address-cells", TreeNode.cells([0])),
              ("#interrupt-cells", TreeNode.cells([3])),
            ]),
          TreeNode(
            name: "middle",
            properties: [
              ("compatible", TreeNode.strings(["acme,middle"])), ("phandle", TreeNode.cells([9])),
              ("#address-cells", TreeNode.cells([1])), ("#interrupt-cells", TreeNode.cells([1])),
              ("interrupt-map", TreeNode.cells([4, 1, 7, 0, 33, 4])),
            ]),
          TreeNode(
            name: "outer@0",
            properties: [
              ("compatible", TreeNode.strings(["acme,outer"])), ("phandle", TreeNode.cells([8])),
              ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1])),
              ("#interrupt-cells", TreeNode.cells([1])), ("ranges", []),
              ("interrupt-map-mask", TreeNode.cells([0xff00, 0x7])),
              ("interrupt-map", TreeNode.cells(outerMap)),
            ],
            children: [
              TreeNode(
                name: "device@8823",
                properties: [
                  ("compatible", TreeNode.strings(["acme,mapped-device"])),
                  ("reg", TreeNode.cells([0x8823, 0x100])),
                  // 9 and 1 are the same pin under the mask's low three
                  // specifier bits; 3 has no row and is not routed anywhere.
                  ("interrupts-extended", TreeNode.cells([8, 9, 8, 2, 8, 3])),
                ]),
              TreeNode(
                name: "plain@8824",
                properties: [
                  ("compatible", TreeNode.strings(["acme,plain-mapped-device"])),
                  ("reg", TreeNode.cells([0x8824, 0x100])),
                  // No explicit parent: the bus nexus is the interrupt
                  // parent even though the root names the controller.
                  ("interrupts", TreeNode.cells([9])),
                ])
            ]),
        ])
    }

    let inventory = try platformInventory(.deviceTree(mappedTree().flattened())).get()
    let device = try XCTUnwrap(inventory.node(at: "/outer@0/device@8823"))
    XCTAssertEqual(
      device.resources.filter {
        if case .interruptCells = $0 { return true }
        return false
      },
      [
        .interruptCells(parent: 7, cells: [0, 33, 4]),
        .interruptCells(parent: 7, cells: [0, 34, 4]),
      ])
    let plain = try XCTUnwrap(inventory.node(at: "/outer@0/plain@8824"))
    XCTAssertEqual(
      plain.resources.filter {
        if case .interruptCells = $0 { return true }
        return false
      }, [.interruptCells(parent: 7, cells: [0, 33, 4])])

    let malformed = try platformInventory(.deviceTree(mappedTree(trailingMapCell: true).flattened())).get()
    let unrouted = try XCTUnwrap(malformed.node(at: "/outer@0/device@8823"))
    XCTAssertFalse(
      unrouted.resources.contains {
        if case .interruptCells = $0 { return true }
        return false
      })
  }

  func testDeviceTreePowerDependenciesAreDecodedByTheirControllers() throws {
    let powerTree = TreeNode(
      name: "",
      properties: [
        ("compatible", TreeNode.strings(["acme,board"])),
        ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1])),
      ],
      children: [
        TreeNode(
          name: "soc",
          properties: [
            ("compatible", TreeNode.strings(["simple-bus"])),
            ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1])),
          ],
          children: [
            TreeNode(
              name: "clock-controller",
              properties: [
                ("compatible", TreeNode.strings(["acme,clock"])), ("phandle", TreeNode.cells([20])),
                ("#clock-cells", TreeNode.cells([1])),
              ]),
            TreeNode(
              name: "fixed-clock",
              properties: [
                ("compatible", TreeNode.strings(["fixed-clock"])), ("phandle", TreeNode.cells([29])),
                ("#clock-cells", TreeNode.cells([0])),
              ]),
            TreeNode(
              name: "reset-controller",
              properties: [
                ("compatible", TreeNode.strings(["acme,reset"])), ("phandle", TreeNode.cells([21])),
                ("#reset-cells", TreeNode.cells([1])),
              ]),
            TreeNode(
              name: "power-controller",
              properties: [
                ("compatible", TreeNode.strings(["acme,power"])), ("phandle", TreeNode.cells([22])),
                ("#power-domain-cells", TreeNode.cells([1])),
              ]),
            TreeNode(
              name: "interconnect-controller",
              properties: [
                ("compatible", TreeNode.strings(["acme,interconnect"])),
                ("phandle", TreeNode.cells([23])), ("#interconnect-cells", TreeNode.cells([2])),
              ]),
            TreeNode(
              name: "gpio-controller",
              properties: [
                ("compatible", TreeNode.strings(["acme,gpio"])), ("phandle", TreeNode.cells([24])),
                ("#gpio-cells", TreeNode.cells([2])),
              ]),
            TreeNode(
              name: "pin-controller",
              properties: [
                ("compatible", TreeNode.strings(["acme,pinctrl"])), ("phandle", TreeNode.cells([25])),
              ],
              children: [
                TreeNode(name: "state-default", properties: [("phandle", TreeNode.cells([26]))]),
                TreeNode(name: "state-sleep", properties: [("phandle", TreeNode.cells([27]))]),
              ]),
            TreeNode(
              name: "regulator-vdd",
              properties: [
                ("compatible", TreeNode.strings(["acme,regulator"])), ("phandle", TreeNode.cells([28])),
              ]),
            TreeNode(
              name: "device",
              properties: [
                ("compatible", TreeNode.strings(["acme,device"])),
                ("clocks", TreeNode.cells([20, 3, 29])),
                ("clock-names", TreeNode.strings(["core", "bus"])),
                ("resets", TreeNode.cells([21, 2])), ("reset-names", TreeNode.strings(["main"])),
                ("power-domains", TreeNode.cells([22, 1])),
                ("interconnects", TreeNode.cells([23, 5, 100])),
                ("interconnect-names", TreeNode.strings(["memory"])),
                ("gpios", TreeNode.cells([24, 9, 1])), ("gpio-names", TreeNode.strings(["enable"])),
                ("reset-gpios", TreeNode.cells([24, 10, 0])),
                ("vdd-supply", TreeNode.cells([28])),
                ("pinctrl-0", TreeNode.cells([26, 27])), ("pinctrl-1", TreeNode.cells([27])),
                ("pinctrl-names", TreeNode.strings(["default", "sleep"])),
              ]),
          ])
      ])
    let inventory = try platformInventory(.deviceTree(powerTree.flattened())).get()
    let device = try XCTUnwrap(inventory.node(at: "/soc/device"))
    XCTAssertEqual(
      device.dependencies,
      [
        .clock(controller: "/soc/clock-controller", cells: [3], name: "core"),
        .clock(controller: "/soc/fixed-clock", cells: [], name: "bus"),
        .reset(controller: "/soc/reset-controller", cells: [2], name: "main"),
        .powerDomain(controller: "/soc/power-controller", cells: [1]),
        .interconnect(controller: "/soc/interconnect-controller", cells: [5, 100], name: "memory"),
        .gpio(controller: "/soc/gpio-controller", cells: [9, 1], name: "enable"),
        .gpio(controller: "/soc/gpio-controller", cells: [10, 0], name: "reset"),
        .regulator(supply: "vdd", node: "/soc/regulator-vdd", handle: 28),
        .pinControl(
          position: 0, name: "default",
          states: [
            PlatformPinControlState(handle: 26, path: "/soc/pin-controller/state-default"),
            PlatformPinControlState(handle: 27, path: "/soc/pin-controller/state-sleep"),
          ]),
        .pinControl(
          position: 1, name: "sleep",
          states: [PlatformPinControlState(handle: 27, path: "/soc/pin-controller/state-sleep")]),
      ])
    // Clocks, resets and supplies have one exact `PowerControl` spelling;
    // everything else is evidence for ordering, pins and lines rather than
    // a `PowerControl` operation.
    let powerNames = device.dependencies.compactMap(\.powerControlName)
    XCTAssertEqual(powerNames.count, 4)
    XCTAssertEqual(Set(powerNames).count, powerNames.count)
    XCTAssertFalse(powerNames.contains(where: \.isEmpty))
    XCTAssertEqual(
      device.dependencies[0].powerControlName,
      "dt.clock.2f736f632f636c6f636b2d636f6e74726f6c6c6572.00000003")
    XCTAssertEqual(device.dependencies.compactMap(\.powerControlName), powerNames)
    XCTAssertNotEqual(
      PlatformDependency.clock(controller: "/soc/clock-controller", cells: [4], name: "core")
        .powerControlName,
      device.dependencies[0].powerControlName)
    XCTAssertEqual(
      PlatformDependency.regulator(supply: "vdd", node: "/soc/regulator-vdd", handle: 28)
        .powerControlName,
      PlatformDependency.regulator(supply: "vcc", node: "/soc/regulator-vdd", handle: 28)
        .powerControlName)
    XCTAssertEqual(inventory.node(at: "/soc/clock-controller")?.dependencies, [])
  }

  func testDeviceTreeDependencyReferencesDoNotFollowUnresolvedHandles() throws {
    let tree = TreeNode(
      name: "",
      properties: [("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1]))],
      children: [
        TreeNode(
          name: "soc",
          properties: [("compatible", TreeNode.strings(["simple-bus"]))],
          children: [
            TreeNode(
              name: "clock-controller",
              properties: [
                ("compatible", TreeNode.strings(["acme,clock"])), ("phandle", TreeNode.cells([20])),
                ("#clock-cells", TreeNode.cells([1])),
              ]),
            TreeNode(
              name: "first-duplicate",
              properties: [
                ("compatible", TreeNode.strings(["fixed-clock"])), ("phandle", TreeNode.cells([21])),
                ("#clock-cells", TreeNode.cells([0])),
              ]),
            TreeNode(
              name: "second-duplicate",
              properties: [
                ("compatible", TreeNode.strings(["fixed-clock"])), ("phandle", TreeNode.cells([21])),
                ("#clock-cells", TreeNode.cells([0])),
              ]),
            TreeNode(
              name: "device",
              properties: [
                ("compatible", TreeNode.strings(["acme,device"])),
                ("clocks", TreeNode.cells([20, 3, 21, 20, 4])),
                ("clock-names", TreeNode.strings(["core", "ambiguous", "after"])),
                ("resets", TreeNode.cells([20, 1])), ("vdd-supply", TreeNode.cells([99])),
              ]),
          ])
      ])
    let inventory = try platformInventory(.deviceTree(tree.flattened())).get()
    // The first entry is whole. The duplicate phandle after it singles out
    // no controller, so the list ends there: the valid handle behind it is
    // not trusted either, and reset or supply references without their
    // targets decode to nothing.
    XCTAssertEqual(
      inventory.node(at: "/soc/device")?.dependencies,
      [.clock(controller: "/soc/clock-controller", cells: [3], name: "core")])
  }

  func testBrokenDeviceTreesAreRefusedWhole() {
    let good = tree().flattened()
    XCTAssertNotNil(try? deviceTreePlatformNodes(good).get())
    var magic = good
    magic[0] = 0
    XCTAssertEqual(platformInventory(.deviceTree(magic)).failure, .deviceTree(.notADeviceTree))
    XCTAssertEqual(platformInventory(.deviceTree([])).failure, .deviceTree(.notADeviceTree))
    var version = good
    version[23] = 3
    XCTAssertEqual(platformInventory(.deviceTree(version)).failure, .deviceTree(.unsupportedVersion))
    // Truncation anywhere, and every single corrupted byte, is either
    // refused or read as some tree; it never traps and never reads outside.
    for length in stride(from: 0, to: good.count, by: 7) {
      _ = deviceTreePlatformNodes(Array(good[..<length]))
    }
    XCTAssertNil(try? deviceTreePlatformNodes(Array(good.dropLast(4))).get())
    var generator = Generator(state: 22)
    for _ in 0..<4000 {
      var bent = good
      for _ in 0..<Int.random(in: 1...4, using: &generator) {
        bent[Int.random(in: 0..<bent.count, using: &generator)] = UInt8.random(in: 0...255, using: &generator)
      }
      if case .success(let nodes) = deviceTreePlatformNodes(bent) {
        XCTAssertLessThanOrEqual(nodes.count, PlatformLimits.nodes)
      }
    }
  }

  private func acpiTable() -> [UInt8] {
    // A _CRS template: ports 0x70..0x77, IRQ 8, a fixed 32-bit memory block
    // and an extended level/low/shared interrupt.
    let template: [UInt8] =
      [0x47, 0x01, 0x70, 0x00, 0x70, 0x00, 0x01, 0x08, 0x22, 0x00, 0x01]
      + [0x86, 0x09, 0x00, 0x01, 0x00, 0x00, 0xd0, 0xfe, 0x00, 0x04, 0x00, 0x00]
      + [0x89, 0x06, 0x00, 0x0d, 0x01, 0x2a, 0x00, 0x00, 0x00] + [0x79, 0x00]
    return AML.table([
      AML.name("BOOT", AML.integer(0)),
      AML.scope(
        "\\_SB_",
        [
          AML.method("_INI", [AML.store(AML.integer(1), AML.call("BOOT"))]),
          AML.device(
            "PCI0",
            [
              AML.name("_HID", AML.eisa("PNP0A08")), AML.name("_CID", AML.eisa("PNP0A03")),
              AML.name("_UID", AML.integer(0)),
              AML.device(
                "ISA_",
                [
                  AML.name("_ADR", AML.integer(0x1f_0000)),
                  AML.device(
                    "RTC_",
                    [
                      AML.name("_HID", AML.eisa("PNP0B00")),
                      // Present only once the system bus was initialized.
                      AML.method(
                        "_STA",
                        [AML.if(AML.call("BOOT"), [AML.return(AML.integer(0x0f))]),
                          AML.return(AML.integer(0))]),
                      AML.name("TMPL", AML.buffer(template)),
                      // The memory base is patched in at run time, as real
                      // firmware does.
                      AML.method(
                        "_CRS",
                        [
                          AML.createDWordField(AML.call("TMPL"), byte: 15, "BASE"),
                          AML.store(AML.integer(0xfed0_2000), AML.call("BASE")),
                          AML.return(AML.call("TMPL")),
                        ]),
                      AML.name("_PRW", AML.list([AML.integer(8), AML.integer(4)])),
                    ]),
                ]),
            ]),
          AML.device(
            "GONE",
            [
              AML.name("_HID", AML.string("ACME0001")), AML.name("_STA", AML.integer(0)),
              AML.device("KID_", [AML.name("_HID", AML.string("ACME0002"))]),
            ]),
          // Not present but functioning: a container whose children count.
          AML.device(
            "BOX_",
            [
              AML.name("_HID", AML.string("ACME0003")), AML.name("_STA", AML.integer(0x08)),
              AML.device(
                "IN__",
                [
                  AML.name("_HID", AML.string("ACME0004")),
                  AML.name("_CID", AML.list([AML.string("ACME00FF"), AML.eisa("PNP0C02")])),
                  AML.name("_UID", AML.string("left")),
                ]),
            ]),
          AML.device(
            "BAD_",
            [AML.name("_HID", AML.string("ACME0005")), AML.method("_STA", [AML.return(AML.call("NOPE"))])]),
        ]),
    ])
  }

  func testACPIDevicesArePublishedAsFirmwareInitializationWouldSeeThem() throws {
    let inventory = try platformInventory(.acpi(definitionBlocks: [acpiTable()])).get()
    XCTAssertEqual(
      inventory.nodes.map(\.path), ["\\_SB_.PCI0", "\\_SB_.PCI0.ISA_.RTC_", "\\_SB_.BOX_.IN__"])
    let clock = try XCTUnwrap(inventory.node(at: "\\_SB_.PCI0.ISA_.RTC_"))
    XCTAssertEqual(clock.description.name, "RTC")
    XCTAssertEqual(clock.description.properties["acpi.hid"], .string("PNP0B00"))
    XCTAssertEqual(clock.description.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(clock.description.properties["power.wakeSleepState"], .u64(4))
    XCTAssertEqual(clock.description.properties["acpi.wakeGpe"], .u64(8))
    XCTAssertEqual(clock.parentPath, "\\_SB_.PCI0")
    XCTAssertEqual(
      clock.resources,
      [
        .ports(base: 0x70, length: 8),
        .interrupt(number: 8, trigger: .edge, activeLow: false, shared: false),
        .memory(base: 0xfed0_2000, length: 0x400),
        .interrupt(number: 42, trigger: .level, activeLow: true, shared: true),
      ])
    let bridge = try XCTUnwrap(inventory.node(at: "\\_SB_.PCI0"))
    XCTAssertEqual(bridge.identities, ["PNP0A08", "PNP0A03"])
    XCTAssertEqual(bridge.description.properties["acpi.uid"], .u64(0))
    XCTAssertEqual(inventory.addressed.map(\.path), ["\\_SB_.PCI0.ISA_"])
    XCTAssertEqual(inventory.addressed.first?.address, 0x1f_0000)
    let inner = try XCTUnwrap(inventory.node(at: "\\_SB_.BOX_.IN__"))
    XCTAssertNil(inner.parentPath)
    XCTAssertEqual(inner.description.properties["acpi.uid"], .string("left"))
    // The device whose status cannot be evaluated is reported, not guessed.
    XCTAssertEqual(inventory.diagnostics.map(\.subject), ["\\_SB_.BAD_._STA"])
    XCTAssertEqual(inventory.diagnostics.first?.error, .undefined("NOPE"))

    func ranks(_ key: String, _ identity: String) -> [String: Int] {
      let dictionary = MatchDictionary(forms: [(key, .scalar(.string(identity)))], score: 10)!
      var out: [String: Int] = [:]
      for found in inventory.candidates(for: dictionary) { out[found.node.path] = found.rank }
      return out
    }
    XCTAssertEqual(ranks("acpi.hid", "PNP0A08"), ["\\_SB_.PCI0": 0])
    XCTAssertEqual(ranks("acpi.cid", "PNP0A03"), ["\\_SB_.PCI0": 1])
    XCTAssertEqual(ranks("acpi.cid", "PNP0C02"), ["\\_SB_.BOX_.IN__": 2])
    XCTAssertEqual(ranks("acpi.hid", "PNP0A03"), [:])
    XCTAssertEqual(ranks("acpi.hid", "ACME0001"), [:])
  }

  func testACPIWakeDescriptionCarriesItsGpeSleepStateAndPowerResources() throws {
    let table = AML.table([
      AML.scope(
        "\\_SB_",
        [
          AML.powerResource("PWRS", systemLevel: 0, order: 1),
          AML.device("GPEB", [AML.name("_HID", AML.string("ACPI0006"))]),
          AML.device(
            "WAKE",
            [
              AML.name("_HID", AML.string("ACME0100")),
              AML.name(
                "_PRW",
                AML.list([
                  AML.list([AML.path("GPEB"), AML.integer(11)]),
                  AML.integer(3),
                  AML.path("PWRS"),
                ])),
            ]),
        ])
    ])
    let inventory = try platformInventory(.acpi(definitionBlocks: [table])).get()
    let device = try XCTUnwrap(inventory.node(at: "\\_SB_.WAKE"))
    XCTAssertEqual(device.description.properties["power.wakeCapable"], .bool(true))
    XCTAssertEqual(device.description.properties["power.wakeSleepState"], .u64(3))
    XCTAssertEqual(device.description.properties["acpi.wakeGpe"], .u64(11))
    XCTAssertEqual(device.description.properties["acpi.wakeGpeBlock"], .string("\\_SB_.GPEB"))
    XCTAssertEqual(
      device.description.properties["acpi.wakePowerResources"], .array([.string("\\_SB_.PWRS")]))
    XCTAssertEqual(inventory.diagnostics, [])
  }

  func testAMalformedACPIWakeDescriptionIsReportedNotInterpreted() throws {
    let table = AML.table([
      AML.scope(
        "\\_SB_",
        [
          AML.device(
            "BADW",
            [AML.name("_HID", AML.string("ACME0101")), AML.name("_PRW", AML.integer(1))])
        ])
    ])
    let inventory = try platformInventory(.acpi(definitionBlocks: [table])).get()
    let device = try XCTUnwrap(inventory.node(at: "\\_SB_.BADW"))
    XCTAssertEqual(device.description.properties["power.wakeCapable"], .bool(true))
    XCTAssertNil(device.description.properties["power.wakeSleepState"])
    XCTAssertEqual(inventory.diagnostics.map(\.subject), ["\\_SB_.BADW._PRW"])
    XCTAssertEqual(inventory.diagnostics.first?.error, .type)
  }

  func testResourceTemplatesAreDecodedOrRefused() {
    // QWord memory, DWord I/O, a bus-number range (skipped) and a vendor
    // descriptor (skipped) before the end tag.
    func address(_ tag: UInt8, type: UInt8, width: Int, base: UInt64, length: UInt64) -> [UInt8] {
      func little(_ value: UInt64) -> [UInt8] { (0..<width).map { UInt8(value >> UInt64($0 * 8) & 0xff) } }
      let body =
        [type, 0x0c, 0x00] + little(0) + little(base) + little(base + length - 1) + little(0)
        + little(length)
      return [tag, UInt8(body.count), 0] + body
    }
    let template =
      address(0x8a, type: 0, width: 8, base: 0x80_0000_0000, length: 0x1_0000_0000)
      + address(0x87, type: 1, width: 4, base: 0xc000, length: 0x100)
      + address(0x88, type: 2, width: 2, base: 0, length: 0x100) + [0x84, 0x02, 0x00, 0xaa, 0xbb]
      + [0x79, 0x00]
    XCTAssertEqual(
      acpiResources(template)?.resources,
      [.memory(base: 0x80_0000_0000, length: 0x1_0000_0000), .ports(base: 0xc000, length: 0x100)])
    XCTAssertNil(acpiResources(Array(template.dropLast(2))))
    XCTAssertNil(acpiResources(Array(template.prefix(20))))
    var generator = Generator(state: 5)
    for _ in 0..<20_000 {
      let bytes = (0..<Int.random(in: 0...64, using: &generator)).map { _ in
        UInt8.random(in: 0...255, using: &generator)
      }
      _ = acpiResources(bytes)
    }
  }

  func testHostileDefinitionBlocksNeverTrapOrRunAway() {
    var generator = Generator(state: 1)
    let good = acpiTable()
    var loadedSomething = 0
    for round in 0..<3000 {
      var table = good
      if round % 3 == 0 {
        // Pure noise behind a valid header.
        for index in 36..<table.count { table[index] = UInt8.random(in: 0...255, using: &generator) }
      } else {
        for _ in 0..<Int.random(in: 1...6, using: &generator) {
          table[Int.random(in: 36..<table.count, using: &generator)] = UInt8.random(
            in: 0...255, using: &generator)
        }
      }
      table[9] = 0
      table[9] = 0 &- table.reduce(0, &+)
      if let inventory = try? platformInventory(.acpi(definitionBlocks: [table]), host: MemoryHost()).get() {
        loadedSomething += inventory.nodes.isEmpty ? 0 : 1
        XCTAssertLessThanOrEqual(inventory.nodes.count, PlatformLimits.nodes)
      }
    }
    // The mutations were mild enough that the walk really ran on many.
    XCTAssertGreaterThan(loadedSomething, 100)
  }

  /// Interrupt-map lookup is indexed: whether firmware puts the useful rows
  /// first or after hundreds of unrelated rows does not change the cost of
  /// resolving the machine's devices. The map itself is read once either way.
  func testInterruptMapLookupDoesNotScanUnrelatedRows() throws {
    func machine(deviceRowsFirst: Bool) -> TreeNode {
      let devices = 128, fillers = 512
      func row(_ address: UInt32) -> [UInt32] { [address, 1, 7, 0, UInt32(address & 0xff), 4] }
      var rows: [[UInt32]] = []
      if deviceRowsFirst {
        rows += (0..<devices).map { row(0x2000 + UInt32($0)) }
        rows += (0..<fillers).map { row(0x1000 + UInt32($0)) }
      } else {
        rows += (0..<fillers).map { row(0x1000 + UInt32($0)) }
        rows += (0..<devices).map { row(0x2000 + UInt32($0)) }
      }
      return TreeNode(
        name: "",
        properties: [
          ("compatible", TreeNode.strings(["acme,board"])),
          ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1])),
        ],
        children: [
          TreeNode(
            name: "gic",
            properties: [
              ("compatible", TreeNode.strings(["acme,gic"])), ("phandle", TreeNode.cells([7])),
              ("interrupt-controller", []), ("#address-cells", TreeNode.cells([0])),
              ("#interrupt-cells", TreeNode.cells([3])),
            ]),
          TreeNode(
            name: "outer@0",
            properties: [
              ("compatible", TreeNode.strings(["acme,outer"])), ("phandle", TreeNode.cells([8])),
              ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([1])),
              ("#interrupt-cells", TreeNode.cells([1])), ("ranges", []),
              ("interrupt-map", TreeNode.cells(rows.flatMap { $0 })),
            ],
            children: (0..<devices).map { index in
              TreeNode(
                name: "device@\(String(0x2000 + index, radix: 16))",
                properties: [
                  ("compatible", TreeNode.strings(["acme,mapped-device"])),
                  ("reg", TreeNode.cells([UInt32(0x2000 + index), 0x100])),
                  ("interrupts-extended", TreeNode.cells([8, 1])),
                ])
            }),
        ])
    }
    func seconds(_ tree: TreeNode) throws -> Double {
      var best = Double.infinity
      for _ in 0..<5 {
        let start = DispatchTime.now().uptimeNanoseconds
        let inventory = try platformInventory(.deviceTree(tree.flattened())).get()
        XCTAssertEqual(inventory.nodes(answeringTo: "acme,mapped-device").count, 128)
        best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
      }
      return best
    }
    let first = try seconds(machine(deviceRowsFirst: true))
    let last = try seconds(machine(deviceRowsFirst: false))
    print("interrupt-map rows first \(Int(first * 1e6)) us, last \(Int(last * 1e6)) us")
    XCTAssertLessThan(last, first * 2 + 0.02)
  }

  func testEnumerationCostPerDeviceDoesNotGrowWithTheMachine() throws {
    func machine(_ count: Int) -> (tree: [UInt8], table: [UInt8]) {
      var soc = TreeNode(
        name: "soc",
        properties: [
          ("compatible", TreeNode.strings(["simple-bus"])), ("#address-cells", TreeNode.cells([2])),
          ("#size-cells", TreeNode.cells([2])), ("ranges", []),
        ])
      var devices: [AML.Code] = []
      for index in 0..<count {
        soc.children.append(
          TreeNode(
            name: "dev@\(index)",
            properties: [
              ("compatible", TreeNode.strings(["acme,dev\(index % 50)", "acme,dev"])),
              ("reg", TreeNode.cells([0, UInt32(index) << 12, 0, 0x1000])),
            ]))
        let name = "D" + String(String(index + 0x1000, radix: 16).uppercased().suffix(3))
        devices.append(
          AML.device(
            name,
            [
              AML.name("_HID", AML.string("ACME\(1000 + index % 50)")),
              AML.name("_UID", AML.integer(UInt64(index))),
              AML.method("_STA", [AML.return(AML.integer(0x0f))]),
              AML.name("_PRW", AML.list([AML.integer(UInt64(index % 32)), AML.integer(3)])),
              AML.name("_CRS", AML.buffer([0x86, 0x09, 0x00, 0x01, 0, 0, 0, 0xfe, 0, 0x10, 0, 0, 0x79, 0])),
            ]))
      }
      let root = TreeNode(
        name: "",
        properties: [("#address-cells", TreeNode.cells([2])), ("#size-cells", TreeNode.cells([2]))],
        children: [soc])
      return (root.flattened(), AML.table([AML.scope("\\_SB_", devices)]))
    }
    func seconds(_ body: () throws -> Void) rethrows -> Double {
      var best = Double.infinity
      for _ in 0..<3 {
        let start = DispatchTime.now().uptimeNanoseconds
        try body()
        best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
      }
      return best
    }
    let small = machine(400), large = machine(3200)
    var counts: [Int] = []
    let treeSmall = try seconds { counts.append(try platformInventory(.deviceTree(small.tree)).get().nodes.count) }
    let treeLarge = try seconds { counts.append(try platformInventory(.deviceTree(large.tree)).get().nodes.count) }
    let tableSmall = try seconds {
      counts.append(try platformInventory(.acpi(definitionBlocks: [small.table])).get().nodes.count)
    }
    let tableLarge = try seconds {
      counts.append(try platformInventory(.acpi(definitionBlocks: [large.table])).get().nodes.count)
    }
    XCTAssertEqual(Set(counts), [401, 3201, 400, 3200])
    let inventory = try platformInventory(.deviceTree(large.tree)).get()
    let dictionary = MatchDictionary(forms: [("dt.compatible", .scalar(.string("acme,dev7")))], score: 1)!
    var found = 0
    let lookup = seconds { for _ in 0..<1000 { found = inventory.candidates(for: dictionary).count } }
    XCTAssertEqual(found, 64)
    print(
      "device tree: \(treeSmall / 400 * 1e6) then \(treeLarge / 3200 * 1e6) microseconds a node;",
      "ACPI: \(tableSmall / 400 * 1e6) then \(tableLarge / 3200 * 1e6) microseconds a device;",
      "identity lookup among 3200: \(lookup / 1000 * 1e6) microseconds")
    // Eight times the devices may not cost more than eight times, with room
    // for noise on a shared machine.
    XCTAssertLessThan(treeLarge / 3200, treeSmall / 400 * 3)
    XCTAssertLessThan(tableLarge / 3200, tableSmall / 400 * 3)
  }
}

extension Result {
  var failure: Failure? {
    if case .failure(let error) = self { return error }
    return nil
  }
}
