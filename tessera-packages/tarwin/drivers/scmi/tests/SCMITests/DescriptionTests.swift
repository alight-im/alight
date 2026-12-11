import PlatformServices
import SCMI
import SCMISimulation
import XCTest

/// A small flattened-device-tree writer for the parser's tests.
private struct TreeNode {
  var name: String
  var properties: [(name: String, value: [UInt8])]
  var children: [TreeNode]

  init(
    _ name: String, _ properties: [(name: String, value: [UInt8])] = [],
    _ children: [TreeNode] = []
  ) {
    self.name = name
    self.properties = properties
    self.children = children
  }

  static func cells(_ values: [UInt32]) -> [UInt8] {
    values.flatMap { [UInt8($0 >> 24), UInt8($0 >> 16 & 0xff), UInt8($0 >> 8 & 0xff), UInt8($0 & 0xff)] }
  }
  static func strings(_ values: [String]) -> [UInt8] {
    values.flatMap { Array($0.utf8) + [0] }
  }

  func flattened() -> [UInt8] {
    var structure: [UInt8] = []
    var strings: [UInt8] = []
    var offsets: [String: UInt32] = [:]
    func pad() { while structure.count % 4 != 0 { structure.append(0) } }
    func emit(_ node: TreeNode, root: Bool) {
      structure += Self.cells([1])
      structure += root ? [0] : Array(node.name.utf8) + [0]
      pad()
      for property in node.properties {
        let offset: UInt32
        if let known = offsets[property.0] {
          offset = known
        } else {
          offset = UInt32(strings.count)
          offsets[property.0] = offset
          strings += Array(property.0.utf8) + [0]
        }
        structure += Self.cells([3, UInt32(property.1.count), offset])
        structure += property.1
        pad()
      }
      for child in node.children { emit(child, root: false) }
      structure += Self.cells([2])
    }
    emit(self, root: true)
    structure += Self.cells([9])
    let header = 40
    let reservations = 16
    let structOffset = header + reservations
    let stringOffset = structOffset + structure.count
    let total = stringOffset + strings.count
    var out = Self.cells([
      0xd00d_feed, UInt32(total), UInt32(structOffset), UInt32(stringOffset), UInt32(header), 17,
      16, 0, UInt32(strings.count), UInt32(structure.count),
    ])
    out += [UInt8](repeating: 0, count: reservations)
    out += structure
    out += strings
    return out
  }
}

final class DescriptionTests: XCTestCase {
  private func tree(protocolChildren: [TreeNode], reg: UInt32 = 0x19) -> [UInt8] {
    TreeNode(
      "", [],
      [
        TreeNode(
          "firmware", [],
          [
            TreeNode(
              "scmi", [],
              [
                TreeNode(
                  "protocol@19", [("reg", TreeNode.cells([reg]))],
                  protocolChildren)
              ])
          ])
      ]).flattened()
  }

  private func refusal(
    of result: Result<SCMIPinControlDescription, SCMIPinControlTreeRefusal>
  ) -> SCMIPinControlTreeRefusal? {
    if case .failure(let refusal) = result { return refusal }
    return nil
  }

  func testProtocol19StatesAreReadFromFlattenedDeviceTree() {
    let blob = tree(protocolChildren: [
      TreeNode(
        "i2c2-pins",
        [
          ("phandle", TreeNode.cells([0x81])),
          ("groups", TreeNode.strings(["g_i2c2_a", "g_i2c2_b"])),
          ("function", TreeNode.strings(["f_i2c2"])),
        ]),
      TreeNode(
        "keys-pins",
        [
          ("phandle", TreeNode.cells([0x82])),
          ("pins", TreeNode.strings(["gpio_5_17", "gpio_5_20"])),
          ("bias-pull-up", []),
          ("input-schmitt-enable", []),
          ("drive-strength", TreeNode.cells([24])),
          ("slew-rate", TreeNode.cells([2])),
          ("low-power-enable", []),
        ]),
      TreeNode(
        "mdio-pins",
        [
          ("phandle", TreeNode.cells([0x83])),
          ("groups", TreeNode.strings(["g_avb_mdio"])),
          ("bias-disable", []),
          ("input-schmitt-disable", []),
          ("drive-strength-microamp", TreeNode.cells([900])),
          ("low-power-disable", []),
        ]),
    ])

    XCTAssertEqual(
      scmiPinControlDescription(deviceTree: blob, path: "/firmware/scmi/protocol@19"),
      .success(
        SCMIPinControlDescription(states: [
          SCMIPinControlStateDescription(
            name: "i2c2-pins", firmwareHandle: 0x81,
            groups: ["g_i2c2_a", "g_i2c2_b"], function: "f_i2c2"),
          SCMIPinControlStateDescription(
            name: "keys-pins", firmwareHandle: 0x82, pins: ["gpio_5_17", "gpio_5_20"],
            configuration: PinConfiguration(
              bias: .pullUp, inputSchmitt: true, driveStrength: 24_000, slewRate: 2,
              lowPowerMode: 1)),
          SCMIPinControlStateDescription(
            name: "mdio-pins", firmwareHandle: 0x83, groups: ["g_avb_mdio"],
            configuration: PinConfiguration(
              bias: PinBias.none, inputSchmitt: false, driveStrength: 900, lowPowerMode: 0)),
        ])))
  }

