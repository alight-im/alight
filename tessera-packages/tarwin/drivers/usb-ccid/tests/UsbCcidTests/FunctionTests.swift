import SmartCardDevice
import UsbCcidSimulation
import UsbHost
import UsbSimulation
import XCTest

@testable import UsbCcid

final class FunctionTests: XCTestCase {
  private func function(_ change: (inout SimulatedCardReader.Options) -> Void = { _ in }) throws
    -> UsbCcidFunction?
  {
    var options = SimulatedCardReader.Options()
    change(&options)
    let reader = SimulatedCardReader(options)
    let bus = try SimulatedBus { $0.attach(reader, port: 1) }
    let info = try XCTUnwrap(bus.device(port: 1))
    return UsbCcidFunction(
      configuration: info.configuration, descriptors: info.configurationBytes,
      interface: reader.interface)
  }

  func testReadsWhatTheReaderSaysOfItself() throws {
    let function = try XCTUnwrap(
      try function {
        $0.slots = 3
        $0.voltages = 0b011
        $0.protocols = 2
        $0.maxFieldSize = 120
        $0.maxMessageBytes = 300
        $0.selectsVoltage = true
        $0.negotiatesFieldSize = true
      })
    XCTAssertEqual(function.slots, 3)
    // Lowest voltage first: 3 V, then 5 V.
    XCTAssertEqual(function.voltages, [2, 1])
    XCTAssertEqual(function.protocols, [.t1])
    XCTAssertEqual(function.maxIFSD, 120)
    XCTAssertEqual(function.maxMessageBytes, 300)
    XCTAssertEqual(function.level, .tpdu)
    XCTAssertTrue(function.selectsVoltage)
    XCTAssertTrue(function.negotiatesIFSD)
    XCTAssertFalse(function.configuresParameters)
    XCTAssertFalse(function.negotiatesParameters)
    XCTAssertEqual(function.bulkIn.address, SimulatedCardReader.bulkIn)
    XCTAssertEqual(function.bulkOut.address, SimulatedCardReader.bulkOut)
    XCTAssertEqual(function.interruptIn?.address, SimulatedCardReader.interruptIn)
  }

  func testFindsTheInterfaceBesideAKeyboardAndTheDescriptorAfterTheEndpoints() throws {
    let function = try XCTUnwrap(
      try function {
        $0.keyboard = true
        $0.descriptorAfterEndpoints = true
        $0.hasInterrupt = false
        $0.level = .extendedAPDU
      })
    XCTAssertEqual(function.interface, 1)
    XCTAssertNil(function.interruptIn)
    XCTAssertEqual(function.level, .extendedAPDU)
    XCTAssertEqual(function.interfaces, [1])
  }

  func testEveryCcidInterfaceOfAConfigurationIsFound() throws {
    var options = SimulatedCardReader.Options()
    options.keyboard = true
    let reader = SimulatedCardReader(options)
    let bus = try SimulatedBus { $0.attach(reader, port: 1) }
    let info = try XCTUnwrap(bus.device(port: 1))
    let found = UsbCcidFunction.functions(
      configuration: info.configuration, descriptors: info.configurationBytes)
    XCTAssertEqual(found.map(\.interface), [1])
    // The keyboard is none.
    XCTAssertNil(
      UsbCcidFunction(
        configuration: info.configuration, descriptors: info.configurationBytes, interface: 0))
  }

  func testAReaderThatSpeaksNoProtocolOrPowersNoCardIsNone() throws {
    XCTAssertNil(try function { $0.protocols = 0 })
    XCTAssertNil(try function { $0.voltages = 0 })
    XCTAssertNotNil(
      try function {
        $0.voltages = 0
        $0.selectsVoltage = true
      })
    XCTAssertNil(try function { $0.maxMessageBytes = 10 })
  }

  func testATruncatedDescriptorIsRefused() throws {
    let reader = SimulatedCardReader()
    let bus = try SimulatedBus { $0.attach(reader, port: 1) }
    let info = try XCTUnwrap(bus.device(port: 1))
    let bytes = info.configurationBytes
    for cut in stride(from: 9, to: bytes.count - 30, by: 5) {
      XCTAssertNil(
        UsbCcidFunction(
          configuration: info.configuration, descriptors: Array(bytes[..<cut]), interface: 0),
        "cut at \(cut)")
    }
  }

  // MARK: Messages

