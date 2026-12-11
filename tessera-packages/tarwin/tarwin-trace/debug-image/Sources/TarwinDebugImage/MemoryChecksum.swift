// GDB `qCRC` memory checksum evidence. The remote protocol uses CRC-32 as
// defined by IEEE 802.3, processed most significant bit first with the
// initial pattern 0xffffffff and no final inversion. This is deliberately not
// the little-endian, inverted CRC-32 spelling used by the kernel dump format.
//
// The checksum consumes the stopped machine's memory as a byte stream. It
// allocates nothing and carries no table beyond this fixed nibble table; the
// requester chooses the byte count explicitly, so cost is linear in that
// request rather than in unrelated memory or packet history.
private let debugCRCNibbleTable: InlineArray<16, UInt32> = [
  0x0000_0000, 0x04c1_1db7, 0x0982_3b6e, 0x0d43_26d9,
  0x1304_76dc, 0x17c5_6b6b, 0x1a86_4db2, 0x1e47_5005,
  0x2608_edb8, 0x22c9_f00f, 0x2f8a_d6d6, 0x2b4b_cb61,
  0x350c_9b64, 0x31cd_86d3, 0x3c8e_a00a, 0x384f_bdbd,
]

/// Compute the protocol's checksum of `[address, address + length)`. Nil is
/// a wrapping range or any memory-access failure; no partial checksum is
/// reported as though it described the requested range.
func debugMemoryCRC32(
  address: UInt64, length: UInt64, readMemory: (UInt64) -> UInt8?
) -> UInt32? {
  if length != 0 && length - 1 > UInt64.max - address { return nil }
  var crc: UInt32 = 0xffff_ffff
  var offset: UInt64 = 0
  while offset < length {
    guard let byte = readMemory(address + offset) else { return nil }
    let highIndex = Int(((crc >> 28) ^ UInt32(byte >> 4)) & 15)
    crc = (crc << 4) ^ debugCRCNibbleTable[highIndex]
    let lowIndex = Int(((crc >> 28) ^ UInt32(byte & 15)) & 15)
    crc = (crc << 4) ^ debugCRCNibbleTable[lowIndex]
    offset += 1
  }
  return crc
}
