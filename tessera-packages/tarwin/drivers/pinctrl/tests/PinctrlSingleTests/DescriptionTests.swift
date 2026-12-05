import PinctrlSingle
import PinctrlSingleSimulation
import PlatformServices
import TarwinDeviceKit
import XCTest

/// Reading a controller and its states out of a flattened device tree.
final class DescriptionTests: XCTestCase {
  typealias Node = SimulatedTreeNode
  private func cells(_ values: UInt32...) -> [UInt8] { Node.cells(values) }

  private func controller(
    _ name: String = "pinmux@4a100800", compatible: [String] = ["pinctrl-single"],
    extra: [(name: String, value: [UInt8])] = [], children: [Node]
  ) -> Node {
    Node(
      name,
      [
        ("compatible", Node.strings(compatible)),
        ("reg", cells(0x4a10_0800, 0x100)),
        ("pinctrl-single,register-width", cells(32)),
        ("pinctrl-single,function-mask", cells(0x7f)),
      ] + extra, children)
  }

  private func tree(_ pinmux: Node) -> [UInt8] {
    Node(
      "", [("compatible", Node.strings(["vendor,board"]))],
      [
        Node("chosen", [("bootargs", Node.strings(["quiet"]))]),
        Node(
          "soc", [("compatible", Node.strings(["simple-bus"]))],
          [
            Node("serial@1000", [("pinctrl-0", cells(5))]),
            pinmux,
            Node("later", [], [Node("uart0", [("pinctrl-single,pins", cells(0xdead, 0xbeef))])]),
          ]),
      ]
    ).flattened()
  }

  func testTheControllersPropertiesAndStatesAreRead() throws {
    let blob = tree(
      controller(
        extra: [("pinctrl-single,function-off", cells(0x7)), ("#pinctrl-cells", cells(1))],
        children: [
          Node(
            "uart0",
            [("phandle", cells(5)), ("pinctrl-single,pins", cells(0x170, 0x30, 0x174, 0x00))]),
          Node(
            "group", [],
            [
              Node("i2c1", [("pinctrl-single,pins", cells(0x18c, 0x32)), ("phandle", cells(9))]),
              Node("empty"),
            ]),
          Node("gpio-range", [("#pinctrl-single,gpio-range-cells", cells(3))]),
        ]))
    let description = try pinctrlSingleDescription(
      deviceTree: blob, path: "/soc/pinmux@4a100800"
    ).get()
    XCTAssertEqual(description.registerWidth, 32)
    XCTAssertEqual(description.functionMask, 0x7f)
    XCTAssertEqual(description.functionOff, 0x7)
    XCTAssertFalse(description.bitPerMux)
    XCTAssertFalse(description.configurable)
    XCTAssertEqual(
      description.states,
      [
        state("uart0", 5, [(0x170, 0x30), (0x174, 0x00)]),
        state("group/i2c1", 9, [(0x18c, 0x32)]),
      ])
  }

  func testWithTwoCellsAPinsValueIsItsConfigurationAndFunctionTogether() throws {
    let blob = tree(
      controller(
        extra: [("#pinctrl-cells", cells(2))],
        children: [Node("mmc", [("pinctrl-single,pins", cells(0x0, 0x30, 0x1, 0x4, 0x10, 0x2))])]))
    let description = try pinctrlSingleDescription(
      deviceTree: blob, path: "/soc/pinmux@4a100800"
    ).get()
    XCTAssertEqual(description.states, [state("mmc", nil, [(0x0, 0x31), (0x4, 0x12)])])
    XCTAssertNil(description.functionOff)
  }

