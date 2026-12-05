import CameraDevice
import TarwinDeviceKit
import UsbVideo
import UsbVideoSimulation
import XCTest

final class DriverTests: XCTestCase {
  private func control(_ description: CameraDescription, _ which: CameraControl)
    -> CameraControlDescription?
  {
    description.controls.first { $0.control == which }
  }

  func testBringUpDescribesTheCameraAsItsDescriptorsAndControlsDo() throws {
    let rig = try Rig()
    let description = try XCTUnwrap(try rig.start().first)
    XCTAssertEqual(rig.driver.state, .running)
    XCTAssertEqual(rig.events, [.ready([description])])
    XCTAssertEqual(
      description.modes,
      [
        CameraModeDescription(
          pixel: .yuy2, width: 160, height: 120, intervals: .discrete(SimulatedCamera.intervals)),
        CameraModeDescription(
          pixel: .yuy2, width: 320, height: 240, intervals: .discrete(SimulatedCamera.intervals)),
        CameraModeDescription(
          pixel: .mjpeg, width: 640, height: 480, intervals: .discrete(SimulatedCamera.intervals)),
      ])
    XCTAssertEqual(
      control(description, .brightness),
      CameraControlDescription(
        control: .brightness, minimum: -64, maximum: 64, step: 1, initial: 0, settable: true))
    XCTAssertEqual(
      control(description, .contrast),
      CameraControlDescription(
        control: .contrast, minimum: 0, maximum: 100, step: 5, initial: 50, settable: true))
    XCTAssertEqual(
      control(description, .exposureTime),
      CameraControlDescription(
        control: .exposureTime, minimum: 1, maximum: 10_000, step: 1, initial: 156, settable: true))
    XCTAssertEqual(control(description, .exposureAutomatic)?.settable, true)
    XCTAssertEqual(control(description, .exposureAutomatic)?.initial, 1)
    XCTAssertEqual(control(description, .privacyShutter)?.settable, false)
    XCTAssertEqual(control(description, .whiteBalanceAutomatic)?.maximum, 1)
    XCTAssertEqual(
      control(description, .scanningMode),
      CameraControlDescription(
        control: .scanningMode, minimum: 0, maximum: 1, step: 1, initial: 1, settable: true))
    XCTAssertEqual(
      control(description, .iris),
      CameraControlDescription(
        control: .iris, minimum: 100, maximum: 1100, step: 50, initial: 400, settable: true))
    XCTAssertEqual(
      control(description, .roll),
      CameraControlDescription(
        control: .roll, minimum: -1800, maximum: 1800, step: 10, initial: 0, settable: true))
    XCTAssertEqual(
      control(description, .pan),
      CameraControlDescription(
        control: .pan, minimum: -648_000, maximum: 648_000, step: 3600, initial: 0, settable: true))
    XCTAssertEqual(
      control(description, .tilt),
      CameraControlDescription(
        control: .tilt, minimum: -180_000, maximum: 180_000, step: 1800, initial: 0, settable: true))
    XCTAssertEqual(
      control(description, .digitalMultiplier),
      CameraControlDescription(
        control: .digitalMultiplier, minimum: 100, maximum: 800, step: 5, initial: 100,
        settable: true))
    XCTAssertEqual(control(description, .hueAutomatic)?.initial, 0)
    XCTAssertEqual(control(description, .hueAutomatic)?.settable, true)
    // What the function does not list is not there.
    XCTAssertNil(control(description, .zoom))
    XCTAssertNil(control(description, .gain))
    XCTAssertTrue(description.hasButton)
    let state = try XCTUnwrap(rig.driver.cameraState(0))
    XCTAssertEqual(state.stream, .closed)
    XCTAssertEqual(state.controls[.contrast], 50)
    XCTAssertEqual(state.controls[.exposureAutomatic], 1)
    XCTAssertEqual(state.controls[.pan], 0)
    XCTAssertEqual(state.controls[.tilt], 0)
    rig.assertClean()
  }

  func testACameraWithoutControlsOrStatusStillComesUp() throws {
    var options = SimulatedCamera.Options()
    options.controls = false
    options.status = false
    options.mjpeg = false
    options.version = 0x0100
    let rig = try Rig(options)
    let description = try XCTUnwrap(try rig.start().first)
    XCTAssertEqual(description.controls, [])
    XCTAssertFalse(description.hasButton)
    XCTAssertEqual(description.modes.count, 2)
    XCTAssertEqual(try rig.ask { .setControl(.brightness, 3, tag: $0) }?.status, .unsupported)
    XCTAssertEqual(try rig.ask { .configure(jpeg, tag: $0) }?.status, .unsupported)
    rig.assertClean()
  }

