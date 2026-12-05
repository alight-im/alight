// The fixed memory a debug capability engine works in. One contiguous,
// physically contiguous block the controller can reach by DMA, carved into
// the context, the event ring with its segment table, the two transfer
// rings, the string descriptors and the data slots. The carve is the same
// on every machine so a composition can size its reservation once.

/// One contiguous block of DMA memory as the composition mapped it: the
/// CPU's writable view and the base address the controller uses. On a
/// machine still under the debug image these are the same memory; the
/// engine never copies between them, it only reads and writes the CPU view
/// and programs device addresses.
public struct UsbDebugMemory {
  /// Byte offsets inside the block. Every region is 64-byte aligned and
  /// the block is one contiguous physical run.
  public static let contextOffset = 0x0000
  public static let contextBytes = 256
  public static let erstOffset = 0x0100
  public static let eventRingOffset = 0x0140
  public static let outRingOffset = 0x0540
  public static let inRingOffset = 0x0940
  public static let stringsOffset = 0x0d40
  public static let stringsBytes = 1024
  public static let receiveOffset = 0x1140
  public static let transmitOffset = 0x2140
  /// The whole block.
  public static let requiredBytes = 0x3140

  /// Transfer rings carry 64 entries each, the last a link back to the
  /// start; the event ring is one segment of 64 entries with no link, its
  /// size told to the hardware through the segment table.
  public static let ringEntries = 64
  /// Data slots: four receive slots of one maximum-size transfer each and
  /// a 4 KiB transmit run the engine posts in maximum-packet pieces.
  public static let receiveSlots = 4
  public static let slotBytes = 1024
  public static let transmitBytes = 4096

  /// The CPU's view of the block.
  public let bytes: UnsafeMutableRawBufferPointer
  /// The address the controller DMAs the block at.
  public let deviceBase: UInt64

  /// Nil when the block is not the carve: too small, or neither
  /// 64-byte-aligned in its CPU view nor in its device address.
  public init?(bytes: UnsafeMutableRawBufferPointer, deviceBase: UInt64) {
    guard bytes.count >= Self.requiredBytes, let base = bytes.baseAddress,
      UInt(bitPattern: base) & 63 == 0, deviceBase & 63 == 0
    else { return nil }
    self.bytes = bytes
    self.deviceBase = deviceBase
  }

  func pointer(_ offset: Int) -> UnsafeMutableRawPointer {
    bytes.baseAddress.unsafelyUnwrapped + offset
  }

  public func deviceAddress(_ offset: Int) -> UInt64 { deviceBase + UInt64(offset) }

  func load8(_ offset: Int) -> UInt8 { pointer(offset).load(as: UInt8.self) }

  func load32(_ offset: Int) -> UInt32 {
    let p = pointer(offset)
    var out: UInt32 = 0
    for i in 0..<4 { out |= UInt32(p.load(fromByteOffset: i, as: UInt8.self)) << UInt32(i * 8) }
    return out
  }

  func store8(_ offset: Int, _ value: UInt8) {
    pointer(offset).storeBytes(of: value, as: UInt8.self)
  }

  func store32(_ offset: Int, _ value: UInt32) {
    let p = pointer(offset)
    for i in 0..<4 {
      p.storeBytes(of: UInt8(truncatingIfNeeded: value >> UInt32(i * 8)), toByteOffset: i, as: UInt8.self)
    }
  }

  func store64(_ offset: Int, _ value: UInt64) {
    store32(offset, UInt32(truncatingIfNeeded: value))
    store32(offset + 4, UInt32(truncatingIfNeeded: value >> 32))
  }

  func zero(_ offset: Int, count: Int) {
    pointer(offset).initializeMemory(as: UInt8.self, repeating: 0, count: count)
  }

  func copyBytes(from source: UnsafeRawPointer, count: Int, to offset: Int) {
    pointer(offset).copyMemory(from: source, byteCount: count)
  }

  /// Writes a USB string descriptor: length and type bytes, then the text
  /// as UTF-16 little-endian, truncated to what a one-byte length covers.
  /// Only scalars in the basic plane are written; a debug device name has
  /// no need of the rest. Returns the descriptor's length.
  @discardableResult
  func writeStringDescriptor(_ offset: Int, text: String, type: UInt8) -> Int {
    let p = pointer(offset)
    var written = 0
    for scalar in text.unicodeScalars where scalar.value < 0x10000 {
      if 2 + written + 2 > 255 { break }
      p.storeBytes(of: UInt8(truncatingIfNeeded: scalar.value), toByteOffset: 2 + written, as: UInt8.self)
      p.storeBytes(
        of: UInt8(truncatingIfNeeded: scalar.value >> 8), toByteOffset: 3 + written, as: UInt8.self)
      written += 2
    }
    p.storeBytes(of: UInt8(truncatingIfNeeded: 2 + written), toByteOffset: 0, as: UInt8.self)
    p.storeBytes(of: type, toByteOffset: 1, as: UInt8.self)
    return 2 + written
  }

  /// Writes the language-id descriptor naming US English only.
  @discardableResult
  func writeLanguageDescriptor(_ offset: Int) -> Int {
    let p = pointer(offset)
    p.storeBytes(of: 4, toByteOffset: 0, as: UInt8.self)
    p.storeBytes(of: 3, toByteOffset: 1, as: UInt8.self)
    p.storeBytes(of: 0x09, toByteOffset: 2, as: UInt8.self)
    p.storeBytes(of: 0x04, toByteOffset: 3, as: UInt8.self)
    return 4
  }
}
