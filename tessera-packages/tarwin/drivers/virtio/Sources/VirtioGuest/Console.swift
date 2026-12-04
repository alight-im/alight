/// Single-port virtio-console device-level evidence: feature negotiation,
/// the generation-consistent configuration snapshot and the emergency-write
/// register path (virtio 1.3 §5.3). This driver owns exactly port zero —
/// queue 0 toward the guest, queue 1 away from it — so it never acknowledges
/// VIRTIO_CONSOLE_F_MULTIPORT: a device offering ports beyond the first
/// keeps them all to itself rather than having input silently dropped.
///
/// VIRTIO_CONSOLE_F_SIZE: the configuration's cols/rows carry the console's
/// dimensions.
public let virtioConsoleSizeFeature: UInt64 = 1
/// VIRTIO_CONSOLE_F_MULTIPORT: the device multiplexes several ports over
/// added queue pairs behind a control queue. Never acknowledged here.
public let virtioConsoleMultiportFeature: UInt64 = 1 << 1
/// VIRTIO_CONSOLE_F_EMERG_WRITE: the configuration's emerg_wr register takes
/// one output byte per write without any queue.
public let virtioConsoleEmergencyWriteFeature: UInt64 = 1 << 2

/// The console feature mask against one concrete offer. Transport and
/// reserved bits are never acknowledged; MULTIPORT never is, because this
/// driver implements exactly the single default port and acknowledging the
/// feature would contractually bind queue pairs and a control queue it does
/// not create.
public func virtioConsoleDeviceBits() -> UInt64 {
  virtioConsoleSizeFeature | virtioConsoleEmergencyWriteFeature
}

/// The console dimensions a SIZE-negotiated snapshot carried. Zero columns
/// or rows mean the device does not know them; they are evidence, never a
/// refusal.
public struct ConsoleSize: Equatable, Sendable {
  public let columns: UInt16
  public let rows: UInt16

  public init(columns: UInt16, rows: UInt16) {
    self.columns = columns
    self.rows = rows
  }
}

/// One consistent read of the console device configuration (§5.3.4). The
/// layout is cols:u16@0, rows:u16@2, max_nr_ports:u32@4, emerg_wr:u32@8;
/// only cols/rows are contractually meaningful to this driver, and only
/// when SIZE was negotiated — without the feature the bytes are never read.
/// max_nr_ports is meaningless without MULTIPORT, which is never
/// acknowledged, and emerg_wr is a write-only register, so neither is ever
/// read back.
public struct ConsoleConfiguration: Equatable {
  /// The console dimensions when SIZE was negotiated, absent otherwise.
  public let size: ConsoleSize?
  /// Whether the emergency-write register path was negotiated.
  public let emergencyWrite: Bool

  public init(size: ConsoleSize?, emergencyWrite: Bool) {
    self.size = size
    self.emergencyWrite = emergencyWrite
  }

  /// Read a generation-consistent snapshot. `configBytes` is the exact
  /// length of the device-specific configuration window the transport
  /// exposed; with SIZE negotiated a window shorter than the rows field is
  /// malformed, because the feature contracts those bytes to exist. Call
  /// again after a configuration-change notification, while registration
  /// and new submissions are stopped.
  public static func snapshot(
    features: UInt64, configBytes: UInt64, generation: () -> UInt32, read: (Int) -> UInt8
  ) -> Self? {
    let sized = features & virtioConsoleSizeFeature != 0
    if sized {
      guard configBytes >= 4 else { return nil }
    }
    func le16(_ offset: Int) -> UInt16 {
      UInt16(read(offset)) | UInt16(read(offset + 1)) << 8
    }
    for _ in 0..<8 {
      let before = generation()
      var size: ConsoleSize?
      if sized {
        size = ConsoleSize(columns: le16(0), rows: le16(2))
      }
      guard generation() == before else { continue }
      return Self(size: size, emergencyWrite: features & virtioConsoleEmergencyWriteFeature != 0)
    }
    return nil
  }
}

/// The architected queue assignment of the single default port (§5.3.2):
/// receive queue 0 carries input toward the guest and transmit queue 1
/// carries output away from it. A multiport device's further queue pairs —
/// control queues at 2 and 3, ports at 4 and beyond — do not exist here
/// because MULTIPORT is never acknowledged.
public enum ConsoleQueues {
  public static let receive = 0
  public static let transmit = 1
}

/// Serialized owner of the emergency-write register. Each output byte is one
/// 32-bit store to emerg_wr at configuration offset 8 (§5.3.5.1: the write
/// is non-blocking and exactly the low byte is emitted), so a byte sequence
/// reaches the console in exactly the order this owner wrote it — the MMIO
/// store completes the write before the next begins. The path exists for
/// output when the queue machinery cannot be trusted: before initialization,
/// after a device break, or from the panic path whose owner has already
/// stopped the queues. It is never a fast path beside live transmit queue
/// use: bytes written here would interleave with queued output, which the
/// emergency user accepts because the alternative is no output at all.
///
/// `ConsoleEmergencyWriter` is constructed only against a negotiated
/// EMERG_WRITE feature; a device that did not offer it has no such register
/// and a write would land in unrelated configuration bytes.
public struct ConsoleEmergencyWriter: Sendable {
  private var written: UInt64 = 0

  public init?(features: UInt64) {
    guard features & virtioConsoleEmergencyWriteFeature != 0 else { return nil }
  }

  /// Bytes this owner has emitted since construction.
  public var count: UInt64 { written }

  /// Emit one byte. `store` performs one 32-bit configuration write at the
  /// given byte offset; it is called exactly once per byte, at offset 8,
  /// with the byte in the low eight bits and the rest zero. A false result
  /// from the store leaves the byte unwritten and stops nothing: the caller
  /// may retry the same byte, and no byte is ever written twice by this
  /// owner because a failed store does not advance the count.
  @discardableResult
  public mutating func writeByte(_ byte: UInt8, store: (Int, UInt32) -> Bool) -> Bool {
    guard store(8, UInt32(byte)) else { return false }
    written += 1
    return true
  }

  /// Emit a byte sequence in order, stopping at the first refused store.
  /// Returns the number of bytes written; the caller owns any retry or
  /// truncation decision.
  @discardableResult
  public mutating func write(_ bytes: some Sequence<UInt8>, store: (Int, UInt32) -> Bool) -> Int {
    var done = 0
    for byte in bytes {
      guard writeByte(byte, store: store) else { break }
      done += 1
    }
    return done
  }
}
