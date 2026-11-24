import KCore
import TarwinBoot

/// The TPM NV indices a SoC installation provisions for Tarwin (decision
/// BO-054), both in the platform manufacturer's range and both created under
/// the platform hierarchy: the 16-byte protected slot object of BO-012 and
/// the anti-rollback counter.
public let socProtectedSlotNVIndex: UInt32 = 0x0150_5401
public let socSecurityFloorNVIndex: UInt32 = 0x0150_5402

/// Raw byte views for the measurement path.
public struct RawByteWindow: ByteBuffer {
  let bytes: UnsafeMutableRawBufferPointer
  public init(_ bytes: UnsafeMutableRawBufferPointer) { self.bytes = bytes }
  public func byteCount() -> UInt64 { UInt64(bytes.count) }
  public func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  public mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
}

private struct RawBytesView: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

private struct LabelBytes: ByteSource {
  let text: StaticString
  func byteCount() -> UInt64 { UInt64(text.utf8CodeUnitCount) }
  func byteAt(_ offset: UInt64) -> UInt8 { text.utf8Start[Int(offset)] }
}

/// The TPM 2.0 Name of an NV index with SHA-256 as its name algorithm, an
/// empty policy and the given attributes and data size: the digest of its
/// public area. Tarwin's indices have fixed public areas, so pinning their
/// Names needs no per-device secret and no stored copy.
@available(macOS 26, *)
public func tpmNVIndexName(index: UInt32, attributes: UInt32, dataBytes: UInt16)
  -> InlineArray<32, UInt8>?
{
  var area = InlineArray<14, UInt8>(repeating: 0)
  func put(_ value: UInt32, at: Int, bytes: Int, _ area: inout InlineArray<14, UInt8>) {
    for i in 0..<bytes { area[at + i] = UInt8(truncatingIfNeeded: value >> UInt32(8 * (bytes - 1 - i))) }
  }
  put(index, at: 0, bytes: 4, &area)
  put(0x000b, at: 4, bytes: 2, &area)
  put(attributes, at: 6, bytes: 4, &area)
  put(0, at: 10, bytes: 2, &area)
  put(UInt32(dataBytes), at: 12, bytes: 2, &area)
  return withUnsafeBytes(of: &area) { bootMeasurementSHA256($0) }
}

/// Name of the BO-012 protected slot index at `socProtectedSlotNVIndex`.
@available(macOS 26, *)
public func socProtectedSlotNVName() -> InlineArray<32, UInt8>? {
  tpmNVIndexName(index: socProtectedSlotNVIndex, attributes: 0x6204_1004, dataBytes: 16)
}

/// Name of the anti-rollback counter index at `socSecurityFloorNVIndex`.
@available(macOS 26, *)
public func socSecurityFloorNVName() -> InlineArray<32, UInt8>? {
  tpmNVIndexName(index: socSecurityFloorNVIndex, attributes: 0x6204_0011, dataBytes: 8)
}

/// Name of the anti-rollback counter index at `socSecurityFloorNVIndex` on a
/// machine whose firmware closes the platform hierarchy before the loader
/// runs: written by its own empty password until write-locked for the boot
/// (`TPMCounterWriter.indexUntilLocked`, decision BO-067).
@available(macOS 26, *)
public func firmwareSecurityFloorNVName() -> InlineArray<32, UInt8>? {
  tpmNVIndexName(index: socSecurityFloorNVIndex, attributes: 0x6204_4014, dataBytes: 8)
}

