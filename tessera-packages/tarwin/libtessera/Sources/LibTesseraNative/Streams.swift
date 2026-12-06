import LibTesseraTarwin
import TarwinABI

// LibTessera.md section 16: device streams. A stream is a ring of buffers
// shared with the kernel; a late consumer sees `overrun`, never a block.

public enum DeviceClass: UInt32, Sendable { case sensor, audioInput, audioOutput, camera, haptic }

/// Sensor kinds of `DeviceInfo.subKind` when `deviceClass` is `.sensor`
/// (LibTessera.md section 16.2). `significant` is the significant-motion
/// trigger; `hinge` is a fold angle.
public enum SensorKind: UInt32, Sendable {
  case accelerometer = 0
  case gyroscope = 1
  case magnetometer = 2
  case barometer = 3
  case ambientLight = 4
  case proximity = 5
  case gravity = 6
  case linearAcceleration = 7
  case rotationVector = 8
  case stepCounter = 9
  case stepDetector = 10
  case temperature = 11
  case humidity = 12
  case heartRate = 13
  case hinge = 14
  case orientation = 15
  case significant = 16
}


/// Audio sample encodings of an audio stream format (LibTessera.md section
/// 16.2). The wire values are fixed; do not reorder these cases.
public enum AudioSampleFormat: UInt32, Sendable {
  case i16 = 0
  case i24 = 1
  case i32 = 2
  case f32 = 3
}

/// Sensor sample layouts of a sensor stream format. `vector3F32` is three
/// little-endian Float32 lanes; `scalarF32` is one; `quaternionF32` is four;
/// `u64Count` is a monotonically increasing count.
public enum SensorSampleFormat: UInt32, Sendable {
  case vector3F32 = 0
  case scalarF32 = 1
  case quaternionF32 = 2
  case u64Count = 3
}

/// Haptic pattern encodings. `amplitudeF32AtHz` is one Float32 amplitude per
/// tick of the pattern rate in the same format record.
public enum HapticPatternFormat: UInt32, Sendable { case amplitudeF32AtHz = 0 }

/// The flags of a stream descriptor. `lowLatency` asks the producer for its
/// smallest practical buffer at some cost in throughput; `wakeup` allows the
/// stream to wake a suspended machine; `exclusive` asks that no second client
/// share the device while this stream exists.
public struct StreamFlags: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let lowLatency = StreamFlags(rawValue: 1 << 0)
  public static let wakeup = StreamFlags(rawValue: 1 << 1)
  public static let exclusive = StreamFlags(rawValue: 1 << 2)
  public static let all: StreamFlags = [.lowLatency, .wakeup, .exclusive]
}

/// The audio interpretation of a stream format. All rates and frame counts
/// are integers; `channelMask` bit n names channel n in the device's channel
/// order.
public struct AudioStreamFormat: Equatable, Sendable {
  public var sampleRate: UInt32
  public var channels: UInt32
  public var sampleFormat: AudioSampleFormat
  public var framesPerBuffer: UInt32
  public var channelMask: UInt64
  public init(
    sampleRate: UInt32, channels: UInt32, sampleFormat: AudioSampleFormat,
    framesPerBuffer: UInt32, channelMask: UInt64 = 0
  ) {
    self.sampleRate = sampleRate
    self.channels = channels
    self.sampleFormat = sampleFormat
    self.framesPerBuffer = framesPerBuffer
    self.channelMask = channelMask
  }
}

/// The camera interpretation of a stream format. Pixel and color-space codes
/// are the device class's published capability codes, not invented here;
/// `framesPerSecondQ16` is a fixed-point rate with sixteen fractional bits.
public struct CameraStreamFormat: Equatable, Sendable {
  public var pixelFormat: UInt32
  public var width: UInt32
  public var height: UInt32
  public var framesPerSecondQ16: UInt32
  public var colorSpace: UInt32
  public var hdrMode: UInt32
  public init(
    pixelFormat: UInt32, width: UInt32, height: UInt32, framesPerSecondQ16: UInt32,
    colorSpace: UInt32 = 0, hdrMode: UInt32 = 0
  ) {
    self.pixelFormat = pixelFormat
    self.width = width
    self.height = height
    self.framesPerSecondQ16 = framesPerSecondQ16
    self.colorSpace = colorSpace
    self.hdrMode = hdrMode
  }
}

