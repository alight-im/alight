import SmartCardDevice
import TarwinDeviceKit
import UsbCcid
import UsbCcidSimulation
import XCTest

// The driver on a reader of the character exchange level: the reader
// clocks characters out and back knowing no protocol, so the procedure
// bytes of T=0, the framing of T=1 and the selection's echo are the
// host's work. These run the shipped driver against the simulated
// reader and card, which share nothing with it.

final class CharacterTests: XCTestCase {
  private func card(_ change: (inout SimulatedSmartCard.Options) -> Void = { _ in })
    -> SimulatedSmartCard
  {
    var options = SimulatedSmartCard.Options()
    change(&options)
    return SimulatedSmartCard(options)
  }
  private func reader(_ change: (inout SimulatedCardReader.Options) -> Void = { _ in })
    -> SimulatedCardReader.Options
  {
    var options = SimulatedCardReader.Options()
    options.level = .character
    change(&options)
    return options
  }

  private func isPowered(_ state: SmartCardSlotState, _ link: SmartCardProtocol) -> Bool {
    if case .powered(_, let spoken) = state.presence { return spoken == link }
    return false
  }

  // MARK: Bring-up

  func testAReaderOfSingleCharactersIsDriven() throws {
    let inserted = card { $0.protocols = [0] }
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertEqual(rig.function.level, .character)
    XCTAssertTrue(try rig.start())
    XCTAssertEqual(rig.events, [.ready])
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    rig.assertClean([inserted])
  }

  func testCharacterLevelPowerOnNegotiatesT1() throws {
    // A card offering both protocols is in T=0 after its reset: the
    // host offers T=1 in a selection of its own, the card's echo comes
    // back character by character, and the card is told what it may
    // take in one block.
    let inserted = card { $0.protocols = [0, 1] }
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertEqual(inserted.ppsExchanges, 1)
    XCTAssertEqual(inserted.negotiatedProtocol, 1)
    XCTAssertEqual(inserted.announcedFieldSize.map(Int.init), rig.function.maxIFSD)
    // Nothing of parameters was asked or set on the reader: it carries
    // no protocol they would mean anything to.
    XCTAssertNil(rig.reader.messages[0x61])
    XCTAssertNil(rig.reader.messages[0x6c])
    rig.assertClean([inserted])
  }

  func testCharacterLevelT1OnlyCardNeedsNoSelection() throws {
    let inserted = card()
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertEqual(inserted.ppsExchanges, 0)
    XCTAssertEqual(inserted.announcedFieldSize.map(Int.init), rig.function.maxIFSD)
    rig.assertClean([inserted])
  }

  func testCharacterLevelT0CardIsNotNegotiatedWith() throws {
    let inserted = card { $0.protocols = [0] }
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    XCTAssertEqual(inserted.ppsExchanges, 0)
    rig.assertClean([inserted])
  }

  // MARK: T=0

  func testCharacterT0Read() throws {
    let inserted = card { $0.protocols = [0] }
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    // INS 0xB0 answers with P1 P2 bytes of the card's pattern.
    let response = try XCTUnwrap(rig.exchange(command(0xb0, 0, 12, expects: 12)))
    XCTAssertEqual(response, cardPattern(12) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testCharacterT0Write() throws {
    let inserted = card { $0.protocols = [0] }
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    // INS 0xA0 answers with the command's data: case three, in which
    // the host's bytes follow the procedure byte.
    let data = pattern(40, seed: 7)
    let response = try XCTUnwrap(rig.exchange(command(0xa0, data: data, expects: 0)))
    XCTAssertEqual(response, data + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testCharacterT0CardNamingItsLengthIsAskedAgain() throws {
    let inserted = card { $0.protocols = [0] }
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    // The pattern command has P1 P2 bytes; asked for more it says how
    // many it has, and the driver asks again with that length.
    let response = try XCTUnwrap(rig.exchange(command(0xb0, 0, 20, expects: 25)))
    XCTAssertEqual(response, cardPattern(20) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testCharacterT0NullBytesPassForTime() throws {
    let inserted = card { $0.protocols = [0] }
    inserted.waitingExtensions = 3
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    inserted.waitingExtensions = 3
    let response = try XCTUnwrap(rig.exchange(command(0xb0, 0, 8, expects: 8)))
    XCTAssertEqual(response, cardPattern(8) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testCharacterT0AnswerInPieces() throws {
    let inserted = card { $0.protocols = [0] }
    let rig = try Rig(reader { _ in }, cards: [inserted])
    // One character an answer or not, the answer's characters assemble.
    rig.reader.characterBurst = 1
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    let response = try XCTUnwrap(rig.exchange(command(0xb0, 0, 30, expects: 30), turns: 9000))
    XCTAssertEqual(response, cardPattern(30) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  // MARK: T=1

  func testCharacterT1Exchange() throws {
    let inserted = card()
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    let data = pattern(90, seed: 3)
    let exchange = try rig.exchange(command(0xa0, data: data, expects: 0))
    if exchange == nil {
      print("reader errors:", rig.reader.protocolErrors)
      print("card errors:", inserted.protocolErrors)
      print("state:", try! rig.state())
    }
    let response = try XCTUnwrap(exchange)
    XCTAssertEqual(response, data + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testCharacterT1LongAnswerInPieces() throws {
    let inserted = card()
    let rig = try Rig(reader { _ in }, cards: [inserted])
    rig.reader.characterBurst = 4
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    let response = try XCTUnwrap(rig.exchange(command(0xb0, 0, 120, expects: 120), turns: 9000))
    XCTAssertEqual(response, cardPattern(120) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testCharacterT1WaitingTimeExtension() throws {
    let inserted = card()
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    inserted.waitingExtensions = 2
    let response = try XCTUnwrap(rig.exchange(command(0xa0, data: pattern(10, seed: 1), expects: 0)))
    XCTAssertEqual(response, pattern(10, seed: 1) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testCharacterT1ResendOfAGarbledBlock() throws {
    let inserted = card()
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    inserted.garbleReceived = 1
    let response = try XCTUnwrap(rig.exchange(command(0xb0, 0, 16, expects: 16)))
    XCTAssertEqual(response, cardPattern(16) + [0x90, 0x00])
    XCTAssertGreaterThan(rig.driver.counters.blockRetries, 0)
    rig.assertClean([inserted])
  }

  // MARK: Sleep and faults

  func testCharacterLevelExchangeSurvivesSuspendAndResume() throws {
    let inserted = card { $0.protocols = [0] }
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    var service = UsbCcidService()
    XCTAssertTrue(rig.driver.suspend(&service))
    rig.collect(service)
    try rig.settle(turns: 10)
    rig.collect(rig.driver.resume())
    try rig.settle(turns: 10)
    let response = try XCTUnwrap(rig.exchange(command(0xb0, 0, 6, expects: 6)))
    XCTAssertEqual(response, cardPattern(6) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testCharacterT0GarbageFromTheCardEndsTheExchange() throws {
    let inserted = card { $0.protocols = [0] }
    let rig = try Rig(reader { _ in }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    // A card whose procedure byte is noise — neither NULL, nor the
    // echo or its complement, nor a status byte — has no answer the
    // host can use; the exchange fails rather than guessing. The
    // application is made to answer with bytes of no status family,
    // which reach the wire where the procedure byte belongs.
    inserted.application = { _, _, _ in SimulatedCardAnswer(status: 0x1f00) }
    let response = try rig.exchange(command(0xb0, 0, 9, expects: 9))
    XCTAssertNil(response)
    XCTAssertNotNil(try rig.state().failure)
  }
}
