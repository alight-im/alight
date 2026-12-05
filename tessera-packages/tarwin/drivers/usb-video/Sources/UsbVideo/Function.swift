import CameraDevice
import TarwinDeviceKit

// A USB video function as its configuration descriptor describes it (USB
// Video Class 1.0 to 1.5; DeviceKit.md section 6.4, "USB video class"): a
// VideoControl interface whose class descriptors draw the function's
// terminals and units, and VideoStreaming interfaces whose class
// descriptors list the formats and frame sizes of one stream each.

/// One frame size of a format.
public struct UsbVideoFrame: Equatable, Sendable {
  public let index: UInt8
  public let width: UInt16
  public let height: UInt16
  public let intervals: CameraFrameIntervals
}

/// One format of a stream, with the frame sizes it comes in.
public struct UsbVideoFormat: Equatable, Sendable {
  public let index: UInt8
  public let pixel: CameraPixelFormat
  public let frames: [UsbVideoFrame]
}

/// An alternate setting of a streaming interface that carries the stream
/// on an isochronous endpoint.
public struct UsbVideoSetting: Equatable, Sendable {
  public let alternate: UInt8
  public let endpoint: UsbEndpointDescription
}

/// A terminal or unit that has controls: the bits of its `bmControls`.
public struct UsbVideoEntity: Equatable, Sendable {
  public let id: UInt8
  public let controls: UInt32
}

/// One streaming interface that captures.
public struct UsbVideoStream: Equatable, Sendable {
  public let interface: UInt8
  public let formats: [UsbVideoFormat]
  /// Isochronous settings, by what the endpoint moves in a service
  /// interval, least first. Empty for a stream on a bulk endpoint.
  public let settings: [UsbVideoSetting]
  /// The endpoint of a stream that travels in bulk transfers.
  public let bulk: UsbEndpointDescription?
  /// The camera terminal the stream comes from.
  public let camera: UsbVideoEntity?
  /// The processing unit on its way.
  public let processing: UsbVideoEntity?
  /// Whether the interface says it reports a button.
  public let hasButton: Bool
}

private func le16(_ bytes: [UInt8], _ at: Int) -> UInt16 {
  UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8
}
private func le32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  UInt32(le16(bytes, at)) | UInt32(le16(bytes, at + 2)) << 16
}
private func bitmap(_ bytes: [UInt8], at: Int, count: Int) -> UInt32 {
  var bits: UInt32 = 0
  for index in 0..<min(count, 4) where at + index < bytes.count {
    bits |= UInt32(bytes[at + index]) << (8 * UInt32(index))
  }
  return bits
}

private enum Entity {
  case camera(controls: UInt32)
  case input
  case output(source: UInt8)
  case processing(source: UInt8, controls: UInt32)
  case unit(sources: [UInt8])
}

private struct RawStream {
  var endpoint: UInt8 = 0
  var terminal: UInt8 = 0
  var trigger = false
  var sawHeader = false
  var formats: [(index: UInt8, pixel: CameraPixelFormat?, frames: [UsbVideoFrame], based: Bool)] =
    []
}

private let guidTail: [UInt8] = [0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71]
// Apple's built-in iSight cameras wrote the same YUY2 GUID with zero in
// the byte that is AA in every other camera's tail.
private let isightGuidTail: [UInt8] = [0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0x00, 0x00, 0x38, 0x9b, 0x71]

public struct UsbVideoFunction: Equatable, Sendable {
  public let controlInterface: UInt8
  /// bcdUVC: 0x0100, 0x0110 or 0x0150.
  public let version: UInt16
  public let streams: [UsbVideoStream]
  /// The interrupt endpoint on which the function says that a control
  /// changed or its button was pressed.
  public let status: UsbEndpointDescription?

  /// The interfaces a session for this function has to hold.
  public var interfaces: Set<UInt8> { Set(streams.map(\.interface)).union([controlInterface]) }

