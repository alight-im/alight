import TarwinBoot
import TarwinPanic
import TarwinUpdate

// Tarwin §30.3: "export diagnostics". The session says which artifacts may
// leave the device; this reads each permitted one from the recovery kernel
// and streams it to wherever the export goes (a volume the user attached, a
// host on a cable), with the digest of what was sent.

/// The diagnostic state the recovery kernel can read without the user's
/// keys. It is asked for every artifact but `slotState`, which the export
/// produces itself.
public protocol DiagnosticSource {
  /// Bytes of `artifact` the device holds, or nil when it holds none.
  mutating func size(of artifact: DiagnosticArtifact) -> UInt64?
  /// Fill `bytes` with the artifact's content from `offset`.
  mutating func read(
    _ artifact: DiagnosticArtifact, at offset: UInt64, into bytes: UnsafeMutableRawBufferPointer
  ) -> Bool
}

/// Where an export goes. One artifact is open at a time.
public protocol DiagnosticSink {
  mutating func begin(_ artifact: DiagnosticArtifact, size: UInt64) -> Bool
  mutating func write(_ bytes: UnsafeRawBufferPointer) -> Bool
  /// The artifact is complete; `digest` is the SHA-256 of what was written.
  mutating func end(_ artifact: DiagnosticArtifact, digest: Digest256) -> Bool
  /// The open artifact could not be completed and must not be kept.
  mutating func abandon(_ artifact: DiagnosticArtifact)
}

/// What became of each artifact, as sets of `1 << artifact.rawValue`.
public struct DiagnosticExportReport: Equatable, Sendable {
  /// Written whole and accepted by the sink.
  public var exported: UInt8 = 0
  /// The device holds none.
  public var absent: UInt8 = 0
  /// The session does not permit it.
  public var withheld: UInt8 = 0
  /// Reading it or writing it failed; the sink was told to drop it.
  public var failed: UInt8 = 0

  public func contains(_ set: UInt8, _ artifact: DiagnosticArtifact) -> Bool {
    set & (1 << artifact.rawValue) != 0
  }
}

/// Bytes of the slot-state artifact.
public var slotStateArtifactBytes: Int { 48 }