  func testDisabledAndMalformedStatesAreNotOffered() {
    let blob = tree(protocolChildren: [
      TreeNode(
        "disabled-pins",
        [
          ("phandle", TreeNode.cells([0x84])),
          ("pins", TreeNode.strings(["gpio_5_17"])),
          ("status", TreeNode.strings(["disabled"])),
        ]),
      TreeNode(
        "okay-pins",
        [
          ("phandle", TreeNode.cells([0x85])),
          ("pins", TreeNode.strings(["gpio_5_20"])),
          ("status", TreeNode.strings(["okay"])),
        ]),
    ])
    XCTAssertEqual(
      scmiPinControlDescription(deviceTree: blob, path: "/firmware/scmi/protocol@19"),
      .success(
        SCMIPinControlDescription(states: [
          SCMIPinControlStateDescription(
            name: "okay-pins", firmwareHandle: 0x85, pins: ["gpio_5_20"])
        ])))
  }

  func testParsedDeviceTreeStateSelectsOnThePlatform() async throws {
    let blob = tree(protocolChildren: [
      TreeNode(
        "uart-pins",
        [
          ("phandle", TreeNode.cells([0x91])),
          ("groups", TreeNode.strings(["uart-pins"])),
          ("function", TreeNode.strings(["uart"])),
          ("bias-pull-up", []),
        ])
    ])
    let description = try scmiPinControlDescription(
      deviceTree: blob, path: "/firmware/scmi/protocol@19"
    ).get()
    let bench = Bench()
    bench.environment.pinDescription = description
    try await bench.start().get()
    let pins = try bench.pins
    try pins.select(state: 0, replacing: nil).get()
    XCTAssertEqual(try pins.multiplexer(pin: 0).get(), 0)
  }

  func testWrongProtocolNodeIsRefused() {
    let blob = tree(protocolChildren: [], reg: 0x14)
    XCTAssertEqual(
      refusal(of: scmiPinControlDescription(deviceTree: blob, path: "/firmware/scmi/protocol@19")),
      .notPinControlProtocol("/firmware/scmi/protocol@19"))
  }

  func testUnsupportedElectricalEvidenceIsRefusedRatherThanDropped() {
    let blob = tree(protocolChildren: [
      TreeNode(
        "wake-pins",
        [
          ("pins", TreeNode.strings(["gpio_5_17"])),
          ("bias-high-impedance", []),
        ])
    ])
    XCTAssertEqual(
      refusal(of: scmiPinControlDescription(deviceTree: blob, path: "/firmware/scmi/protocol@19")),
      .unsupportedStateProperty("wake-pins", "bias-high-impedance"))
  }

  func testMalformedStatePropertiesAreRefused() {
    let blob = tree(protocolChildren: [
      TreeNode(
        "conflicting-pins",
        [
          ("pins", TreeNode.strings(["gpio_5_17"])),
          ("bias-pull-up", []),
          ("bias-pull-down", []),
        ])
    ])
    XCTAssertEqual(
      refusal(of: scmiPinControlDescription(deviceTree: blob, path: "/firmware/scmi/protocol@19")),
      .badState("conflicting-pins", "bias-pull-down"))
  }

  func testTruncatedTreeIsRefused() {
    var blob = tree(protocolChildren: [])
    blob[4] = 0xff
    blob[5] = 0xff
    blob[6] = 0xff
    blob[7] = 0xff
    XCTAssertEqual(
      refusal(of: scmiPinControlDescription(deviceTree: blob, path: "/firmware/scmi/protocol@19")),
      .malformed(at: 4))
  }
}
