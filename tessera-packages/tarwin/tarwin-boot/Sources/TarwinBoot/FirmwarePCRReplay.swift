import KCore

@available(macOS 26, *)
private let sha256RoundConstants: InlineArray<64, UInt32> = [
  0x428a_2f98, 0x7137_4491, 0xb5c0_fbcf, 0xe9b5_dba5,
  0x3956_c25b, 0x59f1_11f1, 0x923f_82a4, 0xab1c_5ed5,
  0xd807_aa98, 0x1283_5b01, 0x2431_85be, 0x550c_7dc3,
  0x72be_5d74, 0x80de_b1fe, 0x9bdc_06a7, 0xc19b_f174,
  0xe49b_69c1, 0xefbe_4786, 0x0fc1_9dc6, 0x240c_a1cc,
  0x2de9_2c6f, 0x4a74_84aa, 0x5cb0_a9dc, 0x76f9_88da,
  0x983e_5152, 0xa831_c66d, 0xb003_27c8, 0xbf59_7fc7,
  0xc6e0_0bf3, 0xd5a7_9147, 0x06ca_6351, 0x1429_2967,
  0x27b7_0a85, 0x2e1b_2138, 0x4d2c_6dfc, 0x5338_0d13,
  0x650a_7354, 0x766a_0abb, 0x81c2_c92e, 0x9272_2c85,
  0xa2bf_e8a1, 0xa81a_664b, 0xc24b_8b70, 0xc76c_51a3,
  0xd192_e819, 0xd699_0624, 0xf40e_3585, 0x106a_a070,
  0x19a4_c116, 0x1e37_6c08, 0x2748_774c, 0x34b0_bcb5,
  0x391c_0cb3, 0x4ed8_aa4a, 0x5b9c_ca4f, 0x682e_6ff3,
  0x748f_82ee, 0x78a5_636f, 0x84c8_7814, 0x8cc7_0208,
  0x90be_fffa, 0xa450_6ceb, 0xbef9_a3f7, 0xc671_78f2,
]

func validMeasurementInput(_ bytes: UnsafeRawBufferPointer) -> Bool {
  guard !bytes.isEmpty, bytes.count <= Int.max - 72, UInt64(bytes.count) <= UInt64.max >> 3,
    let base = bytes.baseAddress else { return false }
  return UInt(bytes.count) <= UInt.max - UInt(bitPattern: base)
}

/// SHA-256 of one pinned boot measurement input.
///
/// This is the software hash used by raw-payload and DICE compositions. UEFI
/// TCG2 normally hashes the same bytes inside its HashLogExtend call, so that
/// path must not hash them again. Nil input, an empty measurement and an
/// extent whose address arithmetic can wrap are rejected.
@available(macOS 26, *)
public func bootMeasurementSHA256(_ bytes: UnsafeRawBufferPointer) -> InlineArray<32, UInt8>? {
  guard validMeasurementInput(bytes) else { return nil }
  return firmwareSHA256(bytes)
}

@available(macOS 26, *)
private func rotate(_ word: UInt32, _ count: Int) -> UInt32 {
  (word >> count) | (word << (32 - count))
}

@available(macOS 26, *)
private func compressSHA256Block(
  state: inout InlineArray<8, UInt32>, schedule: InlineArray<16, UInt32>
) {
  var schedule = schedule
  var a = state[0]
  var b = state[1]
  var c = state[2]
  var d = state[3]
  var e = state[4]
  var f = state[5]
  var g = state[6]
  var h = state[7]
  for round in 0..<64 {
    let slot = round & 15
    if round >= 16 {
      let x = schedule[(slot + 1) & 15]
      let y = schedule[(slot + 14) & 15]
      schedule[slot] =
        schedule[slot] &+ (rotate(x, 7) ^ rotate(x, 18) ^ (x >> 3))
        &+ schedule[(slot + 9) & 15]
        &+ (rotate(y, 17) ^ rotate(y, 19) ^ (y >> 10))
    }
    let first =
      h &+ (rotate(e, 6) ^ rotate(e, 11) ^ rotate(e, 25))
      &+ ((e & f) ^ (~e & g)) &+ sha256RoundConstants[round] &+ schedule[slot]
    let second =
      (rotate(a, 2) ^ rotate(a, 13) ^ rotate(a, 22))
      &+ ((a & b) ^ (a & c) ^ (b & c))
    h = g
    g = f
    f = e
    e = d &+ first
    d = c
    c = b
    b = a
    a = first &+ second
  }
  state[0] &+= a
  state[1] &+= b
  state[2] &+= c
  state[3] &+= d
  state[4] &+= e
  state[5] &+= f
  state[6] &+= g
  state[7] &+= h
}

