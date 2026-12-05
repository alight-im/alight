#if os(macOS)
import Darwin
#else
import Glibc
#endif

/// CRC-32 (IEEE 802.3, reflected) for the hosted atomic journal. The table
/// is generated rather than embedded so the constant cannot drift from the
/// polynomial it names.
enum HostedCRC32 {
  static let table: [UInt32] = (0..<256).map { index in
    var crc = UInt32(index)
    for _ in 0..<8 {
      crc = crc & 1 != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
    }
    return crc
  }

  static func checksum(_ bytes: UnsafeRawBufferPointer, seed: UInt32 = 0) -> UInt32 {
    var crc = ~seed
    for offset in 0..<bytes.count {
      crc = table[Int((crc ^ UInt32(bytes[offset])) & 0xFF)] ^ (crc >> 8)
    }
    return ~crc
  }
}

/// The write-ahead journal backing hosted atomic write units. One journal
/// file sits beside the disk image at `<image>.journal` and holds exactly
/// one outstanding transaction: header block 0 followed by `atomicUnit`
/// data blocks. The final block is an identity trailer written once at
/// creation or migration; because the transaction header is deliberately
/// rewriteable and may tear, the trailer is what authenticates the sidecar
/// as this format at open. A raw image stays mountable byte-for-byte; the
/// journal is host-internal crash-consistency state, never guest-visible
/// data.
///
/// Header layout, little endian, inside one 4096-byte block:
/// - 0: magic u32 `TBJ1` (0x314A4254) and format version u32 1
/// - 8: atomic unit in blocks u32, state u32 (0 clean, 1 committed)
/// - 16: target LBA u64, generation u64
/// - 32: CRC-32 of the whole data area, then CRC-32 of header bytes [0, 36)
///
/// Identity-trailer layout, little endian, inside the final 4096-byte block:
/// - 0: magic u32 `TBJ2` (0x324A4254) and format version u32 2
/// - 8: atomic unit in blocks u32, then a zero u32
/// - 16: CRC-32 of identity bytes [0, 16); every later byte is zero
///
/// The protocol order is write data, sync, write the committed header, sync,
/// copy into the image, sync the image, then write the clean header. Replay
/// is an idempotent copy of one whole unit: in an identified journal a
/// header whose CRC does not validate is a torn commit or a torn clear and
/// is clean either way, because the clear is written only after the image
/// copy is durable. Version-1 journals had no identity trailer; one is
/// admitted only through its intact checksummed header, replayed if
/// necessary and then extended with the trailer; an interrupted extension
/// is authenticated by the same untouched header and retried.
enum HostedAtomicJournal {
  static let magic: UInt32 = 0x314A_4254
  static let version: UInt32 = 1
  static let identityMagic: UInt32 = 0x324A_4254
  static let identityVersion: UInt32 = 2
  static let clean: UInt32 = 0
  static let committed: UInt32 = 1
  /// Hosted atomic units are bounded so one transaction's staging stays a
  /// small, fixed cost next to the image; the wire itself imposes no
  /// smaller bound.
  static let maxUnitBlocks: UInt32 = 1024

  static func path(forImage image: String) -> String { image + ".journal" }

  /// Blocks in the current identified format: transaction header, data and
  /// the immutable identity trailer.
  static func journalBlocks(_ unit: UInt32) -> UInt64 { UInt64(unit) + 2 }

  /// Blocks in the version-1 format accepted for migration.
  static func legacyJournalBlocks(_ unit: UInt32) -> UInt64 { UInt64(unit) + 1 }

