import CameraDevice
import Synchronization
import TarwinIPC
import XCTest

/// The family's stream records and its frame buffer.
final class FamilyTests: XCTestCase {
  func testRequestsAndEventsSurviveTheirRecords() {
    let format = CameraStreamFormat(pixel: .nv12, width: 3840, height: 2160, interval: 166_666)
    let requests: [CameraRequest] = [
      .configure(format, tag: 7), .start(tag: 8), .stop(tag: 9), .close(tag: 10),
      .setControl(.brightness, .min, tag: 11), .setControl(.privacyShutter, .max, tag: .max),
      .setControl(.pan, -72_000, tag: 12), .setControl(.tilt, 18_000, tag: 13),
      .captureStill(tag: 14), .captureStill(tag: .max),
    ]
    for request in requests { XCTAssertEqual(CameraRequest(record: request.record()), request) }
    let events: [CameraEvent] = [
      .reply(tag: 3, .done, value: -1), .reply(tag: .max, .failed, value: .max),
      .stopped(.deviceRemoved), .stopped(.deviceFailed), .control(.zoom, -300), .button(false),
      .button(true), .still(tag: 5, .done, frame: 41), .still(tag: 6, .failed, frame: 0),
      .still(tag: .max, .done, frame: 0xffff_ffff_ffff_ffff),
    ]
    for event in events { XCTAssertEqual(CameraEvent(record: event.record()), event) }
    // Neither side takes the other's records for its own.
    for request in requests { XCTAssertNil(CameraEvent(record: request.record())) }
    for event in events { XCTAssertNil(CameraRequest(record: event.record())) }
  }

  /// A record with anything in it that the request does not define is no
  /// request: what a later version adds is never half understood.
  func testRecordsWithStrayContentAreRefused() {
    let requests: [CameraRequest] = [
      .configure(CameraStreamFormat(pixel: .yuy2, width: 2, height: 2, interval: 1), tag: 1),
      .start(tag: 2), .setControl(.gain, 5, tag: 3),
    ]
    for request in requests {
      for word in 5..<16 {
        var record = request.record()
        record.words[word] = 1
        XCTAssertNil(CameraRequest(record: record))
      }
      var record = request.record()
      record.words[0] |= 1 << 20
      XCTAssertNil(CameraRequest(record: record))
    }
    var control = CameraRequest.setControl(.gain, 1, tag: 1).record()
    control.words[2] = 200
    XCTAssertNil(CameraRequest(record: control))
    var configure = requests[0].record()
    configure.words[2] = 99
    XCTAssertNil(CameraRequest(record: configure))
    var reply = CameraEvent.reply(tag: 1, .done, value: 0).record()
    reply.words[0] |= 200 << 8
    XCTAssertNil(CameraEvent(record: reply))
  }

  func testPixelFormatsMeasureTheirWholeFrames() {
    XCTAssertEqual(CameraPixelFormat.yuy2.frameBytes(width: 640, height: 480), 640 * 480 * 2)
    XCTAssertEqual(CameraPixelFormat.uyvy.frameBytes(width: 640, height: 481), 640 * 481 * 2)
    XCTAssertEqual(CameraPixelFormat.nv12.frameBytes(width: 640, height: 480), 640 * 480 * 3 / 2)
    XCTAssertEqual(CameraPixelFormat.i420.frameBytes(width: 800, height: 600), 800 * 600 * 3 / 2)
    XCTAssertEqual(CameraPixelFormat.yv12.frameBytes(width: 640, height: 480), 640 * 480 * 3 / 2)
    XCTAssertEqual(CameraPixelFormat.monochrome8.frameBytes(width: 639, height: 479), 639 * 479)
    XCTAssertNil(CameraPixelFormat.mjpeg.frameBytes(width: 640, height: 480))
    XCTAssertNil(CameraPixelFormat.h264.frameBytes(width: 640, height: 480))
  }

  func testIntervalsHoldWhatTheyList() {
    let discrete = CameraFrameIntervals.discrete([333_333, 666_666])
    XCTAssertTrue(discrete.contains(666_666))
    XCTAssertFalse(discrete.contains(500_000))
    let stepped = CameraFrameIntervals.stepped(minimum: 100, maximum: 1000, step: 50)
    XCTAssertTrue(stepped.contains(100))
    XCTAssertTrue(stepped.contains(650))
    XCTAssertTrue(stepped.contains(1000))
    XCTAssertFalse(stepped.contains(675))
    XCTAssertFalse(stepped.contains(50))
    XCTAssertFalse(stepped.contains(1050))
  }