/// The sensor interpretation of a stream format. `maxReportLatency` is in
/// nanoseconds and bounds how long samples may remain in the producer before
/// they are delivered when the machine can batch them.
public struct SensorStreamFormat: Equatable, Sendable {
  public var rateHz: UInt32
  public var maxReportLatency: UInt64
  public var sampleFormat: SensorSampleFormat
  public init(rateHz: UInt32, maxReportLatency: UInt64, sampleFormat: SensorSampleFormat) {
    self.rateHz = rateHz
    self.maxReportLatency = maxReportLatency
    self.sampleFormat = sampleFormat
  }
}

/// The haptic interpretation of a stream format.
public struct HapticStreamFormat: Equatable, Sendable {
  public var patternFormat: HapticPatternFormat
  public var rateHz: UInt32
  public init(patternFormat: HapticPatternFormat, rateHz: UInt32) {
    self.patternFormat = patternFormat
    self.rateHz = rateHz
  }
}

/// The eight little-endian words of a stream format's 64-byte wire area.
public typealias StreamFormatWords = (
  UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
)

/// The class-defined format carried in bytes 32...95 of a stream descriptor.
///
/// LibTessera.md section 16.2 packs every class's fields into one fixed
/// 64-byte record rather than making each class reinterpret byte zero:
/// audio occupies bytes 0...23, camera bytes 24...47, the shared rate field
/// byte 48, the sensor and haptic encodings bytes 52 and 54, and the sensor
/// report-latency bytes 56...63. This type keeps those bytes in their packed
/// little-endian wire order and offers typed constructors and projections for
/// the four device classes. `rawWords` remains public for a device-specific
/// extension negotiated out of band; the typed projections return nil when
/// any enumerant in the fixed record is outside this train's encoding, the
/// same canonical validation the LibTessera descriptor reader performs.
public struct StreamFormat: Equatable, Sendable {
  public var rawWords: StreamFormatWords

  public init(rawWords: StreamFormatWords = (0, 0, 0, 0, 0, 0, 0, 0)) {
    self.rawWords = rawWords
  }

  public static func == (left: StreamFormat, right: StreamFormat) -> Bool {
    left.rawWords.0 == right.rawWords.0 && left.rawWords.1 == right.rawWords.1
      && left.rawWords.2 == right.rawWords.2 && left.rawWords.3 == right.rawWords.3
      && left.rawWords.4 == right.rawWords.4 && left.rawWords.5 == right.rawWords.5
      && left.rawWords.6 == right.rawWords.6 && left.rawWords.7 == right.rawWords.7
  }

  private static func word(_ words: StreamFormatWords, _ index: Int) -> UInt64 {
    switch index {
    case 0: return words.0
    case 1: return words.1
    case 2: return words.2
    case 3: return words.3
    case 4: return words.4
    case 5: return words.5
    case 6: return words.6
    default: return words.7
    }
  }

  private static func replacingWord(
    _ words: StreamFormatWords, at index: Int, with value: UInt64
  ) -> StreamFormatWords {
    var copy = words
    switch index {
    case 0: copy.0 = value
    case 1: copy.1 = value
    case 2: copy.2 = value
    case 3: copy.3 = value
    case 4: copy.4 = value
    case 5: copy.5 = value
    case 6: copy.6 = value
    default: copy.7 = value
    }
    return copy
  }

