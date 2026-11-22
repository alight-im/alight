import LibTesseraTarwin
import TarwinABI

// LibTessera.md section 16: device streams. A stream is a ring of buffers
// shared with the kernel; a late consumer sees `overrun`, never a block.

public enum DeviceClass: UInt32, Sendable { case sensor, audioInput, audioOutput, camera, haptic }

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
    withUnsafeBytes(of: format) { raw in
      UnsafeMutableRawBufferPointer(rebasing: b[32..<96]).copyMemory(from: raw)
    }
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
  /// Lists the devices of a class the caller may open; result0 = bytes.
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
