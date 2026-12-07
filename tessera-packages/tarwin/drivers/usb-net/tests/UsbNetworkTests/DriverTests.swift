import NetworkInterface
import TarwinDeviceKit
import TarwinNetWire
import UsbNetwork
import UsbNetworkSimulation
import XCTest

/// The class driver against the adapter model, through the USB driver's
/// real ring session and the simulated xHCI. Every test ends by asking
/// both models what was done to them that their specifications forbid.
final class DriverTests: XCTestCase {
  private func ecm() -> SimulatedNetworkAdapter.Options {
    var options = SimulatedNetworkAdapter.Options()
    options.model = .ethernetControl
    return options
  }
  private func readyRig(
    _ options: SimulatedNetworkAdapter.Options = .init(),
    configuration: UsbNetworkConfiguration = .init(), frameSlots: Int = 256
  ) throws -> Rig {
    let rig = try Rig(options, configuration: configuration, frameSlots: frameSlots)
    XCTAssertNotNil(try rig.start())
    XCTAssertEqual(rig.driver.state, .running)
    return rig
  }
  /// Sends frames and returns what the adapter saw once all were given back.
  private func roundTrip(_ rig: Rig, _ frames: [[UInt8]]) throws {
    let before = rig.done.count
    var next = 0
    try rig.run {
      while next < frames.count, (try? rig.send(frames[next])) ?? nil != nil { next += 1 }
      rig.recycle()
      return rig.done.count - before == frames.count
    }
  }
  /// Posts buffers as frames arrive and returns the frames in order.
  private func take(_ rig: Rig, _ count: Int, buffers: Int = 32) throws -> [[UInt8]] {
    var got: [[UInt8]] = []
    var seen = rig.done.count
    var lent = 0
    try rig.run {
      while seen < rig.done.count {
        if rig.done[seen].direction == .receive {
          got.append(rig.received(rig.done[seen]))
          lent -= 1
        }
        seen += 1
      }
      while lent < buffers, (try? rig.post()) ?? nil != nil { lent += 1 }
      return got.count >= count
    }
    return got
  }

  // MARK: Bring-up

  func testNetworkControlFunctionComesUp() throws {
    let rig = try Rig()
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertEqual(rig.events, [.ready(registration)])
    XCTAssertEqual(registration.model, .networkControl)
    XCTAssertEqual(registration.hardwareAddress.bytes, [0x0a, 0x1b, 0x2c, 0x3d, 0x4e, 0x5f])
    XCTAssertEqual(registration.maximumFrameBytes, Int(rig.adapter.options.maxSegmentBytes))
    XCTAssertTrue(registration.reportsLink)
    XCTAssertFalse(rig.driver.linkConnected)
    // The adapter was told to keep its blocks to what a lane holds, and
    // which frames to pass: directed, broadcast and every group.
    XCTAssertEqual(Int(rig.adapter.inputBytes), rig.driver.configuration.blockBytes)
    XCTAssertEqual(rig.adapter.packetFilter, 0b01110)
    XCTAssertFalse(rig.adapter.frameChecks)
    XCTAssertEqual(rig.adapter.alternates[1], 1)
    rig.assertClean()
  }

  func testEthernetControlFunctionComesUp() throws {
    let rig = try Rig(ecm())
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertEqual(registration.model, .ethernetControl)
    XCTAssertEqual(registration.maximumTransmissionUnit, 1500)
    XCTAssertEqual(rig.adapter.packetFilter, 0b01110)
    rig.assertClean()
  }

  func testFunctionWithoutIdleSettingNotificationsOrFilterComesUpConnected() throws {
    var options = SimulatedNetworkAdapter.Options()
    options.idleSetting = false
    options.notifies = false
    options.capabilities = 0
    options.inMaxBytes = 8192
    let rig = try Rig(options)
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertFalse(registration.reportsLink)
    XCTAssertTrue(rig.driver.linkConnected)
    XCTAssertNil(rig.adapter.packetFilter)
    try roundTrip(rig, [frame(300, seed: 1)])
    XCTAssertEqual(rig.adapter.sent, [frame(300, seed: 1)])
    rig.adapter.receive(frame(700, seed: 2))
    XCTAssertEqual(try take(rig, 1), [frame(700, seed: 2)])
    rig.assertClean()
  }

