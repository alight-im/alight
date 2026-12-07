import TarwinBoot
import TarwinDebugImage
import TarwinPanic
import TarwinTrace

// Tarwin §30.3, "export diagnostics", for the recovery kernel itself: where
// each artifact of the export is on a device that `tarboot` started.
//
// The boot information block (Appendix A.1) names two of them. The previous
// kernel's panic record is at the address of offset 208, inside the memory
// map's panic-record extent; the TCG event log is the extent of offset 160.
// The recovery kernel's own log and, on debug images, the kernel dump are
// byte ranges the kernel composition holds (`DiagnosticBytes`).

/// Physical memory as the recovery kernel reads it: its direct map.
public protocol DiagnosticMemory {
  /// Copy `bytes.count` bytes of physical memory from `address`. False when
  /// any of them is not memory this kernel may read.
  mutating func read(physical address: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool
}

/// One artifact as a range of bytes that does not change while it is
/// exported.
public protocol DiagnosticBytes {
  /// How many bytes there are, or nil when the device holds none.
  mutating func byteCount() -> UInt64?
  mutating func read(at offset: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool
}

/// An artifact the device does not have.
public struct NoDiagnosticBytes: DiagnosticBytes {
  public init() {}
  public mutating func byteCount() -> UInt64? { nil }
  public mutating func read(at offset: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    false
  }
}

/// Whether a panic code's canonical spelling is the diagnostic spelling in
/// the record's fixed cause section. This package is one bridge between the
/// panic and trace packages, so the comparison goes through the spelling
/// (decision PN-031) without adding a package dependency.
private func samePanicDiagnostic(_ code: PanicCode, _ diagnostic: TarwinDiagnostic) -> Bool {
  var same = true
  code.spell { index, value in
    same = same && diagnostic.codeByte(UInt64(index)) == value
  }
  return same
}

/// The diagnostic artifacts of a device started by `tarboot`.
///
/// The panic record is exported only when it is a committed record whose
/// fixed format, CPU evidence and complete log and trace tail records all
/// validate (`validatePanicRecordEvidence` plus the terminal cause payload's
/// canonical panic encoding, §28.4), and then as exactly the record's bytes:
/// a region that holds none, a torn one, one whose checksum fails or one whose tails
/// are not canonical evidence is reported absent, and nothing outside the
/// memory map's panic-record extent is read on the
/// block's word. The record is validated once, when its size is first asked,
/// which reads each of its bytes a bounded number of times; the map is
/// searched once, when the source is made. A kernel dump is exported only when
/// the canonical streaming validator proves its committed header, extent table
/// and every payload byte whole, and then only through the exact committed
/// image length rather than whatever unused blocks the dump partition holds.
public struct BootDiagnosticSource<Memory: DiagnosticMemory, Log: DiagnosticBytes, Dump: DiagnosticBytes>:
  DiagnosticSource
{
  /// The memory map's type of the panic-record extent (Appendix A.1: the
  /// tenth of the types it lists).
  static var panicRecordMapType: UInt32 { 9 }

  private var memory: Memory
  private var recoveryLog: Log
  private var kernelDump: Dump
  /// Where a record may be and how many bytes may be read there.
  private let recordAddress: UInt64
  private let recordCapacity: UInt64
  /// The committed record's length once validated; zero when there is none.
  private var recordBytes: UInt64?
  /// The committed dump image's exact length once validated; zero when there is none.
  private var dumpBytes: UInt64?
  private let logAddress: UInt64
  private let logBytes: UInt64

  /// `info` is the boot information block this kernel was started with.
  public init(
    info: BootInfo, memory: consuming Memory, recoveryLog: consuming Log, kernelDump: consuming Dump
  ) {
    var memory = memory
    var address: UInt64 = 0
    var capacity: UInt64 = 0
    if info.panicRecord != 0, info.mapAddress != 0 {
      var index: UInt64 = 0
      while index < info.mapCount {
        let (offset, overflow) = index.multipliedReportingOverflow(by: 32)
        let (entry, wrapped) = info.mapAddress.addingReportingOverflow(offset)
        guard !overflow, !wrapped,
          let words = Self.mapEntry(&memory, at: entry)
        else { break }
        let (end, past) = words.base.addingReportingOverflow(words.length)
        if words.type == Self.panicRecordMapType, !past, info.panicRecord >= words.base,
          info.panicRecord < end
        {
          address = info.panicRecord
          capacity = min(end - info.panicRecord, PanicLayout.maxBytes)
          break
        }
        index += 1
      }
    }
    recordAddress = address
    recordCapacity = capacity
    recordBytes = capacity == 0 ? 0 : nil
    let (_, logWraps) = info.logAddress.addingReportingOverflow(info.logSize)
    let logHeld = info.logAddress != 0 && info.logSize != 0 && !logWraps
    logAddress = logHeld ? info.logAddress : 0
    logBytes = logHeld ? info.logSize : 0
    self.memory = memory
    self.recoveryLog = recoveryLog
    self.kernelDump = kernelDump
    dumpBytes = nil
  }

  /// One 32-byte memory map entry: base, length and type, little-endian.
  // Invariant: memory reads and byte-source reads are bounds-checked before use, and the caller keeps every buffer valid for the call.
  private static func mapEntry(
    _ memory: inout Memory, at address: UInt64
  ) -> (base: UInt64, length: UInt64, type: UInt32)? {
    var words: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
    return withUnsafeMutableBytes(of: &words) { raw in
      guard unsafe memory.read(physical: address, into: raw) else { return nil }
      return unsafe (
        UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: UInt64.self)),
        UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: 8, as: UInt64.self)),
        UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: 16, as: UInt32.self))
      )
    }
  }

  /// The committed record's length, validating it the first time.
  private mutating func validatedRecordBytes() -> UInt64 {
    if let known = recordBytes { return known }
    var readable = true
    let base = recordAddress
    // A window of the region, so that validation costs one read of memory
    // for every 128 bytes rather than one for each. The width keeps small
    // out-of-order header field reads inside one window while remaining a
    // bounded fixed stack object.
    var window: (
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    var windowStart = UInt64.max
    let capacity = recordCapacity
    // Validate against a local copy of the memory access: the byte closures
    // may not capture the mutating source's `self`, and the value is copied
    // back when validation ends.
    var memory = self.memory
    // Invariant: memory reads and byte-source reads are bounds-checked before use, and the caller keeps every buffer valid for the call.
    let size: UInt64 = withUnsafeMutableBytes(of: &window) { raw in
      let recordByte: (UInt64) -> UInt8 = { offset in
        guard readable, offset < capacity else { return 0 }
        let start = offset & ~127
        if start != windowStart {
          let count = Int(min(128, capacity - start))
          guard
            unsafe memory.read(
              physical: base + start,
              into: UnsafeMutableRawBufferPointer(rebasing: raw[0..<count]))
          else {
            readable = false
            return 0
          }
          windowStart = start
        }
        return unsafe raw[Int(offset - start)]
      }
      guard
        let validation = validatePanicRecordEvidence(capacity, recordByte),
        let terminal = panicLogTailEntry(
          length: validation.tails.logBytes, fromNewest: 0,
          byte: { recordByte(validation.tails.logOffset + $0) }),
        let terminalCause = PanicCauseEncoding.decode(
          byteCount: Int(terminal.length), { terminal.bytes[$0] }),
        samePanicDiagnostic(terminalCause.cause.code, validation.cause)
      else { return 0 }
      return validation.length
    }
    self.memory = memory
    let bytes = readable ? size : 0
    recordBytes = bytes
    return bytes
  }

  /// The committed dump image's exact length, validating it the first time.
  /// Validation is streaming and uses the same bounded 128-byte window rule
  /// as panic-record validation: a byte source that cannot be read, or one
  /// whose committed bytes stop before the image ends, is absent evidence.
  private mutating func validatedDumpBytes() -> UInt64 {
    if let known = dumpBytes { return known }
    guard let capacity = kernelDump.byteCount(), capacity != 0 else {
      dumpBytes = 0
      return 0
    }
    var readable = true
    var window: (
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    var windowStart = UInt64.max
    // Validate against a local copy of the dump access, as in
    // `validatedRecordBytes`: the byte closure may not capture the mutating
    // source's `self`.
    var dump = kernelDump
    // Invariant: byte-source reads are bounds-checked before use, and the caller keeps every buffer valid for the call.
    let size: UInt64 = withUnsafeMutableBytes(of: &window) { raw in
      let dumpByte: (UInt64) -> UInt8? = { offset in
        guard readable, offset < capacity else { return nil }
        let start = offset & ~127
        if start != windowStart {
          let count = Int(min(128, capacity - start))
          guard
            unsafe dump.read(
              at: start,
              into: UnsafeMutableRawBufferPointer(rebasing: raw[0..<count]))
          else {
            readable = false
            return nil
          }
          windowStart = start
        }
        return unsafe raw[Int(offset - start)]
      }
      return validateKernelDumpEvidence(capacity: capacity, byte: dumpByte)?.bytes ?? 0
    }
    kernelDump = dump
    let bytes = readable ? size : 0
    dumpBytes = bytes
    return bytes
  }

  public mutating func size(of artifact: DiagnosticArtifact) -> UInt64? {
    switch artifact {
    case .panicRecord:
      let bytes = validatedRecordBytes()
      return bytes == 0 ? nil : bytes
    case .measurementLog: return logBytes == 0 ? nil : logBytes
    case .recoveryLog: return recoveryLog.byteCount()
    case .kernelDump:
      let bytes = validatedDumpBytes()
      return bytes == 0 ? nil : bytes
    // The export writes this one itself.
    case .slotState: return nil
    }
  }

  // Invariant: memory reads and byte-source reads are bounds-checked before use, and the caller keeps every buffer valid for the call.
  public mutating func read(
    _ artifact: DiagnosticArtifact, at offset: UInt64, into bytes: UnsafeMutableRawBufferPointer
  ) -> Bool {
    let count = UInt64(bytes.count)
    switch artifact {
    case .panicRecord:
      let held = validatedRecordBytes()
      guard offset <= held, count <= held - offset else { return false }
      return unsafe memory.read(physical: recordAddress + offset, into: bytes)
    case .measurementLog:
      guard offset <= logBytes, count <= logBytes - offset else { return false }
      return unsafe memory.read(physical: logAddress + offset, into: bytes)
    case .recoveryLog: return unsafe recoveryLog.read(at: offset, into: bytes)
    case .kernelDump:
      let held = validatedDumpBytes()
      guard held != 0, offset <= held, count <= held - offset else { return false }
      return unsafe kernelDump.read(at: offset, into: bytes)
    case .slotState: return false
    }
  }
}
