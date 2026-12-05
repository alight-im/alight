import TarwinDeviceKit
import UsbSimulation

/// A USB camera for tests: a video function as the class specification
/// (USB Video Class 1.0, 1.1 and 1.5) describes one, at high speed,
/// written from that text and sharing nothing with the driver. It checks
/// what the host does against the class rules and records each breach in
/// `protocolErrors`.
///
/// Entities: 1 the camera terminal, 2 the processing unit, 3 the USB
/// output terminal. Interfaces: 0 control, 1 streaming.
public final class SimulatedCamera: SimulatedUsbDevice {
  /// The uncompressed pixel layout the camera's first format carries.
  public enum UncompressedFormat: Sendable, Equatable {
    /// Packed 4:2:2, Y first: Y0 U Y1 V.
    case yuy2
    /// Packed 4:2:2, chroma first: U Y0 V Y1.
    case uyvy
    /// Planar 4:2:0: Y, then U, then V.
    case i420
    /// Planar 4:2:0: Y, then V, then U.
    case yv12
    /// One byte of luma a pixel.
    case monochrome8

    /// The four-character compression of the format's GUID.
    var code: [UInt8] {
      switch self {
      case .yuy2: return [0x59, 0x55, 0x59, 0x32]  // YUY2
      case .uyvy: return [0x55, 0x59, 0x56, 0x59]  // UYVY
      case .i420: return [0x49, 0x34, 0x32, 0x30]  // I420
      case .yv12: return [0x59, 0x56, 0x31, 0x32]  // YV12
      case .monochrome8: return [0x59, 0x38, 0x20, 0x20]  // Y8, space padded
      }
    }

    var bitsPerPixel: Int {
      switch self {
      case .yuy2, .uyvy: return 16
      case .i420, .yv12: return 12
      case .monochrome8: return 8
      }
    }

    /// Bytes of a frame, whose dimensions the driver requires to be even
    /// where the colour is subsampled.
    func frameBytes(width: Int, height: Int) -> Int {
      switch self {
      case .yuy2, .uyvy: return width * height * 2
      case .i420, .yv12: return width * height * 3 / 2
      case .monochrome8: return width * height
      }
    }
  }

  public struct Options: Sendable {
    /// bcdUVC: 0x0100, 0x0110 or 0x0150.
    public var version: UInt16 = 0x0110
    /// The stream travels on a bulk endpoint; otherwise on an isochronous
    /// one with four alternate settings.
    public var bulk = false
    /// A second format, Motion-JPEG.
    public var mjpeg = true
    /// A frame-based format, H.264.
    public var h264 = false
    /// The pixel layout of the first, uncompressed format.
    public var uncompressed: UncompressedFormat = .yuy2
    /// Whether the terminals have controls.
    public var controls = true
    /// Whether the control interface has a status endpoint.
    public var status = true
    /// The size of a bulk payload.
    public var bulkPayloadBytes = 20_000
    /// Whether the payload headers carry a presentation stamp and a clock
    /// reference, as a camera that times its frames does.
    public var timestamps = true
    /// How fast or slow the camera's own clock runs against the bus's,
    /// in parts per million; a real oscillator is never exact.
    public var clockDriftPPM = 0
    /// How long after its capture a frame's first bytes go on the bus:
    /// the sensor's exposure and readout pipeline. The frame's
    /// presentation stamp stays its capture instant.
    public var pipelineMicroseconds = 0
    /// Whether the streaming interface has the still image probe, commit
    /// and trigger controls. The camera captures into the video stream,
    /// the class's method 2: a triggered still is the stream's next
    /// frame, every payload of it carrying the still image mark.
    public var stillCapture = true
    public init() {}
  }

  /// A way for one frame to go wrong.
  public enum Fault: Sendable {
    /// The last payload does not say the frame ends.
    case noEndOfFrame
    /// One payload of the frame never arrives.
    case missingPayload(Int)
    /// The device marks the frame as gone wrong.
    case errorBit
    /// The frame has fewer bytes than its format says.
    case short
    /// A payload's header claims a length no header has.
    case badHeader
  }

  public struct Mode: Equatable, Sendable {
    public var format: UInt8
    public var frame: UInt8
    public var width: Int
    public var height: Int
    public var mjpeg: Bool
    /// A frame-based compressed format; exclusive with `mjpeg`.
    public var h264: Bool
    public init(format: UInt8, frame: UInt8, width: Int, height: Int, mjpeg: Bool, h264: Bool = false) {
      self.format = format
      self.frame = frame
      self.width = width
      self.height = height
      self.mjpeg = mjpeg
      self.h264 = h264
    }
  }