  /// Runs a stream and checks every frame the client took is the frame
  /// the camera sent, in order.
  private func checkFrames(
    _ options: SimulatedCamera.Options, _ format: CameraStreamFormat, _ mode: SimulatedCamera.Mode,
    frames: Int = 6, uncompressed: SimulatedCamera.UncompressedFormat = .yuy2,
    file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let rig = try Rig(options)
    try rig.start()
    try rig.stream(format, file: file, line: line)
    XCTAssertEqual(rig.client.buffer.state, .running, file: file, line: line)
    XCTAssertTrue(try rig.run(turns: 40_000) { rig.client.taken.count >= frames }, file: file, line: line)
    for (index, frame) in rig.client.taken.enumerated() {
      XCTAssertEqual(frame.number, UInt64(index + 1), file: file, line: line)
      XCTAssertTrue(
        frame.bytes == SimulatedCamera.frame(index + 1, mode: mode, uncompressed: uncompressed),
        "frame \(index + 1)",
        file: file, line: line)
    }
    XCTAssertEqual(rig.client.missed, 0, file: file, line: line)
    let state = try XCTUnwrap(rig.driver.cameraState(0))
    XCTAssertEqual(state.counters.framesDropped, 0, file: file, line: line)
    XCTAssertEqual(state.counters.payloadErrors, 0, file: file, line: line)
    XCTAssertEqual(state.format, format, file: file, line: line)
    XCTAssertEqual(rig.camera.mode, mode, file: file, line: line)
    rig.assertClean(file: file, line: line)
  }

  func testUncompressedFramesArriveWholeOverIsochronousTransfers() throws {
    try checkFrames(.init(), small, smallMode)
    try checkFrames(.init(), large, largeMode)
  }

  func testAdditionalUncompressedLayoutsArriveWhole() throws {
    let layouts: [(SimulatedCamera.UncompressedFormat, CameraPixelFormat)] = [
      (.uyvy, .uyvy), (.i420, .i420), (.yv12, .yv12), (.monochrome8, .monochrome8),
    ]
    for (simulated, pixel) in layouts {
      var options = SimulatedCamera.Options()
      options.uncompressed = simulated
      let format = CameraStreamFormat(pixel: pixel, width: 160, height: 120, interval: 333_333)
      try checkFrames(options, format, smallMode, frames: 3, uncompressed: simulated)
    }
  }

  func testMotionJpegFramesOfVaryingLengthArriveWhole() throws {
    try checkFrames(.init(), jpeg, jpegMode)
  }

  func testH264FramesOfVaryingLengthArriveWhole() throws {
    var options = SimulatedCamera.Options()
    options.h264 = true
    let rig = try Rig(options)
    let description = try XCTUnwrap(try rig.start().first)
    XCTAssertEqual(
      description.modes.last,
      CameraModeDescription(
        pixel: .h264, width: 640, height: 480, intervals: .discrete(SimulatedCamera.intervals)))
    try checkFrames(options, compressed, compressedMode)
    options.bulk = true
    try checkFrames(options, compressed, compressedMode)
  }

  func testH264FramesThatGoWrongAreDroppedAndTheNextOnesStillArrive() throws {
    var options = SimulatedCamera.Options()
    options.h264 = true
    let rig = try Rig(options)
    // A compressed frame has no fixed shape, so the faults that cost it
    // are the ones the payload stream itself carries: the camera's error
    // mark and a header that is no header. Bytes that never arrive inside
    // a frame cannot be told apart from a shorter picture.
    rig.camera.faults[2] = .errorBit
    rig.camera.faults[4] = .badHeader
    try rig.start()
    try rig.stream(compressed)
    XCTAssertTrue(try rig.run(turns: 40_000) { rig.client.taken.count >= 3 })
    // Frames 1, 3 and 5 arrived whole, in order; what was wrong is not
    // there.
    for (frame, number) in zip(rig.client.taken, [1, 3, 5]) {
      XCTAssertTrue(
        frame.bytes == SimulatedCamera.frame(number, mode: compressedMode), "frame \(number)")
    }
    let state = try XCTUnwrap(rig.driver.cameraState(0))
    XCTAssertEqual(state.counters.framesDropped, 2)
    rig.assertClean()
  }

