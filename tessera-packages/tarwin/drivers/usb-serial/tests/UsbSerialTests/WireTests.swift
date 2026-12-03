import SerialPort
import TarwinIPC
import XCTest

/// The stream's records: what one side writes the other reads, and a
/// record nobody could have written is refused.
final class WireTests: XCTestCase {
  private let coding = SerialLineCoding(
    bitsPerSecond: 115_200, dataBits: 8, parity: .even, stopBits: .two)

  func testRequestsSurviveTheRing() throws {
    let requests: [SerialRequest] = [
      .data([7]), .data(Array(0..<UInt8(SerialStreamLimits.recordBytes))),
      .setLineCoding(coding, tag: 1), .setLineCoding(
        SerialLineCoding(bitsPerSecond: 75, dataBits: 5, parity: .space, stopBits: .onePointFive),
        tag: .max),
      .setControlLines([], tag: 2), .setControlLines([.dataTerminalReady, .requestToSend], tag: 3),
      .sendBreak(milliseconds: 250, tag: 4), .sendBreak(milliseconds: 0, tag: 5), .drain(tag: 6),
    ]
    for request in requests {
      let record = try XCTUnwrap(request.record(), "\(request)")
      XCTAssertEqual(SerialRequest(record: record), request)
      // Bytes are the same record both ways; nothing else is.
      if case .data = request { continue }
      XCTAssertNil(SerialEvent(record: record), "\(request)")
    }
  }

  func testEventsSurviveTheRing() throws {
    let events: [SerialEvent] = [
      .data([1, 2, 3]), .data(Array(repeating: 0xff, count: SerialStreamLimits.recordBytes)),
      .reply(tag: 9, .done), .reply(tag: 10, .unsupported), .reply(tag: 11, .invalid),
      .reply(tag: .max, .failed), .signals([]), .signals([.carrierDetect, .overrun]),
      .signals([.dataSetReady, .breakReceived, .ringIndicator, .framingError, .parityError]),
    ]
    for event in events {
      let record = try XCTUnwrap(event.record(), "\(event)")
      XCTAssertEqual(SerialEvent(record: record), event)
      if case .data = event { continue }
      XCTAssertNil(SerialRequest(record: record), "\(event)")
    }
  }

  func testMoreBytesThanARecordHoldsAreNotARecord() {
    let tooMany = Array(repeating: UInt8(1), count: SerialStreamLimits.recordBytes + 1)
    XCTAssertNil(SerialRequest.data(tooMany).record())
    XCTAssertNil(SerialEvent.data(tooMany).record())
  }

  func testLineCodingsNoLineHasAreNotValid() {
    XCTAssertTrue(coding.isValid)
    var none = coding
    none.bitsPerSecond = 0
    XCTAssertFalse(none.isValid)
    for bits: UInt8 in [0, 4, 9, 16] {
      var odd = coding
      odd.dataBits = bits
      XCTAssertFalse(odd.isValid, "\(bits) data bits")
    }
    // One and a half stop bits go with five data bits, two with more.
    XCTAssertFalse(
      SerialLineCoding(bitsPerSecond: 9600, dataBits: 8, parity: .none, stopBits: .onePointFive)
        .isValid)
    XCTAssertFalse(
      SerialLineCoding(bitsPerSecond: 9600, dataBits: 5, parity: .none, stopBits: .two).isValid)
  }

  func testRecordsNobodyWroteAreRefused() throws {
    // Every way of spoiling a good record: an unknown kind, a count past
    // the record, a value outside its type, bytes after the end.
    func spoiled(_ record: borrowing RingRecord, word: Int, to value: UInt32) -> RingRecord {
      var copy = RingRecord()
      for index in 0..<16 { copy.words[index] = record.words[index] }
      copy.words[word] = value
      return copy
    }
    let data = try XCTUnwrap(SerialRequest.data([1, 2, 3]).record())
    XCTAssertNil(SerialRequest(record: spoiled(data, word: 0, to: 0)))
    XCTAssertNil(SerialRequest(record: spoiled(data, word: 0, to: 99)))
    XCTAssertNil(
      SerialRequest(record: spoiled(data, word: 0, to: data.words[0] | 0xff << 8)))
    XCTAssertNil(SerialRequest(record: spoiled(data, word: 9, to: 1)))
    let set = try XCTUnwrap(SerialRequest.setLineCoding(coding, tag: 1).record())
    var refused = 0
    for word in 3..<16 {
      if SerialRequest(record: spoiled(set, word: word, to: 0xffff_ffff)) == nil { refused += 1 }
    }
    XCTAssertEqual(refused, 13, "a line coding with stray or impossible fields was taken")
    let reply = try XCTUnwrap(SerialEvent.reply(tag: 1, .done).record())
    XCTAssertNil(SerialEvent(record: spoiled(reply, word: 0, to: reply.words[0] | 0xee << 16)))
    let signals = try XCTUnwrap(SerialEvent.signals([.carrierDetect]).record())
    XCTAssertNil(SerialEvent(record: spoiled(signals, word: 2, to: 1 << 20)))

    // Random records never crash the decoder, and what is taken encodes
    // back to the same record.
    var state: UInt64 = 0x1234_5678_9abc_def0
    for _ in 0..<20_000 {
      var record = RingRecord()
      for index in 0..<16 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        record.words[index] = index == 0 ? UInt32(state >> 33) & 0x0003_3f1f : UInt32(state >> 40) & 0x3
      }
      if let request = SerialRequest(record: record) {
        XCTAssertEqual(request.record().flatMap { SerialRequest(record: $0) }, request)
      }
      if let event = SerialEvent(record: record) {
        XCTAssertEqual(event.record().flatMap { SerialEvent(record: $0) }, event)
      }
    }
  }
}
