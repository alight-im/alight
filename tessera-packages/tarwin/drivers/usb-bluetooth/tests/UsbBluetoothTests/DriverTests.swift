import BluetoothTransport
import TarwinDeviceKit
import TarwinIPC
import UsbBluetooth
import UsbBluetoothSimulation
import UsbDeviceRing
import UsbHost
import UsbSimulation
import XCTest

/// The transport driver against a simulated controller, through the USB
/// driver's ring session and a simulated xHCI.
final class DriverTests: XCTestCase {
  private typealias Controller = SimulatedBluetoothController
  private let reset = command(0x0c03)
  private let readAddress = command(0x1009)
  private let loopBack = command(0x1802, [1])

  // MARK: Bring-up

  func testStartSendsTheControllerNothing() throws {
    let rig = try Rig()
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertEqual(rig.driver.state, .running)
    XCTAssertEqual(rig.events, [.ready(registration)])
    for _ in 0..<50 { try rig.turn() }
    XCTAssertEqual(rig.adapter.commands, [])
    XCTAssertEqual(rig.adapter.dataTaken, [])
    XCTAssertEqual(rig.client.packets, [])
    rig.assertClean()
  }

  func testNothingHappensBeforeStart() throws {
    let rig = try Rig()
    XCTAssertTrue(rig.client.send(.command, reset))
    rig.adapter.deliver(event: eventPacket(4, seed: 1))
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.adapter.commands, [])
    XCTAssertEqual(rig.client.packets, [])
    XCTAssertEqual(rig.driver.state, .idle)
    // Then both go.
    XCTAssertNotNil(try rig.start())
    XCTAssertTrue(try rig.run { rig.client.events.count == 2 })
    XCTAssertEqual(rig.adapter.commands, [reset])
    rig.assertClean()
  }

  func testMemoryThatIsNotWhatTheDriverNeedsIsRefused() throws {
    let rig = try Rig()
    let ring = RingMemory()
    let stream = RingMemory()
    let small = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { small.deallocate() }
    XCTAssertNil(
      UsbBluetoothDriver(
        function: rig.function, client: UsbDeviceRingClient(ring: ring.view)!,
        region: UsbTransferRegion(small), stream: stream.view))
    var configuration = UsbBluetoothConfiguration()
    configuration.receiveLanes = 0
    let large = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 4096)
    defer { large.deallocate() }
    XCTAssertNil(
      UsbBluetoothDriver(
        function: rig.function, configuration: configuration,
        client: UsbDeviceRingClient(ring: ring.view)!, region: UsbTransferRegion(large),
        stream: stream.view))
  }

  // MARK: Commands and events

  func testCommandsReachTheControllerAndItsAnswersTheService() throws {
    for composite in [false, true] {
      var options = Controller.Options()
      options.composite = composite
      let rig = try Rig(options)
      XCTAssertNotNil(try rig.start())
      let unknown = command(0xfc77, pattern(200, seed: 3))
      for packet in [reset, readAddress, unknown] { try rig.send(.command, packet) }
      XCTAssertTrue(try rig.run { rig.client.events.count == 3 })
      XCTAssertEqual(rig.adapter.commands, [reset, readAddress, unknown])
      XCTAssertEqual(
        rig.client.events,
        [
          Controller.commandComplete(0x0c03, [0]),
          Controller.commandComplete(0x1009, [0] + options.address),
          Controller.commandComplete(0xfc77, [1]),
        ])
      XCTAssertEqual(rig.driver.counters.commandsSent, 3)
      XCTAssertEqual(rig.driver.counters.eventsReceived, 3)
      XCTAssertEqual(rig.client.lost, [])
      rig.assertClean()
    }
  }

  func testEventsOfEveryLengthArriveWholeAndInOrder() throws {
    for packet: UInt16 in [8, 16, 64] {
      var options = Controller.Options()
      options.eventPacket = packet
      let rig = try Rig(options)
      XCTAssertNotNil(try rig.start())
      // Shorter than a packet, exactly one, exactly several, the longest.
      let lengths = [0, 1, 5, 6, 7, 13, 14, 15, 30, 46, 62, 63, 126, 200, 254, 255]
      let events = lengths.enumerated().map { eventPacket($1, seed: $0) }
      for event in events { rig.adapter.deliver(event: event) }
      XCTAssertTrue(try rig.run(turns: 20_000) { rig.client.events.count == events.count })
      XCTAssertEqual(rig.client.events, events)
      XCTAssertEqual(rig.driver.counters.eventsReceived, UInt64(events.count))
      XCTAssertEqual(rig.driver.counters.bytesDiscarded, 0)
      rig.assertClean()
    }
  }

  func testACommandTheControllerRefusesIsReportedLostAndTheNextGoes() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.refusesCommand = true
    try rig.send(.command, reset)
    try rig.send(.command, readAddress)
    XCTAssertTrue(try rig.run { rig.client.events.count == 1 })
    XCTAssertEqual(rig.client.lost, [.command])
    XCTAssertEqual(rig.adapter.commands, [readAddress])
    XCTAssertEqual(rig.driver.counters.commandsSent, 1)
    XCTAssertEqual(rig.driver.counters.packetsLost, 1)
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  // MARK: Data

  func testDataOfEveryLengthGoesThroughTheControllerAndBack() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    try rig.send(.command, loopBack)
    XCTAssertTrue(try rig.run { rig.client.events.count == 1 })
    // Around the bulk packet size and its multiples, up to the
    // controller's buffer.
    let lengths = [0, 1, 59, 60, 61, 124, 187, 188, 189, 500, 1020, 1021]
    let packets = lengths.enumerated().map { dataPacket($1, seed: $0 + 40) }
    for packet in packets { try rig.send(.data, packet) }
    XCTAssertTrue(
      try rig.run(turns: 20_000) {
        rig.client.data.count == packets.count && rig.client.events.count == 1 + packets.count
      })
    XCTAssertEqual(rig.adapter.dataTaken, packets)
    XCTAssertEqual(rig.client.data, packets)
    // One transfer a packet: the controller finds each where it begins.
    XCTAssertEqual(rig.adapter.transfersTaken, packets.count)
    XCTAssertEqual(rig.driver.counters.dataPacketsSent, UInt64(packets.count))
    XCTAssertEqual(rig.driver.counters.dataPacketsReceived, UInt64(packets.count))
    XCTAssertEqual(rig.client.lost, [])
    rig.assertClean()
  }

  func testPacketsAreFoundWhereverTransfersEnd() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    let packets = (0..<12).map { dataPacket(10 + $0 * 37, seed: $0 + 70) }
    // Several packets in one transfer, then one packet over many.
    rig.adapter.deliver(dataBytes: packets[0..<5].flatMap { $0 })
    XCTAssertTrue(try rig.run { rig.client.data.count == 5 })
    rig.adapter.burstBytes = 7
    for packet in packets[5...] { rig.adapter.deliver(data: packet) }
    let events = (0..<6).map { eventPacket(40 + $0, seed: $0 + 90) }
    for event in events { rig.adapter.deliver(event: event) }
    XCTAssertTrue(
      try rig.run(turns: 40_000) {
        rig.client.data.count == packets.count && rig.client.events.count == events.count
      })
    XCTAssertEqual(rig.client.data, packets)
    XCTAssertEqual(rig.client.events, events)
    XCTAssertEqual(rig.driver.counters.bytesDiscarded, 0)
    rig.assertClean()
  }

  func testAServiceThatDoesNotReadHoldsTheControllerOffAndLosesNothing() throws {
    var configuration = UsbBluetoothConfiguration()
    configuration.streamBacklog = 64
    let rig = try Rig(configuration: configuration)
    XCTAssertNotNil(try rig.start())
    rig.client.reads = false
    let packets = (0..<300).map { dataPacket(1 + $0 * 3, seed: $0 + 200) }
    let events = (0..<300).map { eventPacket($0 % 200, seed: $0 + 600) }
    for packet in packets { rig.adapter.deliver(data: packet) }
    for event in events { rig.adapter.deliver(event: event) }
    for _ in 0..<600 { try rig.turn() }
    // The controller keeps what the service has no room for.
    let held = (rig.adapter.dataBytesWaiting, rig.adapter.eventBytesWaiting)
    XCTAssertGreaterThan(held.0, 0)
    XCTAssertGreaterThan(held.1, 0)
    for _ in 0..<200 { try rig.turn() }
    XCTAssertEqual(rig.adapter.dataBytesWaiting, held.0)
    XCTAssertEqual(rig.adapter.eventBytesWaiting, held.1)
    rig.client.reads = true
    XCTAssertTrue(
      try rig.run(turns: 60_000) {
        rig.client.data.count == packets.count && rig.client.events.count == events.count
      })
    XCTAssertEqual(rig.client.data, packets)
    XCTAssertEqual(rig.client.events, events)
    rig.assertClean()
  }

  func testAControllerThatDoesNotTakeDataHoldsTheServiceOff() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = true
    let packets = (0..<400).map { dataPacket(900, seed: $0 + 1000) }
    var next = 0
    for _ in 0..<400 {
      if next < packets.count, rig.client.send(.data, packets[next]) { next += 1 }
      try rig.turn()
    }
    // The stream fills and the service stops; nothing is dropped.
    let reached = next
    XCTAssertLessThan(reached, packets.count)
    for _ in 0..<100 {
      if next < packets.count, rig.client.send(.data, packets[next]) { next += 1 }
      try rig.turn()
    }
    XCTAssertEqual(next, reached)
    // A command is not behind the data.
    XCTAssertEqual(rig.adapter.dataTaken, [])
    rig.adapter.holdsOutput = false
    XCTAssertTrue(
      try rig.run(turns: 60_000) {
        if next < packets.count, rig.client.send(.data, packets[next]) { next += 1 }
        return rig.adapter.dataTaken.count == packets.count
      })
    XCTAssertEqual(rig.adapter.dataTaken, packets)
    XCTAssertEqual(rig.client.lost, [])
    rig.assertClean()
  }

  func testADataPacketLongerThanTheTransportTakesIsReportedLost() throws {
    var configuration = UsbBluetoothConfiguration()
    configuration.laneBytes = 512
    let rig = try Rig(configuration: configuration)
    let registration = try XCTUnwrap(try rig.start())
    let fits = dataPacket(registration.dataPacketBytes - 4, seed: 1)
    let tooLong = dataPacket(registration.dataPacketBytes - 3, seed: 2)
    try rig.send(.data, tooLong)
    try rig.send(.data, fits)
    XCTAssertTrue(try rig.run { rig.adapter.dataTaken.count == 1 && rig.client.lost.count == 1 })
    XCTAssertEqual(rig.adapter.dataTaken, [fits])
    XCTAssertEqual(rig.client.lost, [.data])
    XCTAssertEqual(rig.driver.counters.packetsLost, 1)
    rig.assertClean()
  }

  func testRecordsThatAreNoPacketAreCountedAndSkipped() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    var garbage = RingRecord()
    garbage.words[0] = 0xdead_beef
    XCTAssertTrue(rig.client.push(garbage))
    // An event is not the service's to send.
    let event = BluetoothFragment(kind: .event, bytes: [14, 1, 0], continues: false)
    XCTAssertTrue(rig.client.push(try XCTUnwrap(event.record())))
    // A command that ends short of its header.
    let short = BluetoothFragment(kind: .command, bytes: [3, 12, 9, 1], continues: false)
    XCTAssertTrue(rig.client.push(try XCTUnwrap(short.record())))
    try rig.send(.command, reset)
    XCTAssertTrue(try rig.run { rig.client.events.count == 1 })
    XCTAssertEqual(rig.adapter.commands, [reset])
    XCTAssertEqual(rig.driver.counters.recordsRefused, 3)
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  // MARK: Power

  func testSuspendTakesTransfersOffTheBusAndResumePutsThemBack() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.collect(rig.driver.suspend())
    XCTAssertEqual(rig.driver.state, .suspended)
    for _ in 0..<20 { try rig.turn() }
    // Nothing of the controller is on the bus, and nothing is put there.
    rig.adapter.deliver(event: eventPacket(9, seed: 1))
    rig.adapter.deliver(data: dataPacket(90, seed: 2))
    XCTAssertTrue(rig.client.send(.command, reset))
    XCTAssertTrue(rig.client.send(.data, dataPacket(33, seed: 3)))
    for _ in 0..<50 { try rig.turn() }
    XCTAssertEqual(rig.client.packets, [])
    XCTAssertEqual(rig.adapter.commands, [])
    XCTAssertEqual(rig.adapter.dataTaken, [])
    rig.collect(rig.driver.resume())
    XCTAssertEqual(rig.driver.state, .running)
    XCTAssertTrue(
      try rig.run {
        rig.client.events.count == 2 && rig.client.data.count == 1
          && rig.adapter.dataTaken.count == 1
      })
    XCTAssertEqual(rig.adapter.commands, [reset])
    XCTAssertEqual(rig.adapter.dataTaken, [dataPacket(33, seed: 3)])
    XCTAssertEqual(rig.client.data, [dataPacket(90, seed: 2)])
    XCTAssertEqual(rig.client.lost, [])
    rig.assertClean()
  }

  func testDataOnTheBusAtSuspendGoesAfterResume() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = true
    let packets = (0..<6).map { dataPacket(700 + $0, seed: $0 + 300) }
    for packet in packets[..<4] { try rig.send(.data, packet) }
    for _ in 0..<20 { try rig.turn() }
    rig.collect(rig.driver.suspend())
    for _ in 0..<20 { try rig.turn() }
    rig.adapter.holdsOutput = false
    for packet in packets[4...] { try rig.send(.data, packet) }
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.adapter.dataTaken, [])
    rig.collect(rig.driver.resume())
    XCTAssertTrue(try rig.run { rig.adapter.dataTaken.count == packets.count })
    // Each once, in the order the service sent them.
    XCTAssertEqual(rig.adapter.dataTaken, packets)
    XCTAssertEqual(rig.client.lost, [])
    rig.assertClean()
  }

  func testRemoteWakePutsTheTransportBackOnTheBus() throws {
    var options = SimulatedBluetoothController.Options()
    options.remoteWake = true
    let rig = try Rig(options)
    XCTAssertNotNil(try rig.start())
    rig.collect(rig.driver.suspend())
    for _ in 0..<20 { try rig.turn() }
    XCTAssertTrue(try rig.controller.suspend(slot: rig.info.slot, remoteWakeup: true).get())
    XCTAssertTrue(rig.adapter.suspended && rig.adapter.remoteWakeArmed)

    // A command the service sends while the controller sleeps waits in
    // the transport. The controller's own resume, not a later host resume,
    // puts the pipes back and carries it.
    try rig.send(.command, reset)
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.adapter.commands, [])
    XCTAssertTrue(rig.adapter.signalWake())
    XCTAssertTrue(
      try rig.run {
        rig.events.contains(.wokeUp) && rig.driver.state == .running
          && rig.adapter.commands == [reset] && !rig.client.events.isEmpty
      })
    XCTAssertFalse(rig.adapter.remoteWakeArmed)
    XCTAssertEqual(rig.client.lost, [])
    rig.assertClean()
  }

  // MARK: Failures

  func testAHaltedEndpointIsRecovered() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    for endpoint: UInt8 in [0x81, 0x82] {
      rig.adapter.stallNext = [endpoint]
      for _ in 0..<50 { try rig.turn() }
    }
    XCTAssertEqual(rig.driver.counters.receiveErrors, 2)
    let event = eventPacket(20, seed: 1)
    let packet = dataPacket(200, seed: 2)
    rig.adapter.deliver(event: event)
    rig.adapter.deliver(data: packet)
    XCTAssertTrue(try rig.run { rig.client.packets.count == 2 })
    XCTAssertEqual(rig.client.events, [event])
    XCTAssertEqual(rig.client.data, [packet])

    // A data packet the controller refused is lost, and said to be.
    rig.adapter.stallNext = [0x02]
    try rig.send(.data, dataPacket(100, seed: 3))
    XCTAssertTrue(try rig.run { rig.client.lost == [.data] })
    try rig.send(.data, dataPacket(101, seed: 4))
    XCTAssertTrue(try rig.run { rig.adapter.dataTaken.count == 1 })
    XCTAssertEqual(rig.adapter.dataTaken, [dataPacket(101, seed: 4)])
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  func testAnEndpointThatKeepsFailingEndsTheController() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    XCTAssertTrue(
      try rig.run(turns: 5000) {
        rig.adapter.stallNext.insert(0x82)
        return rig.driver.state == .failed
      })
    XCTAssertEqual(rig.driver.state, .failed)
    XCTAssertTrue(rig.events.contains { if case .failed = $0 { return true } else { return false } })
  }

  func testUnpluggingEndsTheController() throws {
    let rig = try Rig()
    XCTAssertNotNil(try rig.start())
    rig.adapter.holdsOutput = true
    try rig.send(.data, dataPacket(100, seed: 1))
    for _ in 0..<20 { try rig.turn() }
    rig.model.detach(port: 1)
    XCTAssertTrue(try rig.run { rig.driver.state == .removed })
    XCTAssertEqual(rig.events.last, .removed)
    // What had not reached the controller is counted lost.
    XCTAssertEqual(rig.driver.counters.packetsLost, 1)
    XCTAssertEqual(rig.driver.counters.dataPacketsSent, 0)
  }
}