  public static let intervals: [UInt32] = [333_333, 666_666]
  /// What an isochronous setting moves in a microframe, by alternate.
  public static let settingBytes = [0, 512, 1024, 2048, 3072]
  /// The payload header's length: its two fixed bytes, the four of the
  /// presentation stamp and the six of the clock reference a camera that
  /// times its frames adds.
  var headerBytes: Int { options.timestamps ? 12 : 2 }
  /// The camera clock's frequency, as dwClockFrequency of the stream
  /// parameters says it.
  static let clockFrequency: UInt64 = 48_000_000

  public let options: Options
  /// Frames by number, from one, that go wrong.
  public var faults: [Int: Fault] = [:]
  /// The camera sends nothing.
  public var silent = false
  /// Frames whose every payload the host took, since the stream began.
  public private(set) var framesSent = 0
  /// The stream parameters the host committed.
  public private(set) var committed: [UInt8]?
  public private(set) var streaming = false
  /// Control values by entity << 8 | selector.
  public private(set) var values: [UInt16: Int32] = [:]
  /// The bus time, in microseconds, at which each frame of the current
  /// run was captured, in frame order.
  public private(set) var captureTimes: [UInt64] = []
  /// Stills transmitted since the stream began.
  public private(set) var stillsSent = 0
  /// Whether a triggered still is waiting for its frame.
  public private(set) var triggered = false

  private var probe: [UInt8] = []
  private var stillProbe: [UInt8] = []
  private var stillCommitted: [UInt8]?
  private var notifications: [[UInt8]] = []
  // The frame on its way: its payloads, and which is next.
  private var payloads: [[UInt8]] = []
  private var nextPayload = 0
  private var payloadOffset = 0
  private var needsZeroLength = false
  private var frameNumber = 0
  private var microframe = 0
  /// The bus time at which the stream began and its first frame is
  /// captured; each next frame follows one frame interval later.
  private var captureBase: UInt64 = 0
  /// Whether the frame on its way has had the clock reference of its
  /// first bytes put in its payloads.
  private var anchored = false

  /// The camera's own clock at a bus time, in the units the stream
  /// parameters say it runs at, wrapping as a device's does. Its drift
  /// against the bus clock is a real oscillator's.
  private func ticks(_ micros: UInt64) -> UInt32 {
    let nominal = Int64(micros * Self.clockFrequency / 1_000_000)
    let ticks = nominal + nominal * Int64(options.clockDriftPPM) / 1_000_000
    return UInt32(truncatingIfNeeded: UInt64(bitPattern: max(0, ticks)))
  }

  private var probeBytes: Int { options.version >= 0x0150 ? 48 : options.version >= 0x0110 ? 34 : 26 }

  public var modes: [Mode] {
    var list = [
      Mode(format: 1, frame: 1, width: 160, height: 120, mjpeg: false),
      Mode(format: 1, frame: 2, width: 320, height: 240, mjpeg: false),
    ]
    if options.mjpeg { list.append(Mode(format: 2, frame: 1, width: 640, height: 480, mjpeg: true)) }
    if options.h264 {
      list.append(Mode(format: 3, frame: 1, width: 640, height: 480, mjpeg: false, h264: true))
    }
    return list
  }

