import PlatformDevices
import XCTest

/// SPI and UART serial-bus connections from both firmware languages.
final class SerialBusDescriptionTests: XCTestCase {
  private static func little(_ value: UInt64, _ count: Int) -> [UInt8] {
    (0..<count).map { UInt8(value >> UInt64($0 * 8) & 0xff) }
  }

  private static func serial(type: UInt8, flags: UInt16, specific: [UInt8], source: String, vendor: [UInt8] = []) -> [UInt8] {
    let typed = specific + vendor
    let body =
      [1, 0, type, 0x02] + little(UInt64(flags), 2) + [1] + little(UInt64(typed.count), 2)
      + typed + Array(source.utf8) + [0]
    return [0x8e] + little(UInt64(body.count), 2) + body
  }

  private static func spi(source: String, chipSelect: UInt16, hertz: UInt32, flags: UInt16, dataBits: UInt8 = 16, phase: UInt8 = 1, polarity: UInt8 = 1, vendor: [UInt8] = []) -> [UInt8] {
    let specific = little(UInt64(hertz), 4) + [dataBits, phase, polarity] + little(UInt64(chipSelect), 2)
    return serial(type: 2, flags: flags, specific: specific, source: source, vendor: vendor)
  }

  private static func uart(source: String, baud: UInt32, flags: UInt16, parity: UInt8, lines: UInt8, rx: UInt16, tx: UInt16, vendor: [UInt8] = []) -> [UInt8] {
    let specific = little(UInt64(baud), 4) + little(UInt64(rx), 2) + little(UInt64(tx), 2) + [parity, lines]
    return serial(type: 3, flags: flags, specific: specific, source: source, vendor: vendor)
  }

  private static let end: [UInt8] = [0x79, 0x00]

  func testACPIDescribesSPIAndUARTConnections() {
    let spi = Self.spi(
      source: "\\SPIC", chipSelect: 3, hertz: 12_000_000, flags: 0x3, vendor: [0xaa, 0xbb])
    // hardware flow control (1), two stop bits (3), eight data bits (3) and big endian (1)
    let flags = UInt16(1 | 3 << 2 | 3 << 4 | 1 << 7)
    let uart = Self.uart(
      source: "\\UAR0", baud: 115_200, flags: flags, parity: 2, lines: 0x0c, rx: 64, tx: 32,
      vendor: [1])
    let decoded = acpiResources(spi + uart + Self.end)
    XCTAssertEqual(
      decoded?.resources,
      [
        .spi(
          controller: "\\SPIC", chipSelect: 3, wireMode: .threeWire, devicePolarity: .activeHigh,
          dataBits: 16, clockPhase: .second, clockPolarity: .startsHigh, hertz: 12_000_000),
        .uart(
          controller: "\\UAR0", endianness: .big, dataBits: .eight, stopBits: .two,
          flowControl: .hardware, parity: .odd, linesEnabled: 0x0c, receiveFIFOBytes: 64,
          transmitFIFOBytes: 32, baudRate: 115_200),
      ])

    // Unsupported serial types are still skipped rather than mistaken for
    // another bus, and signaling values the bus cannot carry describe
    // nothing, the way an out-of-range I2C address does; a type-specific
    // payload too short to hold the bus's fields is refused as malformed.
    let csi = Self.serial(type: 4, flags: 0, specific: [0], source: "\\CSI0")
    XCTAssertEqual(acpiResources(csi + Self.end)?.resources, [])
    let brokenPhase = Self.spi(source: "\\SPIC", chipSelect: 0, hertz: 1, flags: 0, phase: 9)
    XCTAssertEqual(acpiResources(brokenPhase + Self.end)?.resources, [])
    let brokenParity = Self.uart(source: "\\UAR0", baud: 1, flags: 0, parity: 9, lines: 0, rx: 0, tx: 0)
    XCTAssertEqual(acpiResources(brokenParity + Self.end)?.resources, [])
    var short = Self.spi(source: "\\SPIC", chipSelect: 0, hertz: 1, flags: 0)
    short[10] = 4  // the type-specific length cannot hold SPI's nine bytes
    XCTAssertNil(acpiResources(short + Self.end))
  }

  func testDeviceTreeDescribesSPIChildDevices() {
    let tree = TreeNode(
      name: "",
      properties: [
        ("compatible", TreeNode.strings(["acme,board"])), ("#address-cells", TreeNode.cells([1])),
        ("#size-cells", TreeNode.cells([0])),
      ],
      children: [
        TreeNode(
          name: "spi@1000",
          properties: [
            ("compatible", TreeNode.strings(["acme,spi"])), ("reg", TreeNode.cells([0x1000, 0x100])),
            ("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([0])),
          ],
          children: [
            TreeNode(
              name: "flash@2",
              properties: [
                ("compatible", TreeNode.strings(["acme,flash"])), ("reg", TreeNode.cells([2])),
                ("spi-max-frequency", TreeNode.cells([20_000_000])),
                ("spi-bits-per-word", TreeNode.cells([16])), ("spi-cpol", []), ("spi-cpha", []),
                ("spi-cs-high", []), ("spi-3wire", []),
              ])
          ])
      ])
    let nodes = try! deviceTreePlatformNodes(tree.flattened()).get()
    let flash = try! XCTUnwrap(nodes.first { $0.path == "/spi@1000/flash@2" })
    XCTAssertEqual(
      flash.resources,
      [
        .spi(
          controller: "/spi@1000", chipSelect: 2, wireMode: .threeWire,
          devicePolarity: .activeHigh, dataBits: 16, clockPhase: .second,
          clockPolarity: .startsHigh, hertz: 20_000_000)
      ])

    // A SPI child with no firmware-described maximum clock is not given an
    // invented one, and a register wider than the bus binding describes no
    // chip-select connection either.
    let withoutClock = TreeNode(
      name: "",
      properties: [("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([0]))],
      children: [
        TreeNode(
          name: "spi-0",
          properties: [("#address-cells", TreeNode.cells([1])), ("#size-cells", TreeNode.cells([0]))],
          children: [
            TreeNode(
              name: "device@1",
              properties: [("compatible", TreeNode.strings(["acme,device"])), ("reg", TreeNode.cells([1]))])
          ])
      ])
    let plain = try! deviceTreePlatformNodes(withoutClock.flattened()).get()
    XCTAssertEqual(plain.first { $0.path == "/spi-0/device@1" }?.resources, [])
  }
}
