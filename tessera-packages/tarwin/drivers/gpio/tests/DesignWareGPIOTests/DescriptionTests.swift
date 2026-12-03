import DesignWareGPIO
import XCTest

/// What a device tree says about the controller's ports.
final class DescriptionTests: XCTestCase {
  struct Port {
    var name: String
    var properties: [(String, [UInt32])] = []
    var compatible = "snps,dw-apb-gpio-port"
    var status: String?
  }

  func tree(
    compatible: [String] = ["snps,dw-apb-gpio"], ports: [Port], path: [String] = ["soc", "gpio@20000"]
  ) -> [UInt8] {
    var writer = TreeWriter()
    writer.begin("")
    writer.begin("chosen")
    writer.property("bootargs", strings: ["quiet"])
    writer.end()
    for name in path.dropLast() { writer.begin(name) }
    writer.begin("serial@10000")
    writer.property("compatible", strings: ["ns16550a"])
    writer.end()
    writer.begin(path.last!)
    writer.property("compatible", strings: compatible)
    writer.property("reg", cells: [0x20000, 0x1000])
    for port in ports {
      writer.begin(port.name)
      writer.property("compatible", strings: [port.compatible])
      if let status = port.status { writer.property("status", strings: [status]) }
      for (name, cells) in port.properties { writer.property(name, cells: cells) }
      writer.begin("hog")
      writer.property("reg", cells: [9, 9])
      writer.property("ngpios", cells: [77])
      writer.end()
      writer.end()
    }
    writer.end()
    for _ in path.dropLast() { writer.end() }
    writer.end()
    return writer.blob()
  }

  func testPortsAreReadWithTheirWidths() throws {
    let blob = tree(ports: [
      Port(name: "gpio-port@1", properties: [("reg", [1]), ("snps,nr-gpios", [8])]),
      Port(name: "gpio-port@0", properties: [("reg", [0]), ("ngpios", [20]), ("snps,nr-gpios", [3])]),
      Port(name: "gpio-port@3", properties: [("reg", [3])]),
      Port(name: "gpio-port@2", properties: [("reg", [2]), ("ngpios", [4])], status: "disabled"),
      Port(name: "leds", properties: [("reg", [2])], compatible: "gpio-leds"),
    ])
    let description = try designWareGPIODescription(deviceTree: blob, path: "/soc/gpio@20000").get()
    XCTAssertEqual(description.widths, [20, 8, 0, 32])
    XCTAssertEqual(description.lineCount, 128)
    XCTAssertEqual(DesignWareGPIODescription.line(port: 1, pin: 7), 39)
    let other = try designWareGPIODescription(
      deviceTree: tree(
        compatible: ["vendor,gpio", "apm,dw-apb-gpio"],
        ports: [Port(name: "a", properties: [("reg", [0]), ("ngpios", [1])], status: "okay")],
        path: ["gpio"]), path: "/gpio"
    ).get()
    XCTAssertEqual(other.widths, [1, 0, 0, 0])
    XCTAssertEqual(other.lineCount, 1)
  }

  func testWhatIsNotAControllerOrNotAPortIsRefused() {
    let good = Port(name: "a", properties: [("reg", [0])])
    func refusal(_ blob: [UInt8], _ path: String = "/soc/gpio@20000") -> DesignWareGPIORefusal? {
      if case .failure(let refusal) = designWareGPIODescription(deviceTree: blob, path: path) {
        return refusal
      }
      return nil
    }
    XCTAssertEqual(refusal(tree(ports: [good]), "/soc/gpio@30000"), .noSuchNode)
    XCTAssertEqual(refusal(tree(ports: [good]), "/gpio@20000"), .noSuchNode)
    XCTAssertEqual(refusal(tree(ports: [good]), "/"), .noSuchNode)
    XCTAssertEqual(refusal(tree(ports: [good]), "/soc/serial@10000"), .notAController)
    XCTAssertEqual(refusal(tree(compatible: ["snps,dw-apb-gpio-v9"], ports: [good])), .notAController)
    XCTAssertEqual(refusal(tree(ports: [])), .noPorts)
    XCTAssertEqual(
      refusal(tree(ports: [Port(name: "a", properties: [("reg", [0])], status: "disabled")])),
      .noPorts)
    XCTAssertEqual(refusal([1, 2, 3]), .notADeviceTree)
    let bad: [[(String, [UInt32])]] = [
      [], [("reg", [4])], [("reg", [0, 0])], [("reg", [0]), ("ngpios", [0])],
      [("reg", [0]), ("ngpios", [33])], [("reg", [0]), ("snps,nr-gpios", [1, 2])],
      [("reg", [0]), ("ngpios", [])],
    ]
    for properties in bad {
      guard case .badPort("a", _)? = refusal(tree(ports: [Port(name: "a", properties: properties)]))
      else { return XCTFail("\(properties) was taken for a port") }
    }
    guard case .badPort("b", _)? = refusal(
      tree(ports: [good, Port(name: "b", properties: [("reg", [0])])]))
    else { return XCTFail("a port described twice was accepted") }
  }

  func testDamagedTreesAreRefusedNotRead() {
    let blob = tree(ports: [
      Port(name: "a", properties: [("reg", [0]), ("ngpios", [16])]),
      Port(name: "b", properties: [("reg", [1])]),
    ])
    for length in 0..<blob.count {
      guard case .failure = designWareGPIODescription(
        deviceTree: Array(blob[..<length]), path: "/soc/gpio@20000")
      else { return XCTFail("a tree cut at \(length) was read") }
    }
    var random = Lehmer(state: 0x9e37_79b9)
    for _ in 0..<20_000 {
      var damaged = blob
      for _ in 0..<Int.random(in: 1...3, using: &random) {
        damaged[Int.random(in: 0..<damaged.count, using: &random)] = UInt8.random(in: 0...255, using: &random)
      }
      // Whatever it answers, it answers: no trap, and only what a
      // controller can be.
      if case .success(let description) = designWareGPIODescription(
        deviceTree: damaged, path: "/soc/gpio@20000")
      {
        XCTAssertEqual(description.widths.count, 4)
        XCTAssertTrue(description.widths.allSatisfy { (0...32).contains($0) })
      }
    }
  }

  func testDescriptionsThatAreNotAControllerCannotBeMade() {
    XCTAssertNil(DesignWareGPIODescription(widths: []))
    XCTAssertNil(DesignWareGPIODescription(widths: [0, 0]))
    XCTAssertNil(DesignWareGPIODescription(widths: [33]))
    XCTAssertNil(DesignWareGPIODescription(widths: [8, -1]))
    XCTAssertNil(DesignWareGPIODescription(widths: [1, 1, 1, 1, 1]))
    XCTAssertEqual(DesignWareGPIODescription(widths: [0, 5])?.lineCount, 37)
  }
}