/// Bring the TPM to the started state for this boot. A SoC chain that
/// measured the payload has already issued TPM2_Startup and the TPM answers
/// TPM_RC_INITIALIZE; a chain without measurement leaves it to the payload.
/// Either answer is a working TPM; anything else is no root of trust.
public func startSoCTPM<P: TpmPort>(_ port: inout P) -> Bool {
  guard port.byteCount() >= 12 else { return false }
  let command: InlineArray<12, UInt8> = [0x80, 0x01, 0, 0, 0, 12, 0, 0, 0x01, 0x44, 0, 0]
  for i in 0..<12 { port.putByte(UInt64(i), value: command[i]) }
  guard port.submit(12) == 10, port.byteAt(0) == 0x80, port.byteAt(1) == 0x01,
    port.byteAt(2) == 0, port.byteAt(3) == 0, port.byteAt(4) == 0, port.byteAt(5) == 10
  else { return false }
  let code =
    UInt32(port.byteAt(6)) << 24 | UInt32(port.byteAt(7)) << 16
    | UInt32(port.byteAt(8)) << 8 | UInt32(port.byteAt(9))
  return code == 0 || code == 0x100
}

/// Byte count of the header `beginSoCEventLog` writes.
public let socEventLogHeaderBytes = 65

/// Byte count of the complete log after `measureSoCBootSet` succeeded on a
/// log begun by `beginSoCEventLog`. The log's size is published in the boot
/// information block, which is composed before the measurement runs.
public let socBootSetEventLogBytes: UInt64 = 65 + (50 + 15) + (50 + 25)

/// Byte count of the complete log of a boot: `socBootSetEventLogBytes`, and
/// in developer mode the statement's event behind it (decision BO-077).
public func socBootEventLogBytes(developerMode: Bool) -> UInt64 {
  socBootSetEventLogBytes
    + (developerMode ? UInt64(50 + developerModeMeasurementLabel.utf8CodeUnitCount) : 0)
}

/// Start the TCG crypto-agile event log a raw payload owns: write the Spec
/// ID Event03 header declaring the single SHA-256 bank the measurements
/// below use. Nil when the storage cannot hold the header.
public func beginSoCEventLog(_ log: UnsafeMutableRawBufferPointer) -> MeasurementLog? {
  guard log.count >= socEventLogHeaderBytes, log.baseAddress != nil else { return nil }
  for i in 0..<socEventLogHeaderBytes { log[i] = 0 }
  log[4] = 3  // EV_NO_ACTION on PCR 0 with a zero SHA-1 digest
  log[28] = 33
  let signature: StaticString = "Spec ID Event03"
  for i in 0..<15 { log[32 + i] = signature.utf8Start[i] }
  log[53] = 2  // specification 2.0
  log[55] = 2  // UINTN is 64 bits
  log[56] = 1  // one algorithm
  log[60] = 0x0b
  log[62] = 32
  return MeasurementLog(used: UInt64(socEventLogHeaderBytes), stopped: false)
}

/// Section 6.4 on a TPM the payload drives itself: extend PCR 8 with the
/// SHA-256 of the whole boot set and PCR 9 with that of the boot
/// configuration, recording each in the event log first-to-last; in
/// developer mode PCR 9 is then extended with the developer-mode statement.
/// False is terminal for the boot: a PCR may already have been extended.
@available(macOS 26, *)
public func measureSoCBootSet<P: TpmPort>(
  _ port: inout P, state: inout MeasurementLog, log: UnsafeMutableRawBufferPointer,
  bootSet: UnsafeRawBufferPointer, configuration: UnsafeRawBufferPointer,
  developerMode: Bool = false
) -> Bool {
  // Every digest before any extension, so a refusal here extends nothing.
  guard var first = bootMeasurementSHA256(bootSet),
    var second = bootMeasurementSHA256(configuration),
    var statement = developerModeMeasurementDigest()
  else { return false }
  var window = RawByteWindow(log)
  let one = withUnsafeBytes(of: &first) { digest in
    extendAndRecord(
      &port, state: &state, log: &window, pcr: 8, digest: RawBytesView(bytes: digest),
      event: LabelBytes(text: "Tarwin boot set"))
  }
  guard one else { return false }
  let two = withUnsafeBytes(of: &second) { digest in
    extendAndRecord(
      &port, state: &state, log: &window, pcr: 9, digest: RawBytesView(bytes: digest),
      event: LabelBytes(text: "Tarwin boot configuration"))
  }
  guard two else { return false }
  guard developerMode else { return true }
  // Section 25.5 rule 3: developer mode is measured (decision BO-077).
  return withUnsafeBytes(of: &statement) { digest in
    extendAndRecord(
      &port, state: &state, log: &window, pcr: 9, digest: RawBytesView(bytes: digest),
      event: LabelBytes(text: developerModeMeasurementLabel))
  }
}

