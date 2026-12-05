import SmartCardDevice
import TarwinDeviceKit
import UsbCcid
import UsbCcidSimulation
import UsbDeviceRing
import UsbHost
import UsbSimulation
import XCTest

// PIN entry on the reader's keypad (CCID 1.1 section 6.1.11): the driver
// serializes the operation into the PIN data structure, the simulated
// reader formats the entered digits into the command by the structure's
// own rules, and the card answers the command it forms.
final class PINTests: XCTestCase {
  private func card(_ application: @escaping ([UInt8], [UInt8], Int?) -> SimulatedCardAnswer = {
    _, _, _ in SimulatedCardAnswer()
  }) -> SimulatedSmartCard {
    let card = SimulatedSmartCard()
    card.application = application
    return card
  }

  private func pinReader(_ change: (inout SimulatedCardReader.Options) -> Void = { _ in })
    -> SimulatedCardReader.Options
  {
    var options = SimulatedCardReader.Options()
    options.level = .shortAPDU
    options.pinVerification = true
    options.pinModification = true
    change(&options)
    return options
  }

  /// The formatting of spec example 8.1.5: ASCII, left justified, no
  /// position shift.
  private func asciiBlock(_ bytes: Int) -> SmartCardPINFormatting {
    var formatting = SmartCardPINFormatting()
    formatting.format = .ascii
    formatting.blockBytes = bytes
    formatting.position = 0
    formatting.positionInBytes = false
    return formatting
  }

  func testVerificationFormatsTheEnteredDigits() throws {
    var received: [UInt8]?
    let inserted = card { _, data, _ in
      received = data
      return SimulatedCardAnswer(status: 0x9000)
    }
    let rig = try Rig(pinReader(), cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.pinEntries = ["1357"]
    // CCID 1.1 example 8.1.5: PIN 1357, ASCII, left justification, an
    // eight-byte block of padding.
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting = asciiBlock(8)
    try rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }.get()
    try rig.finish()
    XCTAssertEqual(received, [0x31, 0x33, 0x35, 0x37, 0xff, 0xff, 0xff, 0xff])
    XCTAssertEqual(try rig.driver.takeResponse(slot: 0).get(), [0x90, 0x00])
    XCTAssertNil(try rig.state().failure)
    // The digits never left the reader: the host's structure carries
    // only the padding the template had.
    rig.assertClean([inserted])
  }