  /// Reads the 32-bit field whose first byte is `byteOffset` in a packed
  /// little-endian image. The value is an integer bit pattern, so this is the
  /// same on every host endianness.
  private static func u32(_ words: StreamFormatWords, at byteOffset: Int) -> UInt32 {
    let shift = UInt64((byteOffset & 7) * 8)
    return UInt32(truncatingIfNeeded: word(words, byteOffset / 8) >> shift)
  }

  private static func settingU32(
    _ value: UInt32, at byteOffset: Int, in words: StreamFormatWords
  ) -> StreamFormatWords {
    let shift = UInt64((byteOffset & 7) * 8)
    let mask = UInt64(0xffff_ffff) << shift
    let index = byteOffset / 8
    let merged = (word(words, index) & ~mask) | (UInt64(value) << shift)
    return replacingWord(words, at: index, with: merged)
  }

  /// Reads the 16-bit field whose first byte is `byteOffset`. The wire format
  /// uses this width only for the sensor and haptic enumerants at bytes 52
  /// and 54, both inside word 6.
  private static func u16(_ words: StreamFormatWords, at byteOffset: Int) -> UInt16 {
    let shift = UInt64((byteOffset & 7) * 8)
    return UInt16(truncatingIfNeeded: word(words, byteOffset / 8) >> shift)
  }

  private static func settingU16(
    _ value: UInt16, at byteOffset: Int, in words: StreamFormatWords
  ) -> StreamFormatWords {
    let shift = UInt64((byteOffset & 7) * 8)
    let mask = UInt64(0xffff) << shift
    let index = byteOffset / 8
    let merged = (word(words, index) & ~mask) | (UInt64(value) << shift)
    return replacingWord(words, at: index, with: merged)
  }

  /// Every enumerant field exists in the fixed record even when the stream's
  /// class does not use it. As in the LibTessera descriptor reader, a value
  /// this train does not define makes the record noncanonical rather than
  /// being silently masked out.
  private var hasCanonicalEnumerants: Bool {
    AudioSampleFormat(rawValue: Self.u32(rawWords, at: 8)) != nil
      && SensorSampleFormat(rawValue: UInt32(Self.u16(rawWords, at: 52))) != nil
      && HapticPatternFormat(rawValue: UInt32(Self.u16(rawWords, at: 54))) != nil
  }

  /// Encodes the audio fields at their wire offsets 0...23 and leaves every
  /// other class field zero, which is each unused enumerant's first defined
  /// value.
  public init(audio format: AudioStreamFormat) {
    var words: StreamFormatWords = (0, 0, 0, 0, 0, 0, 0, 0)
    words = Self.settingU32(format.sampleRate, at: 0, in: words)
    words = Self.settingU32(format.channels, at: 4, in: words)
    words = Self.settingU32(format.sampleFormat.rawValue, at: 8, in: words)
    words = Self.settingU32(format.framesPerBuffer, at: 12, in: words)
    words = Self.replacingWord(words, at: 2, with: format.channelMask)
    rawWords = words
  }

  /// The audio projection, or nil when the fixed record's enumerants are not
  /// canonical.
  public func decodeAudio() -> AudioStreamFormat? {
    guard hasCanonicalEnumerants,
      let encoding = AudioSampleFormat(rawValue: Self.u32(rawWords, at: 8))
    else { return nil }
    return AudioStreamFormat(
      sampleRate: Self.u32(rawWords, at: 0), channels: Self.u32(rawWords, at: 4),
      sampleFormat: encoding, framesPerBuffer: Self.u32(rawWords, at: 12),
      channelMask: rawWords.2)
  }

  /// Encodes the camera fields at their wire offsets 24...47 and leaves
  /// every other class field zero.
  public init(camera format: CameraStreamFormat) {
    var words: StreamFormatWords = (0, 0, 0, 0, 0, 0, 0, 0)
    words = Self.settingU32(format.pixelFormat, at: 24, in: words)
    words = Self.settingU32(format.width, at: 28, in: words)
    words = Self.settingU32(format.height, at: 32, in: words)
    words = Self.settingU32(format.framesPerSecondQ16, at: 36, in: words)
    words = Self.settingU32(format.colorSpace, at: 40, in: words)
    words = Self.settingU32(format.hdrMode, at: 44, in: words)
    rawWords = words
  }

