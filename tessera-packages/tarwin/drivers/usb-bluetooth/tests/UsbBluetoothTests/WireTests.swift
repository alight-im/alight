import BluetoothTransport
import TarwinIPC
import XCTest

final class WireTests: XCTestCase {
  private func assemble(_ records: [RingRecord]) -> [BluetoothPacketAssembler.Step] {
    var assembler = BluetoothPacketAssembler()
    return records.map { record in
      guard let fragment = BluetoothFragment(record: record) else { return .refused }
      return assembler.add(fragment)
    }
  }

  func testPacketsOfEveryLengthSurviveTheStream() throws {
    var assembler = BluetoothPacketAssembler()
    var packets: [BluetoothPacket] = []
    for payload in [0, 1, 52, 53, 54, 108, 255] {
      packets.append(BluetoothPacket(kind: .command, bytes: command(0x0c03, pattern(payload, seed: payload))))
      packets.append(BluetoothPacket(kind: .event, bytes: eventPacket(payload, seed: payload + 1)))
    }
    for payload in [0, 1, 51, 52, 53, 300, 1021, 65535] {
      packets.append(BluetoothPacket(kind: .data, bytes: dataPacket(payload, seed: payload + 2)))
    }
    for packet in packets {
      XCTAssertTrue(packet.isWellFormed)
      let records = packet.records()
      XCTAssertFalse(records.isEmpty)
      var whole: BluetoothPacket?
      for (index, record) in records.enumerated() {
        let fragment = try XCTUnwrap(BluetoothFragment(record: record))
        XCTAssertEqual(fragment.record().flatMap { BluetoothFragment(record: $0) }, fragment)
        switch assembler.add(fragment) {
        case .more: XCTAssertLessThan(index, records.count - 1)
        case .packet(let packet):
          XCTAssertEqual(index, records.count - 1)
          whole = packet
        case .refused: XCTFail("refused a fragment of a whole packet")
        }
      }
      XCTAssertEqual(whole, packet)
      XCTAssertFalse(assembler.isMidPacket)
    }
  }

  func testAPacketWhoseHeaderDisagreesWithItsLengthHasNoRecords() {
    XCTAssertEqual(BluetoothPacket(kind: .command, bytes: [3, 12]).records().count, 0)
    XCTAssertEqual(BluetoothPacket(kind: .command, bytes: [3, 12, 2, 0]).records().count, 0)
    XCTAssertEqual(BluetoothPacket(kind: .event, bytes: [14, 1, 0, 0]).records().count, 0)
    XCTAssertEqual(BluetoothPacket(kind: .data, bytes: [1, 0, 0, 1, 5]).records().count, 0)
    XCTAssertEqual(BluetoothPacket(kind: .data, bytes: []).records().count, 0)
  }

  func testRecordsThatAreNoFragmentAreRefused() throws {
    let good = try XCTUnwrap(
      BluetoothFragment(kind: .data, bytes: [1, 0, 1, 0, 9], continues: false).record())
    XCTAssertNotNil(BluetoothFragment(record: good))
    // Each change makes it something the format does not define.
    var unknownKind = good
    unknownKind.words[0] = unknownKind.words[0] & ~0xff | 3
    XCTAssertNil(BluetoothFragment(record: unknownKind))
    var empty = good
    empty.words[0] &= ~0xff00
    XCTAssertNil(BluetoothFragment(record: empty))
    var long = good
    long.words[0] |= 0xff00
    XCTAssertNil(BluetoothFragment(record: long))
    var flags = good
    flags.words[0] |= 1 << 17
    XCTAssertNil(BluetoothFragment(record: flags))
    var reserved = good
    reserved.words[1] = 1
    XCTAssertNil(BluetoothFragment(record: reserved))
    var padding = good
    padding.words[15] = 1 << 24
    XCTAssertNil(BluetoothFragment(record: padding))
    XCTAssertNil(BluetoothFragment(kind: .data, bytes: [], continues: false).record())
    XCTAssertNil(
      BluetoothFragment(kind: .data, bytes: pattern(57, seed: 1), continues: true).record())
  }

  func testTheDriversEventsSurviveTheStream() throws {
    let fragment = BluetoothFragment(kind: .event, bytes: [14, 1, 0], continues: false)
    let events: [BluetoothTransportEvent] = [
      .fragment(fragment), .lost(.command), .lost(.data),
      .fragment(BluetoothFragment(kind: .data, bytes: pattern(56, seed: 3), continues: true)),
    ]
    for event in events {
      let record = try XCTUnwrap(event.record())
      XCTAssertEqual(BluetoothTransportEvent(record: record), event)
    }
    // What the controller never sends is not written or read.
    XCTAssertNil(BluetoothTransportEvent.lost(.event).record())
    let command = BluetoothFragment(kind: .command, bytes: [3, 12, 0], continues: false)
    XCTAssertNil(BluetoothTransportEvent.fragment(command).record())
    XCTAssertNil(BluetoothTransportEvent(record: try XCTUnwrap(command.record())))
    var loss = try XCTUnwrap(BluetoothTransportEvent.lost(.data).record())
    loss.words[7] = 1
    XCTAssertNil(BluetoothTransportEvent(record: loss))
  }

  func testTheAssemblerDropsWhatIsNoPacketAndGoesOnWithTheNext() {
    let whole = BluetoothPacket(kind: .data, bytes: dataPacket(100, seed: 5))
    let records = whole.records()
    XCTAssertEqual(records.count, 2)
    let ending = BluetoothPacket(kind: .event, bytes: eventPacket(3, seed: 6))

    // A packet that changes kind in the middle: both are dropped.
    XCTAssertEqual(
      assemble([records[0]] + ending.records() + records),
      [.more, .refused, .more, .packet(whole)])

    // A fragment that says the packet goes on after its last byte, and
    // what follows it up to the fragment that ends the run.
    let runsOn = BluetoothFragment.record(kind: .event, ending.bytes[...], continues: true)
    XCTAssertEqual(
      assemble([runsOn, records[0], records[1]] + ending.records()),
      [.refused, .refused, .refused, .packet(ending)])

    // A packet that ends short of what its header says.
    let short = BluetoothFragment.record(kind: .data, whole.bytes[..<50], continues: false)
    XCTAssertEqual(assemble([short] + records), [.refused, .more, .packet(whole)])

    // Bytes past what the header says.
    let tooMuch = BluetoothFragment.record(
      kind: .event, (ending.bytes + [1, 2])[...], continues: false)
    XCTAssertEqual(assemble([tooMuch] + ending.records()), [.refused, .packet(ending)])
  }
}