  func testAMessageSurvivesItsBytes() throws {
    let message = UsbCcidMessage(
      kind: UsbCcidMessage.Kind.transferBlock.rawValue, slot: 2, sequence: 200,
      specific: (1, 2, 3), data: pattern(300, seed: 1))
    let bytes = message.bytes
    XCTAssertEqual(UsbCcidMessage.length(of: bytes), bytes.count)
    XCTAssertEqual(UsbCcidMessage(bytes), message)
    XCTAssertNil(UsbCcidMessage(Array(bytes.dropLast())))
    XCTAssertNil(UsbCcidMessage(bytes + [0]))
    XCTAssertNil(UsbCcidMessage.length(of: bytes.prefix(9)))
  }

  func testNotificationsNameSlotsAcrossBytes() throws {
    // Slot 0 present and changed, slot 1 absent, slot 4 present.
    let notification = UsbCcidNotification([0x50, 0b0000_0011, 0b0000_0001], slots: 5)
    guard case .slotChange(let states)? = notification else { return XCTFail() }
    XCTAssertEqual(states.map(\.present), [true, false, false, false, true])
    XCTAssertEqual(states.map(\.changed), [true, false, false, false, false])
    // A reader that sends fewer bytes than its slots need says nothing
    // of the rest.
    guard case .slotChange(let fewer)? = UsbCcidNotification([0x50, 0x01], slots: 6) else {
      return XCTFail()
    }
    XCTAssertEqual(fewer.count, 4)
    XCTAssertEqual(UsbCcidNotification([0x51, 1, 9, 2], slots: 2), .hardwareError(slot: 1, code: 2))
    XCTAssertNil(UsbCcidNotification([0x52, 0], slots: 1))
    XCTAssertNil(UsbCcidNotification([], slots: 1))
  }

  // MARK: The answer to reset

  func testAnswersToResetOfKnownCards() throws {
    // ISO/IEC 7816-3's plainest: T=0, no interface bytes, no check.
    let plain = try XCTUnwrap(SmartCardAnswerToReset([0x3b, 0x02, 0x14, 0x50]))
    XCTAssertEqual(plain.offered, [.t0])
    XCTAssertEqual(plain.initialProtocol, .t0)
    XCTAssertFalse(plain.inverseConvention)
    // A T=1 card: TA1 0x95, TD1 0x81, TD2 0x31, TA3 0xFE, TB3 0x45.
    var bytes: [UInt8] = [0x3b, 0x92, 0x95, 0x81, 0x31, 0xfe, 0x45, 0x41, 0x42]
    bytes.append(bytes.dropFirst().reduce(0, ^))
    let t1 = try XCTUnwrap(SmartCardAnswerToReset(bytes))
    XCTAssertEqual(t1.offered, [.t1])
    XCTAssertEqual(t1.speed, 0x95)
    XCTAssertEqual(t1.informationFieldSize, 0xfe)
    XCTAssertEqual(t1.waitingIntegers, 0x45)
    XCTAssertFalse(t1.usesCRC)
    XCTAssertNil(t1.specificMode)
    // The check byte counts.
    bytes[bytes.count - 1] ^= 1
    XCTAssertNil(SmartCardAnswerToReset(bytes))
    // Cut short anywhere, it is none.
    for cut in 1..<(bytes.count - 1) { XCTAssertNil(SmartCardAnswerToReset(Array(bytes[..<cut]))) }
    XCTAssertNil(SmartCardAnswerToReset([0x3c, 0x00]))
  }

  func testTheSimulatedCardsAnswersAreRead() throws {
    var options = SimulatedSmartCard.Options()
    options.protocols = [0, 1]
    options.fieldSize = 96
    options.crc = true
    options.speed = 0x96
    var answer = try XCTUnwrap(SmartCardAnswerToReset(SimulatedSmartCard(options).answerToReset))
    XCTAssertEqual(answer.offered, [.t0, .t1])
    XCTAssertEqual(answer.initialProtocol, .t0)
    XCTAssertEqual(answer.informationFieldSize, 96)
    XCTAssertTrue(answer.usesCRC)
    XCTAssertEqual(answer.speed, 0x96)

    options = SimulatedSmartCard.Options()
    options.protocols = [0, 1]
    options.specificMode = true
    options.inverseConvention = true
    answer = try XCTUnwrap(SmartCardAnswerToReset(SimulatedSmartCard(options).answerToReset))
    XCTAssertEqual(answer.initialProtocol, .t0)
    XCTAssertNotNil(answer.specificMode)
    XCTAssertTrue(answer.inverseConvention)

    options = SimulatedSmartCard.Options()
    options.protocols = [1]
    options.specificMode = true
    answer = try XCTUnwrap(SmartCardAnswerToReset(SimulatedSmartCard(options).answerToReset))
    XCTAssertEqual(answer.initialProtocol, .t1)
    XCTAssertEqual(answer.informationFieldSize, 32)
  }