  /// The camera projection, or nil when the fixed record's enumerants are
  /// not canonical.
  public func decodeCamera() -> CameraStreamFormat? {
    guard hasCanonicalEnumerants else { return nil }
    return CameraStreamFormat(
      pixelFormat: Self.u32(rawWords, at: 24), width: Self.u32(rawWords, at: 28),
      height: Self.u32(rawWords, at: 32), framesPerSecondQ16: Self.u32(rawWords, at: 36),
      colorSpace: Self.u32(rawWords, at: 40), hdrMode: Self.u32(rawWords, at: 44))
  }

  /// Encodes the sensor fields at their wire offsets: rate at byte 48, the
  /// 16-bit sample-layout encoding at byte 52 and the report latency at
  /// bytes 56...63.
  public init(sensor format: SensorStreamFormat) {
    var words: StreamFormatWords = (0, 0, 0, 0, 0, 0, 0, 0)
    words = Self.settingU32(format.rateHz, at: 48, in: words)
    words = Self.settingU16(UInt16(format.sampleFormat.rawValue), at: 52, in: words)
    words = Self.replacingWord(words, at: 7, with: format.maxReportLatency)
    rawWords = words
  }

  /// The sensor projection, or nil when the fixed record's enumerants are
  /// not canonical.
  public func decodeSensor() -> SensorStreamFormat? {
    guard hasCanonicalEnumerants,
      let sampleFormat = SensorSampleFormat(rawValue: UInt32(Self.u16(rawWords, at: 52)))
    else { return nil }
    return SensorStreamFormat(
      rateHz: Self.u32(rawWords, at: 48), maxReportLatency: rawWords.7,
      sampleFormat: sampleFormat)
  }

  /// Encodes the haptic fields at their wire offsets: the shared rate at
  /// byte 48 and the 16-bit pattern encoding at byte 54.
  public init(haptic format: HapticStreamFormat) {
    var words: StreamFormatWords = (0, 0, 0, 0, 0, 0, 0, 0)
    words = Self.settingU32(format.rateHz, at: 48, in: words)
    words = Self.settingU16(UInt16(format.patternFormat.rawValue), at: 54, in: words)
    rawWords = words
  }

  /// The haptic projection, or nil when the fixed record's enumerants are
  /// not canonical.
  public func decodeHaptic() -> HapticStreamFormat? {
    guard hasCanonicalEnumerants,
      let patternFormat = HapticPatternFormat(rawValue: UInt32(Self.u16(rawWords, at: 54)))
    else { return nil }
    return HapticStreamFormat(patternFormat: patternFormat, rateHz: Self.u32(rawWords, at: 48))
  }
}

/// The flags of a `DeviceInfo` record.
public struct DeviceInfoFlags: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let `default` = DeviceInfoFlags(rawValue: 1 << 0)
  public static let removable = DeviceInfoFlags(rawValue: 1 << 1)
  public static let wakeCapable = DeviceInfoFlags(rawValue: 1 << 2)
}

/// One device returned by `Device.list` (LibTessera.md section 16.2). The
/// name, vendor and capability bytes borrow the listing buffer; they are not
/// copied. `subKind` is class-specific: a `SensorKind` for sensors, an audio
/// role for audio devices and a camera facing for cameras.
public struct DeviceInfo {
  public let deviceId: UInt64
  public let deviceClass: DeviceClass
  public let subKind: UInt32
  public let name: UnsafeRawBufferPointer
  public let vendor: UnsafeRawBufferPointer
  public let capabilities: UnsafeRawBufferPointer
  public let flags: DeviceInfoFlags