  private static func store32(_ buffer: UnsafeMutableRawBufferPointer, _ at: Int, _ value: UInt32) {
    for byte in 0..<4 { buffer[at + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
  }

  private static func store64(_ buffer: UnsafeMutableRawBufferPointer, _ at: Int, _ value: UInt64) {
    for byte in 0..<8 { buffer[at + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
  }

  private static func load32(_ buffer: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
    var value: UInt32 = 0
    for byte in 0..<4 { value |= UInt32(buffer[at + byte]) << UInt32(byte * 8) }
    return value
  }

  private static func load64(_ buffer: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
    var value: UInt64 = 0
    for byte in 0..<8 { value |= UInt64(buffer[at + byte]) << UInt64(byte * 8) }
    return value
  }

  struct Header {
    let unit: UInt32, state: UInt32, lba: UInt64, generation: UInt64, dataCRC: UInt32
  }

  /// Serialize one header block. The persistent fields (magic, version,
  /// unit) are rewritten every time so a header is always self-describing.
  static func writeHeaderBlock(
    into block: UnsafeMutableRawBufferPointer, unit: UInt32, state: UInt32, lba: UInt64,
    generation: UInt64, dataCRC: UInt32
  ) {
    if let base = block.baseAddress { memset(base, 0, block.count) }
    store32(block, 0, magic)
    store32(block, 4, version)
    store32(block, 8, unit)
    store32(block, 12, state)
    store64(block, 16, lba)
    store64(block, 24, generation)
    store32(block, 32, dataCRC)
    store32(block, 36, HostedCRC32.checksum(UnsafeRawBufferPointer(start: block.baseAddress, count: 36)))
  }

  /// Parse one header block. Nil means magic, version or the header's own
  /// checksum did not validate: the block is torn or foreign, never a
  /// committed transaction.
  static func readHeaderBlock(_ block: UnsafeRawBufferPointer) -> Header? {
    guard block.count >= 4096, load32(block, 0) == magic, load32(block, 4) == version,
      load32(block, 36) == HostedCRC32.checksum(
        UnsafeRawBufferPointer(start: block.baseAddress, count: 36))
    else { return nil }
    let unit = load32(block, 8)
    guard unit >= 1, unit <= maxUnitBlocks else { return nil }
    return Header(
      unit: unit, state: load32(block, 12), lba: load64(block, 16),
      generation: load64(block, 24), dataCRC: load32(block, 32))
  }

  /// Serialize the immutable identity trailer. It is written only while
  /// creating or migrating the sidecar, never as part of a transaction, so
  /// a torn transaction header cannot erase the sidecar's format identity.
  static func writeIdentityBlock(into block: UnsafeMutableRawBufferPointer, unit: UInt32) {
    if let base = block.baseAddress { memset(base, 0, block.count) }
    store32(block, 0, identityMagic)
    store32(block, 4, identityVersion)
    store32(block, 8, unit)
    store32(block, 12, 0)
    store32(block, 16, HostedCRC32.checksum(UnsafeRawBufferPointer(start: block.baseAddress, count: 16)))
  }

  /// Parse the immutable identity trailer. Nil means the sidecar is not an
  /// identified version-2 journal; the caller decides whether it is a
  /// migratable legacy journal or foreign data.
  static func readIdentityUnit(_ block: UnsafeRawBufferPointer) -> UInt32? {
    guard block.count >= 4096, load32(block, 0) == identityMagic,
      load32(block, 4) == identityVersion, load32(block, 12) == 0,
      load32(block, 16) == HostedCRC32.checksum(
        UnsafeRawBufferPointer(start: block.baseAddress, count: 16))
    else { return nil }
    let unit = load32(block, 8)
    guard unit >= 1, unit <= maxUnitBlocks else { return nil }
    for index in 20..<4096 where block[index] != 0 { return nil }
    return unit
  }

  static func writeFully(_ fd: Int32, _ buffer: UnsafeRawBufferPointer, at offset: off_t) -> Bool {
    guard let base = buffer.baseAddress else { return false }
    var done = 0
    while done < buffer.count {
      let n = pwrite(fd, base + done, buffer.count - done, offset + off_t(done))
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else { return false }
      done += n
    }
    return true
  }

  static func readFully(_ fd: Int32, _ buffer: UnsafeMutableRawBufferPointer, at offset: off_t)
    -> Bool
  {
    guard let base = buffer.baseAddress else { return false }
    var done = 0
    while done < buffer.count {
      let n = pread(fd, base + done, buffer.count - done, offset + off_t(done))
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else { return false }
      done += n
    }
    return true
  }

  static func dataBytes(_ unit: UInt32, blockBytes: Int) -> Int { Int(unit) * blockBytes }
}