  // MARK: Command APDUs

  func testTheShapesOfACommand() throws {
    let one = try XCTUnwrap(SmartCardCommand([0, 0xa4, 4, 0]))
    XCTAssertNil(one.expected)
    XCTAssertTrue(one.data.isEmpty)
    let two = try XCTUnwrap(SmartCardCommand([0, 0xb0, 0, 0, 0]))
    XCTAssertEqual(two.expected, 256)
    let three = try XCTUnwrap(SmartCardCommand([0, 0xd0, 0, 0, 2, 9, 8]))
    XCTAssertEqual(three.data, [9, 8])
    XCTAssertNil(three.expected)
    let four = try XCTUnwrap(SmartCardCommand([0, 0xa0, 0, 0, 2, 9, 8, 7]))
    XCTAssertEqual(four.data, [9, 8])
    XCTAssertEqual(four.expected, 7)
    XCTAssertFalse(four.extended)
    let long = try XCTUnwrap(SmartCardCommand(extendedCommand(0xa0, data: pattern(700, seed: 2), expects: 0)))
    XCTAssertEqual(long.data, pattern(700, seed: 2))
    XCTAssertEqual(long.expected, 65536)
    XCTAssertTrue(long.extended)
    let read = try XCTUnwrap(SmartCardCommand([0, 0xb0, 0, 0, 0, 0x02, 0x00]))
    XCTAssertEqual(read.expected, 512)
    XCTAssertTrue(read.data.isEmpty)
    // Lengths that do not count what follows.
    XCTAssertNil(SmartCardCommand([0, 0xd0, 0]))
    XCTAssertNil(SmartCardCommand([0, 0xd0, 0, 0, 3, 1, 2]))
    XCTAssertNil(SmartCardCommand([0, 0xd0, 0, 0, 2, 1, 2, 3, 4]))
    XCTAssertNil(SmartCardCommand([0, 0xd0, 0, 0, 0, 0]))
    XCTAssertNil(SmartCardCommand([0, 0xd0, 0, 0, 0, 0, 2, 1]))
  }

  // MARK: T=1 blocks

  func testBlocksSurviveTheirBytesWithEitherCheck() throws {
    let kinds: [SmartCardBlock.Kind] = [
      .information(sequence: 0, more: false), .information(sequence: 1, more: true),
      .supervisory(1, response: false), .supervisory(3, response: true),
    ]
    for crc in [false, true] {
      for kind in kinds {
        let block = SmartCardBlock(kind, [1, 2, 3])
        let bytes = block.bytes(crc: crc)
        XCTAssertEqual(SmartCardBlock(bytes, crc: crc), block)
        // Any byte wrong and it is none.
        for index in bytes.indices {
          var wrong = bytes
          wrong[index] ^= 0x10
          XCTAssertNotEqual(SmartCardBlock(wrong, crc: crc), block)
        }
        XCTAssertNil(SmartCardBlock(Array(bytes.dropLast()), crc: crc))
      }
      let ready = SmartCardBlock(.ready(sequence: 1, error: 2))
      XCTAssertEqual(SmartCardBlock(ready.bytes(crc: crc), crc: crc), ready)
    }
  }

  /// The frame check sequence of ISO/IEC 13239 for its usual test input.
  func testTheCrcIsTheFrameCheckSequence() {
    XCTAssertEqual(SmartCardBlock.check(Array("123456789".utf8), crc: true), [0x90, 0x6e])
  }

  /// The driver and the simulated card frame blocks the same way.
  func testACardTakesTheDriversBlocks() throws {
    for crc in [false, true] {
      var options = SimulatedSmartCard.Options()
      options.crc = crc
      let card = SimulatedSmartCard(options)
      XCTAssertNotNil(card.reset(voltage: 1))
      let apdu = command(0xa0, data: [5, 6, 7], expects: 0)
      let sent = SmartCardBlock(.information(sequence: 0, more: false), apdu)
      let reply = try XCTUnwrap(card.block(sent.bytes(crc: crc)))
      let block = try XCTUnwrap(SmartCardBlock(reply, crc: crc))
      XCTAssertEqual(block.kind, .information(sequence: 0, more: false))
      XCTAssertEqual(block.information, [5, 6, 7, 0x90, 0x00])
      XCTAssertEqual(card.protocolErrors, [])
    }
  }
}
