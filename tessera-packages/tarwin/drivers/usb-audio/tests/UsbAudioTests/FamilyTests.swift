import AudioDevice
import Synchronization
import TarwinIPC
import XCTest

/// The family's stream records and its sample buffer.
final class FamilyTests: XCTestCase {
  func testRequestsAndEventsSurviveTheirRecords() {
    let format = AudioStreamFormat(sample: .signed24, channels: 6, rate: 96000)
    let requests: [AudioRequest] = [
      .configure(format, periodFrames: 960, tag: 7), .start(tag: 8), .stop(tag: 9),
      .close(tag: 10), .setVolume(-32768, tag: 11), .setVolume(32767, tag: 12),
      .setMute(true, tag: 13), .setMute(false, tag: .max),
    ]
    for request in requests { XCTAssertEqual(AudioRequest(record: request.record()), request) }
    let events: [AudioEvent] = [
      .reply(tag: 3, .done, value: -1), .reply(tag: .max, .busy, value: 0),
      .stopped(.deviceRemoved), .controls(volume: -300, muted: true), .connection(false),
      .connection(true),
    ]
    for event in events { XCTAssertEqual(AudioEvent(record: event.record()), event) }
    // Neither side takes the other's records for its own.
    for request in requests { XCTAssertNil(AudioEvent(record: request.record())) }
    for event in events { XCTAssertNil(AudioRequest(record: event.record())) }
  }

  /// A record with anything in it that the request does not define is no
  /// request: what a later version adds is never half understood.
  func testRecordsWithStrayContentAreRefused() {
    let requests: [AudioRequest] = [
      .configure(AudioStreamFormat(sample: .float32, channels: 2, rate: 48000), periodFrames: 4, tag: 1),
      .start(tag: 2), .setVolume(5, tag: 3), .setMute(true, tag: 4),
    ]
    for request in requests {
      for word in 5..<16 {
        var record = request.record()
        record.words[word] = 1
        XCTAssertNil(AudioRequest(record: record))
      }
      var record = request.record()
      record.words[0] |= 1 << 20
      XCTAssertNil(AudioRequest(record: record))
    }
    var mute = AudioRequest.setMute(true, tag: 1).record()
    mute.words[2] = 2
    XCTAssertNil(AudioRequest(record: mute))
    var reply = AudioEvent.reply(tag: 1, .done, value: 0).record()
    reply.words[0] |= 200 << 8
    XCTAssertNil(AudioEvent(record: reply))
  }

  private func buffers(frames: Int, frameBytes: Int) -> (Words, UnsafeMutableRawBufferPointer) {
    let samples = UnsafeMutableRawBufferPointer.allocate(byteCount: frames * frameBytes, alignment: 16)
    return (Words(bytes: 4 * AudioBufferLayout.headerWords), samples)
  }

  func testFramesCrossTheRingWrappedAndWhole() throws {
    let (header, samples) = buffers(frames: 100, frameBytes: 6)
    defer { samples.deallocate() }
    // A client cannot attach before the driver has made the header.
    XCTAssertNil(AudioBufferClient(header: header.view, samples: samples))
    var driver = try XCTUnwrap(AudioBufferDriver(header: header.view, samples: samples))
    let client = try XCTUnwrap(AudioBufferClient(header: header.view, samples: samples))
    XCTAssertNil(client.geometry)
    driver.configure(frameBytes: 6)
    XCTAssertEqual(client.geometry?.capacity, 100)
    // Playback: 37 frames at a time around the ring several times.
    var written: UInt64 = 0
    var taken: UInt64 = 0
    var sent: [UInt8] = []
    var got: [UInt8] = []
    for round in 0..<40 {
      let bytes = pattern(37 * 6, seed: round)
      client.write(first: written, bytes)
      written += 37
      client.commit(written: written)
      sent += bytes
      let ready = driver.available(after: taken)
      XCTAssertEqual(ready, 37)
      driver.read(first: taken, frames: ready, into: &got)
      taken += UInt64(ready)
    }
    XCTAssertEqual(got, sent)
    // Capture: the driver writes, the client reads the same frames.
    let captured = pattern(90 * 6, seed: 99)
    driver.write(first: 1_000_000_007, captured[...])
    XCTAssertEqual(client.read(first: 1_000_000_007, frames: 90), captured)
  }

  func testPositionsAreReadWholeAndWhatTheClientClaimsIsBounded() throws {
    let (header, samples) = buffers(frames: 64, frameBytes: 4)
    defer { samples.deallocate() }
    var driver = try XCTUnwrap(AudioBufferDriver(header: header.view, samples: samples))
    let client = try XCTUnwrap(AudioBufferClient(header: header.view, samples: samples))
    driver.configure(frameBytes: 4)
    let position = AudioBufferPosition(
      frames: 1 << 40 | 5, timestamp: 1 << 50 | 9, taken: 1 << 41 | 3, silentFrames: 77)
    driver.publish(position)
    XCTAssertEqual(client.position(), position)
    driver.setState(.running)
    XCTAssertEqual(client.state, .running)
    // A report caught half written is not returned.
    header.cells[5].store(header.cells[5].load(ordering: .relaxed) | 1, ordering: .relaxed)
    XCTAssertNil(client.position())
    // Whatever the client says it wrote, the driver reads no more than
    // the ring holds and nothing from behind itself.
    for (claim, expected) in [(UInt64.max, 0), (100, 0), (164, 64), (1 << 60, 64), (110, 10)] {
      client.commit(written: claim)
      XCTAssertEqual(driver.available(after: 100), expected)
    }
    // A header the driver's peer scribbled on gives the client no geometry
    // beyond its mapping.
    header.cells[2].store(1 << 30, ordering: .relaxed)
    XCTAssertNil(client.geometry)
    XCTAssertEqual(client.read(first: 0, frames: 10), [])
  }
}
