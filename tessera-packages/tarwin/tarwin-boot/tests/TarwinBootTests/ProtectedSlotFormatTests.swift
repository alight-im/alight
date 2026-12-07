import TarwinBoot
import Testing

private func formatProbeState(
  active: UInt8 = 1,
  a: SlotState = SlotState(tries: 2, confirmed: true),
  b: SlotState = SlotState(tries: 3, confirmed: false),
  recoveryRequested: Bool = true,
  developerMode: Bool = true
) -> ProtectedSlotConfiguration {
  ProtectedSlotConfiguration(
    active: active, a: a, b: b,
    recoveryRequested: recoveryRequested, developerMode: developerMode)
}

private func encodedBytes(_ configuration: ProtectedSlotConfiguration) -> [UInt8]? {
  var bytes = [UInt8](repeating: 0xAA, count: protectedSlotFormatBytes)
  let encoded = bytes.withUnsafeMutableBytes { output in
    encodeProtectedSlotConfiguration(configuration, into: output)
  }
  return encoded ? bytes : nil
}

private func decodedRoundTrip(_ configuration: ProtectedSlotConfiguration) -> ProtectedSlotConfiguration? {
  guard let bytes = encodedBytes(configuration) else { return nil }
  return bytes.withUnsafeBytes { decodeProtectedSlotConfiguration($0) }
}

// MARK: - Encoding validation

@Test func encodeProducesTheCanonicalRevisionOneLayout() {
  guard let bytes = encodedBytes(formatProbeState()) else {
    Issue.record("valid state refused")
    return
  }
  #expect(
    bytes[0] == 0x54 && bytes[1] == 0x53 && bytes[2] == 0x4C && bytes[3] == 0x54
      && bytes[4] == 1)
}

@Test func encodeCarriesEveryStateFieldAtItsWireOffset() {
  guard let bytes = encodedBytes(formatProbeState()) else {
    Issue.record("valid state refused")
    return
  }
  #expect(
    bytes[5] == 1 && bytes[6] == 2 && bytes[7] == 1 && bytes[8] == 3 && bytes[9] == 0
      && bytes[10] == 1 && bytes[11] == 1)
}

@Test func encodeRoundTripsEveryStructuralValidState() {
  let states: [ProtectedSlotConfiguration] = [
    formatProbeState(active: 0, a: SlotState(tries: 0, confirmed: false),
      b: SlotState(tries: 3, confirmed: true), recoveryRequested: false, developerMode: false),
    formatProbeState(active: 1, a: SlotState(tries: 3, confirmed: true),
      b: SlotState(tries: 1, confirmed: true), recoveryRequested: true, developerMode: true),
    formatProbeState(active: 0, a: SlotState(tries: 1, confirmed: false),
      b: SlotState(tries: 0, confirmed: false), recoveryRequested: false, developerMode: true),
  ]
  #expect(states.allSatisfy { decodedRoundTrip($0) == $0 })
}

@Test func encodeOfInvalidStateWritesNothing() {
  var bytes = [UInt8](repeating: 0xAA, count: protectedSlotFormatBytes)
  let encoded = bytes.withUnsafeMutableBytes { output in
    encodeProtectedSlotConfiguration(
      formatProbeState(a: SlotState(tries: 4, confirmed: false)), into: output)
  }
  #expect(!encoded && bytes.allSatisfy { $0 == 0xAA })
}

@Test func encodeRefusesAnInvalidActiveSlot() {
  var bytes = [UInt8](repeating: 0, count: protectedSlotFormatBytes)
  let encoded = bytes.withUnsafeMutableBytes { output in
    encodeProtectedSlotConfiguration(formatProbeState(active: 2), into: output)
  }
  #expect(!encoded)
}

@Test func encodeIntoATruncatedOutputWritesNothing() {
  var bytes = [UInt8](repeating: 0xAA, count: protectedSlotFormatBytes - 1)
  let encoded = bytes.withUnsafeMutableBytes { output in
    encodeProtectedSlotConfiguration(formatProbeState(), into: output)
  }
  #expect(!encoded && bytes.allSatisfy { $0 == 0xAA })
}

// MARK: - Decoding validation

@Test func decodeRefusesTruncatedBytes() {
  guard let bytes = encodedBytes(formatProbeState()) else {
    Issue.record("valid state refused")
    return
  }
  let truncated = Array(bytes.dropLast())
  #expect(truncated.withUnsafeBytes { decodeProtectedSlotConfiguration($0) } == nil)
}

@Test func decodeRefusesAppendedBytes() {
  guard var bytes = encodedBytes(formatProbeState()) else {
    Issue.record("valid state refused")
    return
  }
  bytes.append(0)
  #expect(bytes.withUnsafeBytes { decodeProtectedSlotConfiguration($0) } == nil)
}

@Test func decodeRefusesAFlippedPayloadByteAsCorruption() {
  guard var bytes = encodedBytes(formatProbeState()) else {
    Issue.record("valid state refused")
    return
  }
  bytes[6] ^= 0x01
  #expect(bytes.withUnsafeBytes { decodeProtectedSlotConfiguration($0) } == nil)
}