/// Write the slot-state artifact: both slots' tries and success flags, and
/// the security versions (§6.5). All integers are little-endian.
///
///      0  u32  magic "TSLS"
///      4  u8   revision, 1
///      5  u8   bit 0: protected slot state read and is well formed;
///              bit 1: slot A's boot set verifies; bit 2: slot B's does
///      6  u16  zero
///      8  16 bytes: protected slot state in `tarwin-boot`'s encoding
///              (`encodeProtectedSlotConfiguration`), or zero without bit 0
///     24  u64  the anti-rollback floor
///     32  u64  security version of slot A's boot set, or zero without bit 1
///     40  u64  security version of slot B's boot set, or zero without bit 2
///
/// Reads only. Returns false when `output` is not exactly that size.
// Invariant: output and scratch buffers are valid for their stated counts, and every rebasing or subscript stays inside them.
public func writeSlotStateArtifact<A: TrainAuthority, B: BootSetStore, P: ProtectedSlotStore>(
  authority: A, bootSets: inout B, slots: inout P, into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == slotStateArtifactBytes else { return false }
  for index in 0..<output.count { unsafe output[index] = 0 }
  var flags: UInt8 = 0
  if let configuration = slots.read(),
    unsafe encodeProtectedSlotConfiguration(
      configuration,
      into: UnsafeMutableRawBufferPointer(rebasing: output[8..<(8 + protectedSlotFormatBytes)]))
  {
    flags |= 1
  }
  // Invariant: output and scratch buffers are valid for their stated counts, and every rebasing or subscript stays inside them.
  func put(_ value: UInt64, at offset: Int) {
    for index in 0..<8 { unsafe output[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
  }
  put(authority.securityFloor(), at: 24)
  var index: UInt8 = 0
  while let slot = TarwinBoot.BootSlot(rawValue: index) {
    index += 1
    var version: UInt64?
    _ = bootSets.read(slot: slot) {
      version = authority.authenticateBootSet($0)?.securityVersion
      return version != nil
    }
    if let version {
      flags |= slot == .a ? 2 : 4
      put(version, at: slot == .a ? 32 : 40)
    }
  }
  unsafe output[0] = 0x54  // T
  unsafe output[1] = 0x53  // S
  unsafe output[2] = 0x4c  // L
  unsafe output[3] = 0x53  // S
  unsafe output[4] = 1
  unsafe output[5] = flags
  return true
}

/// What a slot-state artifact says.
public struct SlotStateReport: Equatable, Sendable {
  /// Protected slot state, when the device could read it and it was well
  /// formed.
  public var slots: ProtectedSlotConfiguration?
  public var securityFloor: UInt64
  /// The security version of each slot's boot set, when that boot set
  /// verifies.
  public var versionA: UInt64?
  public var versionB: UInt64?
}

/// Read a slot-state artifact (`writeSlotStateArtifact`). Nil when `bytes`
/// is not one: another size, magic or revision, a reserved bit or field
/// set, or slot state its flag promises that does not decode.
// Invariant: output and scratch buffers are valid for their stated counts, and every rebasing or subscript stays inside them.
public func readSlotStateArtifact(_ bytes: UnsafeRawBufferPointer) -> SlotStateReport? {
  guard bytes.count == slotStateArtifactBytes, unsafe bytes[0] == 0x54, unsafe bytes[1] == 0x53,
    unsafe bytes[2] == 0x4c, unsafe bytes[3] == 0x53, unsafe bytes[4] == 1, unsafe bytes[5] & ~7 == 0, unsafe bytes[6] == 0,
    unsafe bytes[7] == 0
  else { return nil }
  // Invariant: output and scratch buffers are valid for their stated counts, and every rebasing or subscript stays inside them.
  func word(_ offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<8 { unsafe value |= UInt64(bytes[offset + index]) << (UInt64(index) * 8) }
    return value
  }
  let flags = unsafe bytes[5]
  var slots: ProtectedSlotConfiguration?
  if flags & 1 != 0 {
    guard
      let read = unsafe decodeProtectedSlotConfiguration(
        UnsafeRawBufferPointer(rebasing: bytes[8..<(8 + protectedSlotFormatBytes)]))
    else { return nil }
    slots = read
  }
  return SlotStateReport(
    slots: slots, securityFloor: word(24), versionA: flags & 2 != 0 ? word(32) : nil,
    versionB: flags & 4 != 0 ? word(40) : nil)
}

/// Export every diagnostic artifact the session permits.
///
/// Each artifact is streamed through `scratch` (at least
/// `slotStateArtifactBytes`; nothing is exported through less) and is
/// independent of the others: one that is absent, withheld or fails does not
/// stop the rest. Nothing on the device is changed; in particular the panic
/// record stays where it is for the logger service of the next normal boot
/// (§28.4). User data is never read.
// Invariant: output and scratch buffers are valid for their stated counts, and every rebasing or subscript stays inside them.
public func exportDiagnostics<
  S: DiagnosticSource, K: DiagnosticSink, A: TrainAuthority, B: BootSetStore, P: ProtectedSlotStore
>(
  session: borrowing RecoverySession, source: inout S, sink: inout K,
  authority: A, bootSets: inout B, slots: inout P, scratch: UnsafeMutableRawBufferPointer
) -> DiagnosticExportReport {
  var report = DiagnosticExportReport()
  guard scratch.count >= slotStateArtifactBytes else { return report }
  var raw: UInt8 = 0
  while let artifact = DiagnosticArtifact(rawValue: raw) {
    raw += 1
    let bit: UInt8 = 1 << artifact.rawValue
    guard session.mayExport(artifact) else {
      report.withheld |= bit
      continue
    }
    if artifact == .slotState {
      let record = unsafe UnsafeMutableRawBufferPointer(rebasing: scratch[0..<slotStateArtifactBytes])  // Invariant: the buffer range is valid and bounded by its checked count.
      var sent = false
      if unsafe writeSlotStateArtifact(  // Invariant: the buffer range is valid and bounded by its checked count.
        authority: authority, bootSets: &bootSets, slots: &slots, into: record),
        sink.begin(artifact, size: UInt64(record.count))
      {
        let content = UnsafeRawBufferPointer(record)
        sent = unsafe sink.write(content) && sink.end(artifact, digest: SHA256.hash(content))  // Invariant: the buffer range is valid and bounded by its checked count.
        if !sent { sink.abandon(artifact) }
      }
      if sent { report.exported |= bit } else { report.failed |= bit }
      continue
    }
    guard let size = source.size(of: artifact) else {
      report.absent |= bit
      continue
    }
    guard sink.begin(artifact, size: size) else {
      report.failed |= bit
      continue
    }
    var hash = SHA256()
    var offset: UInt64 = 0
    var sent = true
    while offset < size {
      let count = Int(min(size - offset, UInt64(scratch.count)))
      let piece = unsafe UnsafeMutableRawBufferPointer(rebasing: scratch[0..<count])  // Invariant: the buffer range is valid and bounded by its checked count.
      guard unsafe source.read(artifact, at: offset, into: piece), unsafe sink.write(UnsafeRawBufferPointer(piece))  // Invariant: the buffer range is valid and bounded by its checked count.
      else {
        sent = false
        break
      }
      unsafe hash.update(UnsafeRawBufferPointer(piece))  // Invariant: the buffer range is valid and bounded by its checked count.
      offset += UInt64(count)
    }
    if sent, sink.end(artifact, digest: hash.finish()) {
      report.exported |= bit
    } else {
      sink.abandon(artifact)
      report.failed |= bit
    }
  }
  return report
}