/// The BO-012 protected slot object on the payload's own TPM, as the byte
/// store slot selection runs on. The port is borrowed for the store's life;
/// the caller holds the TPM exclusively.
@available(macOS 26, *)
public struct SoCProtectedSlotBytes<P: TpmPort>: ProtectedSlotByteStore {
  let port: UnsafeMutablePointer<P>
  let name: InlineArray<32, UInt8>
  let authorization: UnsafeRawBufferPointer

  @unsafe public init?(port: UnsafeMutablePointer<P>, authorization: UnsafeRawBufferPointer) {
    guard let name = socProtectedSlotNVName() else { return nil }
    self.port = port
    self.name = name
    self.authorization = authorization
  }

  public mutating func read(into bytes: inout InlineArray<16, UInt8>) -> Bool {
    var name = self.name
    var staged = InlineArray<16, UInt8>(repeating: 0)
    let read = withUnsafeBytes(of: &name) { nameBytes in
      withUnsafeMutableBytes(of: &staged) { output in
        readTPMProtectedSlotBytes(
          &port.pointee, index: socProtectedSlotNVIndex, name: nameBytes,
          authorization: authorization, into: output)
      }
    }
    guard read else { return false }
    bytes = staged
    return true
  }

  public mutating func write(_ bytes: InlineArray<16, UInt8>) -> Bool {
    var name = self.name
    var value = bytes
    return withUnsafeBytes(of: &name) { nameBytes in
      withUnsafeBytes(of: &value) { input in
        writeTPMProtectedSlotBytes(
          &port.pointee, index: socProtectedSlotNVIndex, name: nameBytes,
          authorization: authorization, bytes: input)
      }
    }
  }
}

/// Close the platform hierarchy for the rest of this boot: replace its
/// authorization with 32 bytes drawn from the TPM that are kept nowhere.
/// After this nothing the kernel or anything above it runs can advance the
/// anti-rollback counter or delete and redefine Tarwin's NV indices; the
/// authorization returns to empty at the next TPM reset, for the next
/// `tarboot`. False means the hierarchy may still be open and the boot must
/// stop.
@available(macOS 26, *)
public func lockSoCPlatformHierarchy<P: TpmPort>(_ port: inout P) -> Bool {
  let commandBytes: UInt64 = 61
  var secret = InlineArray<32, UInt8>(repeating: 0)
  guard port.byteCount() >= commandBytes, readTPMEntropy32(&port, into: &secret) else {
    return false
  }
  defer {
    secret = .init(repeating: 0)
    for index in 0..<commandBytes { port.putByte(index, value: 0) }
  }
  // TPM2_HierarchyChangeAuth(TPM_RH_PLATFORM) under an empty password session.
  let head: InlineArray<29, UInt8> = [
    0x80, 0x02, 0, 0, 0, 61, 0, 0, 0x01, 0x29,
    0x40, 0, 0, 0x0c,
    0, 0, 0, 9, 0x40, 0, 0, 0x09, 0, 0, 0, 0, 0,
    0, 32,
  ]
  for index in 0..<29 { port.putByte(UInt64(index), value: head[index]) }
  for index in 0..<32 { port.putByte(UInt64(29 + index), value: secret[index]) }
  guard port.submit(commandBytes) >= 10, port.byteAt(0) == 0x80, port.byteAt(1) == 0x02 else {
    return false
  }
  for index in 6..<10 where port.byteAt(UInt64(index)) != 0 { return false }
  return true
}
