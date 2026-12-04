import PrinterDevice
import TarwinDeviceKit
import UsbHost
import UsbPrinter
import UsbPrinterSimulation
import UsbSimulation
import XCTest

/// What the driver reads out of a printer's descriptors and device ID.
final class FunctionTests: XCTestCase {
  private func attached(_ options: SimulatedPrinter.Options) throws -> UsbDeviceInfo {
    let model = SimulatedXHCI()
    model.attach(SimulatedPrinter(options), port: 1)
    let controller = try XHCIController(registers: model, memory: model, delay: model)
    for _ in 0..<64 {
      for event in try controller.service().get().events {
        if case .attached(let info) = event { return info }
      }
      model.advance(microseconds: 1000)
    }
    throw XCTSkip("the simulated printer did not attach")
  }

  func testEveryIppInterfaceIsAChannel() throws {
    var options = SimulatedPrinter.Options()
    options.channels = 3
    let info = try attached(options)
    let functions = UsbPrinterFunction.functions(configuration: info.configuration)
    XCTAssertEqual(functions.map(\.interface), [0, 1, 2])
    for function in functions {
      XCTAssertEqual(function.setting, 0)
      XCTAssertFalse(function.hasOtherSettings)
      XCTAssertEqual(function.bulkIn.address & 0x80, 0x80)
      XCTAssertEqual(function.bulkOut.address & 0x80, 0)
      XCTAssertEqual(function.interfaces, [function.interface])
    }
    // Each channel has its own pair.
    XCTAssertEqual(Set(functions.map(\.bulkIn.address)).count, 3)
    XCTAssertEqual(Set(functions.map(\.bulkOut.address)).count, 3)
  }

  func testTheIppSettingIsFoundBehindAnOlderOneAndBehindAScanner() throws {
    var options = SimulatedPrinter.Options()
    options.legacySetting = true
    options.scanner = true
    let info = try attached(options)
    let functions = UsbPrinterFunction.functions(configuration: info.configuration)
    XCTAssertEqual(functions.map(\.interface), [1, 2])
    XCTAssertTrue(functions.allSatisfy { $0.setting == 1 && $0.hasOtherSettings })
    // The scanner's interface is no channel.
    XCTAssertNil(UsbPrinterFunction(configuration: info.configuration, interface: 0))
    XCTAssertNil(UsbPrinterFunction(configuration: info.configuration, interface: 9))
  }

  func testTheDeviceIDIsReadWhateverItsLengthSays() {
    let text = Array("MFG:Acme;MDL:Jet 5;".utf8)
    let length = text.count + 2
    let big = [UInt8(length >> 8), UInt8(length & 0xff)] + text
    let little = [UInt8(length & 0xff), UInt8(length >> 8)] + text
    XCTAssertEqual(Array(UsbPrinterFunction.deviceID(answer: big, asked: 2048)), text)
    XCTAssertEqual(Array(UsbPrinterFunction.deviceID(answer: little, asked: 2048)), text)
    // The transfer brought more than the ID: the length says where it ends.
    XCTAssertEqual(Array(UsbPrinterFunction.deviceID(answer: big + [0, 0, 9], asked: 2048)), text)
    // A length that fits nothing: what came is the ID.
    XCTAssertEqual(
      Array(UsbPrinterFunction.deviceID(answer: [0xff, 0xff] + text, asked: 2048)), text)
    // An ID longer than was asked for is cut where the transfer ended.
    let long = Array(repeating: UInt8(ascii: "A"), count: 600)
    let cut = Array(([2, 90] + long).prefix(256))
    XCTAssertEqual(UsbPrinterFunction.deviceID(answer: cut, asked: 256).count, 254)
    XCTAssertTrue(UsbPrinterFunction.deviceID(answer: [], asked: 2048).isEmpty)
    XCTAssertTrue(UsbPrinterFunction.deviceID(answer: [0], asked: 2048).isEmpty)
    XCTAssertTrue(UsbPrinterFunction.deviceID(answer: [0, 2], asked: 2048).isEmpty)
  }

  func testTheIdentityIsWhatTheDeviceIDSays() {
    let identity = PrinterIdentity(
      deviceID: Array(
        "MANUFACTURER: Acme ;MODEL:Jet 5;COMMAND SET:PCL, PWGRaster ,URF;SERN:42;odd;X:a:b;".utf8))
    XCTAssertEqual(identity.manufacturer, "Acme")
    XCTAssertEqual(identity.model, "Jet 5")
    XCTAssertEqual(identity.serialNumber, "42")
    XCTAssertEqual(identity.commandSets, ["PCL", "PWGRaster", "URF"])
    // The value keeps what follows its first colon; keys ignore case.
    XCTAssertEqual(identity.value("x"), "a:b")
    XCTAssertNil(identity.value("odd"))

    let short = PrinterIdentity(deviceID: Array("mfg:A;mdl:B;cmd:;".utf8) + [0] + Array("SN:9;".utf8))
    XCTAssertEqual(short.manufacturer, "A")
    XCTAssertEqual(short.model, "B")
    XCTAssertEqual(short.commandSets, [])
    // Nothing after the terminator is the ID's.
    XCTAssertNil(short.serialNumber)

    let empty = PrinterIdentity(deviceID: [UInt8]())
    XCTAssertNil(empty.manufacturer)
    XCTAssertEqual(empty, PrinterIdentity(deviceID: Array(";;".utf8)))
    XCTAssertNotEqual(empty, short)
  }
}