  /// The smallest encoding of one record: fixed fields, three empty
  /// variable-field counts and final alignment.
  static let minimumByteCount = 48

  init(cursor: inout WireValueCursor) throws(TesseraError) {
    deviceId = try cursor.integer()
    let classWord: UInt32 = try cursor.integer()
    guard let deviceClass = DeviceClass(rawValue: classWord) else {
      throw TesseraError(.invalidArgument)
    }
    self.deviceClass = deviceClass
    subKind = try cursor.integer()
    name = try cursor.fieldBytes(utf8: true)
    vendor = try cursor.fieldBytes(utf8: true)
    capabilities = try cursor.fieldBytes()
    let flagWord: UInt32 = try cursor.integer()
    flags = DeviceInfoFlags(rawValue: flagWord)
    try cursor.align()
  }
}

/// Walks the `Vector<DeviceInfo>` a `Device.list` completion wrote. Each
/// record is validated and decoded once, as it is reached; reaching the end
/// also validates the vector's trailing padding and exact length. The walk
/// never allocates and never reads outside the buffer. Because records are
/// variable-length, iteration is sequential; `count` answers the number of
/// records without materializing them.
public struct DeviceInfoList {
  public let count: Int
  private var cursor: WireValueCursor
  private var returned = 0

  public init(wire bytes: UnsafeRawBufferPointer) throws(TesseraError) {
    var cursor = WireValueCursor(bytes)
    count = try cursor.beginVector(minimumElementSize: DeviceInfo.minimumByteCount)
    self.cursor = cursor
  }

  public mutating func next() throws(TesseraError) -> DeviceInfo? {
    guard returned < count else {
      try cursor.align()
      guard cursor.atEnd else { throw TesseraError(.invalidArgument) }
      return nil
    }
    let info = try DeviceInfo(cursor: &cursor)
    returned += 1
    return info
  }
}

/// 96 bytes: class, device, ring geometry, flags and the class-defined
/// 64-byte format of `StreamFormat`.
///
/// In `streamOpen` and `streamReconfigure`, `bufferSize` of zero asks the
/// device to compute the smallest buffer that fits `format`; the completion
/// reports the size and count actually negotiated. The train-private
/// `streamCreate` call is different: it creates the real ring, so its
/// descriptor must already carry the nonzero negotiated size.
public struct StreamDescriptor: Sendable {
  public var deviceClass: DeviceClass
  public var deviceId: UInt64
  public var bufferCount: UInt32
  public var bufferSize: UInt32
  public var flags: StreamFlags = []
  public var format = StreamFormat()
  public static let byteCount = 96
  public init(deviceClass: DeviceClass, deviceId: UInt64, bufferCount: UInt32, bufferSize: UInt32)
  {
    self.deviceClass = deviceClass
    self.deviceId = deviceId
    self.bufferCount = bufferCount
    self.bufferSize = bufferSize
  }

  /// The largest buffer size a stream descriptor may carry. This is the
  /// LibTessera contract's fixed 64 MiB ceiling, not a device capability;
  /// smaller or larger usable sizes remain the producer's negotiation.
  public static let maximumBufferSize: UInt32 = 64 * 1024 * 1024

  /// A client-side negotiation shape is impossible when its ring count is
  /// outside the architecture's 2...32 slots, it names a flag this train
  /// does not define, or its requested size passes the fixed stream ceiling.
  /// Whether a size within that ceiling, the format and the device are
  /// usable is the producer's negotiation, not a caller-side refusal.
  var requestShapeError: TesseraError? {
    if !(2...32).contains(bufferCount) || flags.rawValue & ~StreamFlags.all.rawValue != 0 {
      return TesseraError(.invalidArgument)
    }
    if bufferSize > Self.maximumBufferSize { return TesseraError(.outOfRange) }
    return nil
  }