@Test func decodeRefusesAFlippedCRCByte() {
  guard var bytes = encodedBytes(formatProbeState()) else {
    Issue.record("valid state refused")
    return
  }
  bytes[12] ^= 0x01
  #expect(bytes.withUnsafeBytes { decodeProtectedSlotConfiguration($0) } == nil)
}

@Test func decodeRefusesNonCanonicalFlagBytes() {
  // Flag bytes carry exactly 0 or 1; any other value is corruption of the
  // whole object, never a reinterpreted truth value.
  guard let bytes = encodedBytes(formatProbeState()) else {
    Issue.record("valid state refused")
    return
  }
  for offset in [7, 9, 10, 11] {
    var damaged = bytes
    damaged[offset] = 2
    // Re-seal the CRC so only the flag value itself is malformed.
    var crc = UInt32.max
    for byte in damaged[0..<12] {
      crc ^= UInt32(byte)
      for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xedb8_8320) }
    }
    crc = ~crc
    for i in 0..<4 { damaged[12 + i] = UInt8((crc >> (8 * i)) & 255) }
    if damaged.withUnsafeBytes({ decodeProtectedSlotConfiguration($0) }) != nil {
      #expect(Bool(false))
      return
    }
  }
  #expect(Bool(true))
}

@Test func decodeRefusesAWrongMagicOrRevision() {
  guard var bytes = encodedBytes(formatProbeState()) else {
    Issue.record("valid state refused")
    return
  }
  bytes[4] = 2
  #expect(bytes.withUnsafeBytes { decodeProtectedSlotConfiguration($0) } == nil)
}

@Test func decodeRefusesAnImpossibleAttemptCounterEvenWithAValidCRC() {
  guard var bytes = encodedBytes(formatProbeState()) else {
    Issue.record("valid state refused")
    return
  }
  bytes[6] = 4
  // Re-seal the CRC so only the counter value is out of range.
  var crc = UInt32.max
  for byte in bytes[0..<12] {
    crc ^= UInt32(byte)
    for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xedb8_8320) }
  }
  crc = ~crc
  for i in 0..<4 { bytes[12 + i] = UInt8((crc >> (8 * i)) & 255) }
  // Malformed bytes are failure of the whole state, never exhausted tries.
  #expect(bytes.withUnsafeBytes { decodeProtectedSlotConfiguration($0) } == nil)
}

// MARK: - Byte-store adaptation

private final class FormatProbeByteStore: ProtectedSlotByteStore {
  var bytes: InlineArray<16, UInt8>?
  var writeAcknowledged = true
  var shortRead = false
  var writes = 0
  var lastWritten: InlineArray<16, UInt8>?

  func read(into bytes: inout InlineArray<16, UInt8>) -> Bool {
    guard !shortRead, let stored = self.bytes else { return false }
    bytes = stored
    return true
  }

  func write(_ bytes: InlineArray<16, UInt8>) -> Bool {
    writes += 1
    lastWritten = bytes
    self.bytes = bytes
    return writeAcknowledged
  }
}

@Test func byteStoreAdaptationRoundTripsThroughTheCanonicalObject() {
  let backend = FormatProbeByteStore()
  var store = EncodedProtectedSlotStore(backend: backend)
  let state = formatProbeState()
  let written = store.write(state)
  let readback = store.read()
  #expect(written && readback == state)
}

@Test func byteStoreAdaptationFailsClosedOnMalformedBytes() {
  var malformed = InlineArray<16, UInt8>(repeating: 0)
  malformed[0] = 0x54
  let backend = FormatProbeByteStore()
  backend.bytes = malformed
  var store = EncodedProtectedSlotStore(backend: backend)
  // Corruption is no selection state; it is never reinterpreted as exhausted
  // tries or as a zeroed configuration a caller might charge against.
  let readback = store.read()
  #expect(readback == nil)
}

@Test func byteStoreAdaptationFailsClosedOnAShortRead() {
  let backend = FormatProbeByteStore()
  backend.shortRead = true
  var store = EncodedProtectedSlotStore(backend: backend)
  let readback = store.read()
  #expect(readback == nil)
}

@Test func byteStoreWritePublishesExactlyTheCanonicalBytes() {
  let backend = FormatProbeByteStore()
  var store = EncodedProtectedSlotStore(backend: backend)
  let state = formatProbeState(active: 0)
  let accepted = store.write(state)
  #expect(accepted)
  guard let published = backend.lastWritten else {
    Issue.record("nothing written")
    return
  }
  var observed = false
  withUnsafeBytes(of: published) { raw in
    observed = decodeProtectedSlotConfiguration(raw) == state
  }
  #expect(observed)
}

@Test func byteStoreWriteOfInvalidStatePublishesNothing() {
  let backend = FormatProbeByteStore()
  var store = EncodedProtectedSlotStore(backend: backend)
  let refused = store.write(formatProbeState(active: 2))
  #expect(!refused && backend.writes == 0)
}