  public init(_ options: Options = Options()) {
    self.options = options
    func le16(_ value: Int) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8 & 0xff)] }
    func le32(_ value: Int) -> [UInt8] { le16(value & 0xffff) + le16(value >> 16) }

    // The control interface's entities.
    let has: UInt8 = options.controls ? 1 : 0
    var entities: [UInt8] = []
    // Camera terminal: scanning mode (D0), exposure mode (D1), exposure
    // time (D3), iris (D7), pan/tilt (D11), roll (D13), privacy (D18).
    entities += [18, 0x24, 2, 1, 0x01, 0x02, 0, 0, 0, 0, 0, 0, 0, 0, 3, has * 0x8b, has * 0x28, has * 0x04]
    // Processing unit: brightness (D0), contrast (D1), white balance
    // temperature (D6) and its automatic mode (D12), the hue's automatic
    // mode (D11) and the digital multiplier (D14).
    if options.version >= 0x0110 {
      entities += [13, 0x24, 5, 2, 1, 0, 0, 3, has * 0x43, has * 0x58, 0, 0, 0]
    } else {
      entities += [11, 0x24, 5, 2, 1, 0, 0, 2, has * 0x43, has * 0x58, 0]
    }
    entities += [9, 0x24, 3, 3, 0x01, 0x01, 0, 2, 0]
    let total = 13 + entities.count
    entities =
      [13, 0x24, 1] + le16(Int(options.version)) + le16(total) + le32(Int(Self.clockFrequency)) + [1, 1]
      + entities

    // The streaming interface's formats.
    var formats: [UInt8] = []
    func frame(_ subtype: UInt8, _ index: UInt8, _ width: Int, _ height: Int, _ bytes: Int) -> [UInt8] {
      var d: [UInt8] = [UInt8(26 + 4 * Self.intervals.count), 0x24, subtype, index, 0]
      d += le16(width) + le16(height) + le32(bytes * 8 * 15) + le32(bytes * 8 * 30) + le32(bytes)
      d += le32(Int(Self.intervals[0])) + [UInt8(Self.intervals.count)]
      for interval in Self.intervals { d += le32(Int(interval)) }
      return d
    }
    let uncompressedHead: [UInt8] = [27, 0x24, 4, 1, 2]
    formats += uncompressedHead + options.uncompressed.code
    formats += [0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71]
    formats += [UInt8(options.uncompressed.bitsPerPixel), 1, 0, 0, 0, 0]
    formats += frame(
      5, 1, 160, 120, options.uncompressed.frameBytes(width: 160, height: 120))
    formats += frame(
      5, 2, 320, 240, options.uncompressed.frameBytes(width: 320, height: 240))
    if options.mjpeg {
      formats += [11, 0x24, 6, 2, 1, 1, 1, 0, 0, 0, 0]
      formats += frame(7, 1, 640, 480, Self.mjpegMost)
    }
    if options.h264 {
      // A frame-based format (Frame Based Payload 3.1.1): the H.264
      // GUID, one frame size, one picture a frame of no fixed length.
      formats += [28, 0x24, 0x10, 3, 1, 0x48, 0x32, 0x36, 0x34]
      formats += [0x00, 0x00, 0x10, 0x00, 0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71]
      formats += [16, 1, 0, 0, 0, 0, 1]
      // Its frame (3.1.2): the line size takes the greatest frame size's
      // place, and the interval count sits before it.
      var d: [UInt8] = [UInt8(26 + 4 * Self.intervals.count), 0x24, 0x11, 1, 0]
      d += le16(640) + le16(480) + le32(2_000_000) + le32(40_000_000)
      d += le32(Int(Self.intervals[0])) + [UInt8(Self.intervals.count)] + le32(0)
      for interval in Self.intervals { d += le32(Int(interval)) }
      formats += d
    }
    // Colour matching, which a host may pass over.
    formats += [6, 0x24, 0x0d, 1, 1, 4]
    let count = 1 + (options.mjpeg ? 1 : 0) + (options.h264 ? 1 : 0)
    let header = 13 + count
    var input: [UInt8] = [UInt8(header), 0x24, 1, UInt8(count)]
    input += le16(header + formats.count) + [0x81, 0, 3, 0, options.status ? 1 : 0, 0, 1]
    input += [UInt8](repeating: 0, count: count)

    var interfaces = [
      SimulatedInterface(
        number: 0, alternate: 0, classCode: 0x0e, subclass: 1, interfaceProtocol: 0,
        endpoints: options.status
          ? [SimulatedEndpoint(address: 0x83, attributes: 3, maxPacket: 16, interval: 6)] : [],
        extra: entities)
    ]
    if options.bulk {
      interfaces.append(
        SimulatedInterface(
          number: 1, alternate: 0, classCode: 0x0e, subclass: 2, interfaceProtocol: 0,
          endpoints: [SimulatedEndpoint(address: 0x81, attributes: 2, maxPacket: 512, interval: 0)],
          extra: input + formats))
    } else {
      interfaces.append(
        SimulatedInterface(
          number: 1, alternate: 0, classCode: 0x0e, subclass: 2, interfaceProtocol: 0,
          endpoints: [], extra: input + formats))
      let packets: [UInt16] = [512, 1024, 1024 | 1 << 11, 1024 | 2 << 11]
      for (alternate, packet) in packets.enumerated() {
        interfaces.append(
          SimulatedInterface(
            number: 1, alternate: UInt8(alternate + 1), classCode: 0x0e, subclass: 2,
            interfaceProtocol: 0,
            endpoints: [SimulatedEndpoint(address: 0x81, attributes: 0x05, maxPacket: packet, interval: 1)],
            extra: []))
      }
    }
    super.init(speed: .high, configurations: [SimulatedConfiguration(interfaces: interfaces)])
    resetState()
  }

  private func resetState() {
    values = [:]
    if options.controls {
      for (key, control) in Self.controls {
        values[key] = control.initial
        if let second = control.secondInitial { values[Self.panTiltTiltKey] = second }
      }
    }
    probe = parameters(modes[0], interval: Self.intervals[0])
    committed = nil
    streaming = false
    notifications = []
    payloads = []
    stillProbe = []
    stillCommitted = nil
    triggered = false
    stillsSent = 0
  }

  public override func reset() {
    super.reset()
    resetState()
  }

  // MARK: Frames

  static let mjpegMost = 12_000
  static let h264Most = 8_000

  /// The bytes of frame `number` (from one) of a mode: what a host that
  /// delivers the frame whole has to deliver.
  public static func frame(
    _ number: Int, mode: Mode, uncompressed: UncompressedFormat = .yuy2
  ) -> [UInt8] {
    if mode.h264 {
      // One picture's bitstream, the start code of its first unit first,
      // shorter or longer as compressed frames are.
      var bytes: [UInt8] = [0, 0, 0, 1, 0x65]
      let count = 1200 + number * 977 % 3500
      var seed = UInt32(truncatingIfNeeded: number) &* 2_654_435_761
      for _ in 0..<count {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        bytes.append(UInt8(seed >> 24))
      }
      return bytes
    }
    if mode.mjpeg {
      var bytes: [UInt8] = [0xff, 0xd8]
      let count = 3000 + number * 977 % 5000
      var seed = UInt32(truncatingIfNeeded: number) &* 2_654_435_761
      for _ in 0..<count {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        bytes.append(UInt8(seed >> 24))
      }
      return bytes + [0xff, 0xd9]
    }
    let count = uncompressed.frameBytes(width: mode.width, height: mode.height)
    var bytes = [UInt8](repeating: 0, count: count)
    for index in 0..<count { bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ number &* 7) }
    return bytes
  }

  /// The mode the host committed.
  public var mode: Mode? {
    guard let committed else { return nil }
    return modes.first { $0.format == committed[2] && $0.frame == committed[3] }
  }

  private func word(_ bytes: [UInt8], _ at: Int) -> Int {
    Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
  }

  /// The stream parameters the camera answers a probe with.
  private func parameters(_ mode: Mode, interval: UInt32) -> [UInt8] {
    func le32(_ value: Int) -> [UInt8] {
      [UInt8(value & 0xff), UInt8(value >> 8 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 24 & 0xff)]
    }
    let frameBytes: Int
    if mode.h264 {
      frameBytes = Self.h264Most
    } else if mode.mjpeg {
      frameBytes = Self.mjpegMost
    } else {
      frameBytes = options.uncompressed.frameBytes(width: mode.width, height: mode.height)
    }
    let payload: Int
    if options.bulk {
      payload = options.bulkPayloadBytes
    } else {
      // Enough to move a frame in the time of one.
      let microframes = max(1, Int(interval) / 1250)
      let needed = (frameBytes + microframes - 1) / microframes + headerBytes
      payload = Self.settingBytes.first { $0 >= needed } ?? Self.settingBytes.last!
    }
    var bytes: [UInt8] = [1, 0, mode.format, mode.frame]
    bytes += le32(Int(interval)) + [0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
    bytes += le32(frameBytes) + le32(payload)
    if probeBytes >= 34 { bytes += le32(Int(Self.clockFrequency)) + [3, UInt8(options.version >> 4 & 0xf), 0, 0] }
    bytes += [UInt8](repeating: 0, count: probeBytes - bytes.count)
    return bytes
  }

  /// Cuts the next frame into payloads. The frame's presentation stamp
  /// is its capture instant in the camera clock's units: the sensor
  /// exposes a frame every frame interval of the stream parameters from
  /// when the stream began, whether the bus has kept up or not. The
  /// clock reference is written when the frame's first bytes go on the
  /// bus, as the class specifies.
  private func prepare() {
    guard let mode else { return }
    frameNumber += 1
    let fault = faults[frameNumber]
    // A triggered still is the next frame the stream carries, marked in
    // every payload's header (the class's method 2).
    let still = triggered
    if still {
      triggered = false
      stillsSent += 1
    }
    var bytes = Self.frame(frameNumber, mode: mode, uncompressed: options.uncompressed)
    if case .short? = fault { bytes.removeLast(bytes.count / 3) }
    let most = (options.bulk ? options.bulkPayloadBytes : word(committed!, 22)) - headerBytes
    let interval = word(committed!, 4)
    let capture: UInt64
    if options.bulk {
      capture = captureBase + UInt64(frameNumber - 1) * UInt64(interval) / 10
    } else {
      capture = captureBase + UInt64((frameNumber - 1) * max(1, interval / 1250)) * 125
    }
    let pts = ticks(capture)
    captureTimes.append(capture)
    payloads = []
    anchored = false
    var offset = 0
    let fid: UInt8 = frameNumber % 2 == 1 ? 1 : 0
    repeat {
      let count = min(most, bytes.count - offset)
      let last = offset + count == bytes.count
      var info: UInt8 = 0x80 | fid
      if options.timestamps { info |= 0x0c }
      if still { info |= 0x20 }
      if last { info |= 2 }
      if last, case .noEndOfFrame? = fault { info &= ~2 }
      if case .errorBit? = fault, offset == 0 { info |= 0x40 }
      var header: [UInt8] = [UInt8(headerBytes), info]
      if options.timestamps {
        header += [
          UInt8(pts & 0xff), UInt8(pts >> 8 & 0xff), UInt8(pts >> 16 & 0xff), UInt8(pts >> 24 & 0xff),
        ]
        header += [UInt8](repeating: 0, count: 6)
      }
      if case .badHeader? = fault, payloads.count == 1 { header[0] = 1 }
      payloads.append(header + bytes[offset..<offset + count])
      offset += count
    } while offset < bytes.count
    if case .missingPayload(let index)? = fault, payloads.indices.contains(index) {
      payloads[index] = []
    }
    nextPayload = 0
    payloadOffset = 0
  }

  /// The frame's first bytes are going on the bus: the clock reference
  /// is the camera clock read now and the bus's frame counter, written
  /// the same into every payload of the frame, as the revision of the
  /// class the camera answers to has it.
  private func anchor() {
    guard options.timestamps, !anchored else { return }
    anchored = true
    let now = clock.microseconds
    let stc = ticks(now)
    let sof = UInt16(truncatingIfNeeded: now / 1000) & 2047
    for index in payloads.indices where payloads[index].count >= 12 {
      payloads[index][6] = UInt8(truncatingIfNeeded: stc)
      payloads[index][7] = UInt8(truncatingIfNeeded: stc >> 8)
      payloads[index][8] = UInt8(truncatingIfNeeded: stc >> 16)
      payloads[index][9] = UInt8(truncatingIfNeeded: stc >> 24)
      payloads[index][10] = UInt8(truncatingIfNeeded: sof)
      payloads[index][11] = UInt8(truncatingIfNeeded: sof >> 8)
    }
  }

  private func begin() {
    streaming = true
    frameNumber = 0
    framesSent = 0
    microframe = 0
    captureBase = clock.microseconds
    captureTimes = []
    payloads = []
    nextPayload = 0
    needsZeroLength = false
  }

  public override func interfaceChanged(_ interface: UInt8, alternate: UInt8) {
    guard interface == 1, !options.bulk else { return }
    guard alternate != 0 else {
      streaming = false
      return
    }
    guard let committed else {
      return noteProtocolError("a streaming setting selected before the stream was committed")
    }
    if Self.settingBytes[Int(alternate)] < word(committed, 22) {
      noteProtocolError("the setting selected is too small for the payload committed")
    }
    begin()
  }

  public override func isochronousInput(endpoint: UInt8, length: Int) -> [UInt8]? {
    guard endpoint == 0x81, streaming, !silent, let committed else { return nil }
    defer { microframe += 1 }
    if nextPayload >= payloads.count {
      // The next frame goes on the bus when its time comes: its capture
      // plus the sensor pipeline behind it.
      let period = max(1, word(committed, 4) / 1250)
      let pipeline = (options.pipelineMicroseconds + 124) / 125
      guard microframe >= frameNumber * period + pipeline else { return nil }
      prepare()
    }
    if !anchored, !payloads[nextPayload].isEmpty { anchor() }
    let payload = payloads[nextPayload]
    nextPayload += 1
    if nextPayload == payloads.count { framesSent += 1 }
    if payload.count > length { noteProtocolError("a packet asked for less than a payload") }
    return payload.isEmpty ? nil : payload
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    if endpoint == 0x83 {
      return notifications.isEmpty ? .nak : .data(notifications.removeFirst())
    }
    guard endpoint == 0x81, options.bulk else { return .nak }
    guard committed != nil else {
      noteProtocolError("the stream read before it was committed")
      return .nak
    }
    guard streaming, !silent else { return .nak }
    if length % 512 != 0 { noteProtocolError("a bulk transfer that is not whole packets") }
    if needsZeroLength {
      needsZeroLength = false
      return .data([])
    }
    while nextPayload >= payloads.count || payloads[nextPayload].isEmpty {
      if nextPayload < payloads.count {
        nextPayload += 1
        if nextPayload == payloads.count { framesSent += 1 }
      } else {
        prepare()
      }
    }
    if !anchored {
      // A frame's first bytes go on the bus when their capture is behind
      // the sensor pipeline, never before: the sensor exposes a frame
      // every frame interval however fast the host asks.
      guard let capture = captureTimes.last,
        clock.microseconds >= capture + UInt64(options.pipelineMicroseconds)
      else { return .nak }
      anchor()
    }
    let payload = payloads[nextPayload]
    let count = min(length, payload.count - payloadOffset)
    let part = Array(payload[payloadOffset..<payloadOffset + count])
    payloadOffset += count
    if payloadOffset == payload.count {
      // A payload shorter than the agreed size that fills its last
      // transfer is ended by an empty one.
      needsZeroLength = count == length && payload.count < options.bulkPayloadBytes
      nextPayload += 1
      payloadOffset = 0
      if nextPayload == payloads.count { framesSent += 1 }
    }
    return .data(part)
  }

  // MARK: Controls

  struct ControlModel {
    var size: Int
    var minimum: Int32
    var maximum: Int32
    var step: Int32
    var initial: Int32
    var readOnly = false
    /// No least and greatest: a flag or a set of modes.
    var plain = false
    /// The second signed 32-bit half of a paired control, when there is one.
    var secondMinimum: Int32?
    var secondMaximum: Int32?
    var secondStep: Int32?
    var secondInitial: Int32?
  }

  static let scanningMode: UInt16 = 0x0101
  static let exposureMode: UInt16 = 0x0102
  static let exposureTime: UInt16 = 0x0104
  static let iris: UInt16 = 0x0109
  static let panTilt: UInt16 = 0x010d
  /// The tilt half of the one class control, which `values` cannot carry
  /// under the same key.
  private static let panTiltTiltKey: UInt16 = 0xff0d
  static let roll: UInt16 = 0x010f
  static let privacy: UInt16 = 0x0111
  static let brightness: UInt16 = 0x0202
  static let contrast: UInt16 = 0x0203
  static let whiteBalance: UInt16 = 0x020a
  static let whiteBalanceAutomatic: UInt16 = 0x020b
  static let digitalMultiplier: UInt16 = 0x020e
  static let hueAutomatic: UInt16 = 0x0210

  static let controls: [UInt16: ControlModel] = [
    // Progressive scan.
    scanningMode: .init(size: 1, minimum: 0, maximum: 1, step: 1, initial: 1),
    // Manual and aperture priority.
    exposureMode: .init(size: 1, minimum: 1, maximum: 8, step: 0x09, initial: 8, plain: true),
    exposureTime: .init(size: 4, minimum: 1, maximum: 10_000, step: 1, initial: 156),
    iris: .init(size: 2, minimum: 100, maximum: 1100, step: 50, initial: 400),
    // Arc seconds: pan ±180 degrees by one degree, tilt ±50 by half one.
    panTilt: .init(
      size: 8, minimum: -648_000, maximum: 648_000, step: 3600, initial: 0,
      secondMinimum: -180_000, secondMaximum: 180_000, secondStep: 1800, secondInitial: 0),
    roll: .init(size: 2, minimum: -1800, maximum: 1800, step: 10, initial: 0),
    privacy: .init(size: 1, minimum: 0, maximum: 1, step: 1, initial: 0, readOnly: true, plain: true),
    brightness: .init(size: 2, minimum: -64, maximum: 64, step: 1, initial: 0),
    contrast: .init(size: 2, minimum: 0, maximum: 100, step: 5, initial: 50),
    whiteBalance: .init(size: 2, minimum: 2800, maximum: 6500, step: 10, initial: 4600),
    whiteBalanceAutomatic: .init(size: 1, minimum: 0, maximum: 1, step: 1, initial: 1, plain: true),
    digitalMultiplier: .init(size: 2, minimum: 100, maximum: 800, step: 5, initial: 100),
    hueAutomatic: .init(size: 1, minimum: 0, maximum: 1, step: 1, initial: 0, plain: true),
  ]

  /// Whether the camera holds the control itself for the moment.
  private func held(_ key: UInt16) -> Bool {
    switch key {
    case Self.exposureTime: return values[Self.exposureMode] != 1
    case Self.whiteBalance: return values[Self.whiteBalanceAutomatic] != 0
    default: return false
    }
  }

  /// The person closes or opens the shutter.
  public func setPrivacy(_ closed: Bool) {
    values[Self.privacy] = closed ? 1 : 0
    notifications.append([1, 1, 0, 0x11, 0, closed ? 1 : 0])
  }

  /// The camera's own exposure loop moves a value the host cannot see move.
  public func drift(brightness: Int32) {
    values[Self.brightness] = brightness
    notifications.append([1, 2, 0, 0x02, 0, UInt8(truncatingIfNeeded: brightness), UInt8(truncatingIfNeeded: brightness >> 8)])
  }

  /// The paired aim control as the camera holds it.
  public var panTiltPosition: (pan: Int32, tilt: Int32) {
    (values[Self.panTilt] ?? 0, values[Self.panTiltTiltKey] ?? 0)
  }

  /// The camera's own mechanism moved its aim.
  public func driftPanTilt(pan: Int32, tilt: Int32) {
    values[Self.panTilt] = pan
    values[Self.panTiltTiltKey] = tilt
    notifications.append([1, 1, 0, 0x0d, 0, 0])
  }

  public func button(_ pressed: Bool) {
    notifications.append([2, 1, 0, pressed ? 1 : 0])
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    guard setup.requestType & 0x7f == 0x21 else { return nil }
    let selector = UInt8(setup.value >> 8)
    let interface = UInt8(setup.index & 0xff)
    let entity = UInt8(setup.index >> 8)
    let reads = setup.requestType & 0x80 != 0
    if reads != (setup.request & 0x80 != 0) {
      noteProtocolError("a request whose direction is not its code's")
      return .stall
    }
    if interface == 1 { return streamRequest(setup, selector, data) }
    guard interface == 0, setup.value & 0xff == 0 else { return .stall }
    let key = UInt16(entity) << 8 | UInt16(selector)
    guard options.controls, let control = Self.controls[key] else {
      noteProtocolError("a request for a control the function does not list")
      return .stall
    }
    func bytes(_ value: Int32) -> SimulatedResponse {
      let raw = UInt32(bitPattern: value)
      return .data((0..<control.size).map { UInt8(truncatingIfNeeded: raw >> (8 * UInt32($0))) })
    }
    func pairedBytes(_ pan: Int32, _ tilt: Int32) -> SimulatedResponse {
      var data = [UInt8](repeating: 0, count: 8)
      for (component, value) in [pan, tilt].enumerated() {
        let raw = UInt32(bitPattern: value)
        for byte in 0..<4 {
          data[component * 4 + byte] = UInt8(truncatingIfNeeded: raw >> (8 * UInt32(byte)))
        }
      }
      return .data(data)
    }
    let paired = key == Self.panTilt
    switch setup.request {
    case 0x86:
      var info: UInt8 = control.readOnly ? 0x09 : 0x03
      if held(key) { info |= 0x04 }
      return .data([info])
    case 0x85: return .data([UInt8(control.size), 0])
    case 0x81:
      if paired { return pairedBytes(values[key] ?? 0, values[Self.panTiltTiltKey] ?? 0) }
      return bytes(values[key] ?? control.initial)
    case 0x87:
      if paired { return pairedBytes(control.initial, control.secondInitial ?? control.initial) }
      return bytes(control.initial)
    case 0x84:
      if paired { return pairedBytes(control.step, control.secondStep ?? control.step) }
      return bytes(control.step)
    case 0x82, 0x83:
      // A flag has no least and greatest.
      guard !control.plain else { return .stall }
      if paired {
        return setup.request == 0x82
          ? pairedBytes(control.minimum, control.secondMinimum ?? control.minimum)
          : pairedBytes(control.maximum, control.secondMaximum ?? control.maximum)
      }
      return bytes(setup.request == 0x82 ? control.minimum : control.maximum)
    case 0x01:
      guard !control.readOnly else {
        noteProtocolError("a control that cannot be set was set")
        return .stall
      }
      guard data.count == control.size, Int(setup.length) == control.size else {
        noteProtocolError("a control set with the wrong length")
        return .stall
      }
      func signed32(_ bytes: [UInt8]) -> Int32 {
        var raw: UInt32 = 0
        for (index, byte) in bytes.enumerated() { raw |= UInt32(byte) << (8 * UInt32(index)) }
        return Int32(bitPattern: raw)
      }
      if paired {
        guard let tiltMinimum = control.secondMinimum, let tiltMaximum = control.secondMaximum,
          let tiltStep = control.secondStep
        else { return .stall }
        let pan = signed32(Array(data[0..<4]))
        let tilt = signed32(Array(data[4..<8]))
        guard pan >= control.minimum, pan <= control.maximum,
          (pan - control.minimum) % control.step == 0,
          tilt >= tiltMinimum, tilt <= tiltMaximum, (tilt - tiltMinimum) % tiltStep == 0
        else {
          noteProtocolError("a paired control set to a value it does not have")
          return .stall
        }
        // Not a breach: the host cannot know before it asks.
        if held(key) { return .stall }
        values[key] = pan
        values[Self.panTiltTiltKey] = tilt
        return .ack
      }
      var raw: UInt32 = 0
      for (index, byte) in data.enumerated() { raw |= UInt32(byte) << (8 * UInt32(index)) }
      let value: Int32 = control.size == 2 ? Int32(Int16(truncatingIfNeeded: raw)) : Int32(bitPattern: raw)
      if key == Self.exposureMode {
        guard value == 1 || value == 8 else {
          noteProtocolError("an exposure mode the camera does not have")
          return .stall
        }
      } else {
        guard value >= control.minimum, value <= control.maximum,
          (value - control.minimum) % control.step == 0
        else {
          noteProtocolError("a control set to a value it does not have")
          return .stall
        }
      }
      // Not a breach: the host cannot know before it asks.
      if held(key) { return .stall }
      values[key] = value
      return .ack
    default: return .stall
    }
  }

  private func streamRequest(_ setup: SimulatedSetup, _ selector: UInt8, _ data: [UInt8])
    -> SimulatedResponse
  {
    guard setup.index >> 8 == 0, setup.value & 0xff == 0, selector >= 1, selector <= 5 else {
      return .stall
    }
    if selector >= 3 { return stillRequest(setup, selector, data) }
    switch setup.request {
    case 0x81, 0x82, 0x83, 0x87:
      return .data(selector == 2 ? committed ?? probe : probe)
    case 0x85: return .data([UInt8(probeBytes), 0])
    case 0x86: return .data([0x03])
    case 0x01:
      guard data.count == probeBytes else {
        noteProtocolError("stream parameters of the wrong length for the function's revision")
        return .stall
      }
      if selector == 1 {
        guard let mode = modes.first(where: { $0.format == data[2] && $0.frame == data[3] }) else {
          return .stall
        }
        // The nearest interval the camera has.
        let asked = word(data, 4)
        let interval = Self.intervals.min { abs(Int($0) - asked) < abs(Int($1) - asked) }!
        probe = parameters(mode, interval: interval)
        return .ack
      }
      guard Array(data[2..<8]) == Array(probe[2..<8]), Array(data[18..<26]) == Array(probe[18..<26])
      else {
        noteProtocolError("the stream committed is not the one negotiated")
        return .stall
      }
      if streaming, !options.bulk {
        noteProtocolError("the stream committed while it runs")
        return .stall
      }
      committed = data
      if options.bulk { begin() }
      return .ack
    default: return .stall
    }
  }

  /// The still image probe, commit and trigger controls (USB Video
  /// Class 1.5, sections 4.3.1.3 to 4.3.1.5): the host negotiates the
  /// still's shape, commits it, then triggers one capture. The still
  /// travels in the video stream, so the capture has no shape of its
  /// own beyond what was negotiated.
  private func stillRequest(_ setup: SimulatedSetup, _ selector: UInt8, _ data: [UInt8])
    -> SimulatedResponse
  {
    // A camera without the controls stalls them; asking is no breach.
    guard options.stillCapture else { return .stall }
    switch setup.request {
    case 0x86: return .data([0x03])
    case 0x85: return .data([UInt8(selector == 5 ? 1 : 11), 0])
    case 0x81, 0x82, 0x83, 0x87:
      switch selector {
      case 3:
        guard !stillProbe.isEmpty else { return .stall }
        return .data(stillProbe)
      case 4:
        guard let current = stillCommitted ?? (stillProbe.isEmpty ? nil : stillProbe) else {
          return .stall
        }
        return .data(current)
      default:
        return .data([triggered ? 1 : 0])
      }
    case 0x01:
      switch selector {
      case 3:
        guard data.count == 11, Int(setup.length) == 11 else {
          noteProtocolError("still parameters of the wrong length")
          return .stall
        }
        guard modes.contains(where: { $0.format == data[0] && $0.frame == data[1] }) else {
          noteProtocolError("still parameters naming no format and frame the camera has")
          return .stall
        }
        stillProbe = data
        return .ack
      case 4:
        guard data.count == 11, Int(setup.length) == 11 else {
          noteProtocolError("still parameters of the wrong length")
          return .stall
        }
        guard data == stillProbe else {
          noteProtocolError("the still committed is not the one negotiated")
          return .stall
        }
        stillCommitted = data
        return .ack
      default:
        guard data.count == 1, Int(setup.length) == 1, data[0] <= 1 else {
          noteProtocolError("a still image trigger that is no trigger")
          return .stall
        }
        if data[0] == 1 {
          guard stillCommitted != nil else {
            noteProtocolError("a still triggered before its parameters were committed")
            return .stall
          }
          triggered = true
        } else {
          triggered = false
        }
        return .ack
      }
    default: return .stall
    }
  }
}