  func testEveryRevisionOfTheClassNegotiatesWithItsOwnParameters() throws {
    for version: UInt16 in [0x0100, 0x0110, 0x0150] {
      var options = SimulatedCamera.Options()
      options.version = version
      try checkFrames(options, small, smallMode, frames: 3)
    }
  }

  func testFramesArriveWholeOverBulkTransfers() throws {
    var options = SimulatedCamera.Options()
    options.bulk = true
    try checkFrames(options, small, smallMode)
    try checkFrames(options, jpeg, jpegMode)
    // Payloads that end exactly at the end of a transfer, and ones
    // smaller than a transfer.
    options.bulkPayloadBytes = 16_384
    try checkFrames(options, large, largeMode)
    options.bulkPayloadBytes = 4096
    try checkFrames(options, jpeg, jpegMode)
    options.bulkPayloadBytes = 50_000
    try checkFrames(options, large, largeMode)
  }

  func testFrameGapsMatchTheCaptureInterval() throws {
    let rig = try Rig()
    try rig.start()
    try rig.stream(small)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 8 }
    let times = rig.client.taken.map(\.timestamp)
    for (earlier, later) in zip(times, times.dropFirst()) {
      // A thirtieth of a second apart, to within a transfer or two.
      let gap = Int64(later) - Int64(earlier)
      XCTAssertLessThan(abs(gap - 33_250_000), 3_000_000)
    }
    // On the monotonic clock, not the bus's.
    XCTAssertGreaterThan(times[0], rig.clockOffset)
    XCTAssertLessThanOrEqual(times.last!, rig.now)
    rig.assertClean()
  }

  func testFramesAreStampedWithTheTimeTheyWereCaptured() throws {
    var options = SimulatedCamera.Options()
    // Four milliseconds of sensor pipeline behind every capture: timing
    // the frame as it arrives would put it whole milliseconds late.
    options.pipelineMicroseconds = 4000
    let rig = try Rig(options)
    try rig.start()
    try rig.stream(jpeg)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 8 }
    // The camera stamps its payloads: the stamp is the capture instant
    // they name, on the monotonic clock, however long the frame then
    // took to cross the bus, to within the bus's service intervals.
    for (frame, capture) in zip(rig.client.taken, rig.camera.captureTimes) {
      let expected = rig.clockOffset + capture * 1000
      XCTAssertLessThan(abs(Int64(frame.timestamp) - Int64(expected)), 1_000_000)
    }
    rig.assertClean()
  }

  func testBulkFramesAreStampedWithTheTimeTheyWereCaptured() throws {
    var options = SimulatedCamera.Options()
    options.bulk = true
    let rig = try Rig(options)
    try rig.start()
    try rig.stream(jpeg)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 8 }
    for (frame, capture) in zip(rig.client.taken, rig.camera.captureTimes) {
      let expected = rig.clockOffset + capture * 1000
      XCTAssertLessThan(abs(Int64(frame.timestamp) - Int64(expected)), 1_000_000)
    }
    rig.assertClean()
  }

  func testACameraWhoseClockDriftsKeepsCaptureTimeStamps() throws {
    var options = SimulatedCamera.Options()
    options.clockDriftPPM = 400
    let rig = try Rig(options)
    try rig.start()
    try rig.stream(jpeg)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 8 }
    for (frame, capture) in zip(rig.client.taken, rig.camera.captureTimes) {
      let expected = rig.clockOffset + capture * 1000
      XCTAssertLessThan(abs(Int64(frame.timestamp) - Int64(expected)), 1_000_000)
    }
    rig.assertClean()
  }

  func testACameraThatDoesNotStampIsTimedAsItArrives() throws {
    var options = SimulatedCamera.Options()
    options.timestamps = false
    options.pipelineMicroseconds = 4000
    let rig = try Rig(options)
    try rig.start()
    try rig.stream(jpeg)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 8 }
    // No stamps in the payloads: the frame is timed as its first bytes
    // arrive, the sensor pipeline behind its capture.
    for (frame, capture) in zip(rig.client.taken, rig.camera.captureTimes) {
      XCTAssertGreaterThanOrEqual(
        frame.timestamp, rig.clockOffset + capture * 1000 + 3_000_000)
    }
    let times = rig.client.taken.map(\.timestamp)
    for (earlier, later) in zip(times, times.dropFirst()) {
      let gap = Int64(later) - Int64(earlier)
      XCTAssertLessThan(abs(gap - 33_250_000), 3_000_000)
    }
    rig.assertClean()
  }

  func testTheIntervalInEffectIsTheOneTheCameraAgreedTo() throws {
    let rig = try Rig()
    try rig.start()
    var slow = small
    slow.interval = 666_666
    let reply = try rig.ask { .configure(slow, tag: $0) }
    XCTAssertEqual(reply?.status, .done)
    XCTAssertEqual(reply?.value, 666_666)
    XCTAssertEqual(try rig.ask { .start(tag: $0) }?.status, .done)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 4 }
    let times = rig.client.taken.map(\.timestamp)
    XCTAssertGreaterThan(times[3] - times[1], 120_000_000)
    rig.assertClean()
  }

  func testRequestsTheCameraCannotMeetAreRefused() throws {
    let rig = try Rig()
    try rig.start()
    // Nothing configured.
    XCTAssertEqual(try rig.ask { .start(tag: $0) }?.status, .invalid)
    XCTAssertEqual(try rig.ask { .stop(tag: $0) }?.status, .invalid)
    var odd = small
    odd.width = 162
    XCTAssertEqual(try rig.ask { .configure(odd, tag: $0) }?.status, .unsupported)
    odd = small
    odd.interval = 400_000
    XCTAssertEqual(try rig.ask { .configure(odd, tag: $0) }?.status, .unsupported)
    odd = small
    odd.pixel = .nv12
    XCTAssertEqual(try rig.ask { .configure(odd, tag: $0) }?.status, .unsupported)
    XCTAssertEqual(rig.driver.cameraState(0)?.stream, .closed)
    try rig.stream(small)
    // Not while it runs.
    XCTAssertEqual(try rig.ask { .configure(large, tag: $0) }?.status, .invalid)
    XCTAssertEqual(try rig.ask { .start(tag: $0) }?.status, .invalid)
    XCTAssertEqual(rig.driver.cameraState(0)?.stream, .running)
    // A record that is no request is counted and passed over.
    var record = CameraRequest.stop(tag: 9).record()
    record.words[9] = 1
    _ = rig.client.toDriver.push(record)
    XCTAssertEqual(try rig.ask { .stop(tag: $0) }?.status, .done)
    XCTAssertEqual(rig.driver.cameraState(0)?.counters.recordsRefused, 1)
    rig.assertClean()
  }

  func testABufferTooSmallForTwoFramesIsRefused() throws {
    let rig = try Rig(frameBytes: 160 * 120 * 2 * 3)
    try rig.start()
    XCTAssertEqual(try rig.ask { .configure(large, tag: $0) }?.status, .invalid)
    XCTAssertEqual(rig.driver.cameraState(0)?.stream, .closed)
    XCTAssertEqual(try rig.ask { .configure(small, tag: $0) }?.status, .done)
    rig.assertClean()
  }

  func testStoppingAndStartingAgainBeginsANewRunOfFrames() throws {
    for bulk in [false, true] {
      var options = SimulatedCamera.Options()
      options.bulk = bulk
      let rig = try Rig(options)
      try rig.start()
      try rig.stream(small)
      try rig.run(turns: 40_000) { rig.client.taken.count >= 3 }
      XCTAssertEqual(try rig.ask { .stop(tag: $0) }?.status, .done)
      XCTAssertEqual(rig.client.buffer.state, .stopped)
      XCTAssertEqual(rig.driver.cameraState(0)?.stream, .stopped)
      let before = rig.client.taken.count
      try rig.run(turns: 600) { false }
      XCTAssertEqual(rig.client.taken.count, before, "frames after a stop")
      // Another format, without closing.
      rig.client.taken = []
      try rig.stream(jpeg)
      try rig.run(turns: 40_000) { rig.client.taken.count >= 3 }
      XCTAssertEqual(rig.client.taken.first?.number, 1)
      for (index, frame) in rig.client.taken.enumerated() {
        XCTAssertTrue(frame.bytes == SimulatedCamera.frame(index + 1, mode: jpegMode))
      }
      XCTAssertEqual(try rig.ask { .close(tag: $0) }?.status, .done)
      XCTAssertEqual(rig.client.buffer.state, .closed)
      XCTAssertNil(rig.driver.cameraState(0)?.format)
      XCTAssertEqual(try rig.ask { .start(tag: $0) }?.status, .invalid)
      rig.assertClean()
    }
  }

  func testFramesThatGoWrongAreDroppedAndTheNextOnesStillArrive() throws {
    for bulk in [false, true] {
      var options = SimulatedCamera.Options()
      options.bulk = bulk
      let rig = try Rig(options)
      rig.camera.faults = [
        2: .missingPayload(3), 4: .errorBit, 6: .short, 8: .badHeader,
      ]
      try rig.start()
      try rig.stream(large)
      try rig.run(turns: 80_000) { rig.camera.framesSent >= 11 }
      try rig.run(turns: 200) { false }
      let sent = rig.camera.framesSent
      // The frames the client has are, in order, the ones that came whole.
      let good = (1...sent).filter { rig.camera.faults[$0] == nil }
      XCTAssertGreaterThanOrEqual(rig.client.taken.count, good.count - 1)
      for (frame, number) in zip(rig.client.taken, good) {
        XCTAssertTrue(
          frame.bytes == SimulatedCamera.frame(number, mode: largeMode), "frame \(number), bulk \(bulk)")
      }
      let counters = try XCTUnwrap(rig.driver.cameraState(0)).counters
      XCTAssertEqual(counters.framesDropped, 4, "bulk \(bulk)")
      XCTAssertGreaterThanOrEqual(counters.payloadErrors, 2)
      XCTAssertEqual(counters.frames, UInt64(rig.client.taken.count))
      rig.assertClean()
    }
  }

  func testAFrameThatNeverSaysItEndsIsStillDelivered() throws {
    let rig = try Rig()
    rig.camera.faults = [1: .noEndOfFrame, 2: .noEndOfFrame, 3: .noEndOfFrame]
    try rig.start()
    // Uncompressed: whole when it has its bytes.
    try rig.stream(small)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 5 }
    for (index, frame) in rig.client.taken.enumerated() {
      XCTAssertTrue(frame.bytes == SimulatedCamera.frame(index + 1, mode: smallMode))
    }
    XCTAssertEqual(try rig.ask { .stop(tag: $0) }?.status, .done)
    // Compressed: whole when the next frame begins.
    rig.client.taken = []
    try rig.stream(jpeg)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 5 }
    for (index, frame) in rig.client.taken.enumerated() {
      XCTAssertTrue(frame.bytes == SimulatedCamera.frame(index + 1, mode: jpegMode))
    }
    XCTAssertEqual(rig.driver.cameraState(0)?.counters.framesDropped, 0)
    rig.assertClean()
  }

  func testAClientThatFallsBehindLosesTheOldestFramesOnly() throws {
    let rig = try Rig(frameBytes: 160 * 120 * 2 * 3)
    try rig.start()
    rig.takes = false
    try rig.stream(small)
    try rig.run(turns: 40_000) { rig.client.buffer.delivered >= 10 }
    let delivered = rig.client.buffer.delivered
    XCTAssertEqual(rig.frameSignals, Int(delivered))
    // The buffer holds three: the newest two are whole, whatever the
    // driver is writing now.
    XCTAssertNil(rig.client.buffer.frame(delivered - 3))
    XCTAssertNil(rig.client.buffer.frame(delivered + 1))
    for number in [delivered - 1, delivered] {
      let frame = try XCTUnwrap(rig.client.buffer.frame(number))
      XCTAssertTrue(frame.bytes == SimulatedCamera.frame(Int(number), mode: smallMode))
    }
    XCTAssertEqual(rig.driver.cameraState(0)?.counters.framesDropped, 0)
    rig.assertClean()
  }

  func testControlsAreSetWithinTheirRangeAndStep() throws {
    let rig = try Rig()
    try rig.start()
    var reply = try rig.ask { .setControl(.brightness, -20, tag: $0) }
    XCTAssertEqual(reply?.status, .done)
    XCTAssertEqual(reply?.value, -20)
    XCTAssertEqual(rig.camera.values[0x0202], -20)
    // Beyond the range: its nearest end. Between steps: the step below.
    reply = try rig.ask { .setControl(.brightness, 1000, tag: $0) }
    XCTAssertEqual(reply?.value, 64)
    XCTAssertEqual(rig.camera.values[0x0202], 64)
    reply = try rig.ask { .setControl(.contrast, 43, tag: $0) }
    XCTAssertEqual(reply?.value, 40)
    XCTAssertEqual(rig.camera.values[0x0203], 40)
    XCTAssertEqual(rig.driver.cameraState(0)?.controls[.contrast], 40)
    // A signed control carries its sign both ways.
    reply = try rig.ask { .setControl(.roll, -2000, tag: $0) }
    XCTAssertEqual(reply?.value, -1800)
    XCTAssertEqual(rig.camera.values[0x010f], -1800)
    reply = try rig.ask { .setControl(.roll, -37, tag: $0) }
    XCTAssertEqual(reply?.value, -40)
    XCTAssertEqual(rig.camera.values[0x010f], -40)
    XCTAssertEqual(rig.driver.cameraState(0)?.controls[.roll], -40)
    // Pan and tilt are independent to the client but one paired control on
    // the bus: setting either preserves the other.
    reply = try rig.ask { .setControl(.pan, 722_000, tag: $0) }
    XCTAssertEqual(reply?.value, 648_000)
    XCTAssertEqual(rig.camera.panTiltPosition.pan, 648_000)
    XCTAssertEqual(rig.camera.panTiltPosition.tilt, 0)
    reply = try rig.ask { .setControl(.tilt, 3_700, tag: $0) }
    XCTAssertEqual(reply?.value, 3_600)
    XCTAssertEqual(rig.camera.panTiltPosition.pan, 648_000)
    XCTAssertEqual(rig.camera.panTiltPosition.tilt, 3_600)
    XCTAssertEqual(rig.driver.cameraState(0)?.controls[.pan], 648_000)
    XCTAssertEqual(rig.driver.cameraState(0)?.controls[.tilt], 3_600)
    // The scanning mode, iris and digital multiplier are the camera's own.
    reply = try rig.ask { .setControl(.scanningMode, 0, tag: $0) }
    XCTAssertEqual(reply?.status, .done)
    XCTAssertEqual(rig.camera.values[0x0101], 0)
    reply = try rig.ask { .setControl(.iris, 1000, tag: $0) }
    XCTAssertEqual(reply?.status, .done)
    XCTAssertEqual(rig.camera.values[0x0109], 1000)
    reply = try rig.ask { .setControl(.digitalMultiplier, 400, tag: $0) }
    XCTAssertEqual(reply?.value, 400)
    XCTAssertEqual(rig.camera.values[0x020e], 400)
    // An automatic mode is a flag: what is asked of it comes out 0 or 1.
    reply = try rig.ask { .setControl(.hueAutomatic, 1, tag: $0) }
    XCTAssertEqual(reply?.status, .done)
    XCTAssertEqual(rig.camera.values[0x0210], 1)
    // What the camera only reports, or does not have.
    XCTAssertEqual(try rig.ask { .setControl(.privacyShutter, 1, tag: $0) }?.status, .unsupported)
    XCTAssertEqual(try rig.ask { .setControl(.zoom, 1, tag: $0) }?.status, .unsupported)
    rig.assertClean()
  }

  func testAControlTheCameraHoldsItselfIsRefusedUntilItLetsGo() throws {
    let rig = try Rig()
    try rig.start()
    // Exposure is automatic: the time is the camera's.
    var reply = try rig.ask { .setControl(.exposureTime, 300, tag: $0) }
    XCTAssertEqual(reply?.status, .invalid)
    XCTAssertEqual(reply?.value, 156)
    XCTAssertEqual(try rig.ask { .setControl(.exposureAutomatic, 0, tag: $0) }?.status, .done)
    XCTAssertEqual(rig.camera.values[0x0102], 1)
    reply = try rig.ask { .setControl(.exposureTime, 300, tag: $0) }
    XCTAssertEqual(reply?.status, .done)
    XCTAssertEqual(rig.camera.values[0x0104], 300)
    XCTAssertEqual(try rig.ask { .setControl(.exposureAutomatic, 7, tag: $0) }?.value, 1)
    XCTAssertEqual(rig.camera.values[0x0102], 8)
    XCTAssertEqual(try rig.ask { .setControl(.whiteBalanceTemperature, 5000, tag: $0) }?.status, .invalid)
    XCTAssertEqual(try rig.ask { .setControl(.whiteBalanceAutomatic, 0, tag: $0) }?.status, .done)
    XCTAssertEqual(try rig.ask { .setControl(.whiteBalanceTemperature, 5003, tag: $0) }?.value, 5000)
    rig.assertClean()
  }

  func testTheCameraReportsItsShutterItsOwnChangesAndItsButton() throws {
    let rig = try Rig()
    try rig.start()
    try rig.stream(small)
    rig.camera.setPrivacy(true)
    try rig.run { rig.client.events.contains(.control(.privacyShutter, 1)) }
    XCTAssertEqual(rig.client.events, [.control(.privacyShutter, 1)])
    XCTAssertEqual(rig.driver.cameraState(0)?.controls[.privacyShutter], 1)
    rig.camera.drift(brightness: -7)
    rig.camera.driftPanTilt(pan: 72_000, tilt: -18_000)
    rig.camera.button(true)
    rig.camera.button(false)
    rig.camera.setPrivacy(false)
    try rig.run { rig.client.events.count >= 7 }
    XCTAssertEqual(
      Set(rig.client.events.map { "\($0)" }),
      Set(
        [
          CameraEvent.control(.privacyShutter, 1), .control(.brightness, -7),
          .control(.pan, 72_000), .control(.tilt, -18_000), .button(true),
          .button(false), .control(.privacyShutter, 0),
        ].map { "\($0)" }))
    // Frames went on all the while.
    try rig.run(turns: 40_000) { rig.client.taken.count >= 3 }
    XCTAssertEqual(rig.driver.cameraState(0)?.counters.framesDropped, 0)
    rig.assertClean()
  }

  func testSuspendStillsTheStreamAndResumeCarriesItOn() throws {
    for bulk in [false, true] {
      var options = SimulatedCamera.Options()
      options.bulk = bulk
      let rig = try Rig(options)
      try rig.start()
      try rig.stream(small)
      try rig.run(turns: 40_000) { rig.client.taken.count >= 2 }
      rig.collect(rig.driver.suspend())
      XCTAssertEqual(rig.driver.state, .suspended)
      try rig.run(turns: 100) { false }
      let before = rig.client.taken.count
      // Requests wait while suspended.
      let tag = rig.client.tag()
      rig.client.send(.setControl(.brightness, 5, tag: tag))
      try rig.run(turns: 400) { false }
      XCTAssertEqual(rig.client.taken.count, before)
      XCTAssertNil(rig.client.replies[tag])
      rig.collect(rig.driver.resume())
      try rig.run { rig.client.replies[tag] != nil }
      XCTAssertEqual(rig.client.replies[tag]?.status, .done)
      try rig.run(turns: 40_000) { rig.client.taken.count >= before + 3 }
      XCTAssertGreaterThanOrEqual(rig.client.taken.count, before + 3)
      // Every frame delivered is a frame the camera sent, whole.
      var number = 0
      for frame in rig.client.taken {
        var matched = false
        while number < rig.camera.framesSent + 2, !matched {
          number += 1
          matched = frame.bytes == SimulatedCamera.frame(number, mode: smallMode)
        }
        XCTAssertTrue(matched, "bulk \(bulk)")
      }
      rig.assertClean()
    }
  }

  func testUnpluggingStopsTheStreamAndTellsTheClient() throws {
    let rig = try Rig()
    try rig.start()
    try rig.stream(small)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 1 }
    let tag = rig.client.tag()
    rig.client.send(.setControl(.brightness, 5, tag: tag))
    rig.model.detach(port: 1)
    try rig.run { rig.driver.state == .removed }
    XCTAssertEqual(rig.driver.state, .removed)
    XCTAssertEqual(rig.events.last, .removed)
    XCTAssertTrue(rig.client.events.contains(.stopped(.deviceRemoved)))
    XCTAssertEqual(rig.client.buffer.state, .closed)
    // Whatever was asked is answered, one way or the other.
    try rig.run(turns: 50) { false }
    if let reply = rig.client.replies[tag] { XCTAssertNotEqual(reply.status, .unsupported) }
    XCTAssertEqual(rig.driver.cameraState(0)?.stream, .closed)
  }

  func testACameraThatFallsSilentLeavesTheStreamRunningAndGoesOnWhenItSpeaks() throws {
    let rig = try Rig()
    try rig.start()
    try rig.stream(small)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 2 }
    rig.camera.silent = true
    try rig.run(turns: 3000) { false }
    let before = rig.client.taken.count
    XCTAssertEqual(rig.driver.cameraState(0)?.stream, .running)
    rig.camera.silent = false
    try rig.run(turns: 40_000) { rig.client.taken.count >= before + 2 }
    XCTAssertGreaterThanOrEqual(rig.client.taken.count, before + 2)
    rig.assertClean()
  }

  // MARK: Still capture

  /// Asks for one still and runs until it is answered.
  private func capture(
    _ rig: Rig, file: StaticString = #filePath, line: UInt = #line
  ) throws -> (status: CameraStatus, frame: UInt64)? {
    let tag = rig.client.tag()
    XCTAssertTrue(rig.client.send(.captureStill(tag: tag)), file: file, line: line)
    try rig.run(turns: 40_000) { rig.client.stills[tag] != nil }
    return rig.client.stills[tag]
  }

  func testATriggeredStillArrivesWholeAsAFrameOfTheStream() throws {
    for bulk in [false, true] {
      var options = SimulatedCamera.Options()
      options.bulk = bulk
      let rig = try Rig(options)
      let description = try XCTUnwrap(try rig.start().first)
      XCTAssertTrue(description.hasStillCapture, "bulk \(bulk)")
      try rig.stream(small)
      try rig.run(turns: 40_000) { rig.client.taken.count >= 2 }
      let answer = try XCTUnwrap(try capture(rig), "bulk \(bulk)")
      XCTAssertEqual(answer.status, .done, "bulk \(bulk)")
      XCTAssertEqual(rig.camera.stillsSent, 1, "bulk \(bulk)")
      XCTAssertFalse(rig.camera.triggered, "bulk \(bulk)")
      // The still is a frame of the stream, as whole as every other.
      XCTAssertGreaterThan(answer.frame, 0, "bulk \(bulk)")
      let still = try XCTUnwrap(rig.client.buffer.frame(answer.frame), "bulk \(bulk)")
      XCTAssertTrue(
        still.bytes == SimulatedCamera.frame(Int(answer.frame), mode: smallMode), "bulk \(bulk)")
      // The stream carries on past it.
      try rig.run(turns: 40_000) { rig.client.taken.count >= Int(answer.frame) + 2 }
      let state = try XCTUnwrap(rig.driver.cameraState(0))
      XCTAssertEqual(state.counters.framesDropped, 0, "bulk \(bulk)")
      XCTAssertEqual(state.counters.payloadErrors, 0, "bulk \(bulk)")
      rig.assertClean()
    }
  }

  func testAStillCaptureNeedsARunningStreamAndACameraThatCaptures() throws {
    var options = SimulatedCamera.Options()
    options.stillCapture = false
    let rig = try Rig(options)
    let description = try XCTUnwrap(try rig.start().first)
    XCTAssertFalse(description.hasStillCapture)
    try rig.stream(small)
    XCTAssertEqual(try capture(rig)?.status, .unsupported)
    rig.assertClean()

    let running = try Rig()
    try running.start()
    // Neither closed nor configured-but-standing-still is running.
    XCTAssertEqual(try capture(running)?.status, .invalid)
    XCTAssertEqual(
      try running.ask { .configure(small, tag: $0) }?.status, .done)
    XCTAssertEqual(try capture(running)?.status, .invalid)
    // The camera was never asked for a still it cannot give.
    XCTAssertNil(running.client.events.first)
    running.assertClean()
  }

  func testAStillLostOnTheBusFailsItsCaptureAndTheStreamCarriesOn() throws {
    let rig = try Rig()
    try rig.start()
    try rig.stream(small)
    // Every frame of the run goes wrong on the camera's own say-so:
    // whatever frame the still becomes, it does not arrive whole.
    for number in 1...40 { rig.camera.faults[number] = .errorBit }
    let answer = try XCTUnwrap(try capture(rig))
    XCTAssertEqual(answer.status, .failed)
    XCTAssertEqual(answer.frame, 0)
    XCTAssertEqual(rig.camera.stillsSent, 1)
    // The capture was answered once and the driver is none the worse.
    XCTAssertEqual(rig.driver.state, .running)
    rig.camera.faults = [:]
    try rig.run(turns: 40_000) { rig.client.taken.count >= 2 }
    rig.assertClean()
  }

  func testUnpluggingAnswersTheCaptureItHeld() throws {
    let rig = try Rig()
    try rig.start()
    try rig.stream(small)
    try rig.run(turns: 40_000) { rig.client.taken.count >= 1 }
    let tag = rig.client.tag()
    XCTAssertTrue(rig.client.send(.captureStill(tag: tag)))
    rig.model.detach(port: 1)
    try rig.run { rig.client.stills[tag] != nil }
    let answer = try XCTUnwrap(rig.client.stills[tag])
    XCTAssertEqual(answer.status, .failed)
    XCTAssertEqual(answer.frame, 0)
    XCTAssertEqual(rig.driver.state, .removed)
  }
}