  /// Throws the exact shape error of a client negotiation request. In
  /// particular an over-ceiling byte count is `outOfRange`, not the generic
  /// malformed-argument failure of an impossible ring count or flag.
  func validateRequestShape() throws(TesseraError) {
    if let error = requestShapeError { throw error }
  }

  /// A device-end creation shape additionally needs the negotiated nonzero
  /// buffer size, because it is the shape of the ring itself.
  var ringShapeError: TesseraError? {
    if bufferSize == 0 { return TesseraError(.invalidArgument) }
    return requestShapeError
  }

  /// Throws the exact shape error of a device-end ring creation or
  /// reconfiguration answer.
  func validateRingShape() throws(TesseraError) {
    if let error = ringShapeError { throw error }
  }

  func encode(into b: UnsafeMutableRawBufferPointer) {
    Wire.put(deviceClass.rawValue, b, 0)
    Wire.put(deviceId, b, 8)
    Wire.put(bufferCount, b, 16)
    Wire.put(bufferSize, b, 20)
    Wire.put(flags.rawValue, b, 24)
    Wire.put(format.rawWords.0, b, 32)
    Wire.put(format.rawWords.1, b, 40)
    Wire.put(format.rawWords.2, b, 48)
    Wire.put(format.rawWords.3, b, 56)
    Wire.put(format.rawWords.4, b, 64)
    Wire.put(format.rawWords.5, b, 72)
    Wire.put(format.rawWords.6, b, 80)
    Wire.put(format.rawWords.7, b, 88)
  }
}


/// Metadata flags of a `StreamPacket` (LibTessera.md section 16.2).
/// `discontinuity` marks a timestamp or signal discontinuity before this
/// buffer; `endOfStream` is the producer's final buffer; `keyframe` marks a
/// camera compressed-buffer boundary; `silence` marks audio the producer has
/// already determined to be silence.
public struct StreamPacketFlags: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  public static let discontinuity = StreamPacketFlags(rawValue: 1 << 0)
  public static let endOfStream = StreamPacketFlags(rawValue: 1 << 1)
  public static let keyframe = StreamPacketFlags(rawValue: 1 << 2)
  public static let silence = StreamPacketFlags(rawValue: 1 << 3)
  public static let all: StreamPacketFlags = [
    .discontinuity, .endOfStream, .keyframe, .silence,
  ]
}

/// What a successful `Stream.open` completion negotiated. The handle is the
/// client end of the stream; the size and count describe the ring actually
/// created, which may differ from the request.
public struct OpenedStream: Equatable, Sendable {
  public var stream: Handle
  public var bufferSize: UInt32
  public var bufferCount: UInt32
  public init(stream: Handle, bufferSize: UInt32, bufferCount: UInt32) {
    self.stream = stream
    self.bufferSize = bufferSize
    self.bufferCount = bufferCount
  }
}

extension Completion {
  /// Interprets this completion as the answer to `Stream.open`: throws the
  /// completion's error, else returns its handle and negotiated geometry
  /// (LibTessera.md section 16.3). The caller keys the wait and therefore
  /// knows which operation this completion belongs to; the record itself
  /// carries only the Stream completion kind.
  public func openedStream() throws(TesseraError) -> OpenedStream {
    _ = try get()
    return OpenedStream(
      stream: Handle(raw: result0), bufferSize: UInt32(truncatingIfNeeded: result1),
      bufferCount: UInt32(truncatingIfNeeded: aux))
  }
}

public struct StreamPacket: Equatable, Sendable {
  public var timestamp: UInt64
  public var length: UInt32
  public var flags: StreamPacketFlags
  public var sequence: UInt64
  public static let byteCount = 32
  public init(
    timestamp: UInt64, length: UInt32, flags: StreamPacketFlags = [], sequence: UInt64 = 0
  ) {
    self.timestamp = timestamp
    self.length = length
    self.flags = flags
    self.sequence = sequence
  }

  /// The four flag bits this train defines; metadata bits outside them are
  /// reserved in the fixed packet record.
  var hasValidFlags: Bool { flags.rawValue & ~StreamPacketFlags.all.rawValue == 0 }
}

