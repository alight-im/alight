/// Revision-1 bytes of the protected slot-selection variable.
///
/// The variable's integrity and rollback protection come from the authenticated
/// firmware/SoC storage primitive that carries these bytes. This CRC detects a
/// torn or corrupted write; it is not authentication. The format is fixed size
/// so a truncated variable, appended data and partial in-memory output all fail.
public let protectedSlotFormatBytes = 16

private func protectedSlotCRC(_ bytes: UnsafeRawBufferPointer) -> UInt32 {
  var crc = UInt32.max
  for byte in bytes {
    crc ^= UInt32(byte)
    for _ in 0..<8 {
      let mask = crc & 1
      crc = (crc >> 1) ^ (mask == 0 ? 0 : 0xedb8_8320)
    }
  }
  return ~crc
}

private func validProtectedSlotState(_ state: SlotState) -> Bool {
  state.tries <= 3
}

private func validProtectedSlot(_ configuration: ProtectedSlotConfiguration) -> Bool {
  configuration.active <= 1 && validProtectedSlotState(configuration.a)
    && validProtectedSlotState(configuration.b)
}

private func writeProtectedSlotByte(
  _ byte: UInt8, at offset: Int, into output: UnsafeMutableRawBufferPointer
) {
  output[offset] = byte
}

private func writeProtectedSlotCRC(_ crc: UInt32, at offset: Int, into output: UnsafeMutableRawBufferPointer) {
  for i in 0..<4 { output[offset + i] = UInt8((crc >> (8 * i)) & 255) }
}

/// Encode a valid complete selection state after validating every field.
/// Invalid input writes nothing. `output` may be exactly the variable size or
/// a larger caller-owned buffer; firmware publication must use exactly 16 bytes.
public func encodeProtectedSlotConfiguration(
  _ configuration: ProtectedSlotConfiguration,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count >= protectedSlotFormatBytes, validProtectedSlot(configuration) else { return false }
  for i in 0..<protectedSlotFormatBytes { output[i] = 0 }
  writeProtectedSlotByte(0x54, at: 0, into: output)  // T
  writeProtectedSlotByte(0x53, at: 1, into: output)  // S
  writeProtectedSlotByte(0x4c, at: 2, into: output)  // L
  writeProtectedSlotByte(0x54, at: 3, into: output)  // T
  writeProtectedSlotByte(1, at: 4, into: output)
  writeProtectedSlotByte(configuration.active, at: 5, into: output)
  writeProtectedSlotByte(configuration.a.tries, at: 6, into: output)
  writeProtectedSlotByte(configuration.a.confirmed ? 1 : 0, at: 7, into: output)
  writeProtectedSlotByte(configuration.b.tries, at: 8, into: output)
  writeProtectedSlotByte(configuration.b.confirmed ? 1 : 0, at: 9, into: output)
  writeProtectedSlotByte(configuration.recoveryRequested ? 1 : 0, at: 10, into: output)
  writeProtectedSlotByte(configuration.developerMode ? 1 : 0, at: 11, into: output)
  let crc = protectedSlotCRC(UnsafeRawBufferPointer(rebasing: output[..<12]))
  writeProtectedSlotCRC(crc, at: 12, into: output)
  return true
}

private func slotFlags(_ byte: UInt8) -> Bool? {
  if byte == 0 { return false }
  if byte == 1 { return true }
  return nil
}

/// Decode the complete variable. Any malformed byte invalidates the whole
/// state; callers treat that as recovery, never as a zero attempt counter.
public func decodeProtectedSlotConfiguration(
  _ bytes: UnsafeRawBufferPointer
) -> ProtectedSlotConfiguration? {
  guard bytes.count == protectedSlotFormatBytes,
    bytes[0] == 0x54, bytes[1] == 0x53, bytes[2] == 0x4c, bytes[3] == 0x54,
    bytes[4] == 1, bytes[5] <= 1, bytes[6] <= 3, bytes[8] <= 3,
    let developerMode = slotFlags(bytes[11]),
    let aConfirmed = slotFlags(bytes[7]), let bConfirmed = slotFlags(bytes[9]),
    let recoveryRequested = slotFlags(bytes[10])
  else { return nil }
  var expected: UInt32 = 0
  for i in 0..<4 { expected |= UInt32(bytes[12 + i]) << (8 * i) }
  guard expected == protectedSlotCRC(UnsafeRawBufferPointer(rebasing: bytes[..<12])) else { return nil }
  let configuration = ProtectedSlotConfiguration(
    active: bytes[5],
    a: SlotState(tries: bytes[6], confirmed: aConfirmed),
    b: SlotState(tries: bytes[8], confirmed: bConfirmed),
    recoveryRequested: recoveryRequested,
    developerMode: developerMode)
  return validProtectedSlot(configuration) ? configuration : nil
}
