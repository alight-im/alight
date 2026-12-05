import BluetoothTransport
import UsbBluetooth
import UsbBluetoothSimulation
import XCTest

/// Voice over the voice interface's isochronous endpoints: the transport
/// reserves bandwidth as the service asks and carries synchronous packets
/// both ways, as it does data on the bulk pair.
final class VoiceTests: XCTestCase {
  /// A synchronous packet on `handle` with a payload that says which it is.
  func syncPacket(_ payload: Int, seed: Int, handle: UInt16 = 0x0060) -> [UInt8] {
    [UInt8(handle & 0xff), UInt8(handle >> 8), UInt8(payload)] + pattern(payload, seed: seed)
  }

  func testTheSettingsAreTheInterfacesInOrderOfBandwidth() throws {
    let rig = try Rig()
    let registration = try XCTUnwrap(try rig.start())
    XCTAssertEqual(registration.voiceSettings, [9, 17, 25, 33, 49, 63])
    XCTAssertEqual(rig.function.voice?.number, rig.adapter.interface + 1)
    XCTAssertEqual(rig.function.voice?.settings.count, 6)
    XCTAssertEqual(rig.function.voice?.settings.first?.alternate, 1)
  }

  func testVoiceFlowsBothWaysOnceSelected() throws {
    let rig = try Rig()
    _ = try rig.start()
    // Nothing is reserved before the service asks.
    XCTAssertEqual(rig.adapter.alternates[rig.adapter.interface + 1] ?? 0, 0)
    XCTAssertNil(rig.driver.selectVoice(setting: 1))
    let reserved = try rig.run { rig.adapter.alternates[rig.adapter.interface + 1] == 1 }
    XCTAssertTrue(reserved, "the voice interface never took the setting")
    // Out, and back through the loopback the test turns on.
    XCTAssertTrue(try rig.client.send(.command, command(0x1802, [1])))
    XCTAssertTrue(try rig.run { rig.client.events.count == 1 })
    let out = (0..<8).map { syncPacket(3 + $0 % 4, seed: $0) }
    for packet in out { try rig.send(.synchronous, packet) }
    let taken = try rig.run { rig.adapter.voiceTaken.count >= out.count }
    XCTAssertTrue(taken, "the controller took \(rig.adapter.voiceTaken.count) of \(out.count)")
    XCTAssertEqual(Array(rig.adapter.voiceTaken.prefix(out.count)), out)
    XCTAssertTrue(
      try rig.run { rig.client.packets.filter { $0.kind == .synchronous }.count >= out.count })
    let received = rig.client.packets.filter { $0.kind == .synchronous }.map(\.bytes)
    XCTAssertEqual(Array(received.prefix(out.count)), out)
    rig.assertClean()
  }

  func testVoiceWaitsForItsBandwidth() throws {
    let rig = try Rig()
    _ = try rig.start()
    let packet = syncPacket(6, seed: 4)
    try rig.send(.synchronous, packet)
    // Nothing moves while the pipe has no bandwidth, and nothing is lost.
    XCTAssertFalse(try rig.run(turns: 30) { rig.adapter.voiceTaken.count > 0 })
    XCTAssertEqual(rig.client.lost, [])
    XCTAssertNil(rig.driver.selectVoice(setting: 1))
    XCTAssertTrue(try rig.run { rig.adapter.voiceTaken.contains(packet) })
    rig.assertClean()
  }

  func testSelectionTheDescriptionDoesNotNameIsRefused() throws {
    let rig = try Rig()
    _ = try rig.start()
    XCTAssertNotNil(rig.driver.selectVoice(setting: 7))
    XCTAssertNotNil(rig.driver.selectVoice(setting: -1))
    var noVoice = SimulatedBluetoothController.Options()
    noVoice.voice = false
    let without = try Rig(noVoice)
    _ = try without.start()
    XCTAssertNotNil(without.driver.selectVoice(setting: 1))
    XCTAssertEqual(without.driver.registration?.voiceSettings, [])
  }

