import SmartCardDevice
import TarwinDeviceKit
import UsbCcid
import UsbCcidSimulation
import UsbDeviceRing
import UsbHost
import UsbSimulation
import XCTest

final class DriverTests: XCTestCase {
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
    change(&options)
    return options
  }
  private func quick(_ change: (inout UsbCcidConfiguration) -> Void = { _ in })
    -> UsbCcidConfiguration
  {
    var configuration = UsbCcidConfiguration()
    configuration.responseMilliseconds = 40
    configuration.pollMilliseconds = 20
    change(&configuration)
    return configuration
  }
  private func isPowered(_ state: SmartCardSlotState, _ link: SmartCardProtocol) -> Bool {
    if case .powered(_, let spoken) = state.presence { return spoken == link }
    return false
  }

  // MARK: Bring-up

  func testStartLearnsWhatIsInEverySlot() throws {
    let rig = try Rig(reader { $0.slots = 3 }, cards: [card(), nil, card()])
    XCTAssertTrue(try rig.start())
    XCTAssertEqual(rig.events, [.ready])
    XCTAssertEqual(try rig.state(0).presence, .present)
    XCTAssertEqual(try rig.state(1).presence, .empty)
    XCTAssertEqual(try rig.state(2).presence, .present)
    XCTAssertEqual(try rig.state(1).insertions, 0)
    XCTAssertGreaterThan(try rig.state(0).insertions, 0)
    guard case .failure = rig.driver.slotState(3) else { return XCTFail() }
    rig.assertClean()
  }

  func testNothingIsAnsweredBeforeTheReaderIsReady() throws {
    let rig = try Rig(cards: [card()])
    guard case .failure = rig.driver.slotState(0) else { return XCTFail() }
    guard case .failure = rig.call({ $0.powerOn(slot: 0, &$1) }) else { return XCTFail() }
  }

  func testAReaderOfSingleCharactersIsNotDriven() throws {
    let simulated = SimulatedCardReader(reader { $0.level = .character })
    let bus = try SimulatedBus { $0.attach(simulated, port: 1) }
    let info = try XCTUnwrap(bus.device(port: 1))
    let function = try XCTUnwrap(
      UsbCcidFunction(
        configuration: info.configuration, descriptors: info.configurationBytes, interface: 0))
    XCTAssertEqual(function.level, .character)
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { bytes.deallocate() }
    let ring = RingMemory()
    XCTAssertNil(
      UsbCcidDriver(
        function: function, client: UsbDeviceRingClient(ring: ring.view)!,
        region: UsbTransferRegion(bytes)))
  }

  // MARK: Power

  func testPowerOnBringsACardToItsProtocol() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    let state = try rig.powerOn()
    XCTAssertEqual(state.presence, .powered(atr: inserted.answerToReset, protocol: .t1))
    XCTAssertNil(state.failure)
    XCTAssertEqual(state.activity, .idle)
    XCTAssertTrue(rig.reader.isPowered())
    // The reader was set to the card and the card told what the reader
    // takes in one block.
    XCTAssertEqual(rig.reader.messages[0x61], 1)
    XCTAssertEqual(inserted.announcedFieldSize.map(Int.init), rig.function.maxIFSD)
    rig.assertClean([inserted])
  }

  func testTheLowestVoltageIsTriedFirst() throws {
    let modern = card()
    var rig = try Rig(cards: [modern])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    XCTAssertEqual(rig.reader.powerSelections, [3])

    // A card that needs 5 V stays mute until it gets them.
    let old = card { $0.voltages = 1 }
    rig = try Rig(cards: [old])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertEqual(rig.reader.powerSelections, [3, 2, 1])
    rig.assertClean([old])

    // A reader that finds the voltage is left to.
    rig = try Rig(reader { $0.selectsVoltage = true }, cards: [old])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertEqual(rig.reader.powerSelections, [0])
    rig.assertClean([old])
  }

  func testOnlyTheReadersVoltagesAreAsked() throws {
    let rig = try Rig(reader { $0.voltages = 0b101 }, cards: [card { $0.voltages = 1 }])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertEqual(rig.reader.powerSelections, [3, 1])
    rig.assertClean()
  }

  func testAMuteCardIsLeftWithoutPower() throws {
    let inserted = card()
    inserted.mute = true
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    let state = try rig.powerOn()
    XCTAssertEqual(state.presence, .present)
    XCTAssertEqual(state.failure, .cardMute)
    XCTAssertEqual(rig.reader.powerSelections.count, 3)
    // It answers later.
    inserted.mute = false
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertNil(try rig.state().failure)
    rig.assertClean([inserted])
  }

  func testPowerOnResetsAPoweredCardAndPowerOffTakesItsPower() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    XCTAssertEqual(try rig.exchange(command(0xa0, data: [1], expects: 0)), [1, 0x90, 0x00])
    let before = inserted.resets
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertEqual(inserted.resets, before + 1)
    // The block numbers began anew with the reset.
    XCTAssertEqual(try rig.exchange(command(0xa0, data: [2], expects: 0)), [2, 0x90, 0x00])

    try rig.call { $0.powerOff(slot: 0, &$1) }.get()
    XCTAssertEqual(try rig.finish().presence, .present)
    XCTAssertFalse(rig.reader.isPowered())
    XCTAssertFalse(inserted.powered)
    guard case .failure = rig.call({ $0.transmit(slot: 0, apdu: command(0xd0), &$1) }) else {
      return XCTFail()
    }
    rig.assertClean([inserted])
  }

  func testAReaderThatSetsItselfIsAskedWhatItChose() throws {
    let inserted = card { $0.protocols = [0, 1] }
    let rig = try Rig(
      reader {
        $0.configuresParameters = true
        $0.negotiatesFieldSize = true
      }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    XCTAssertNil(rig.reader.messages[0x61])
    XCTAssertEqual(rig.reader.messages[0x6c], 1)
    XCTAssertEqual(try rig.exchange(command(0xb0, 0, 9, expects: 9)), cardPattern(9) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testAReaderThatTellsTheFieldSizeIsLeftTo() throws {
    let inserted = card()
    let rig = try Rig(reader { $0.negotiatesFieldSize = true }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertNil(inserted.announcedFieldSize)
    XCTAssertEqual(
      try rig.exchange(command(0xb0, 0, 100, expects: 100)), cardPattern(100) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testACardInSpecificModeSpeaksTheProtocolItNames() throws {
    let inserted = card {
      $0.protocols = [1]
      $0.specificMode = true
      $0.crc = true
      $0.fieldSize = 64
    }
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    let data = pattern(150, seed: 4)
    XCTAssertEqual(try rig.exchange(command(0xa0, data: data, expects: 0)), data + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testACardWhoseProtocolTheReaderLacksIsLeftWithoutPower() throws {
    let rig = try Rig(reader { $0.protocols = 1 }, cards: [card()])
    XCTAssertTrue(try rig.start())
    let state = try rig.powerOn()
    XCTAssertEqual(state.presence, .present)
    XCTAssertEqual(state.failure, .unsupported)
    XCTAssertFalse(rig.reader.isPowered())
    rig.assertClean()
  }

  // MARK: Protocol negotiation

  func testTheBetterProtocolAndSpeedAreNegotiated() throws {
    let inserted = card {
      $0.protocols = [0, 1]
      $0.speed = 0x94
    }
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    let state = try rig.powerOn()
    XCTAssertEqual(state.presence, .powered(atr: inserted.answerToReset, protocol: .t1))
    XCTAssertNil(state.failure)
    // One selection, accepted: T=1 at the speed TA1 named.
    XCTAssertEqual(inserted.ppsExchanges, 1)
    XCTAssertEqual(inserted.negotiatedProtocol, 1)
    XCTAssertEqual(inserted.negotiatedSpeed, 0x94)
    // And the exchange after it runs on the protocol negotiated.
    let data = pattern(150, seed: 9)
    XCTAssertEqual(try rig.exchange(command(0xa0, data: data, expects: 0)), data + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testTheSpeedAloneIsNegotiatedWhenTheProtocolIsAlreadyTheBetterOne() throws {
    let inserted = card {
      $0.protocols = [1]
      $0.speed = 0x96
    }
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertEqual(inserted.ppsExchanges, 1)
    XCTAssertEqual(inserted.negotiatedProtocol, 1)
    XCTAssertEqual(inserted.negotiatedSpeed, 0x96)
    rig.assertClean([inserted])
  }

  func testNothingIsNegotiatedWhenTheResetIsAlreadyTheBest() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertEqual(inserted.ppsExchanges, 0)
    rig.assertClean([inserted])
  }

  func testACardInSpecificModeIsNotNegotiatedWith() throws {
    let inserted = card {
      $0.protocols = [1]
      $0.specificMode = true
      $0.speed = 0x94
    }
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertEqual(inserted.ppsExchanges, 0)
    rig.assertClean([inserted])
  }

  func testARefusalLeavesTheCardAsTheResetLeftIt() throws {
    let inserted = card {
      $0.protocols = [0, 1]
      $0.speed = 0x94
    }
    inserted.refusesPPS = true
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    let state = try rig.powerOn()
    XCTAssertNil(state.failure)
    XCTAssertTrue(isPowered(state, .t0))
    XCTAssertEqual(inserted.ppsExchanges, 1)
    XCTAssertNil(inserted.negotiatedProtocol)
    XCTAssertEqual(try rig.exchange(command(0xb0, 0, 9, expects: 9)), cardPattern(9) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testAWrongEchoKeepsTheResetProtocol() throws {
    let inserted = card {
      $0.protocols = [0, 1]
      $0.speed = 0x94
    }
    inserted.corruptsPPS = true
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    let state = try rig.powerOn()
    XCTAssertNil(state.failure)
    XCTAssertTrue(isPowered(state, .t0))
    XCTAssertEqual(inserted.ppsExchanges, 1)
    XCTAssertEqual(try rig.exchange(command(0xb0, 0, 9, expects: 9)), cardPattern(9) + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  // MARK: T=1

  func testExchangesOverT1() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    XCTAssertEqual(try rig.exchange(command(0xd0)), [0x90, 0x00])
    XCTAssertEqual(try rig.exchange(command(0xa0, data: [1, 2, 3], expects: 0)), [1, 2, 3, 0x90, 0x00])
    XCTAssertEqual(try rig.exchange(command(0xb0, 0, 20, expects: 20)), cardPattern(20) + [0x90, 0x00])
    XCTAssertEqual(try rig.exchange(command(0x11)), [0x6d, 0x00])
    let state = try rig.state()
    XCTAssertNil(state.failure)
    XCTAssertFalse(state.responseWaiting)
    // A response is handed over once.
    try rig.call { $0.transmit(slot: 0, apdu: command(0xd0), &$1) }.get()
    XCTAssertTrue(try rig.finish().responseWaiting)
    XCTAssertEqual(try rig.driver.takeResponse(slot: 0).get(), [0x90, 0x00])
    XCTAssertNil(try rig.driver.takeResponse(slot: 0).get())
    XCTAssertEqual(inserted.commands, 5)
    rig.assertClean([inserted])
  }

  func testLongApdusAreChainedBothWays() throws {
    for crc in [false, true] {
      let inserted = card {
        $0.fieldSize = 40
        $0.crc = crc
      }
      let rig = try Rig(cards: [inserted])
      XCTAssertTrue(try rig.start())
      try rig.powerOn()
      let data = pattern(3000, seed: 7)
      let before = inserted.blocksReceived
      XCTAssertEqual(
        try rig.exchange(extendedCommand(0xa0, data: data, expects: 0), turns: 40_000),
        data + [0x90, 0x00])
      // No block was longer than the card takes (the card checks) and
      // the APDU needed many.
      XCTAssertGreaterThan(inserted.blocksReceived - before, 3000 / 40)
      XCTAssertEqual(inserted.commands, 1)
      XCTAssertEqual(rig.driver.counters.blockRetries, 0)
      rig.assertClean([inserted])
    }
  }

  func testACardThatAsksForMoreTimeGetsIt() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    inserted.waitingExtensions = 5
    XCTAssertEqual(try rig.exchange(command(0xa0, data: [9], expects: 0)), [9, 0x90, 0x00])
    XCTAssertEqual(inserted.waitingExtensions, 0)
    XCTAssertEqual(inserted.commands, 1)
    rig.assertClean([inserted])
  }

  func testBlocksLostEitherWayAreRepeated() throws {
    let inserted = card { $0.fieldSize = 50 }
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    let data = pattern(180, seed: 8)
    // The card's blocks arrive broken.
    inserted.corruptBlocks = 2
    XCTAssertEqual(try rig.exchange(command(0xa0, data: data, expects: 0)), data + [0x90, 0x00])
    XCTAssertEqual(rig.driver.counters.blockRetries, 2)
    // The driver's do.
    inserted.garbleReceived = 1
    XCTAssertEqual(try rig.exchange(command(0xa0, data: data, expects: 0)), data + [0x90, 0x00])
    XCTAssertEqual(rig.driver.counters.blockRetries, 3)
    // In the middle of a chain, either way.
    for loss in 1...6 {
      try rig.call { $0.transmit(slot: 0, apdu: command(0xa0, data: data, expects: 0), &$1) }.get()
      let start = inserted.blocksReceived
      try rig.run { inserted.blocksReceived >= start + loss || (try? rig.state().activity) == .idle }
      if loss % 2 == 0 { inserted.corruptBlocks = 1 } else { inserted.garbleReceived = 1 }
      XCTAssertNil(try rig.finish().failure, "loss \(loss)")
      XCTAssertEqual(try rig.driver.takeResponse(slot: 0).get(), data + [0x90, 0x00], "loss \(loss)")
    }
    // The command was carried out once each time.
    XCTAssertEqual(inserted.commands, 8)
    rig.assertClean([inserted])
  }

  func testACardThatKeepsFailingIsResynchronized() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    inserted.corruptBlocks = rig.configuration.retryLimit + 1
    XCTAssertNil(try rig.exchange(command(0xa0, data: [1], expects: 0)))
    var state = try rig.state()
    XCTAssertEqual(state.failure, .cardProtocol)
    XCTAssertEqual(inserted.resynchronizations, 1)
    // The card kept its power and both sides count from zero again.
    XCTAssertTrue(isPowered(state, .t1))
    XCTAssertEqual(try rig.exchange(command(0xa0, data: [2], expects: 0)), [2, 0x90, 0x00])
    state = try rig.state()
    XCTAssertNil(state.failure)
    rig.assertClean([inserted])
  }

  func testACardThatFallsSilentLosesItsPower() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    inserted.silent = true
    XCTAssertNil(try rig.exchange(command(0xd0)))
    let state = try rig.state()
    XCTAssertEqual(state.failure, .cardMute)
    XCTAssertEqual(state.presence, .present)
    XCTAssertFalse(rig.reader.isPowered())
    XCTAssertEqual(rig.driver.state, .ready)
    rig.assertClean([inserted])
  }

  func testACardsAbortEndsTheExchange() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    inserted.abortNext = true
    XCTAssertNil(try rig.exchange(command(0xd0)))
    XCTAssertEqual(try rig.state().failure, .cardProtocol)
    XCTAssertEqual(try rig.state().presence, .present)
    // A reset later the card is spoken to again.
    try rig.powerOn()
    XCTAssertEqual(try rig.exchange(command(0xd0)), [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testAResponseLongerThanKeptEndsTheExchange() throws {
    let inserted = card()
    let rig = try Rig(configuration: quick { $0.responseBytes = 100 }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    XCTAssertEqual(try rig.exchange(command(0xb0, 0, 98, expects: 98)), cardPattern(98) + [0x90, 0x00])
    XCTAssertNil(try rig.exchange(command(0xb0, 0, 200, expects: 200)))
    XCTAssertEqual(try rig.state().failure, .cardProtocol)
    XCTAssertEqual(try rig.state().presence, .present)
  }

  // MARK: T=0

  func testExchangesOverT0() throws {
    let inserted = card { $0.protocols = [0] }
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    // No data either way.
    XCTAssertEqual(try rig.exchange(command(0xd0)), [0x90, 0x00])
    // Data from the card, of the length asked.
    XCTAssertEqual(try rig.exchange(command(0xb0, 0, 10, expects: 10)), cardPattern(10) + [0x90, 0x00])
    // Of a length the card corrects.
    XCTAssertEqual(try rig.exchange(command(0xb0, 0, 10, expects: 0)), cardPattern(10) + [0x90, 0x00])
    // Data to the card.
    XCTAssertEqual(try rig.exchange(command(0xd0, data: [1, 2, 3])), [0x90, 0x00])
    // Both ways: the response is fetched with GET RESPONSE.
    let data = pattern(200, seed: 3)
    XCTAssertEqual(try rig.exchange(command(0xa0, data: data, expects: 0)), data + [0x90, 0x00])
    // No more of it than the client asked for.
    let part = try XCTUnwrap(try rig.exchange(command(0xa0, data: data, expects: 50)))
    XCTAssertEqual(Array(part.dropLast(2)), Array(data.prefix(50)))
    XCTAssertEqual(part[part.count - 2], 0x61)
    XCTAssertEqual(try rig.exchange(command(0x11)), [0x6d, 0x00])
    XCTAssertNil(try rig.state().failure)
    rig.assertClean([inserted])
  }

  func testT0CarriesNoExtendedLengths() throws {
    let rig = try Rig(cards: [card { $0.protocols = [0] }])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    let refused = rig.call {
      $0.transmit(slot: 0, apdu: extendedCommand(0xa0, data: pattern(300, seed: 1)), &$1)
    }
    guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
    XCTAssertEqual(try rig.state().activity, .idle)
  }

  // MARK: Readers that take APDUs

  func testAReaderOfShortApdus() throws {
    for link: [UInt8] in [[0], [1]] {
      let inserted = card { $0.protocols = link }
      let rig = try Rig(reader { $0.level = .shortAPDU }, cards: [inserted])
      XCTAssertTrue(try rig.start())
      XCTAssertTrue(isPowered(try rig.powerOn(), link == [0] ? .t0 : .t1))
      // The reader speaks to the card; the driver sets nothing.
      XCTAssertNil(rig.reader.messages[0x61])
      let data = pattern(250, seed: 5)
      XCTAssertEqual(try rig.exchange(command(0xa0, data: data, expects: 0)), data + [0x90, 0x00])
      XCTAssertEqual(try rig.exchange(command(0xd0)), [0x90, 0x00])
      inserted.waitingExtensions = 3
      XCTAssertEqual(try rig.exchange(command(0xb0, 0, 7, expects: 7)), cardPattern(7) + [0x90, 0x00])
      let refused = rig.call {
        $0.transmit(slot: 0, apdu: extendedCommand(0xa0, data: pattern(300, seed: 1)), &$1)
      }
      guard case .failure(.unsupported) = refused else { return XCTFail("\(refused)") }
      rig.assertClean([inserted])
    }
  }

  func testAReaderOfExtendedApdusTakesThemInPieces() throws {
    let inserted = card()
    let rig = try Rig(reader { $0.level = .extendedAPDU }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    // Shorter than a message, exactly a message's data, and many.
    let room = rig.driver.messageBytes - UsbCcidMessage.headerBytes
    for count in [10, room - 9, room - 8, 5000] {
      let data = pattern(count, seed: count)
      XCTAssertEqual(
        try rig.exchange(extendedCommand(0xa0, data: data, expects: 0), turns: 20_000),
        data + [0x90, 0x00], "\(count) bytes")
    }
    XCTAssertEqual(
      try rig.exchange(extendedCommand(0xb0, 0x10, 0x00, expects: 0x1000), turns: 20_000),
      cardPattern(0x1000) + [0x90, 0x00])
    XCTAssertEqual(inserted.commands, 5)
    rig.assertClean([inserted])
  }

  func testAnAnswerInSeveralTransfersIsPutTogether() throws {
    let inserted = card()
    let rig = try Rig(reader { $0.level = .extendedAPDU }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    rig.reader.burstBytes = 7
    try rig.powerOn()
    let data = pattern(100, seed: 6)
    XCTAssertEqual(try rig.exchange(command(0xa0, data: data, expects: 0)), data + [0x90, 0x00])
    rig.assertClean([inserted])
  }

  // MARK: Cards coming and going

  func testCardsComeAndGo() throws {
    let rig = try Rig()
    XCTAssertTrue(try rig.start())
    XCTAssertEqual(try rig.state().presence, .empty)
    let signals = rig.clientSignals
    let first = card()
    rig.reader.insert(first)
    try rig.run { (try? rig.state().presence) == .present }
    XCTAssertEqual(try rig.state().insertions, 1)
    XCTAssertGreaterThan(rig.clientSignals, signals)
    try rig.powerOn()
    rig.reader.remove()
    try rig.run { (try? rig.state().presence) == .empty }
    XCTAssertEqual(try rig.state().presence, .empty)
    guard case .failure = rig.call({ $0.powerOn(slot: 0, &$1) }) else { return XCTFail() }
    rig.reader.insert(first)
    try rig.run { (try? rig.state().presence) == .present }
    XCTAssertEqual(try rig.state().insertions, 2)
    rig.assertClean([first])
  }

  func testAnotherCardInAPoweredCardsPlaceIsSeen() throws {
    let rig = try Rig(cards: [card()])
    XCTAssertTrue(try rig.start())
    try rig.settle()
    try rig.powerOn()
    let before = try rig.state().insertions
    // Out and in between two looks of the host.
    rig.reader.remove()
    rig.reader.insert(card { $0.protocols = [0] })
    try rig.run { (try? rig.state().presence) == .present }
    XCTAssertEqual(try rig.state().presence, .present)
    XCTAssertEqual(try rig.state().insertions, before + 1)
    XCTAssertTrue(isPowered(try rig.powerOn(), .t0))
    rig.assertClean()
  }

  func testACardPulledDuringAnExchange() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.hold()
    try rig.call { $0.transmit(slot: 0, apdu: command(0xd0), &$1) }.get()
    try rig.run { rig.reader.messages[0x6f, default: 0] >= 2 }
    XCTAssertEqual(try rig.state().activity, .exchanging)
    rig.reader.remove()
    let state = try rig.finish()
    XCTAssertEqual(state.failure, .cardRemoved)
    XCTAssertEqual(state.presence, .empty)
    XCTAssertFalse(state.responseWaiting)
    rig.assertClean([inserted])
  }

  func testAReaderWithoutAnInterruptEndpointIsAsked() throws {
    let rig = try Rig(reader { $0.hasInterrupt = false }, configuration: quick())
    XCTAssertTrue(try rig.start())
    XCTAssertNil(rig.function.interruptIn)
    XCTAssertEqual(try rig.state().presence, .empty)
    let inserted = card()
    rig.reader.insert(inserted)
    try rig.run { (try? rig.state().presence) == .present }
    XCTAssertEqual(try rig.state().presence, .present)
    try rig.powerOn()
    XCTAssertEqual(try rig.exchange(command(0xd0)), [0x90, 0x00])
    rig.reader.remove()
    try rig.run { (try? rig.state().presence) == .empty }
    XCTAssertEqual(try rig.state().presence, .empty)
    rig.assertClean([inserted])
  }

  func testAReaderThatTakesTheCardsPowerSaysSo() throws {
    let rig = try Rig(cards: [card()])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.hardwareError()
    try rig.run { (try? rig.state().presence) == .present }
    XCTAssertEqual(try rig.state().presence, .present)
    XCTAssertEqual(rig.driver.counters.hardwareErrors, 1)
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    rig.assertClean()
  }

  // MARK: Several slots

  func testSlotsTakeTurns() throws {
    let cards = [card(), card { $0.protocols = [0] }, card { $0.fieldSize = 33 }]
    let rig = try Rig(reader { $0.slots = 3 }, cards: cards)
    XCTAssertTrue(try rig.start())
    for slot in 0..<3 { try rig.call { $0.powerOn(slot: UInt8(slot), &$1) }.get() }
    for slot in 0..<3 { try rig.finish(UInt8(slot)) }
    XCTAssertTrue(isPowered(try rig.state(0), .t1))
    XCTAssertTrue(isPowered(try rig.state(1), .t0))
    XCTAssertTrue(isPowered(try rig.state(2), .t1))
    let data = (0..<3).map { pattern(120 + 40 * $0, seed: $0) }
    for slot in 0..<3 {
      try rig.call {
        $0.transmit(slot: UInt8(slot), apdu: command(0xa0, data: data[slot], expects: 0), &$1)
      }.get()
    }
    // A slot with an operation takes no second one.
    guard case .failure = rig.call({ $0.powerOff(slot: 1, &$1) }) else { return XCTFail() }
    for slot in 0..<3 {
      XCTAssertNil(try rig.finish(UInt8(slot)).failure)
      XCTAssertEqual(try rig.driver.takeResponse(slot: UInt8(slot)).get(), data[slot] + [0x90, 0x00])
    }
    rig.assertClean(cards)
  }

  // MARK: Refusals

  func testWhatASlotCannotDoIsRefused() throws {
    let rig = try Rig(reader { $0.slots = 2 }, cards: [card(), nil])
    XCTAssertTrue(try rig.start())
    func refused<T>(_ result: Result<T, DriverError>) -> Bool {
      if case .failure(.invalidRequest) = result { return true }
      return false
    }
    XCTAssertTrue(refused(rig.call { $0.powerOn(slot: 1, &$1) }))
    XCTAssertTrue(refused(rig.call { $0.powerOff(slot: 1, &$1) }))
    XCTAssertTrue(refused(rig.call { $0.powerOn(slot: 2, &$1) }))
    XCTAssertTrue(refused(rig.call { $0.transmit(slot: 0, apdu: command(0xd0), &$1) }))
    XCTAssertTrue(refused(rig.call { $0.cancel(slot: 0, &$1) }))
    XCTAssertTrue(refused(rig.driver.takeResponse(slot: 9)))
    try rig.powerOn()
    XCTAssertTrue(refused(rig.call { $0.transmit(slot: 0, apdu: [0, 1, 2], &$1) }))
    XCTAssertTrue(refused(rig.call { $0.transmit(slot: 0, apdu: [0, 0xd0, 0, 0, 5, 1], &$1) }))
    XCTAssertEqual(try rig.state().activity, .idle)
    rig.assertClean()
  }

  func testAReadersOwnRefusalIsHandedOn() throws {
    let rig = try Rig(cards: [card()])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.failNext = 0x42
    XCTAssertNil(try rig.exchange(command(0xd0)))
    XCTAssertEqual(try rig.state().failure, .reader(code: 0x42))
    rig.assertClean()
  }

  // MARK: Cancel

  func testCancelEndsAnExchangeAndTakesTheCardsPower() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.hold()
    let sent = rig.reader.messages[0x6f, default: 0]
    try rig.call { $0.transmit(slot: 0, apdu: command(0xd0), &$1) }.get()
    try rig.run { rig.reader.messages[0x6f, default: 0] > sent }
    try rig.call { $0.cancel(slot: 0, &$1) }.get()
    // Asked twice, it is one cancel.
    try rig.call { $0.cancel(slot: 0, &$1) }.get()
    let state = try rig.finish()
    XCTAssertEqual(state.failure, .cancelled)
    XCTAssertEqual(state.presence, .present)
    XCTAssertFalse(state.responseWaiting)
    XCTAssertEqual(rig.reader.abortRequests, 1)
    XCTAssertFalse(rig.reader.isPowered())
    XCTAssertEqual(inserted.commands, 0)
    // The slot works on.
    rig.reader.release()
    try rig.powerOn()
    XCTAssertEqual(try rig.exchange(command(0xd0)), [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testCancelOnAReaderWithoutAbortEndsWithTheCommand() throws {
    let inserted = card()
    let rig = try Rig(reader { $0.hasAbort = false }, cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.hold()
    let sent = rig.reader.messages[0x6f, default: 0]
    try rig.call { $0.transmit(slot: 0, apdu: command(0xd0), &$1) }.get()
    try rig.run { rig.reader.messages[0x6f, default: 0] > sent }
    try rig.call { $0.cancel(slot: 0, &$1) }.get()
    try rig.run(turns: 200) { false }
    XCTAssertEqual(try rig.state().activity, .exchanging)
    rig.reader.release()
    let state = try rig.finish()
    XCTAssertEqual(state.failure, .cancelled)
    XCTAssertEqual(state.presence, .present)
    XCTAssertFalse(state.responseWaiting)
    XCTAssertFalse(rig.reader.isPowered())
    rig.assertClean([inserted])
  }

  func testCancelOfAnExchangeThatWaitsItsTurn() throws {
    let cards = [card(), card()]
    let rig = try Rig(reader { $0.slots = 2 }, cards: cards)
    XCTAssertTrue(try rig.start())
    try rig.powerOn(0)
    try rig.powerOn(1)
    rig.reader.hold(slot: 0)
    let sent = rig.reader.messages[0x6f, default: 0]
    try rig.call { $0.transmit(slot: 0, apdu: command(0xa0, data: [4], expects: 0), &$1) }.get()
    try rig.run { rig.reader.messages[0x6f, default: 0] > sent }
    try rig.call { $0.transmit(slot: 1, apdu: command(0xd0), &$1) }.get()
    try rig.call { $0.cancel(slot: 1, &$1) }.get()
    rig.reader.release(slot: 0)
    XCTAssertEqual(try rig.finish(1).failure, .cancelled)
    XCTAssertEqual(try rig.state(1).presence, .present)
    XCTAssertEqual(cards[1].commands, 0)
    XCTAssertNil(try rig.finish(0).failure)
    XCTAssertEqual(try rig.driver.takeResponse(slot: 0).get(), [4, 0x90, 0x00])
    rig.assertClean(cards)
  }

  // MARK: Readers that fail

  func testAReaderThatDoesNotAnswerInTimeLosesTheCommand() throws {
    let inserted = card()
    let rig = try Rig(configuration: quick(), cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.holdsAnswers = true
    XCTAssertNil(try rig.exchange(command(0xd0)))
    XCTAssertEqual(try rig.state().failure, .transport)
    XCTAssertEqual(rig.driver.counters.commandsLost, 1)
    XCTAssertEqual(rig.driver.state, .ready)
    // The late answer is not taken for the next command's.
    rig.reader.holdsAnswers = false
    XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
    XCTAssertGreaterThanOrEqual(rig.driver.counters.strays, 1)
    XCTAssertEqual(try rig.exchange(command(0xa0, data: [7], expects: 0)), [7, 0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testAReaderThatStopsAnsweringIsGivenUp() throws {
    let rig = try Rig(configuration: quick(), cards: [card()])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.mute = true
    for _ in 0..<rig.configuration.failureLimit {
      guard case .success = rig.call({ $0.powerOn(slot: 0, &$1) }) else { break }
      try rig.run { rig.driver.state == .failed || (try? rig.state().activity) == .idle }
    }
    XCTAssertEqual(rig.driver.state, .failed)
    XCTAssertEqual(rig.events.last, .failed(.deviceNotResponding))
    guard case .failure(.deviceNotResponding) = rig.driver.slotState(0) else { return XCTFail() }
    guard case .failure(.deviceNotResponding) = rig.call({ $0.powerOn(slot: 0, &$1) }) else {
      return XCTFail()
    }
  }

  func testAStalledEndpointIsCleared() throws {
    for endpoint in [SimulatedCardReader.bulkIn, SimulatedCardReader.bulkOut] {
      let inserted = card()
      let rig = try Rig(configuration: quick(), cards: [inserted])
      XCTAssertTrue(try rig.start())
      try rig.powerOn()
      rig.reader.stallNext = [endpoint]
      XCTAssertNil(try rig.exchange(command(0xd0)))
      XCTAssertEqual(try rig.state().failure, .transport)
      try rig.run(turns: 100) { false }
      XCTAssertEqual(rig.reader.halted, [])
      XCTAssertTrue(isPowered(try rig.powerOn(), .t1))
      XCTAssertEqual(try rig.exchange(command(0xa0, data: [7], expects: 0)), [7, 0x90, 0x00])
      XCTAssertEqual(rig.driver.state, .ready)
      rig.assertClean([inserted])
    }
  }

  // MARK: Suspend and removal

  func testSuspendTakesTheTransfersOffTheBus() throws {
    let inserted = card()
    let rig = try Rig(cards: [inserted])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    // Not during an operation.
    rig.reader.hold()
    try rig.call { $0.transmit(slot: 0, apdu: command(0xd0), &$1) }.get()
    var result = UsbCcidService()
    XCTAssertFalse(rig.driver.suspend(&result))
    rig.reader.release()
    try rig.finish()

    XCTAssertTrue(rig.driver.suspend(&result))
    rig.collect(result)
    try rig.run(turns: 50) { false }
    XCTAssertEqual(rig.driver.state, .suspended)
    guard case .failure = rig.call({ $0.powerOn(slot: 0, &$1) }) else { return XCTFail() }
    // The card leaves while nobody listens.
    rig.reader.remove()
    rig.reader.settle()
    try rig.run(turns: 50) { false }
    XCTAssertTrue(isPowered(try rig.state(), .t1))
    rig.collect(rig.driver.resume())
    try rig.run { (try? rig.state().presence) == .empty }
    XCTAssertEqual(try rig.state().presence, .empty)
    // And the reader is listened to again.
    rig.reader.insert(inserted)
    try rig.run { (try? rig.state().presence) == .present }
    try rig.powerOn()
    XCTAssertEqual(try rig.exchange(command(0xd0)), [0x90, 0x00])
    rig.assertClean([inserted])
  }

  func testAReaderThatLeavesEndsEverything() throws {
    let rig = try Rig(cards: [card()])
    XCTAssertTrue(try rig.start())
    try rig.powerOn()
    rig.reader.hold()
    try rig.call { $0.transmit(slot: 0, apdu: command(0xd0), &$1) }.get()
    try rig.run(turns: 20) { false }
    rig.bus.model.detach(port: 1)
    try rig.run { rig.driver.state == .removed }
    XCTAssertEqual(rig.events.last, .removed)
    guard case .failure(.deviceRemoved) = rig.driver.slotState(0) else { return XCTFail() }
    guard case .failure(.deviceRemoved) = rig.call({ $0.transmit(slot: 0, apdu: command(0xd0), &$1) })
    else { return XCTFail() }
    XCTAssertTrue(rig.driver.service().events.isEmpty)
  }
}
