import CameraDevice
import UsbVideo
import UsbVideoSimulation
import XCTest

/// The cost of a frame does not grow with how long the stream has run.
final class ScaleTests: XCTestCase {
  private func seconds(_ body: () throws -> Void) rethrows -> Double {
    let clock = ContinuousClock()
    let start = clock.now
    try body()
    let elapsed = clock.now - start
    return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
  }

  /// The stream runs for most of a minute of bus time; a stretch late in
  /// the run costs what a stretch early in it did, and every frame the
  /// camera sent is one the client took.
  func testAFrameCostsTheSameAfterLongStreaming() throws {
    let rig = try Rig()
    rig.client.keepsFrames = false
    try rig.start()
    try rig.stream(large)
    // 8000 turns are a second of bus time.
    let stretch = 8000
    var times: [Double] = []
    for _ in 0..<40 {
      times.append(try seconds { try rig.run(turns: stretch) { false } })
    }
    let early = times[1..<9].min()!
    let late = times[32..<40].min()!
    print(
      "usb-video: \(stretch) turns (1 s of 320x240 YUY2 at 30 frames a second) early "
        + "\(early * 1000) ms, after \(times.count) s \(late * 1000) ms")
    XCTAssertLessThan(late, early * 2 + 0.01)
    let state = try XCTUnwrap(rig.driver.cameraState(0))
    XCTAssertGreaterThanOrEqual(state.counters.frames + 1, UInt64(rig.camera.framesSent))
    XCTAssertGreaterThan(state.counters.frames, 30 * 38)
    XCTAssertEqual(state.counters.framesDropped, 0)
    XCTAssertEqual(rig.client.missed, 0)
    XCTAssertEqual(rig.client.next, state.counters.frames + 1)
    rig.assertClean()
  }

  /// Bulk, where frames come as fast as they are read: a frame late in
  /// a long run costs what an early one did.
  func testBulkFramesCostTheSameAfterLongStreaming() throws {
    var options = SimulatedCamera.Options()
    options.bulk = true
    let rig = try Rig(options)
    rig.client.keepsFrames = false
    try rig.start()
    try rig.stream(large)
    var times: [Double] = []
    var frames: [UInt64] = []
    for _ in 0..<20 {
      let before = rig.client.buffer.delivered
      times.append(try seconds { try rig.run(turns: 250) { false } })
      frames.append(rig.client.buffer.delivered - before)
    }
    let early = zip(times[1..<6], frames[1..<6]).map { $0 / Double(max($1, 1)) }.min()!
    let late = zip(times[15..<20], frames[15..<20]).map { $0 / Double(max($1, 1)) }.min()!
    print(
      "usb-video bulk: a 320x240 YUY2 frame early \(early * 1e6) us, after "
        + "\(rig.client.buffer.delivered) frames \(late * 1e6) us")
    XCTAssertLessThan(late, early * 2 + 0.0001)
    XCTAssertEqual(rig.driver.cameraState(0)?.counters.framesDropped, 0)
    XCTAssertEqual(rig.client.missed, 0)
    rig.assertClean()
  }
}
