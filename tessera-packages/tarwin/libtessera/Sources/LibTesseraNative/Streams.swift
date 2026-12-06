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

/// 96 bytes: class, device, ring geometry, flags and a 64-byte format whose
/// layout the device class defines.
public struct StreamDescriptor: Sendable {
  public var deviceClass: DeviceClass
  public var deviceId: UInt64
  public var bufferCount: UInt32
  public var bufferSize: UInt32
  public var flags: UInt32 = 0
  public var format: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
    (0, 0, 0, 0, 0, 0, 0, 0)
  public static let byteCount = 96
  public init(deviceClass: DeviceClass, deviceId: UInt64, bufferCount: UInt32, bufferSize: UInt32)
  {
    self.deviceClass = deviceClass
    self.deviceId = deviceId
    self.bufferCount = bufferCount
    self.bufferSize = bufferSize
  }
  func encode(into b: UnsafeMutableRawBufferPointer) {
    Wire.put(deviceClass.rawValue, b, 0)
    Wire.put(deviceId, b, 8)
    Wire.put(bufferCount, b, 16)
    Wire.put(bufferSize, b, 20)
    Wire.put(flags, b, 24)
    Wire.put(format.0, b, 32)
    Wire.put(format.1, b, 40)
    Wire.put(format.2, b, 48)
    Wire.put(format.3, b, 56)
    Wire.put(format.4, b, 64)
    Wire.put(format.5, b, 72)
    Wire.put(format.6, b, 80)
    Wire.put(format.7, b, 88)
  }
}

public struct StreamPacket: Equatable, Sendable {
  public var timestamp: UInt64
  public var length: UInt32
  public var flags: UInt32
  public var sequence: UInt64
  public static let byteCount = 32
  public init(timestamp: UInt64, length: UInt32, flags: UInt32 = 0, sequence: UInt64 = 0) {
    self.timestamp = timestamp
    self.length = length
    self.flags = flags
    self.sequence = sequence
  }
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

  /// Completion kind `Stream`: result0 is the Stream handle.
  public mutating func streamOpen(_ descriptor: StreamDescriptor, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    guard descriptor.bufferCount != 0, descriptor.bufferSize != 0 else {
      throw TesseraError(.invalidArgument)
    }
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
    try withRecord(StreamPacket.byteCount) { (bytes) throws(TesseraError) in
      Wire.put(packet.timestamp, bytes, 0)
      Wire.put(packet.length, bytes, 8)
      Wire.put(packet.flags, bytes, 12)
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

  public mutating func streamReconfigure(
    _ stream: Handle, descriptor: StreamDescriptor, port: Handle, key: UInt64
  ) throws(TesseraError) {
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