@available(macOS 26, *)
private func initialSHA256State() -> InlineArray<8, UInt32> {
  [
    0x6a09_e667, 0xbb67_ae85, 0x3c6e_f372, 0xa54f_f53a,
    0x510e_527f, 0x9b05_688c, 0x1f83_d9ab, 0x5be0_cd19,
  ]
}

/// Incremental SHA-256 over bytes observed in exactly one validation pass.
/// Fixed 64-byte storage and a UInt64 byte count are the whole state; the
/// boot profile performs no allocation. `finish` does not alter the number of
/// input bytes already witnessed by the pass.
@available(macOS 26, *)
struct MeasurementSHA256Stream {
  private var state = initialSHA256State()
  private var block = InlineArray<64, UInt8>(repeating: 0)
  private var length: UInt64 = 0

  private static func compress(
    bytes: borrowing InlineArray<64, UInt8>, state: inout InlineArray<8, UInt32>
  ) {
    var schedule = InlineArray<16, UInt32>(repeating: 0)
    for index in 0..<64 {
      schedule[index >> 2] = (schedule[index >> 2] << 8) | UInt32(bytes[index])
    }
    compressSHA256Block(state: &state, schedule: schedule)
  }

  mutating func append(_ byte: UInt8) {
    block[Int(length & 63)] = byte
    length += 1
    if length & 63 == 0 { Self.compress(bytes: block, state: &state) }
  }

  func finish() -> InlineArray<32, UInt8> {
    var finalState = state
    let bits = length << 3
    let remaining = Int(length & 63)
    var final = InlineArray<128, UInt8>(repeating: 0)
    for index in 0..<remaining { final[index] = block[index] }
    final[remaining] = 0x80
    let end = remaining + 1 + 8 <= 64 ? 64 : 128
    for index in 0..<8 {
      final[end - 1 - index] = UInt8(truncatingIfNeeded: bits >> UInt64(index * 8))
    }
    var first = InlineArray<64, UInt8>(repeating: 0)
    for index in 0..<64 { first[index] = final[index] }
    Self.compress(bytes: first, state: &finalState)
    if end == 128 {
      var second = InlineArray<64, UInt8>(repeating: 0)
      for index in 0..<64 { second[index] = final[64 + index] }
      Self.compress(bytes: second, state: &finalState)
    }
    var digest = InlineArray<32, UInt8>(repeating: 0)
    for index in 0..<32 {
      digest[index] = UInt8(truncatingIfNeeded: finalState[index >> 2] >> (24 - 8 * (index & 3)))
    }
    return digest
  }
}

@available(macOS 26, *)
private func firmwareSHA256(length: UInt64, byteAt: (UInt64) -> UInt8) -> InlineArray<32, UInt8> {
  var state = initialSHA256State()
  let end = (length + 72) & ~UInt64(63)
  let bits = length << 3
  var schedule = InlineArray<16, UInt32>(repeating: 0)
  for base in stride(from: UInt64(0), to: end, by: 64) {
    for index in 0..<64 {
      let at = base + UInt64(index)
      let byte: UInt8
      if at < length {
        byte = byteAt(at)
      } else if at == length {
        byte = 0x80
      } else if at >= end - 8 {
        byte = UInt8(truncatingIfNeeded: bits >> (8 * (end - 1 - at)))
      } else {
        byte = 0
      }
      schedule[index >> 2] = (schedule[index >> 2] << 8) | UInt32(byte)
    }
    compressSHA256Block(state: &state, schedule: schedule)
  }
  var digest = InlineArray<32, UInt8>(repeating: 0)
  for i in 0..<32 {
    digest[i] = UInt8(truncatingIfNeeded: state[i >> 2] >> (24 - 8 * (i & 3)))
  }
  return digest
}

@available(macOS 26, *)
func firmwareSHA256(_ bytes: UnsafeRawBufferPointer) -> InlineArray<32, UInt8> {
  firmwareSHA256(length: UInt64(bytes.count)) { bytes[Int($0)] }
}

/// SHA-256 of one bounds-checked extent behind the archive byte-source
/// interface. Boot-set inventory uses this to retain process-measurement
/// continuity evidence without requiring contiguous storage in the archive
/// validator itself. Nil means the extent is outside the source or its bit
/// length and padding arithmetic are not representable.
@available(macOS 26, *)
func bootSetByteSourceSHA256<S: ByteSource>(
  _ bytes: S, offset: UInt64, length: UInt64
) -> InlineArray<32, UInt8>? {
  guard offset <= bytes.byteCount(), length <= bytes.byteCount() - offset,
    length <= UInt64.max >> 3, length <= UInt64.max - 72
  else { return nil }
  return firmwareSHA256(length: length) { bytes.byteAt(offset + $0) }
}