  func testDeviceWithoutUsableAddressIsRefused() throws {
    for text in ["", "not an address", "FFFFFFFFFFFF"] {
      var options = SimulatedNetworkAdapter.Options()
      options.address = text
      let rig = try Rig(options)
      XCTAssertNil(try rig.start())
      XCTAssertEqual(rig.driver.state, .failed)
      guard case .failed = rig.events.last else { return XCTFail("no failure reported for \(text)") }
      // Nothing was selected on a device the driver would not run.
      XCTAssertNotEqual(rig.adapter.alternates[1], 1)
      rig.assertClean()
    }
  }

  func testFunctionWhoseFramesAreTooSmallIsRefused() throws {
    var options = SimulatedNetworkAdapter.Options()
    options.maxSegmentBytes = 600
    let rig = try Rig(options)
    XCTAssertNil(try rig.start())
    XCTAssertEqual(rig.driver.state, .failed)
    rig.assertClean()
  }

  // MARK: Transmit

  func testEthernetControlSendsEachFrameAsItsOwnTransfer() throws {
    let rig = try readyRig(ecm())
    // Sizes around the packet size: whole packets need an empty one after.
    let sizes = [14, 60, 511, 512, 513, 1023, 1024, 1025, 1514]
    let frames = sizes.enumerated().map { frame($1, seed: $0) }
    try roundTrip(rig, frames)
    XCTAssertEqual(rig.adapter.sent, frames)
    XCTAssertEqual(rig.adapter.unitsTaken, frames.count)
    XCTAssertEqual(rig.done.map(\.direction), .init(repeating: .transmit, count: frames.count))
    XCTAssertEqual(rig.driver.statistics.framesSent, UInt64(frames.count))
    XCTAssertEqual(rig.driver.statistics.bytesSent, UInt64(sizes.reduce(0, +)))
    rig.assertClean()
  }

  func testNetworkControlAggregatesFramesIntoBlocks() throws {
    let rig = try readyRig()
    let frames = (0..<200).map { frame(14 + ($0 * 97) % 1500, seed: $0) }
    try roundTrip(rig, frames)
    XCTAssertEqual(rig.adapter.sent, frames)
    XCTAssertLessThan(rig.adapter.unitsTaken, frames.count / 2)
    XCTAssertEqual(rig.driver.statistics.framesSent, 200)
    XCTAssertEqual(rig.driver.statistics.transmitErrors, 0)
    // Every frame's buffer came back exactly once.
    XCTAssertEqual(Set(rig.done.map(\.id)).count, 200)
    rig.assertClean()
  }

  func testNetworkControlFrameChecksInBothDirections() throws {
    var configuration = UsbNetworkConfiguration()
    configuration.frameChecks = true
    var options = SimulatedNetworkAdapter.Options()
    // The frame-check control is independent of the datagram-size control.
    options.capabilities = 0b1_0001
    let rig = try readyRig(options, configuration: configuration)
    XCTAssertTrue(rig.adapter.frameChecks)
    // At and above the 802.3 minimum a frame comes through unchanged;
    // the wire form's padding and check never reach either peer.
    let frames = [60, 61, 300, 1514].enumerated().map { frame($1, seed: 700 + $0) }
    try roundTrip(rig, frames)
    XCTAssertEqual(rig.adapter.sent, frames)
    for incomingFrame in frames { rig.adapter.receive(incomingFrame) }
    XCTAssertEqual(try take(rig, frames.count), frames)
    XCTAssertEqual(rig.driver.statistics.receiveErrors, 0)
    rig.assertClean()
  }

  func testNetworkControlKeepsSixteenBitBlocksWhenBothFormatsExist() throws {
    var options = SimulatedNetworkAdapter.Options()
    options.formats = 3
    let rig = try readyRig(options)
    XCTAssertFalse(rig.adapter.blockFormat32)
    XCTAssertEqual(rig.adapter.formatSelections, [0])
    try roundTrip(rig, [frame(240, seed: 800)])
    XCTAssertEqual(rig.adapter.sent, [frame(240, seed: 800)])
    rig.assertClean()
  }