  func testVerificationBcdRightJustified() throws {
    var received: [UInt8]?
    let inserted = card { _, data, _ in
      received = data
      return SimulatedCardAnswer(status: 0x9000)
    }
    let rig = try Rig(pinReader(), cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.pinEntries = ["13579"]
    // CCID 1.1 example 8.1.4: PIN 13579, BCD, right justification, one
    // control byte before the block, the padding zeroed.
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [0x01, 0, 0, 0, 0])
    verification.formatting.format = .bcd
    verification.formatting.rightJustified = true
    verification.formatting.position = 1
    verification.formatting.positionInBytes = true
    verification.formatting.blockBytes = 4
    verification.minimumDigits = 4
    verification.maximumDigits = 8
    try rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }.get()
    try rig.finish()
    XCTAssertEqual(received, [0x01, 0x00, 0x01, 0x35, 0x79])
    rig.assertClean([inserted])
  }

  func testModificationFormatsBothPinsWithTheirLengths() throws {
    var received: [UInt8]?
    let inserted = card { _, data, _ in
      received = data
      return SimulatedCardAnswer(status: 0x9000)
    }
    let rig = try Rig(pinReader(), cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.pinEntries = ["1234", "56789", "56789"]
    // CCID 1.1 example 8.2.2: ASCII, left justification, blocks of
    // seven bytes at insertion offsets 0 and 8, the length in four bits
    // at bit position 4 from each offset, confirmation entered.
    var modification = SmartCardPINModification()
    modification.apdu = command(0x24, data: [0x20] + [UInt8](repeating: 0xff, count: 7)
      + [0x20] + [UInt8](repeating: 0xff, count: 7))
    modification.formatting = asciiBlock(7)
    modification.formatting.position = 1
    modification.formatting.positionInBytes = true
    modification.formatting.lengthBits = 4
    modification.formatting.lengthPosition = 4
    modification.formatting.lengthPositionInBytes = false
    modification.insertionOffsetOld = 0
    modification.insertionOffsetNew = 8
    modification.confirmation = true
    modification.currentPIN = true
    modification.maximumDigits = 7
    modification.messages = .indices([0, 1, 2])
    try rig.call { $0.enterPIN(slot: 0, operation: .modify(modification), &$1) }.get()
    try rig.finish()
    XCTAssertEqual(
      received,
      [0x24, 0x31, 0x32, 0x33, 0x34, 0xff, 0xff, 0xff,
        0x25, 0x35, 0x36, 0x37, 0x38, 0x39, 0xff, 0xff])
    rig.assertClean([inserted])
  }

  func testTheStructureTheDriverSendsIsTheSpecLayout() throws {
    // The bytes on the wire, independently of what the reader does with
    // them: bPINOperation, bTimeOut, the three formatting bytes, the
    // digit limits most-first, validation, messages, language, the
    // message index, three prologue zeroes, the APDU.
    let inserted = card()
    let rig = try Rig(pinReader(), cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.pinEntries = ["1234"]
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting = asciiBlock(8)
    verification.timeoutSeconds = 30
    verification.language = 0x0409
    verification.messages = .indices([0])
    verification.validation = [.maxSizeReached, .validationKey]
    rig.reader.hold()
    try rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }.get()
    try rig.run { rig.reader.messages[0x69, default: 0] > 0 }
    rig.reader.release()
    try rig.finish()
    // The reader saw no breach of the class rules.
    rig.assertClean([inserted])
  }

  func testEntryWithoutDigitsTimesOut() throws {
    let inserted = card()
    let rig = try Rig(pinReader(), cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting = asciiBlock(8)
    try rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }.get()
    let state = try rig.finish()
    XCTAssertEqual(state.failure, .pinTimeout)
    XCTAssertEqual(inserted.commands, 0)
    rig.assertClean([inserted])
  }

  func testEntryCancelledOnTheKeypad() throws {
    let inserted = card()
    let rig = try Rig(pinReader(), cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.pinEntryCancelled = true
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting = asciiBlock(8)
    try rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }.get()
    let state = try rig.finish()
    XCTAssertEqual(state.failure, .pinCancelled)
    XCTAssertEqual(inserted.commands, 0)
    rig.assertClean([inserted])
  }

  func testVerificationIsRefusedOnAReaderWithoutIt() throws {
    let inserted = card()
    let rig = try Rig(pinReader { $0.pinVerification = false }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting = asciiBlock(8)
    let refused = rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }
    guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
    XCTAssertEqual(rig.reader.messages[0x69, default: 0], 0)
    rig.assertClean([inserted])
  }

  func testAnInstructionThatIsNoPinCommandIsRefused() throws {
    let inserted = card()
    let rig = try Rig(pinReader(), cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.pinEntries = ["1234"]
    var verification = SmartCardPINVerification()
    // INS 0xa0 is no VERIFY: the reader protects the PIN's capture.
    verification.apdu = command(0xa0, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting = asciiBlock(8)
    try rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }.get()
    let state = try rig.finish()
    guard case .reader = state.failure else { return XCTFail("\(state.failure as Any)") }
    XCTAssertEqual(inserted.commands, 0)
    XCTAssertEqual(rig.reader.pinEntries, ["1234"], "the entry was never taken")
    rig.assertClean([inserted])
  }

  func testCancelEndsAPinEntry() throws {
    let inserted = card()
    let rig = try Rig(pinReader(), cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.hold()
    rig.reader.pinEntries = ["1234"]
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting = asciiBlock(8)
    let sent = rig.reader.messages[0x69, default: 0]
    try rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }.get()
    try rig.run { rig.reader.messages[0x69, default: 0] > sent }
    try rig.call { $0.cancel(slot: 0, &$1) }.get()
    let state = try rig.finish()
    XCTAssertEqual(state.failure, .cancelled)
    XCTAssertEqual(state.presence, .present)
    rig.assertClean([inserted])
  }

  func testThePinEntryWaitsAsLongAsItsUser() throws {
    let inserted = card()
    var configuration = UsbCcidConfiguration()
    configuration.responseMilliseconds = 40
    configuration.pinMilliseconds = 5000
    let rig = try Rig(pinReader(), configuration: configuration, cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.hold()
    rig.reader.pinEntries = ["1234"]
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting = asciiBlock(8)
    try rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }.get()
    try rig.run(turns: 100) { false }
    // The wait the driver armed is the PIN entry's, not a command's.
    XCTAssertEqual(rig.waits.last, 5000)
    // Far past a command's deadline, the exchange is still waiting.
    try rig.run(turns: 300, microseconds: 1000) { false }
    XCTAssertEqual(try rig.state().activity, .exchanging)
    rig.reader.release()
    XCTAssertNil(try rig.finish().failure)
    rig.assertClean([inserted])
  }

  func testVerificationAtExtendedLevel() throws {
    var received: [UInt8]?
    let inserted = card { _, data, _ in
      received = data
      return SimulatedCardAnswer(status: 0x9000)
    }
    let rig = try Rig(pinReader { $0.level = .extendedAPDU }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.pinEntries = ["4711"]
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting = asciiBlock(8)
    try rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }.get()
    try rig.finish()
    XCTAssertEqual(received, [0x34, 0x37, 0x31, 0x31, 0xff, 0xff, 0xff, 0xff])
    rig.assertClean([inserted])
  }

  func testASuspendWaitsForTheEntry() throws {
    let inserted = card()
    let rig = try Rig(pinReader(), cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.hold()
    rig.reader.pinEntries = ["1234"]
    var verification = SmartCardPINVerification()
    verification.apdu = command(0x20, data: [UInt8](repeating: 0xff, count: 8))
    verification.formatting = asciiBlock(8)
    try rig.call { $0.enterPIN(slot: 0, operation: .verify(verification), &$1) }.get()
    try rig.run(turns: 20) { false }
    var result = UsbCcidService()
    XCTAssertFalse(rig.driver.suspend(&result))
    rig.assertClean([inserted])
  }
}