  func testFramesAreDeliveredWholeAndTheOldestGiveWay() throws {
    let header = Words(bytes: 4 * CameraBufferLayout.headerWords(slots: 4))
    let frames = UnsafeMutableRawBufferPointer.allocate(byteCount: 4 * 100, alignment: 16)
    defer { frames.deallocate() }
    // A client cannot attach before the driver has made the header.
    XCTAssertNil(CameraBufferClient(header: header.view, frames: UnsafeRawBufferPointer(frames)))
    var driver = try XCTUnwrap(CameraBufferDriver(header: header.view, frames: frames))
    let client = try XCTUnwrap(
      CameraBufferClient(header: header.view, frames: UnsafeRawBufferPointer(frames)))
    XCTAssertEqual(client.state, .closed)
    XCTAssertEqual(driver.slots(of: 100), 4)
    XCTAssertEqual(driver.slots(of: 300), 1)
    driver.configure(frameBytes: 100)
    XCTAssertEqual(client.geometry?.slots, 4)
    XCTAssertNil(client.frame(1))

    func deliver(_ number: Int, bytes: Int) {
      driver.begin()
      let content = [UInt8](repeating: UInt8(number), count: bytes)
      XCTAssertTrue(driver.append(content[..<(bytes / 2)]))
      XCTAssertTrue(driver.append(content[(bytes / 2)...]))
      driver.finish(timestamp: UInt64(number) * 1000)
    }
    deliver(1, bytes: 100)
    deliver(2, bytes: 40)
    XCTAssertEqual(client.delivered, 2)
    XCTAssertEqual(
      client.frame(2),
      CameraFrame(number: 2, timestamp: 2000, bytes: [UInt8](repeating: 2, count: 40)))
    XCTAssertEqual(client.frame(1)?.bytes.count, 100)
    XCTAssertNil(client.frame(0))
    XCTAssertNil(client.frame(3))

    // A frame being written is not there, nor is the one whose slot it took.
    deliver(3, bytes: 10)
    deliver(4, bytes: 10)
    driver.begin()
    XCTAssertTrue(driver.append([9, 9, 9][...]))
    XCTAssertEqual(driver.prefix(2), [9, 9])
    XCTAssertNil(client.frame(1))
    XCTAssertNil(client.frame(5))
    XCTAssertNotNil(client.frame(2))
    // More than a slot holds is refused; a dropped frame is never seen.
    XCTAssertFalse(driver.append([UInt8](repeating: 1, count: 98)[...]))
    driver.drop()
    XCTAssertEqual(client.delivered, 4)
    XCTAssertNil(client.frame(5))
    deliver(5, bytes: 7)
    XCTAssertEqual(client.frame(5)?.bytes, [UInt8](repeating: 5, count: 7))
    XCTAssertEqual(client.frame(4)?.timestamp, 4000)

    // Configured again, the buffer is empty and counts from one.
    driver.configure(frameBytes: 200)
    XCTAssertEqual(client.geometry?.slots, 2)
    XCTAssertEqual(client.delivered, 0)
    XCTAssertNil(client.frame(1))
    XCTAssertNil(client.frame(5))
    deliver(1, bytes: 200)
    XCTAssertEqual(client.frame(1)?.bytes.count, 200)
    driver.setState(.running)
    XCTAssertEqual(client.state, .running)
  }

  /// A header that says more than the memory holds is not followed.
  func testAClientDoesNotFollowAHeaderThatLies() throws {
    let header = Words(bytes: 4 * CameraBufferLayout.headerWords(slots: 4))
    let frames = UnsafeMutableRawBufferPointer.allocate(byteCount: 400, alignment: 16)
    defer { frames.deallocate() }
    var driver = try XCTUnwrap(CameraBufferDriver(header: header.view, frames: frames))
    driver.configure(frameBytes: 100)
    driver.begin()
    XCTAssertTrue(driver.append([1, 2, 3][...]))
    driver.finish(timestamp: 1)
    let client = try XCTUnwrap(
      CameraBufferClient(header: header.view, frames: UnsafeRawBufferPointer(frames)))
    XCTAssertNotNil(client.frame(1))
    // A slot that claims more bytes than a slot has.
    header.cells[CameraBufferLayout.fixedWords + 1].store(5000, ordering: .relaxed)
    XCTAssertNil(client.frame(1))
    header.cells[CameraBufferLayout.fixedWords + 1].store(3, ordering: .relaxed)
    // More slots, or bigger ones, than the memory holds.
    header.cells[2].store(60, ordering: .relaxed)
    XCTAssertNil(client.geometry)
    XCTAssertNil(client.frame(1))
    header.cells[2].store(4, ordering: .relaxed)
    header.cells[3].store(1 << 30, ordering: .relaxed)
    XCTAssertNil(client.geometry)
    XCTAssertNil(client.frame(1))
    header.cells[3].store(100, ordering: .relaxed)
    XCTAssertEqual(client.frame(1)?.bytes, [1, 2, 3])
  }
}
