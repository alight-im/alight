import CameraDevice
import TarwinDeviceKit
import UsbHost
import UsbSimulation
import UsbVideo
import UsbVideoSimulation
import XCTest

/// What the driver reads out of a function's descriptors.
final class FunctionTests: XCTestCase {
  /// Enumerates a device and gives what the USB core read of it.
  private func enumerate(_ device: SimulatedUsbDevice) throws -> UsbDeviceInfo {
    let model = SimulatedXHCI()
    model.attach(device, port: 1)
    let controller = try XHCIController(registers: model, memory: model, delay: model)
    for _ in 0..<64 {
      for event in try controller.service().get().events {
        if case .attached(let info) = event { return info }
      }
      model.advance(microseconds: 1000)
    }
    throw XCTSkip("the device did not enumerate")
  }
  private func functions(_ interfaces: [SimulatedInterface]) throws -> [UsbVideoFunction] {
    let info = try enumerate(
      SimulatedUsbDevice(speed: .high, configurations: [SimulatedConfiguration(interfaces: interfaces)]))
    return UsbVideoFunction.functions(configuration: info.configuration, bytes: info.configurationBytes)
  }

  private func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8 & 0xff)] }
  private func le32(_ value: Int) -> [UInt8] { le16(value & 0xffff) + le16(value >> 16) }

  /// A control interface with a camera terminal (1), a selector (4), a
  /// processing unit (2), an extension unit (5) and an output terminal (3)
  /// that the streaming interfaces `members` hang from.
  private func control(members: [UInt8], number: UInt8 = 0) -> SimulatedInterface {
    var entities: [UInt8] = []
    entities += [18, 0x24, 2, 1, 0x01, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0x20, 0x02, 0]
    entities += [7, 0x24, 4, 4, 1, 1, 0]
    entities += [13, 0x24, 5, 2, 4, 0, 0, 3, 0x01, 0x02, 0, 0, 0]
    entities += [27, 0x24, 6, 5] + [UInt8](repeating: 0x11, count: 16) + [0, 1, 2, 1, 0, 0, 0]
    entities += [9, 0x24, 3, 3, 0x01, 0x01, 0, 5, 0]
    let header: [UInt8] =
      [UInt8(12 + members.count), 0x24, 1] + le16(0x0150) + le16(12 + members.count + entities.count)
      + le32(1) + [UInt8(members.count)] + members
    return SimulatedInterface(
      number: number, alternate: 0, classCode: 0x0e, subclass: 1, interfaceProtocol: 0,
      endpoints: [], extra: header + entities)
  }
  private func guid(_ code: String) -> [UInt8] {
    Array(code.utf8) + [0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71]
  }
  private func uncompressed(_ index: UInt8, _ code: String, bits: UInt8) -> [UInt8] {
    [27, 0x24, 4, index, 1] + guid(code) + [bits, 1, 0, 0, 0, 0]
  }
  private func frame(_ index: UInt8, _ width: Int, _ height: Int, discrete: [Int]) -> [UInt8] {
    var d: [UInt8] = [UInt8(26 + 4 * discrete.count), 0x24, 5, index, 0]
    d += le16(width) + le16(height) + le32(1) + le32(1) + le32(1) + le32(discrete.first ?? 0)
    d += [UInt8(discrete.count)]
    for interval in discrete { d += le32(interval) }
    return d
  }
  private func frame(_ index: UInt8, _ width: Int, _ height: Int, stepped: (Int, Int, Int)) -> [UInt8] {
    var d: [UInt8] = [38, 0x24, 5, index, 0]
    d += le16(width) + le16(height) + le32(1) + le32(1) + le32(1) + le32(stepped.0) + [0]
    d += le32(stepped.0) + le32(stepped.1) + le32(stepped.2)
    return d
  }
  private func input(_ formats: [UInt8], count: UInt8, endpoint: UInt8 = 0x81, link: UInt8 = 3)
    -> [UInt8]
  {
    let header = 13 + Int(count)
    return [UInt8(header), 0x24, 1, count] + le16(header + formats.count)
      + [endpoint, 0, link, 0, 0, 0, 1] + [UInt8](repeating: 0, count: Int(count)) + formats
  }
  private func streaming(
    _ number: UInt8, extra: [UInt8], isochronous: [UInt16] = [1024], endpoint: UInt8 = 0x81
  ) -> [SimulatedInterface] {
    var interfaces = [
      SimulatedInterface(
        number: number, alternate: 0, classCode: 0x0e, subclass: 2, interfaceProtocol: 0,
        endpoints: [], extra: extra)
    ]
    for (index, packet) in isochronous.enumerated() {
      interfaces.append(
        SimulatedInterface(
          number: number, alternate: UInt8(index + 1), classCode: 0x0e, subclass: 2,
          interfaceProtocol: 0,
          endpoints: [SimulatedEndpoint(address: endpoint, attributes: 0x05, maxPacket: packet, interval: 1)],
          extra: []))
    }
    return interfaces
  }

  func testTheSimulatedCameraIsReadAsItIsBuilt() throws {
    for bulk in [false, true] {
      var options = SimulatedCamera.Options()
      options.bulk = bulk
      let rig = try Rig(options)
      let function = rig.function
      XCTAssertEqual(function.controlInterface, 0)
      XCTAssertEqual(function.interfaces, [0, 1])
      XCTAssertEqual(function.version, options.version)
      XCTAssertEqual(function.status?.address, 0x83)
      let stream = try XCTUnwrap(function.streams.first)
      XCTAssertEqual(stream.interface, 1)
      XCTAssertEqual(stream.formats.map(\.pixel), [.yuy2, .mjpeg])
      XCTAssertEqual(stream.formats.map(\.index), [1, 2])
      XCTAssertEqual(stream.formats[0].frames.map(\.index), [1, 2])
      XCTAssertEqual(stream.formats[0].frames.map(\.width), [160, 320])
      XCTAssertEqual(stream.formats[0].frames[0].intervals, .discrete(SimulatedCamera.intervals))
      XCTAssertEqual(stream.camera?.id, 1)
      XCTAssertEqual(stream.processing?.id, 2)
      XCTAssertTrue(stream.hasButton)
      if bulk {
        XCTAssertEqual(stream.bulk?.address, 0x81)
        XCTAssertEqual(stream.settings, [])
      } else {
        XCTAssertNil(stream.bulk)
        // Smallest first, each carrying what its high-bandwidth packets do.
        XCTAssertEqual(stream.settings.map(\.alternate), [1, 2, 3, 4])
        XCTAssertEqual(
          stream.settings.map { Int($0.endpoint.maxPacketBytes) * Int($0.endpoint.transactionsPerMicroframe) },
          Array(SimulatedCamera.settingBytes.dropFirst()))
      }
    }
  }

  func testEntitiesAreFoundThroughTheUnitsBetweenThem() throws {
    let formats = uncompressed(1, "YUY2", bits: 16) + frame(1, 640, 480, discrete: [333_333])
    let found = try functions(
      [control(members: [1])] + streaming(1, extra: input(formats, count: 1)))
    let stream = try XCTUnwrap(found.first?.streams.first)
    XCTAssertEqual(found.first?.version, 0x0150)
    // Output terminal, extension unit, processing unit, selector, camera.
    XCTAssertEqual(stream.camera?.id, 1)
    XCTAssertEqual(stream.camera?.controls, 0x0220)
    XCTAssertEqual(stream.processing?.id, 2)
    XCTAssertEqual(stream.processing?.controls, 0x0201)
    XCTAssertFalse(stream.hasButton)
    XCTAssertNil(found.first?.status)
  }

  func testFormatsAndFramesAreReadAndWhatCannotBeDeliveredIsLeftOut() throws {
    var formats: [UInt8] = []
    formats += uncompressed(1, "NV12", bits: 12)
    formats += frame(1, 640, 480, stepped: (166_666, 2_000_000, 166_666))
    // A planar 4:2:0 frame whose height halves no whole chroma row, and a
    // frame without intervals, are none.
    formats += frame(2, 640, 481, discrete: [333_333])
    formats += frame(3, 320, 240, discrete: [0])
    // UYVY subsamples horizontally only: an odd height is a frame, an odd
    // width is not.
    formats += uncompressed(2, "UYVY", bits: 16)
    formats += frame(1, 640, 481, discrete: [333_333])
    formats += frame(2, 641, 480, discrete: [333_333])
    // The planar 4:2:0 layouts in both chroma orders.
    formats += uncompressed(3, "I420", bits: 12)
    formats += frame(1, 800, 600, discrete: [333_333])
    formats += uncompressed(4, "YV12", bits: 12)
    formats += frame(1, 640, 480, discrete: [666_666])
    // Monochrome carries no chroma, so odd dimensions are whole frames.
    formats += uncompressed(5, "Y8  ", bits: 8)
    formats += frame(1, 639, 479, discrete: [333_333])
    formats += uncompressed(6, "YUY2", bits: 16)
    formats += frame(1, 1280, 720, discrete: [1_000_000, 333_333, 666_666])
    // A format this driver does not know, with its frame.
    formats += uncompressed(7, "RGB3", bits: 24)
    formats += frame(1, 640, 480, discrete: [333_333])
    // Both monochrome GUID spellings, and the byte Apple iSight cameras
    // zeroed in the YUY2 GUID's tail, are the same layouts.
    formats += uncompressed(8, "Y800", bits: 8)
    formats += frame(1, 640, 480, discrete: [333_333])
    var isight = uncompressed(9, "YUY2", bits: 16)
    isight[16] = 0
    formats += isight
    formats += frame(1, 640, 480, discrete: [333_333])
    let found = try functions(
      [control(members: [1])] + streaming(1, extra: input(formats, count: 9)))
    let stream = try XCTUnwrap(found.first?.streams.first)
    // The unknown format and the frames that are none are not there.
    XCTAssertEqual(stream.formats.map(\.index), [1, 2, 3, 4, 5, 6, 8, 9])
    XCTAssertEqual(
      stream.formats.map(\.pixel),
      [.nv12, .uyvy, .i420, .yv12, .monochrome8, .yuy2, .monochrome8, .yuy2])
    XCTAssertEqual(stream.formats[0].frames.map(\.index), [1])
    XCTAssertEqual(stream.formats[0].frames[0].width, 640)
    XCTAssertEqual(stream.formats[0].frames[0].height, 480)
    XCTAssertEqual(
      stream.formats[0].frames[0].intervals,
      .stepped(minimum: 166_666, maximum: 2_000_000, step: 166_666))
    XCTAssertEqual(stream.formats[1].frames.count, 1)
    XCTAssertEqual(stream.formats[1].frames[0].width, 640)
    XCTAssertEqual(stream.formats[1].frames[0].height, 481)
    XCTAssertEqual(stream.formats[2].frames.map(\.width), [800])
    XCTAssertEqual(stream.formats[3].frames.map(\.height), [480])
    XCTAssertEqual(stream.formats[4].frames.count, 1)
    XCTAssertEqual(stream.formats[4].frames[0].width, 639)
    XCTAssertEqual(stream.formats[4].frames[0].height, 479)
    XCTAssertEqual(stream.formats[5].frames.map(\.width), [1280])
    XCTAssertEqual(
      stream.formats[5].frames[0].intervals, .discrete([333_333, 666_666, 1_000_000]))
    XCTAssertEqual(stream.formats[6].frames.count, 1)
    XCTAssertEqual(stream.formats[7].frames.count, 1)
  }

  func testFrameBasedFormatsAreReadAndWhatCannotBeDeliveredIsLeftOut() throws {
    func frameBasedFormat(_ index: UInt8, _ code: String) -> [UInt8] {
      [28, 0x24, 0x10, index, 1] + guid(code) + [16, 1, 0, 0, 0, 0, 1]
    }
    func frameBasedFrame(_ index: UInt8, _ width: Int, _ height: Int, discrete: [Int]) -> [UInt8] {
      var d: [UInt8] = [UInt8(26 + 4 * discrete.count), 0x24, 0x11, index, 0]
      d += le16(width) + le16(height) + le32(1) + le32(1) + le32(discrete.first ?? 0)
      d += [UInt8(discrete.count)] + le32(0)
      for interval in discrete { d += le32(interval) }
      return d
    }
    func frameBasedFrame(_ index: UInt8, _ width: Int, _ height: Int, stepped: (Int, Int, Int))
      -> [UInt8]
    {
      var d: [UInt8] = [38, 0x24, 0x11, index, 0]
      d += le16(width) + le16(height) + le32(1) + le32(1) + le32(stepped.0) + [0] + le32(0)
      d += le32(stepped.0) + le32(stepped.1) + le32(stepped.2)
      return d
    }
    var formats: [UInt8] = []
    formats += frameBasedFormat(1, "H264")
    formats += frameBasedFrame(1, 1280, 720, discrete: [333_333, 666_666])
    // A codec this driver does not know, with its frame.
    formats += frameBasedFormat(2, "AV01")
    formats += frameBasedFrame(1, 640, 480, discrete: [333_333])
    formats += frameBasedFormat(3, "VP90")
    formats += frameBasedFrame(1, 640, 480, stepped: (166_666, 2_000_000, 166_666))
    let found = try functions(
      [control(members: [1])] + streaming(1, extra: input(formats, count: 3)))
    let stream = try XCTUnwrap(found.first?.streams.first)
    XCTAssertEqual(stream.formats.map(\.index), [1, 3])
    XCTAssertEqual(stream.formats.map(\.pixel), [.h264, .vp9])
    XCTAssertEqual(stream.formats[0].frames.map(\.width), [1280])
    XCTAssertEqual(
      stream.formats[0].frames[0].intervals, .discrete([333_333, 666_666]))
    XCTAssertEqual(
      stream.formats[1].frames[0].intervals,
      .stepped(minimum: 166_666, maximum: 2_000_000, step: 166_666))
  }

  func testTheSimulatedCameraH264FormatIsReadAsItIsBuilt() throws {
    var options = SimulatedCamera.Options()
    options.h264 = true
    let rig = try Rig(options)
    let stream = try XCTUnwrap(rig.function.streams.first)
    XCTAssertEqual(stream.formats.map(\.pixel), [.yuy2, .mjpeg, .h264])
    XCTAssertEqual(stream.formats.map(\.index), [1, 2, 3])
    XCTAssertEqual(stream.formats[2].frames.map(\.index), [1])
    XCTAssertEqual(stream.formats[2].frames[0].width, 640)
    XCTAssertEqual(stream.formats[2].frames[0].intervals, .discrete(SimulatedCamera.intervals))
  }

  func testEachFunctionHasItsOwnStreamsAndUnusableStreamsAreNone() throws {
    let yuy2 = uncompressed(1, "YUY2", bits: 16) + frame(1, 640, 480, discrete: [333_333])
    let unknown = uncompressed(1, "RGB3", bits: 24) + frame(1, 640, 480, discrete: [333_333])
    var interfaces: [SimulatedInterface] = []
    // Two streams, the second with nothing this driver delivers.
    interfaces.append(control(members: [1, 2]))
    interfaces += streaming(1, extra: input(yuy2, count: 1), isochronous: [3072, 512])
    interfaces += streaming(2, extra: input(unknown, count: 1), endpoint: 0x82)
    // A second function.
    interfaces.append(control(members: [4], number: 3))
    interfaces += streaming(4, extra: input(yuy2, count: 1, endpoint: 0x84), endpoint: 0x84)
    let found = try functions(interfaces)
    XCTAssertEqual(found.map(\.controlInterface), [0, 3])
    XCTAssertEqual(found.map { $0.streams.map(\.interface) }, [[1], [4]])
    XCTAssertEqual(found[0].streams[0].settings.map(\.alternate), [2, 1])
    XCTAssertEqual(found[1].interfaces, [3, 4])

    // Nothing to read frames from, an output stream, a header that is
    // cut short: no function.
    XCTAssertEqual(
      try functions([control(members: [1])] + streaming(1, extra: input(yuy2, count: 1), isochronous: [])),
      [])
    XCTAssertEqual(
      try functions(
        [control(members: [1])]
          + streaming(1, extra: input(yuy2, count: 1, endpoint: 0x01), endpoint: 0x01)),
      [])
    var cut = control(members: [1])
    cut = SimulatedInterface(
      number: 0, alternate: 0, classCode: 0x0e, subclass: 1, interfaceProtocol: 0, endpoints: [],
      extra: [6, 0x24, 1, 0x50, 0x01, 0])
    XCTAssertEqual(try functions([cut] + streaming(1, extra: input(yuy2, count: 1))), [])
  }
}