extension LibTessera {
  /// Lists the devices of a class the caller may open; result0 = bytes. Decode
  /// the written prefix with `DeviceInfoList`.
  public mutating func deviceList(
    _ deviceClass: DeviceClass, out: UnsafeMutableRawBufferPointer, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.deviceList, UInt64(deviceClass.rawValue), address(out.baseAddress),
      UInt64(out.count), port.raw, key)
  }

  /// Asks the Devices service to open a stream. Completion kind `Stream`:
  /// result0 is the Stream handle, result1 the negotiated buffer size and
  /// aux the negotiated buffer count. A descriptor buffer count outside
  /// 2...32, or a flag outside this train's three defined flags, is refused
  /// without entering the kernel; a zero requested buffer size is valid and
  /// asks the device to compute it from `format`.
  public mutating func streamOpen(_ descriptor: StreamDescriptor, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    try descriptor.validateRequestShape()
    try withRecord(StreamDescriptor.byteCount) { (bytes) throws(TesseraError) in
      descriptor.encode(into: bytes)
      _ = try call(TarwinCall.streamOpen, address(bytes.baseAddress), port.raw, key)
    }
  }

  /// The Memory object behind ring slot `index`.
  public mutating func streamBuffer(_ stream: Handle, index: UInt32) throws(TesseraError)
    -> Handle
  {
    Handle(raw: try call(TarwinCall.streamBuffer, stream.raw, UInt64(index)).first)
  }

  /// Hands slot `index` to the device (output) or back to it (input). The
  /// completion reports the packet actually transferred.
  public mutating func streamEnqueue(
    _ stream: Handle, index: UInt32, packet: StreamPacket, port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard packet.hasValidFlags else { throw TesseraError(.invalidArgument) }
    try withRecord(StreamPacket.byteCount) { (bytes) throws(TesseraError) in
      Wire.put(packet.timestamp, bytes, 0)
      Wire.put(packet.length, bytes, 8)
      Wire.put(packet.flags.rawValue, bytes, 12)
      Wire.put(packet.sequence, bytes, 16)
      _ = try call(
        TarwinCall.streamEnqueue, stream.raw, UInt64(index), address(bytes.baseAddress), port.raw,
        key)
    }
  }

  public mutating func streamStart(_ stream: Handle, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.streamStart, stream.raw, port.raw, key)
  }

  public mutating func streamStop(_ stream: Handle, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.streamStop, stream.raw, port.raw, key)
  }

  /// Drops every queued packet; each pending enqueue completes `Cancelled`.
  public mutating func streamFlush(_ stream: Handle, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.streamFlush, stream.raw, port.raw, key)
  }

  /// Asks for a new ring and format while the stream is stopped. The same
  /// caller-side shape rules as `streamOpen` apply; the producer answers the
  /// request or refuses it with its own error.
  public mutating func streamReconfigure(
    _ stream: Handle, descriptor: StreamDescriptor, port: Handle, key: UInt64
  ) throws(TesseraError) {
    try descriptor.validateRequestShape()
    try withRecord(StreamDescriptor.byteCount) { (bytes) throws(TesseraError) in
      descriptor.encode(into: bytes)
      _ = try call(
        TarwinCall.streamReconfigure, stream.raw, address(bytes.baseAddress), port.raw, key)
    }
  }

  /// A class-defined control request; result0 = bytes written to `out`.
  public mutating func streamControl(
    _ stream: Handle, request: UInt32, in input: UnsafeRawBufferPointer,
    out: UnsafeMutableRawBufferPointer, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try callWide(
      TarwinCall.streamControl, count: 8,
      (
        stream.raw, UInt64(request), address(input.baseAddress), UInt64(input.count),
        address(out.baseAddress), UInt64(out.count), port.raw, key, 0, 0, 0, 0
      ))
  }
}