@available(macOS 26, *)
public func extendSHA256PCR(
  previous: borrowing InlineArray<32, UInt8>, event: borrowing InlineArray<32, UInt8>
) -> InlineArray<32, UInt8> {
  var block = InlineArray<64, UInt8>(repeating: 0)
  for i in 0..<32 {
    block[i] = previous[i]
    block[32 + i] = event[i]
  }
  return withUnsafeBytes(of: &block) { firmwareSHA256($0) }
}

/// Replay one measured-boot SHA-256 PCR from its trusted initial value.
///
/// The caller supplies the complete immutable applicable log, including final
/// events, and protects the log and TPM access path. Replay alone does not
/// authenticate event contents or prove the live PCR matches this result.
@available(macOS 26, *)
public func replayMeasuredPCR(
  _ bytes: UnsafeRawBufferPointer, index: UInt8, initial: borrowing InlineArray<32, UInt8>
) -> InlineArray<32, UInt8>? {
  guard (8...12).contains(index), let format = EventLogFormat(bytes) else { return nil }
  var result = InlineArray<32, UInt8>(repeating: 0)
  for i in 0..<32 { result[i] = initial[i] }
  var pos = format.firstEvent
  while pos < bytes.count {
    guard let event = format.event(bytes, at: pos) else { return nil }
    if event.pcr == UInt32(index) && event.type != 3 {
      var digest = InlineArray<32, UInt8>(repeating: 0)
      for i in 0..<32 { digest[i] = bytes[event.sha256 + i] }
      result = extendSHA256PCR(previous: result, event: digest)
    }
    pos = event.payload.upperBound
  }
  return pos == bytes.count ? result : nil
}

/// The statement `tarboot` measures into PCR 9, directly behind the boot
/// configuration, on a boot in developer mode (section 25.5 rule 3, decision
/// BO-077). The event's data is this text and its digest the SHA-256 of it.
/// A boot outside developer mode records no such event, so PCR 9 of the two
/// differs for the same boot set.
public let developerModeMeasurementLabel: StaticString = "Tarwin developer mode"

/// SHA-256 of `developerModeMeasurementLabel`, the digest PCR 9 is extended
/// with in developer mode.
@available(macOS 26, *)
public func developerModeMeasurementDigest() -> InlineArray<32, UInt8>? {
  bootMeasurementSHA256(
    UnsafeRawBufferPointer(
      start: developerModeMeasurementLabel.utf8Start,
      count: developerModeMeasurementLabel.utf8CodeUnitCount))
}

/// Whether a handed-off event log says the boot was in developer mode: true
/// when it holds the developer-mode statement once, on PCR 9, extended, with
/// the statement's digest, directly behind the boot configuration's event;
/// false when it holds none. Nil for a log that does not walk to its end or
/// holds the statement any other way. Like `eventLogRecordsBootSet` this reads
/// the log, not the TPM.
@available(macOS 26, *)
public func eventLogDeveloperMode(_ log: UnsafeRawBufferPointer) -> Bool? {
  guard let format = EventLogFormat(log), let statement = developerModeMeasurementDigest()
  else { return nil }
  var pos = format.firstEvent
  var configurationSeen = false
  var configurationImmediatelyPreceded = false
  var found = false
  while pos < log.count {
    guard let event = format.event(log, at: pos) else { return nil }
    func matches(_ label: StaticString) -> Bool {
      guard label.utf8CodeUnitCount == event.payload.count else { return false }
      for i in 0..<event.payload.count
      where log[event.payload.lowerBound + i] != label.utf8Start[i] {
        return false
      }
      return true
    }
    let isConfiguration = matches("Tarwin boot configuration")
    if isConfiguration { configurationSeen = true }
    if matches(developerModeMeasurementLabel) {
      guard event.type == 13, event.pcr == 9, configurationSeen,
        configurationImmediatelyPreceded, !found
      else { return nil }
      for i in 0..<32 where log[event.sha256 + i] != statement[i] { return nil }
      found = true
    }
    configurationImmediatelyPreceded = isConfiguration
    pos = event.payload.upperBound
  }
  return pos == log.count ? found : nil
}