  /// The function whose VideoControl interface is `controlInterface`: nil
  /// when that interface is not one, its descriptors are malformed, or
  /// none of its streaming interfaces captures in a format this driver
  /// delivers (one of the uncompressed layouts of `CameraPixelFormat`,
  /// Motion-JPEG, or a frame-based compressed format it names).
  public init?(
    configuration: UsbConfigurationDescription, bytes: [UInt8], controlInterface: UInt8
  ) {
    guard
      let control = configuration.interfaces.first(where: {
        $0.number == controlInterface && $0.alternateSetting == 0
      }), control.interfaceClass == 0x0e, control.interfaceSubclass == 1
    else { return nil }

    var entities: [UInt8: Entity] = [:]
    var members: [UInt8] = []
    var version: UInt16?
    var raw: [UInt8: RawStream] = [:]
    // Where the walk is: this function's control interface, one of the
    // streaming interfaces its header names, or elsewhere.
    var inControl = false
    var streaming: UInt8?
    var offset = 0
    while offset + 2 <= bytes.count {
      let size = Int(bytes[offset])
      guard size >= 2, offset + size <= bytes.count else { return nil }
      let d = Array(bytes[offset..<offset + size])
      offset += size
      switch d[1] {
      case 4:
        guard size >= 9 else { return nil }
        inControl = d[2] == controlInterface && d[3] == 0 && d[5] == 0x0e && d[6] == 1
        streaming = nil
        // The class descriptors follow the interface's first setting.
        if d[5] == 0x0e, d[6] == 2, d[3] == 0, members.contains(d[2]), raw[d[2]] == nil {
          streaming = d[2]
          raw[d[2]] = RawStream()
        }
      case 0x24 where inControl && size >= 3:
        switch d[2] {
        case 1:
          guard size >= 12, version == nil else { return nil }
          version = le16(d, 3)
          let count = Int(d[11])
          guard size >= 12 + count else { return nil }
          members = Array(d[12..<12 + count])
        case 2:
          guard size >= 8 else { return nil }
          var entity = Entity.input
          if le16(d, 4) == 0x0201 {
            guard size >= 15, size >= 15 + Int(d[14]) else { return nil }
            entity = .camera(controls: bitmap(d, at: 15, count: Int(d[14])))
          }
          guard entities.updateValue(entity, forKey: d[3]) == nil else { return nil }
        case 3:
          guard size >= 9 else { return nil }
          guard entities.updateValue(.output(source: d[7]), forKey: d[3]) == nil else { return nil }
        case 4:
          guard size >= 6, size >= 6 + Int(d[4]) else { return nil }
          guard
            entities.updateValue(.unit(sources: Array(d[5..<5 + Int(d[4])])), forKey: d[3]) == nil
          else { return nil }
        case 5:
          guard size >= 8, size >= 8 + Int(d[7]) else { return nil }
          guard
            entities.updateValue(
              .processing(source: d[4], controls: bitmap(d, at: 8, count: Int(d[7]))), forKey: d[3])
              == nil
          else { return nil }
        case 6:
          guard size >= 22, size >= 22 + Int(d[21]) else { return nil }
          guard
            entities.updateValue(.unit(sources: Array(d[22..<22 + Int(d[21])])), forKey: d[3])
              == nil
          else { return nil }
        default: break
        }
      case 0x24 where streaming != nil && size >= 3:
        var stream = raw[streaming!]!
        switch d[2] {
        case 1:
          guard size >= 13, !stream.sawHeader else { return nil }
          stream.sawHeader = true
          stream.endpoint = d[6]
          stream.terminal = d[8]
          stream.trigger = d[10] != 0
        case 4:
          guard size >= 27 else { return nil }
          var pixel: CameraPixelFormat?
          let tail = Array(d[9..<21])
          if tail == guidTail || tail == isightGuidTail {
            switch Array(d[5..<9]) {
            case [0x59, 0x55, 0x59, 0x32] where d[21] == 16: pixel = .yuy2
            case [0x55, 0x59, 0x56, 0x59] where d[21] == 16 && tail == guidTail: pixel = .uyvy
            case [0x4e, 0x56, 0x31, 0x32] where d[21] == 12 && tail == guidTail: pixel = .nv12
            case [0x49, 0x34, 0x32, 0x30] where d[21] == 12 && tail == guidTail: pixel = .i420
            case [0x59, 0x56, 0x31, 0x32] where d[21] == 12 && tail == guidTail: pixel = .yv12
            case [0x59, 0x38, 0x30, 0x30] where d[21] == 8 && tail == guidTail:
              pixel = .monochrome8
            case [0x59, 0x38, 0x20, 0x20] where d[21] == 8 && tail == guidTail:
              pixel = .monochrome8
            default: break
            }
          }
          stream.formats.append((d[3], pixel, [], false))
        case 6:
          guard size >= 11 else { return nil }
          stream.formats.append((d[3], .mjpeg, [], false))
        case 0x10:
          // A frame-based format: the compressed bitstream of one
          // picture a frame, the format's GUID its codec.
          guard size >= 28 else { return nil }
          var pixel: CameraPixelFormat?
          if Array(d[9..<21]) == guidTail {
            switch Array(d[5..<9]) {
            case [0x48, 0x32, 0x36, 0x34]: pixel = .h264
            case [0x48, 0x32, 0x36, 0x35]: pixel = .hevc
            case [0x56, 0x50, 0x38, 0x30]: pixel = .vp8
            case [0x56, 0x50, 0x39, 0x30]: pixel = .vp9
            default: break
            }
          }
          stream.formats.append((d[3], pixel, [], true))
        case 5, 7, 0x11:
          guard size >= 26, !stream.formats.isEmpty else { return nil }
          // The interval type sits one word earlier in a frame-based
          // frame, whose line size takes the place of the greatest frame
          // size an uncompressed frame carries.
          let typeAt = stream.formats[stream.formats.count - 1].based ? 21 : 25
          let intervals: CameraFrameIntervals
          if d[typeAt] == 0 {
            guard size >= 38 else { return nil }
            intervals = .stepped(minimum: le32(d, 26), maximum: le32(d, 30), step: le32(d, 34))
            guard le32(d, 26) > 0, le32(d, 26) <= le32(d, 30) else { break }
          } else {
            guard size >= 26 + 4 * Int(d[typeAt]) else { return nil }
            let list = (0..<Int(d[typeAt])).map { le32(d, 26 + 4 * $0) }.filter { $0 > 0 }.sorted()
            guard !list.isEmpty else { break }
            intervals = .discrete(list)
          }
          // A frame of no size, or of an odd size in a format that
          // halves its colour, is no frame.
          guard d[3] > 0, le16(d, 5) > 0, le16(d, 7) > 0 else { break }
          let pixel = stream.formats[stream.formats.count - 1].pixel
          let packedSubsampled = pixel == .yuy2 || pixel == .uyvy
          let planarSubsampled = pixel == .nv12 || pixel == .i420 || pixel == .yv12
          if packedSubsampled || planarSubsampled, le16(d, 5) % 2 != 0 { break }
          if planarSubsampled, le16(d, 7) % 2 != 0 { break }
          stream.formats[stream.formats.count - 1].frames.append(
            UsbVideoFrame(index: d[3], width: le16(d, 5), height: le16(d, 7), intervals: intervals))
        default: break
        }
        raw[streaming!] = stream
      default: break
      }
    }
    guard let version else { return nil }

    /// The camera terminal and processing unit behind a terminal the
    /// stream is linked to.
    func path(from terminal: UInt8) -> (camera: UsbVideoEntity?, processing: UsbVideoEntity?) {
      var camera: UsbVideoEntity?
      var processing: UsbVideoEntity?
      var next: UInt8? = terminal
      var steps = 0
      while let id = next, steps < 32, let entity = entities[id] {
        steps += 1
        switch entity {
        case .camera(let controls):
          camera = UsbVideoEntity(id: id, controls: controls)
          next = nil
        case .input: next = nil
        case .output(let source): next = source
        case .processing(let source, let controls):
          if processing == nil { processing = UsbVideoEntity(id: id, controls: controls) }
          next = source
        case .unit(let sources): next = sources.first
        }
      }
      return (camera, processing)
    }

    var streams: [UsbVideoStream] = []
    for number in members {
      guard let stream = raw[number], stream.sawHeader, stream.endpoint & 0x80 != 0 else { continue }
      let formats = stream.formats.compactMap { format -> UsbVideoFormat? in
        guard let pixel = format.pixel, format.index > 0, !format.frames.isEmpty else { return nil }
        return UsbVideoFormat(index: format.index, pixel: pixel, frames: format.frames)
      }
      guard !formats.isEmpty else { continue }
      var settings: [UsbVideoSetting] = []
      var bulk: UsbEndpointDescription?
      for interface in configuration.interfaces where interface.number == number {
        guard let endpoint = interface.endpoints.first(where: { $0.address == stream.endpoint })
        else { continue }
        switch endpoint.transferType {
        case .isochronous
        where interface.alternateSetting != 0 && usbVideoPayload(endpoint) > 2
          && usbVideoPayload(endpoint) <= 0xffff:
          settings.append(UsbVideoSetting(alternate: interface.alternateSetting, endpoint: endpoint))
        case .bulk where interface.alternateSetting == 0: bulk = endpoint
        default: break
        }
      }
      guard !settings.isEmpty || bulk != nil else { continue }
      settings.sort { usbVideoPayload($0.endpoint) < usbVideoPayload($1.endpoint) }
      let (camera, processing) = path(from: stream.terminal)
      streams.append(
        UsbVideoStream(
          interface: number, formats: formats, settings: bulk == nil ? settings : [], bulk: bulk,
          camera: camera, processing: processing, hasButton: stream.trigger))
    }
    guard !streams.isEmpty else { return nil }
    self.controlInterface = controlInterface
    self.version = version
    self.streams = streams
    status = control.endpoints.first { $0.transferType == .interrupt && $0.isInput }
  }

  /// Every video function of a configuration, in the order of their
  /// control interfaces.
  public static func functions(configuration: UsbConfigurationDescription, bytes: [UInt8])
    -> [UsbVideoFunction]
  {
    configuration.interfaces.compactMap { interface in
      guard interface.alternateSetting == 0, interface.interfaceClass == 0x0e,
        interface.interfaceSubclass == 1
      else { return nil }
      return UsbVideoFunction(
        configuration: configuration, bytes: bytes, controlInterface: interface.number)
    }
  }
}

/// The most bytes an endpoint moves in one service interval.
func usbVideoPayload(_ endpoint: UsbEndpointDescription) -> Int {
  if case .periodic(_, _, let bytes)? = endpoint.companion { return Int(bytes) }
  return Int(endpoint.maxPacketBytes) * Int(max(1, endpoint.transactionsPerMicroframe))
}
