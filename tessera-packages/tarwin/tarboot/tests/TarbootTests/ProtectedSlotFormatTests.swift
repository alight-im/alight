import Tarboot
import Testing

private func encoded(_ configuration: ProtectedSlotConfiguration) -> [UInt8]? {
  var bytes = [UInt8](repeating: 0xa5, count: protectedSlotFormatBytes)
  let ok = bytes.withUnsafeMutableBytes {
    encodeProtectedSlotConfiguration(configuration, into: $0)
  }
  return ok ? bytes : nil
}

private func decoded(_ bytes: [UInt8]) -> ProtectedSlotConfiguration? {
  bytes.withUnsafeBytes { decodeProtectedSlotConfiguration($0) }
}

private func testCRC(_ bytes: ArraySlice<UInt8>) -> UInt32 {
  var crc = UInt32.max
  for byte in bytes {
    crc ^= UInt32(byte)
    for _ in 0..<8 {
      crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0xedb8_8320)
    }
  }
  return ~crc
}

private func repairCRC(_ bytes: inout [UInt8]) {
  let crc = testCRC(bytes[..<12])
  for i in 0..<4 { bytes[12 + i] = UInt8((crc >> (8 * i)) & 255) }
}

@Test func protectedSlotFormatRoundTripsEveryValidState() {
  for active: UInt8 in [0, 1] {
    for aTries: UInt8 in 0...3 {
      for bTries: UInt8 in 0...3 {
        for aConfirmed in [false, true] {
          for bConfirmed in [false, true] {
            for recovery in [false, true] {
              for developer in [false, true] {
                let state = ProtectedSlotConfiguration(
                  active: active,
                  a: SlotState(tries: aTries, confirmed: aConfirmed),
                  b: SlotState(tries: bTries, confirmed: bConfirmed),
                  recoveryRequested: recovery, developerMode: developer)
                #expect(encoded(state) != nil)
                if let bytes = encoded(state) {
                  #expect(decoded(bytes) == state)
                }
              }
            }
          }
        }
      }
    }
  }
}

@Test func protectedSlotFormatHasOneExactCanonicalEncoding() {
  let state = ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 2, confirmed: false), b: SlotState(tries: 3, confirmed: true))
  #expect(encoded(state) == [
    0x54, 0x53, 0x4c, 0x54, 1, 0, 2, 0, 3, 1, 0, 0, 0x21, 0x8f, 0xd9, 0x9c,
  ])
  var requested = state
  requested.recoveryRequested = true
  #expect(encoded(requested) == [
    0x54, 0x53, 0x4c, 0x54, 1, 0, 2, 0, 3, 1, 1, 0, 0x60, 0xbe, 0xc2, 0x85,
  ])

  var larger = [UInt8](repeating: 0xa5, count: protectedSlotFormatBytes + 3)
  #expect(larger.withUnsafeMutableBytes { encodeProtectedSlotConfiguration(state, into: $0) })
  #expect(larger[protectedSlotFormatBytes...].allSatisfy { $0 == 0xa5 })
}

@Test func developerModeIsItsOwnByteAndLeavesOlderObjectsReadable() {
  let state = ProtectedSlotConfiguration(
    active: 1, a: SlotState(tries: 2, confirmed: true), b: SlotState(tries: 3, confirmed: false))
  var developer = state
  developer.developerMode = true
  guard let plain = encoded(state), let marked = encoded(developer) else {
    Issue.record("both states encode")
    return
  }
  // Only the mode's byte and the checksum differ, so an object written before
  // the mode existed reads as outside developer mode.
  let differing = plain.indices.filter { plain[$0] != marked[$0] }
  #expect(differing.filter { $0 < 12 }.count == 1)
  #expect(decoded(plain)?.developerMode == false)
  #expect(decoded(marked)?.developerMode == true)
}

@Test func protectedSlotFormatRejectsMalformedBytes() {
  let state = ProtectedSlotConfiguration(
    active: 1, a: SlotState(tries: 1, confirmed: true), b: SlotState(tries: 0, confirmed: false))
  let good = encoded(state)
  #expect(good != nil)
  guard var bytes = good else { return }
  #expect(decoded(Array(bytes.dropLast())) == nil)
  #expect(decoded(bytes + [0]) == nil)

  for index in bytes.indices {
    var changed = bytes
    changed[index] ^= 1
    #expect(decoded(changed) == nil)
  }

  for (index, value) in [(4, 0), (4, 2), (5, 2), (6, 4), (8, 4), (7, 2), (9, 2), (10, 2), (11, 2)] {
    bytes = good!
    bytes[index] = UInt8(value)
    // Restore the CRC so structural validation, not the checksum, rejects the value.
    repairCRC(&bytes)
    #expect(decoded(bytes) == nil)
  }
}

@Test func protectedSlotFormatRejectsInvalidInputWithoutWriting() {
  for state in [
    ProtectedSlotConfiguration(
      active: 2, a: SlotState(tries: 3, confirmed: false), b: SlotState(tries: 3, confirmed: false)),
    ProtectedSlotConfiguration(
      active: 0, a: SlotState(tries: 4, confirmed: false), b: SlotState(tries: 3, confirmed: false)),
    ProtectedSlotConfiguration(
      active: 0, a: SlotState(tries: 3, confirmed: false), b: SlotState(tries: 4, confirmed: false)),
  ] {
    var output = [UInt8](repeating: 0xa5, count: protectedSlotFormatBytes)
    #expect(!output.withUnsafeMutableBytes { encodeProtectedSlotConfiguration(state, into: $0) })
    #expect(output.allSatisfy { $0 == 0xa5 })
  }
  var short = [UInt8](repeating: 0xa5, count: protectedSlotFormatBytes - 1)
  #expect(!short.withUnsafeMutableBytes {
    encodeProtectedSlotConfiguration(
      .init(active: 0, a: SlotState(tries: 3, confirmed: false), b: SlotState(tries: 3, confirmed: false)),
      into: $0)
  })
}