/// Replay the complete copied firmware log for the fixed cold PC Client profile.
/// Static PCRs 8 and 9 start at zero. The exact archive and configuration
/// measurements must occur once, in order, before the successful exit event;
/// the developer-mode statement may directly follow the configuration once.
@available(macOS 26, *)
public func replayColdFirmwarePCRs(
  _ bytes: UnsafeRawBufferPointer, archive: borrowing InlineArray<32, UInt8>,
  configuration: borrowing InlineArray<32, UInt8>, dedicatedBanks: Bool
) -> (archive: InlineArray<32, UInt8>, configuration: InlineArray<32, UInt8>)? {
  guard let format = EventLogFormat(bytes) else { return nil }
  let reset = InlineArray<32, UInt8>(repeating: 0)
  var pcr8 = reset
  var pcr9 = reset
  var pos = format.firstEvent
  var nextPCR: UInt32 = 8
  var exitConfirmed = false
  var configurationImmediatelyPreceded = false
  var developerMode = false
  while pos < bytes.count {
    guard let event = format.event(bytes, at: pos), event.pcr != 10 else { return nil }
    func matches(_ label: StaticString) -> Bool {
      guard label.utf8CodeUnitCount == event.payload.count else { return false }
      for i in 0..<event.payload.count
      where bytes[event.payload.lowerBound + i] != label.utf8Start[i] {
        return false
      }
      return true
    }
    let isArchive = matches("Tarwin boot set")
    let isConfiguration = matches("Tarwin boot configuration")
    let isDeveloperMode = matches(developerModeMeasurementLabel)
    if isDeveloperMode {
      // Decision BO-077: at most once, directly behind the configuration,
      // carrying the digest of the fixed statement.
      guard event.type == 13, event.pcr == 9, nextPCR == 10,
        configurationImmediatelyPreceded, !developerMode, !exitConfirmed,
        let statement = developerModeMeasurementDigest()
      else { return nil }
      for i in 0..<32 where bytes[event.sha256 + i] != statement[i] { return nil }
      developerMode = true
    }
    if dedicatedBanks && matches("Exit Boot Services Returned with Success") {
      guard nextPCR == 10, !exitConfirmed, event.pcr == 5, event.type == 0x8000_0007
      else { return nil }
      exitConfirmed = true
    }
    if isArchive || isConfiguration {
      guard event.type == 13, event.pcr == nextPCR, event.pcr == (isArchive ? 8 : 9)
      else { return nil }
      for i in 0..<32
      where bytes[event.sha256 + i] != (isArchive ? archive[i] : configuration[i]) {
        return nil
      }
      nextPCR += 1
    }
    if event.type != 3 && (event.pcr == 8 || event.pcr == 9) {
      guard !dedicatedBanks || isArchive || isConfiguration || isDeveloperMode else { return nil }
      var digest = InlineArray<32, UInt8>(repeating: 0)
      for i in 0..<32 { digest[i] = bytes[event.sha256 + i] }
      if event.pcr == 8 {
        pcr8 = extendSHA256PCR(previous: pcr8, event: digest)
      } else {
        pcr9 = extendSHA256PCR(previous: pcr9, event: digest)
      }
    }
    configurationImmediatelyPreceded = isConfiguration
    pos = event.payload.upperBound
  }
  guard pos == bytes.count, nextPCR == 10, !dedicatedBanks || exitConfirmed else { return nil }
  return (pcr8, pcr9)
}

/// Whether a handed-off event log records the measurement of the boot set the
/// kernel was handed (section 6.4): exactly one "Tarwin boot set" event, on
/// PCR 8, carrying the SHA-256 of `bootSet`, followed by exactly one "Tarwin
/// boot configuration" event on PCR 9. A log that does not walk to its end,
/// or records either measurement twice, out of order or on another register,
/// is refused.
///
/// This ties the log to the bytes in memory; it does not read the TPM, so it
/// does not prove the registers hold what the log replays to.
@available(macOS 26, *)
public func eventLogRecordsBootSet(
  _ log: UnsafeRawBufferPointer, bootSet: UnsafeRawBufferPointer
) -> Bool {
  guard let format = EventLogFormat(log), let digest = bootMeasurementSHA256(bootSet)
  else { return false }
  var pos = format.firstEvent
  var next: UInt32 = 8
  while pos < log.count {
    guard let event = format.event(log, at: pos) else { return false }
    func matches(_ label: StaticString) -> Bool {
      guard label.utf8CodeUnitCount == event.payload.count else { return false }
      for i in 0..<event.payload.count
      where log[event.payload.lowerBound + i] != label.utf8Start[i] {
        return false
      }
      return true
    }
    let isArchive = matches("Tarwin boot set")
    if isArchive || matches("Tarwin boot configuration") {
      guard event.type == 13, event.pcr == next, event.pcr == (isArchive ? 8 : 9)
      else { return false }
      if isArchive {
        for i in 0..<32 where log[event.sha256 + i] != digest[i] { return false }
      }
      next += 1
    }
    pos = event.payload.upperBound
  }
  return pos == log.count && next == 10
}