  func testNetworkControlSelectsThirtyTwoBitBlocksWhenSixteenIsUnavailable() throws {
    var options = SimulatedNetworkAdapter.Options()
    options.formats = 2
    let rig = try readyRig(options)
    XCTAssertTrue(rig.adapter.blockFormat32)
    XCTAssertEqual(rig.adapter.formatSelections, [1])
    let frames = (0..<24).map { frame(80 + $0 * 47, seed: 900 + $0) }
    try roundTrip(rig, frames)
    XCTAssertEqual(rig.adapter.sent, frames)
    let incoming = (0..<12).map { frame(120 + $0 * 59, seed: 1100 + $0) }
    incoming.forEach(rig.adapter.receive)
    XCTAssertEqual(try take(rig, incoming.count), incoming)
    rig.assertClean()
  }

  func testNetworkControlKeepsToAwkwardBlockRules() throws {
    var options = SimulatedNetworkAdapter.Options()
    options.outMaxBytes = 2048
    options.divisor = 32
    options.remainder = 7
    options.alignment = 16
    options.maxDatagrams = 3
    let rig = try readyRig(options)
    let frames = (0..<60).map { frame(14 + ($0 * 211) % 1500, seed: $0) }
    try roundTrip(rig, frames)
    XCTAssertEqual(rig.adapter.sent, frames)
    XCTAssertGreaterThanOrEqual(rig.adapter.unitsTaken, 20)
    rig.assertClean()
  }

  func testScatteredTransmitFrameIsGathered() throws {
    let rig = try readyRig()
    let whole = frame(900, seed: 5)
    let base = rig.memory.base + 200 * 2048
    // Three pieces at separate places, and the list that names them.
    let pieces = [(base, 14), (base + 1000, 500), (base + 3000, 386)]
    var at = 0
    var list: [UInt8] = []
    for (address, count) in pieces {
      XCTAssertTrue(rig.memory.write(address, whole[at..<at + count]))
      at += count
      for shift in 0..<8 { list.append(UInt8(truncatingIfNeeded: address >> UInt64(8 * shift))) }
      list += [UInt8(count & 0xff), UInt8(count >> 8), 0, 0, 0, 0, 0, 0]
    }
    XCTAssertTrue(rig.memory.write(base + 5000, list[...]))
    func push(_ vectors: UInt32, bytes: UInt32) throws {
      let record = try XCTUnwrap(
        NetFrame(
          direction: .transmit, queue: 0, id: 0x900 + UInt64(vectors), epoch: Rig.epoch, iova: 0,
          bytes: bytes, scatterList: base + 5000, scatterVectors: vectors))
      guard case .transferred = rig.toDriver.push(record.record()) else { return XCTFail("ring full") }
    }
    try push(3, bytes: 900)
    try rig.run { rig.done.count == 1 }
    XCTAssertEqual(rig.adapter.sent, [whole])
    // A list that does not add up to the frame sends nothing.
    try push(2, bytes: 900)
    try rig.run(turns: 50) { false }
    XCTAssertEqual(rig.adapter.sent, [whole])
    XCTAssertEqual(rig.driver.statistics.recordsRefused, 1)
    rig.assertClean()
  }

  // MARK: Receive

  func testEthernetControlReceivesFramesOfEverySize() throws {
    let rig = try readyRig(ecm())
    let sizes = [14, 60, 511, 512, 513, 1024, 1514, 1536 - 22]
    let frames = sizes.enumerated().map { frame($1, seed: 100 + $0) }
    frames.forEach(rig.adapter.receive)
    XCTAssertEqual(try take(rig, frames.count), frames)
    XCTAssertEqual(rig.driver.statistics.framesReceived, UInt64(frames.count))
    XCTAssertEqual(rig.driver.statistics.receiveErrors, 0)
    rig.assertClean()
  }