  func testBitsAndConfigurationAreRead() throws {
    let blob = tree(
      controller(
        compatible: ["vendor,pads", "pinconf-single"],
        extra: [("pinctrl-single,bit-per-mux", [])],
        children: [
          Node(
            "pwm",
            [
              ("pinctrl-single,bits", cells(0x8, 0x300, 0xf00, 0xc, 0x1, 0xf)),
              ("pinctrl-single,bias-pullup", cells(0x18, 0x18, 0, 0x18)),
              ("pinctrl-single,bias-pulldown", cells(0, 0x8, 0, 0x18)),
              ("pinctrl-single,input-schmitt-enable", cells(0x20, 0x20, 0, 0x20)),
              ("pinctrl-single,drive-strength", cells(0x80, 0xc0)),
              ("pinctrl-single,slew-rate", cells(0x100, 0x100)),
              ("pinctrl-single,low-power-mode", cells(0, 0x600)),
            ])
        ]))
    let description = try pinctrlSingleDescription(
      deviceTree: blob, path: "/soc/pinmux@4a100800"
    ).get()
    XCTAssertTrue(description.bitPerMux)
    XCTAssertTrue(description.configurable)
    var expected = PinctrlSingleState(
      name: "pwm",
      entries: [
        PinctrlSingleEntry(offset: 0x8, value: 0x300, mask: 0xf00),
        PinctrlSingleEntry(offset: 0xc, value: 0x1, mask: 0xf),
      ])
    expected.pullUp = PinctrlSingleSwitch(input: 0x18, enable: 0x18, disable: 0, mask: 0x18)
    expected.pullDown = PinctrlSingleSwitch(input: 0, enable: 0x8, disable: 0, mask: 0x18)
    expected.inputSchmitt = PinctrlSingleSwitch(input: 0x20, enable: 0x20, disable: 0, mask: 0x20)
    expected.driveStrength = PinctrlSingleField(value: 0x80, mask: 0xc0)
    expected.slewRate = PinctrlSingleField(value: 0x100, mask: 0x100)
    expected.lowPowerMode = PinctrlSingleField(value: 0, mask: 0x600)
    XCTAssertEqual(description.states, [expected])
  }

  /// The tree a driver is given is the tree it runs from: what is read
  /// selects the functions firmware wrote down.
  func testADescriptionReadFromATreeDrivesTheController() async throws {
    let blob = tree(
      controller(
        compatible: ["pinconf-single"], extra: [("pinctrl-single,function-off", cells(0x7))],
        children: [
          Node(
            "uart0",
            [
              ("phandle", cells(5)), ("pinctrl-single,pins", cells(0x10, 0x2, 0x14, 0x2)),
              ("pinctrl-single,bias-pullup", cells(0x180, 0x180, 0x100, 0x180)),
            ])
        ]))
    let description = try pinctrlSingleDescription(
      deviceTree: blob, path: "/soc/pinmux@4a100800"
    ).get()
    let bench = Bench(description, compatible: "pinconf-single")
    try await bench.start().get()
    let pins = try bench.pins
    let uart = try pins.state(firmwareHandle: 5).get()
    try pins.select(state: uart, replacing: nil).get()
    XCTAssertEqual(bench.model.register(0x10), 0x182)
    XCTAssertEqual(try pins.configuration(pin: 5).get().bias, .pullUp)
    try pins.configure(pin: 5, PinConfiguration(bias: PinBias.none)).get()
    XCTAssertEqual(bench.model.register(0x14), 0x102)
  }

  func testGPIORangesAreReadInFirmwareOrder() throws {
    let blob = tree(
      controller(
        extra: [("pinctrl-single,gpio-range", cells(7, 0, 3, 0, 11, 3, 9, 1, 99))],
        children: [
          Node("range-a", [("phandle", cells(7)), ("#pinctrl-single,gpio-range-cells", cells(3))]),
          Node("range-b", [("phandle", cells(11)), ("#pinctrl-single,gpio-range-cells", cells(4))]),
          Node("uart0", [("pinctrl-single,pins", cells(0, 1))]),
        ]))
    let description = try pinctrlSingleDescription(
      deviceTree: blob, path: "/soc/pinmux@4a100800"
    ).get()
    XCTAssertEqual(
      description.gpioRanges,
      [
        PinctrlSingleGPIORange(
          handle: 7, nodeName: "range-a", pinBase: 0, pinCount: 3, gpioFunction: 0),
        PinctrlSingleGPIORange(
          handle: 11, nodeName: "range-b", pinBase: 3, pinCount: 9, gpioFunction: 1),
      ])
  }

  func testGPIORangesOutOfShapeRefuseTheController() {
    let rangeNode = Node(
      "range", [("phandle", cells(7)), ("#pinctrl-single,gpio-range-cells", cells(3))])
    let state = Node("uart0", [("pinctrl-single,pins", cells(0, 1))])
    let cases: [(String, [UInt8], [Node])] = [
      ("a missing range node", cells(9, 0, 1, 0), [rangeNode, state]),
      ("a short range", cells(7, 0, 1), [rangeNode, state]),
      ("an empty range", cells(7, 0, 0, 0), [rangeNode, state]),
      ("a range property that is not cells", [1, 2, 3], [rangeNode, state]),
    ]
    for (name, ranges, children) in cases {
      let blob = tree(controller(extra: [("pinctrl-single,gpio-range", ranges)], children: children))
      guard
        case .notAController? = pinctrlSingleDescription(
          deviceTree: blob, path: "/soc/pinmux@4a100800"
        ).failure
      else { return XCTFail(name) }
    }
  }

