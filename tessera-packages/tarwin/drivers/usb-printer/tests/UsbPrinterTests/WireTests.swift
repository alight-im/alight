import PrinterDevice
import TarwinIPC
import XCTest

/// The stream's records: what one side writes the other reads, and a
/// record nobody could have written is refused.
final class WireTests: XCTestCase {
  func testRequestsSurviveTheRing() throws {
    let requests: [PrinterRequest] = [
      .data([7]), .data(Array(0..<UInt8(PrinterStreamLimits.recordBytes))), .drain(tag: 6),
      .drain(tag: .max),
    ]
    for request in requests {
      let record = try XCTUnwrap(request.record(), "\(request)")
      XCTAssertEqual(PrinterRequest(record: record), request)
      // Bytes are the same record both ways; nothing else is.
      if case .data = request { continue }
      XCTAssertNil(PrinterEvent(record: record), "\(request)")
    }
  }

  func testEventsSurviveTheRing() throws {
    let events: [PrinterEvent] = [
      .data([1, 2, 3]), .data(Array(repeating: 0xff, count: PrinterStreamLimits.recordBytes)),
      .reply(tag: 9, .done), .reply(tag: 10, .aborted), .reply(tag: .max, .failed),
      .portStatus([], .done), .portStatus([.paperEmpty, .selected, .fault], .done),
      .portStatus([], .unsupported), .portStatus([], .failed), .lost(bytes: 1),
      .lost(bytes: .max), .restarted,
    ]
    for event in events {
      let record = try XCTUnwrap(event.record(), "\(event)")
      XCTAssertEqual(PrinterEvent(record: record), event)
      if case .data = event { continue }
      XCTAssertNil(PrinterRequest(record: record), "\(event)")
    }
  }

  func testWhatSaysNothingIsNotARecord() {
    let tooMany = Array(repeating: UInt8(1), count: PrinterStreamLimits.recordBytes + 1)
    XCTAssertNil(PrinterRequest.data(tooMany).record())
    XCTAssertNil(PrinterEvent.data(tooMany).record())
    XCTAssertNil(PrinterRequest.data([]).record())
    XCTAssertNil(PrinterEvent.data([]).record())
    XCTAssertNil(PrinterEvent.lost(bytes: 0).record())
    // A status that was not read carries none.
    XCTAssertNil(PrinterEvent.portStatus(.selected, .failed).record())
  }

  func testDataRecordsAreTheSameEitherWay() throws {
    let bytes = Array(UInt8(1)...40)
    let whole = try XCTUnwrap(PrinterRequest.data(bytes).record())
    let slice = PrinterRequest.dataRecord(bytes[...])
    XCTAssertEqual(PrinterRequest(record: slice), .data(bytes))
    XCTAssertEqual(PrinterEvent(record: PrinterEvent.dataRecord(bytes[...])), .data(bytes))
    XCTAssertEqual(PrinterRequest.dataBytes(of: whole), bytes.count)
    let drain = try XCTUnwrap(PrinterRequest.drain(tag: 1).record())
    XCTAssertNil(PrinterRequest.dataBytes(of: drain))
  }

  func testRecordsNobodyWroteAreRefused() throws {
    // Every single-bit change of a valid record either reads as another
    // valid record that writes back to the same words, or is refused.
    let samples: [RingRecord] = try [
      XCTUnwrap(PrinterRequest.data([1, 2, 3, 4, 5]).record()),
      XCTUnwrap(PrinterRequest.drain(tag: 77).record()),
      XCTUnwrap(PrinterEvent.reply(tag: 5, .aborted).record()),
      XCTUnwrap(PrinterEvent.portStatus([.selected], .done).record()),
      XCTUnwrap(PrinterEvent.lost(bytes: 300).record()),
      XCTUnwrap(PrinterEvent.restarted.record()),
    ]
    for sample in samples {
      for word in 0..<16 {
        for bit in 0..<32 {
          var changed = RingRecord()
          for index in 0..<16 { changed.words[index] = sample.words[index] }
          changed.words[word] ^= 1 << UInt32(bit)
          if let request = PrinterRequest(record: changed) {
            let again = try XCTUnwrap(request.record())
            for index in 0..<16 { XCTAssertEqual(again.words[index], changed.words[index]) }
          }
          if let event = PrinterEvent(record: changed) {
            let again = try XCTUnwrap(event.record())
            for index in 0..<16 { XCTAssertEqual(again.words[index], changed.words[index]) }
          }
        }
      }
    }
  }
}
