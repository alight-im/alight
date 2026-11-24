import AudioDevice
import UsbAudio
import UsbAudioSimulation
import XCTest

/// The cost of a period does not grow with how long the stream has run.
final class ScaleTests: XCTestCase {
  private func seconds(_ body: () throws -> Void) rethrows -> Double {
    let clock = ContinuousClock()
    let start = clock.now
    try body()
    let elapsed = clock.now - start
    return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
  }

  /// Both streams run for most of a minute of bus time; a stretch late in the run
  /// costs what a stretch early in it did, and every frame is accounted.
  func testAPeriodCostsTheSameAfterLongStreaming() throws {
    var options = SimulatedHeadset.Options()
    options.revisionTwo = true
    options.asynchronous = true
    options.clockOffset = 300
    options.keepsSamples = false
    let rig = try Rig(options)
    try rig.start()
    XCTAssertEqual(
      try rig.ask(rig.playback) { .configure(stereo16(48000), periodFrames: 480, tag: $0) }?.status,
      .done)
    XCTAssertEqual(
      try rig.ask(rig.capture) { .configure(mono16(48000), periodFrames: 480, tag: $0) }?.status,
      .done)
    let chunk = pattern(4 * 480, seed: 1)
    _ = rig.playback.write(chunk, from: 0)
    XCTAssertEqual(try rig.ask(rig.playback) { .start(tag: $0) }?.status, .done)
    XCTAssertEqual(try rig.ask(rig.capture) { .start(tag: $0) }?.status, .done)
    var read: UInt64 = 0
    rig.eachTurn = {
      _ = rig.playback.write(chunk, from: 0)
      if let position = rig.capture.buffer.position(), position.frames >= read + 480 {
        _ = rig.capture.buffer.read(first: read, frames: 480)
        read += 480
      }
    }
    // 8000 turns are a second of bus time.
    let stretch = 8000
    var times: [Double] = []
    for _ in 0..<40 {
      times.append(try seconds { try rig.run(turns: stretch) { false } })
    }
    let early = times[1..<9].min()!
    let late = times[32..<40].min()!
    print(
      "usb-audio: \(stretch) turns (1 s of both streams) early \(early * 1000) ms, "
        + "after \(times.count) s \(late * 1000) ms")
    XCTAssertLessThan(late, early * 2 + 0.01)
    let playback = try XCTUnwrap(rig.playback.buffer.position())
    // Every frame the device took is one the driver counted as played.
    XCTAssertEqual(UInt64(rig.headset.playedFrames), playback.frames)
    XCTAssertEqual(playback.silentFrames, 0)
    XCTAssertGreaterThan(playback.frames, 48000 * 38)
    XCTAssertGreaterThan(rig.driver.endpointState(1)!.counters.frames, 48000 * 38)
    XCTAssertEqual(rig.driver.endpointState(0)?.counters.packetErrors, 0)
    rig.assertClean()
  }
}