  func testOnlyTheNodeAtThePathIsRead() {
    let blob = tree(controller(children: [Node("uart0", [("pinctrl-single,pins", cells(0, 1))])]))
    for path in [
      "/soc/pinmux", "/pinmux@4a100800", "/soc/later/pinmux@4a100800", "/later/uart0", "/", "",
      "/soc/pinmux@4a100800/uart0/deeper", "/chosen/pinmux@4a100800",
    ] {
      XCTAssertEqual(
        pinctrlSingleDescription(deviceTree: blob, path: path).failure, .noSuchNode, path)
    }
    // A node that is there and is not a controller.
    for path in ["/soc", "/soc/later/uart0", "/soc/serial@1000"] {
      guard case .notAController? = pinctrlSingleDescription(deviceTree: blob, path: path).failure
      else { return XCTFail(path) }
    }
  }

  func testAControllerThatDoesNotSayWhatItHasToIsRefused() {
    let children = [Node("uart0", [("pinctrl-single,pins", cells(0, 1))])]
    let incomplete: [Node] = [
      Node("pinmux@4a100800", [("compatible", Node.strings(["pinctrl-single"]))], children),
      Node(
        "pinmux@4a100800",
        [
          ("compatible", Node.strings(["pinctrl-single"])),
          ("pinctrl-single,register-width", cells(32)),
        ], children),
      Node(
        "pinmux@4a100800",
        [
          ("compatible", Node.strings(["pinctrl-single"])),
          ("pinctrl-single,register-width", cells(0, 32)),
          ("pinctrl-single,function-mask", cells(0x7)),
        ], children),
      controller(extra: [("#pinctrl-cells", cells(3))], children: children),
    ]
    for node in incomplete {
      guard
        case .notAController? = pinctrlSingleDescription(
          deviceTree: tree(node), path: "/soc/pinmux@4a100800"
        ).failure
      else { return XCTFail("\(node.properties.map(\.name))") }
    }
  }

  func testAStateOutOfShapeRefusesTheDescription() {
    let bad: [[(name: String, value: [UInt8])]] = [
      [("pinctrl-single,pins", cells(0x10))],
      [("pinctrl-single,pins", [1, 2, 3])],
      [("pinctrl-single,pins", [])],
      [("pinctrl-single,bits", cells(0x10, 1))],
      [("pinctrl-single,pins", cells(0, 1)), ("pinctrl-single,bits", cells(0, 1, 1))],
      [("pinctrl-single,pins", cells(0, 1)), ("pinctrl-single,bias-pullup", cells(1, 1, 0))],
      [("pinctrl-single,pins", cells(0, 1)), ("pinctrl-single,drive-strength", cells(1))],
    ]
    for properties in bad {
      let blob = tree(controller(children: [Node("uart0", properties)]))
      guard
        case .badState("uart0", _)? = pinctrlSingleDescription(
          deviceTree: blob, path: "/soc/pinmux@4a100800"
        ).failure
      else { return XCTFail("\(properties.map(\.name))") }
    }
  }

  /// Firmware's tree is not trusted: cut anywhere, or with any byte
  /// changed, it is read to the same description or refused, and never
  /// read past its end.
  func testADamagedTreeIsRefusedOrReadAndNeverTrapsTheReader() throws {
    let blob = tree(
      controller(
        compatible: ["pinconf-single"],
        children: [
          Node(
            "uart0",
            [
              ("phandle", cells(5)), ("pinctrl-single,pins", cells(0x10, 0x2, 0x14, 0x2)),
              ("pinctrl-single,bias-pullup", cells(0x180, 0x180, 0x100, 0x180)),
            ])
        ]))
    let path = "/soc/pinmux@4a100800"
    let whole = try pinctrlSingleDescription(deviceTree: blob, path: path).get()
    for length in 0..<blob.count {
      XCTAssertNotNil(
        pinctrlSingleDescription(deviceTree: Array(blob[..<length]), path: path).failure,
        "cut at \(length)")
    }
    var random = SplitMix(seed: 0x51_4e_47_4c)
    var read = 0
    for _ in 0..<20_000 {
      var damaged = blob
      let at = Int(random.next() % UInt64(blob.count))
      damaged[at] = UInt8(truncatingIfNeeded: random.next())
      if case .success = pinctrlSingleDescription(deviceTree: damaged, path: path) { read += 1 }
    }
    // Most single bytes are not the controller's; the reader still answers.
    XCTAssertGreaterThan(read, 0)
    XCTAssertEqual(try pinctrlSingleDescription(deviceTree: blob, path: path).get(), whole)
  }
}