  func testNetworkControlReceivesBlocksInOrder() throws {
    let rig = try readyRig()
    let frames = (0..<300).map { frame(14 + ($0 * 53) % 1500, seed: 1000 + $0) }
    frames.forEach(rig.adapter.receive)
    XCTAssertEqual(try take(rig, frames.count), frames)
    XCTAssertEqual(rig.driver.statistics.bytesReceived, UInt64(frames.reduce(0) { $0 + $1.count }))
    rig.assertClean()
  }

  /// A block that fills a transfer of whole packets is followed by an
  /// empty packet, which is no frame.
  func testBlockThatFillsATransferIsFollowedByAnEmptyOne() throws {
    var options = SimulatedNetworkAdapter.Options()
    options.inMaxBytes = 32768
    var configuration = UsbNetworkConfiguration()
    configuration.blockBytes = 4096
    let rig = try readyRig(options, configuration: configuration)
    rig.adapter.framesPerBlock = 3
    // Header 12, table 8 + 4 * 4 = 24, payload aligned: three frames that end at 4096.
    let sizes = [1500, 1500, 4096 - 36 - 1500 - 1500 - 4]
    var frames = sizes.enumerated().map { frame($1, seed: $0) }
    frames.forEach(rig.adapter.receive)
    let tail = frame(80, seed: 9)
    rig.adapter.receive(tail)
    frames.append(tail)
    XCTAssertEqual(try take(rig, 4), frames)
    XCTAssertEqual(rig.driver.statistics.receiveErrors, 0)
    rig.assertClean()
  }

  /// With no buffers the device is held off: nothing is lost, and frames
  /// arrive in order once the stack lends buffers again.
  func testFramesWaitForBuffersInsteadOfBeingDropped() throws {
    let rig = try readyRig()
    let frames = (0..<120).map { frame(60 + $0, seed: $0) }
    frames.forEach(rig.adapter.receive)
    try rig.run(turns: 300) { false }
    XCTAssertEqual(rig.done.count, 0)
    // The adapter still holds what the driver had no room to ask for.
    XCTAssertGreaterThan(rig.adapter.framesWaiting, 0)
    for _ in 0..<5 { try rig.post() }
    try rig.run(turns: 100) { rig.done.count == 5 }
    try rig.run(turns: 100) { false }
    XCTAssertEqual(rig.done.count, 5)
    var got = rig.done.map { rig.received($0) }
    got += try take(rig, 115)
    XCTAssertEqual(got, frames)
    rig.assertClean()
  }