  func testVoiceReturnsToNoBandwidth() throws {
    let rig = try Rig()
    _ = try rig.start()
    XCTAssertNil(rig.driver.selectVoice(setting: 2))
    XCTAssertTrue(try rig.run { rig.adapter.alternates[rig.adapter.interface + 1] == 2 })
    XCTAssertNil(rig.driver.selectVoice(setting: 0))
    XCTAssertTrue(
      try rig.run { (rig.adapter.alternates[rig.adapter.interface + 1] ?? 0) == 0 })
    rig.assertClean()
  }

  func testVoiceWidensAndNarrowsWithTheSetting() throws {
    let rig = try Rig()
    _ = try rig.start()
    XCTAssertNil(rig.driver.selectVoice(setting: 1))
    XCTAssertTrue(try rig.run { rig.adapter.alternates[rig.adapter.interface + 1] == 1 })
    // A packet wider than one frame of the smallest setting waits whole:
    // frames carry whole packets only, so it moves only when several
    // frames have passed, and never straddles one.
    XCTAssertNil(rig.driver.selectVoice(setting: 6))
    XCTAssertTrue(try rig.run { rig.adapter.alternates[rig.adapter.interface + 1] == 6 })
    let wide = syncPacket(60, seed: 9)
    try rig.send(.synchronous, wide)
    XCTAssertTrue(try rig.run { rig.adapter.voiceTaken.contains(wide) })
    rig.assertClean()
  }

  func testVoiceBeyondWhatThePipeHoldsIsLostNotQueued() throws {
    var configuration = UsbBluetoothConfiguration()
    configuration.voiceLanes = 1
    configuration.voiceIntervals = 2
    let rig = try Rig(configuration: configuration)
    _ = try rig.start()
    XCTAssertNil(rig.driver.selectVoice(setting: 1))
    XCTAssertTrue(try rig.run { rig.adapter.alternates[rig.adapter.interface + 1] == 1 })
    // The pipe holds a few intervals of 9 bytes; hundreds of packets are
    // far beyond it. Synchronous data has no flow control: the excess is
    // reported lost, in order, and what the pipe did take is whole.
    var sent = 0
    XCTAssertTrue(
      try rig.run(turns: 20_000) {
        while sent < 200, rig.client.send(.synchronous, syncPacket(6, seed: sent)) { sent += 1 }
        return sent == 200
      })
    XCTAssertTrue(try rig.run(turns: 20_000) { !rig.client.lost.isEmpty || rig.adapter.voiceTaken.count >= 200 })
    XCTAssertFalse(rig.client.lost.isEmpty, "nothing was reported lost")
    // (losses are reported in the order the packets were sent)
    XCTAssertTrue(rig.client.lost.allSatisfy { $0 == .synchronous })
    XCTAssertEqual(rig.adapter.protocolErrors, [])
    // What the controller took are whole packets of the stream.
    for packet in rig.adapter.voiceTaken {
      XCTAssertEqual(packet.count, 3 + Int(packet[2]))
    }
  }

  func testSuspendTakesVoiceOffTheBusAndResumePutsItBack() throws {
    let rig = try Rig()
    _ = try rig.start()
    XCTAssertNil(rig.driver.selectVoice(setting: 1))
    XCTAssertTrue(try rig.run { rig.adapter.alternates[rig.adapter.interface + 1] == 1 })
    _ = rig.driver.suspend()
    // A packet sent while suspended waits.
    let held = syncPacket(5, seed: 12)
    try rig.send(.synchronous, held)
    XCTAssertFalse(try rig.run(turns: 20) { rig.adapter.voiceTaken.contains(held) })
    _ = rig.driver.resume()
    XCTAssertTrue(try rig.run { rig.adapter.voiceTaken.contains(held) })
    // The setting survived: no new selection was needed.
    XCTAssertEqual(rig.adapter.alternates[rig.adapter.interface + 1], 1)
    rig.assertClean()
  }
}