  func testMalformedBlocksAreDroppedAndTheFunctionGoesOn() throws {
    let rig = try readyRig()
    var looped: [UInt8] = [0x4e, 0x43, 0x4d, 0x48, 12, 0, 0, 0, 48, 0, 12, 0]
    looped += [0x4e, 0x43, 0x4d, 0x30, 16, 0, 12, 0, 28, 0, 20, 0, 0, 0, 0, 0]
    looped += [UInt8](repeating: 0xee, count: 20)
    rig.adapter.rawBlocks = [
      [1, 2, 3], [UInt8](repeating: 0xff, count: 900), looped,
      [0x4e, 0x43, 0x4d, 0x48, 12, 0, 0, 0, 0xff, 0xff, 12, 0],
    ]
    try rig.post()
    try rig.run { rig.adapter.rawBlocks.isEmpty }
    rig.adapter.receive(frame(200, seed: 1))
    XCTAssertEqual(try take(rig, 1), [frame(200, seed: 1)])
    XCTAssertEqual(rig.driver.statistics.receiveErrors, 4)
    XCTAssertEqual(rig.driver.statistics.framesReceived, 1)
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  // MARK: Records the stack may not send

  func testRecordsOutsideTheGrantAreNotActedOn() throws {
    let rig = try readyRig()
    try rig.send(frame(100, seed: 1), epoch: Rig.epoch + 1)  // a grant that is over
    try rig.send(frame(100, seed: 2), offloads: 1)  // an offload the device lacks
    try rig.send(frame(100, seed: 3), address: 0x1000)  // memory that was never lent
    try rig.send(frame(1600, seed: 4))  // larger than the device takes
    try rig.post(bytes: 256)  // a buffer too small for a frame
    try rig.post(epoch: 99)
    try rig.send(frame(100, seed: 5))
    try rig.run { rig.done.count == 1 }
    try rig.run(turns: 50) { false }
    XCTAssertEqual(rig.adapter.sent, [frame(100, seed: 5)])
    XCTAssertEqual(rig.done.count, 1)
    XCTAssertEqual(rig.driver.statistics.recordsRefused, 6)
    // The refused buffers are not used for what arrives.
    rig.adapter.receive(frame(90, seed: 6))
    try rig.run(turns: 100) { false }
    XCTAssertEqual(rig.done.count, 1)
    rig.assertClean()
  }

  // MARK: Link, filters, power

  func testLinkAndSpeedNotificationsBecomeEvents() throws {
    let rig = try readyRig()
    rig.events = []
    rig.adapter.speedChanged(receive: 1_000_000_000, transmit: 100_000_000)
    rig.adapter.linkChanged(connected: true)
    try rig.run { rig.events.count == 2 }
    XCTAssertEqual(
      rig.events, [.speed(receive: 1_000_000_000, transmit: 100_000_000), .link(connected: true)])
    XCTAssertTrue(rig.driver.linkConnected)
    // The same state again is no event; a change is.
    rig.adapter.linkChanged(connected: true)
    rig.adapter.linkChanged(connected: false)
    try rig.run { rig.events.count == 3 }
    try rig.run(turns: 50) { false }
    XCTAssertEqual(rig.events.last, .link(connected: false))
    XCTAssertEqual(rig.events.count, 3)
    rig.assertClean()
  }

  func testReceiveFilterFollowsWhatTheStackAsksFor() throws {
    let rig = try readyRig()
    let groups: [NetworkHardwareAddress] = [
      NetworkHardwareAddress(0x01, 0, 0x5e, 0, 0, 1),
      NetworkHardwareAddress(0x33, 0x33, 0, 0, 0, 1),
    ]
    var filter = UsbNetworkFilter()
    filter.multicast = groups
    _ = rig.driver.setFilter(filter)
    try rig.run { rig.adapter.packetFilter == 0b11100 }
    XCTAssertEqual(rig.adapter.multicast, groups.map(\.bytes))

    // More groups than the adapter can hold: every group passes instead.
    filter.multicast = (0..<20).map { NetworkHardwareAddress(0x01, 0, 0x5e, 0, 1, UInt8($0)) }
    _ = rig.driver.setFilter(filter)
    try rig.run { rig.adapter.packetFilter == 0b01110 }

    filter.multicast = []
    _ = rig.driver.setFilter(filter)
    try rig.run { rig.adapter.packetFilter == 0b01100 }

    filter.promiscuous = true
    _ = rig.driver.setFilter(filter)
    try rig.run { rig.adapter.packetFilter == 0b01101 }
    XCTAssertEqual(rig.adapter.packetFilter, 0b01101)
    rig.assertClean()
  }

  func testResidualReceiveFilterAppliesInsideNetworkControlBlocks() throws {
    let rig = try readyRig()
    var filter = UsbNetworkFilter()
    filter.multicast = []
    _ = rig.driver.setFilter(filter)
    try rig.run { rig.adapter.packetFilter == 0b01100 }

    func destination(_ bytes: [UInt8], _ destination: [UInt8]) -> [UInt8] {
      var frame = bytes
      frame.replaceSubrange(0..<6, with: destination)
      return frame
    }
    let broadcast = destination(frame(240, seed: 71), [0xff, 0xff, 0xff, 0xff, 0xff, 0xff])
    let group = destination(frame(241, seed: 72), [0x01, 0, 0x5e, 0, 0, 8])
    let directed = frame(242, seed: 73)
    rig.adapter.receive(group)
    rig.adapter.receive(broadcast)
    rig.adapter.receive(group)
    rig.adapter.receive(directed)
    XCTAssertEqual(try take(rig, 2, buffers: 4), [broadcast, directed])
    rig.assertClean()
  }

  func testFilterChangedWhileSuspendedIsNotPutOnTheBusUntilResume() throws {
    let rig = try readyRig()
    _ = rig.driver.suspend()
    try rig.run { rig.session.outstanding == 0 }
    var filter = UsbNetworkFilter()
    filter.multicast = []
    _ = rig.driver.setFilter(filter)
    try rig.run(turns: 30) { false }
    XCTAssertEqual(rig.session.outstanding, 0)
    XCTAssertEqual(rig.adapter.packetFilter, 0b01110)

    _ = rig.driver.resume()
    try rig.run { rig.adapter.packetFilter == 0b01100 }
    XCTAssertEqual(rig.driver.state, .running)
    rig.assertClean()
  }

  func testSuspendTakesTransfersOffTheBusAndResumePutsThemBack() throws {
    let rig = try readyRig()
    try roundTrip(rig, [frame(100, seed: 1)])
    _ = rig.driver.suspend()
    try rig.run { rig.session.outstanding == 0 }
    XCTAssertEqual(rig.session.outstanding, 0)
    XCTAssertEqual(rig.driver.state, .suspended)
    // Frames sent meanwhile wait.
    try rig.send(frame(200, seed: 2))
    try rig.run(turns: 50) { false }
    XCTAssertEqual(rig.adapter.sent.count, 1)
    XCTAssertEqual(rig.session.outstanding, 0)

    _ = rig.driver.resume()
    try rig.run { rig.adapter.sent.count == 2 }
    XCTAssertEqual(rig.adapter.sent.last, frame(200, seed: 2))
    rig.adapter.receive(frame(300, seed: 3))
    XCTAssertEqual(try take(rig, 1), [frame(300, seed: 3)])
    XCTAssertEqual(rig.driver.statistics.transmitErrors, 0)
    rig.assertClean()
  }

  func testRemoteWakePutsTheInterfaceBackOnTheBus() throws {
    var options = SimulatedNetworkAdapter.Options()
    options.remoteWake = true
    let rig = try readyRig(options)
    XCTAssertTrue(try rig.run { rig.session.outstanding > 0 })
    _ = rig.driver.suspend()
    XCTAssertTrue(try rig.run { rig.session.outstanding == 0 })
    // Every cancellation the suspend caused is accounted for.
    XCTAssertTrue(try rig.run(turns: 20) { rig.session.outstanding == 0 })
    XCTAssertTrue(try rig.controller.suspend(slot: rig.info.slot, remoteWakeup: true).get())
    XCTAssertTrue(rig.adapter.suspended && rig.adapter.remoteWakeArmed)

    // Frames the stack sends meanwhile wait. A frame arriving from the
    // network wakes the adapter: its own resume, not a later host resume,
    // puts the endpoints back and carries both directions.
    let outgoing = frame(240, seed: 17)
    let incoming = frame(360, seed: 18)
    _ = try rig.send(outgoing)
    _ = try rig.post()
    for _ in 0..<20 { try rig.turn() }
    XCTAssertEqual(rig.adapter.sent, [])
    rig.adapter.receive(incoming)
    XCTAssertTrue(
      try rig.run {
        rig.events.contains(.wokeUp) && rig.driver.state == .running
          && rig.adapter.sent == [outgoing]
      })
    XCTAssertFalse(rig.adapter.remoteWakeArmed)
    XCTAssertEqual(try take(rig, 1, buffers: 0), [incoming])
    XCTAssertEqual(rig.driver.statistics.transmitErrors, 0)
    rig.assertClean()
  }

  func testAnUnarmedAdapterDoesNotWakeTheBus() throws {
    var options = SimulatedNetworkAdapter.Options()
    options.remoteWake = true
    let rig = try readyRig(options)
    XCTAssertTrue(try rig.run { rig.session.outstanding > 0 })
    _ = rig.driver.suspend()
    XCTAssertTrue(try rig.run { rig.session.outstanding == 0 })
    // Suspended without arming, network noise stays the device's own.
    XCTAssertFalse(try rig.controller.suspend(slot: rig.info.slot, remoteWakeup: false).get())
    XCTAssertTrue(rig.adapter.suspended && !rig.adapter.remoteWakeArmed)
    rig.adapter.receive(frame(240, seed: 19))
    for _ in 0..<20 { try rig.turn() }
    XCTAssertFalse(rig.events.contains(.wokeUp))
    XCTAssertEqual(rig.driver.state, .suspended)
  }

  // MARK: Network-family contract parity

  func testFamilyOffloadValidationIsTheNetworkWireContractExactly() {
    for bits: UInt32 in [0, 1, 2, 4, 8, 16, 3, 9, 24, 31, 32] {
      let offloads = NetworkInterfaceOffloads(rawValue: bits)
      for segmentSize: UInt32 in [0, 1, 1200] {
        for vlanTag: UInt16 in [0, 100] {
          XCTAssertEqual(
            offloads.validFrameMetadata(segmentSize: segmentSize, vlanTag: vlanTag),
            netFrameOffloadsValid(bits, segmentSize) && netFrameVlanValid(bits, vlanTag),
            "bits \(bits), segment size \(segmentSize), VLAN \(vlanTag)")
        }
      }
    }
  }

  // MARK: Errors

  func testHaltedEndpointsAreRecovered() throws {
    for options in [SimulatedNetworkAdapter.Options(), ecm()] {
      let rig = try readyRig(options)
      rig.adapter.stallNext = [0x82]
      rig.adapter.receive(frame(400, seed: 1))
      XCTAssertEqual(try take(rig, 1), [frame(400, seed: 1)])
      XCTAssertGreaterThan(rig.driver.statistics.receiveErrors, 0)

      rig.adapter.stallNext = [0x02]
      try rig.send(frame(500, seed: 2))
      try rig.run { rig.done.contains { $0.direction == .transmit } }
      // The frame in the stalled transfer is given back, and counted lost.
      XCTAssertEqual(rig.driver.statistics.transmitErrors, 1)
      XCTAssertEqual(rig.adapter.sent, [])
      try roundTrip(rig, [frame(600, seed: 3), frame(512, seed: 4)])
      XCTAssertEqual(rig.adapter.sent, [frame(600, seed: 3), frame(512, seed: 4)])
      XCTAssertEqual(rig.driver.state, .running)
      XCTAssertEqual(rig.adapter.halted, [])
      rig.assertClean()
    }
  }

  func testEndpointThatKeepsFailingEndsTheFunction() throws {
    let rig = try readyRig()
    try rig.run(turns: 4000) {
      rig.adapter.stallNext = [0x82]
      return rig.driver.state != .running
    }
    XCTAssertEqual(rig.driver.state, .failed)
    guard case .failed = rig.events.last else { return XCTFail("no failure reported") }
    // A failed function takes nothing more from the stack's ring.
    let turnsBefore = rig.driver.statistics
    try rig.send(frame(100, seed: 1))
    try rig.run(turns: 20) { false }
    XCTAssertEqual(rig.driver.statistics, turnsBefore)
  }

  func testUnpluggingGivesBackWhatTheStackLent() throws {
    let rig = try readyRig()
    try roundTrip(rig, [frame(100, seed: 1)])
    rig.model.detach(port: 1)
    for index in 0..<10 { try rig.send(frame(100 + index, seed: index)) }
    try rig.run { rig.driver.state == .removed }
    XCTAssertEqual(rig.driver.state, .removed)
    XCTAssertEqual(rig.events.last, .removed)
    try rig.run(turns: 20) { false }
    // One sent before, and whatever the driver had taken came back unsent.
    let transmitted = rig.done.filter { $0.direction == .transmit }
    XCTAssertEqual(Set(transmitted.map(\.id)).count, transmitted.count)
    XCTAssertEqual(rig.adapter.sent.count, 1)
    XCTAssertEqual(
      UInt64(transmitted.count),
      rig.driver.statistics.framesSent + rig.driver.statistics.transmitErrors)
  }
}
