/// One StartupEntry as it appears in a kernel-written LaunchRequest. The
/// handle is already a name in the Launcher's table: the kernel moved or
/// minted every capability before serializing the request. `rights` is the
/// narrowing mask of a parent-supplied entry. Kernel-minted executable, job
/// and LaunchInfo entries carry zero because no parent narrowing mask is
/// being conveyed; their already installed table handles carry the exact
/// rights the object owner minted before serialization.
public struct LaunchRequestEntryWireRecord: Equatable, Sendable {
  public let tag: UInt32
  public let rights: UInt32
  public let handle: UInt64

  public init(tag: UInt32, rights: UInt32, handle: UInt64) {
    self.tag = tag
    self.rights = rights
    self.handle = handle
  }
}

/// The fixed part of one kernel-written LaunchRequest after every fact that
/// does not depend on the entry vector has been validated. `entryCount` is
/// part of the semantic header because the packed flags/count word is the
/// only authority for how many entry records follow it.
public struct LaunchRequestHeaderWireRecord: Equatable, Sendable {
  public let id: UInt64
  public let parentProcess: UInt64
  public let parentJob: UInt64
  public let flags: UInt32
  public let stackSize: UInt64
  public let name: ProcessDiagnosticName
  public let entryCount: Int

  public init?(
    id: UInt64,
    parentProcess: UInt64,
    parentJob: UInt64,
    flags: UInt32,
    stackSize: UInt64,
    name: ProcessDiagnosticName,
    entryCount: Int
  ) {
    guard id != 0, parentProcess != 0, parentJob != 0,
      flags & ~LaunchRequestWire.validFlagsMask == 0,
      entryCount > 0, entryCount <= LaunchRequestWire.maximumEntryCount
    else { return nil }
    self.id = id
    self.parentProcess = parentProcess
    self.parentJob = parentJob
    self.flags = flags
    self.stackSize = stackSize
    self.name = name
    self.entryCount = entryCount
  }
}

public enum LaunchRequestWireIssue: Equatable, Sendable {
  case shortHeader(actual: Int)
  case tooManyEntries(UInt32)
  case inexactByteCount(expected: Int, actual: Int)
  case outputEntriesTooSmall(required: Int, actual: Int)
  case outputTooSmall(required: Int, actual: Int)
  case entryCountMismatch(header: Int, entries: Int)
  case invalidRequestID
  case invalidParentProcess
  case invalidParentJob
  case unknownFlags(UInt32)
  case nameTooLong(UInt64)
  case malformedNameUTF8
  case nonzeroNamePadding(offset: Int)
  case nonzeroReserved(offset: Int)
  case missingExecutable(entry: Int, tag: UInt32)
  case kernelEntryRightsNotZero(entry: Int, tag: UInt32)
  case misorderedKernelEntry(entry: Int, tag: UInt32)
  case reservedParentTag(entry: Int, tag: UInt32)
  case invalidHandle(entry: Int)
  case duplicateTag(entry: Int, firstEntry: Int, tag: UInt32)
  case duplicateHandle(entry: Int, firstEntry: Int, handle: UInt64)
  case inconsistent
}

public enum LaunchRequestWireParseOutcome: Equatable, Sendable {
  case valid(LaunchRequestHeaderWireRecord)
  case refused(LaunchRequestWireIssue)
}

public enum LaunchRequestWireWriteOutcome: Equatable, Sendable {
  case written(byteCount: Int)
  case refused(LaunchRequestWireIssue)
}

/// Canonical byte contract of the request `Launch.next` writes for the
/// Launcher. Version one has a fixed 128-byte little-endian header followed
/// by one sixteen-byte StartupEntry for each moved capability:
///
/// | Offset | Size | Field |
/// | --- | --- | --- |
/// | 0 | u64 | nonzero request identifier answered by `Launch.complete` |
/// | 8 | u64 | nonzero launching-process object identifier |
/// | 16 | u64 | nonzero parent-job object identifier |
/// | 24 | u32 | launch flags; bits 0 through 2 are suspended, inherit-QoS and confined |
/// | 28 | u32 | entry count, 1 through 259 |
/// | 32 | u64 | requested main-thread stack bytes; zero remains the default selector |
/// | 40 | u64 | diagnostic-name byte count, at most 64 |
/// | 48 | 64 bytes | UTF-8 name prefix followed by zero padding |
/// | 112 | 16 bytes | reserved zero |
///
/// The first entry is the executable (tag 14). The optional job (tag 13)
/// and LaunchInfo arguments (tag 8) follow in that order when present. Every
/// remaining entry is parent-suppliable by the Startup authority rule. The
/// order is semantic rather than cosmetic: the Launcher's strict view names
/// the executable first and treats the other kernel-minted entries as the
/// exact authority the kernel added before the parent's vector.
public enum LaunchRequestWire {
  public static let headerByteCount = 128
  public static let maximumEntryCount = 259
  public static let maximumByteCount = headerByteCount + maximumEntryCount * 16

  public static let argumentsTag: UInt32 = 8
  public static let jobTag: UInt32 = 13
  public static let executableTag: UInt32 = 14

  public static let suspendedFlag: UInt32 = 1 << 0
  public static let inheritQoSFlag: UInt32 = 1 << 1
  public static let confinedFlag: UInt32 = 1 << 2
  public static let validFlagsMask: UInt32 = suspendedFlag | inheritQoSFlag | confinedFlag

  /// Parse one exact kernel-written request. The input slice is the exact
  /// result byte count returned by `Launch.next`, not the maximum-sized
  /// receiving buffer: trailing spare capacity is not part of the message.
  /// Every fixed-field, padding, entry-order, nonzero-handle and duplicate
  /// fact is proved before the first decoded entry is written, so malformed
  /// wire input cannot become partially authority-bearing Launcher state.
  public static func parse(
    bytes: UnsafeRawBufferPointer,
    into outputEntries: UnsafeMutableBufferPointer<LaunchRequestEntryWireRecord>
  ) -> LaunchRequestWireParseOutcome {
    guard bytes.count >= headerByteCount else {
      return .refused(.shortHeader(actual: bytes.count))
    }
    let packedFlagsAndCount = loadUInt64(bytes, at: 24)
    let flags = UInt32(truncatingIfNeeded: packedFlagsAndCount)
    let entryCountWord = UInt32(truncatingIfNeeded: packedFlagsAndCount >> 32)
    guard entryCountWord <= UInt32(maximumEntryCount) else {
      return .refused(.tooManyEntries(entryCountWord))
    }
    let entryCount = Int(entryCountWord)
    let expectedBytes = headerByteCount + entryCount * 16
    guard bytes.count == expectedBytes else {
      return .refused(.inexactByteCount(expected: expectedBytes, actual: bytes.count))
    }
    guard outputEntries.count >= entryCount else {
      return .refused(.outputEntriesTooSmall(required: entryCount, actual: outputEntries.count))
    }

    let id = loadUInt64(bytes, at: 0)
    guard id != 0 else { return .refused(.invalidRequestID) }
    let parentProcess = loadUInt64(bytes, at: 8)
    guard parentProcess != 0 else { return .refused(.invalidParentProcess) }
    let parentJob = loadUInt64(bytes, at: 16)
    guard parentJob != 0 else { return .refused(.invalidParentJob) }
    let unknownFlags = flags & ~validFlagsMask
    guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }

    let nameCountWord = loadUInt64(bytes, at: 40)
    guard nameCountWord <= UInt64(ProcessDiagnosticName.maximumByteCount) else {
      return .refused(.nameTooLong(nameCountWord))
    }
    let nameCount = Int(nameCountWord)
    let nameBytes = UnsafeRawBufferPointer(rebasing: bytes[48..<(48 + nameCount)])
    guard DiagnosticUTF8.isValid(nameBytes) else { return .refused(.malformedNameUTF8) }
    for offset in (48 + nameCount)..<112 where bytes[offset] != 0 {
      return .refused(.nonzeroNamePadding(offset: offset))
    }
    for offset in 112..<headerByteCount where bytes[offset] != 0 {
      return .refused(.nonzeroReserved(offset: offset))
    }
    guard let name = ProcessDiagnosticName(nameBytes) else {
      return .refused(.inconsistent)
    }

    if let issue = validateEntries(bytes: bytes, count: entryCount) {
      return .refused(issue)
    }
    guard let header = LaunchRequestHeaderWireRecord(
      id: id,
      parentProcess: parentProcess,
      parentJob: parentJob,
      flags: flags,
      stackSize: loadUInt64(bytes, at: 32),
      name: name,
      entryCount: entryCount)
    else {
      return .refused(.inconsistent)
    }

    for entryIndex in 0..<entryCount {
      outputEntries[entryIndex] = entry(at: entryIndex, in: bytes)
    }
    return .valid(header)
  }

  /// Write one canonical request after proving the complete semantic shape.
  /// `header.entryCount` must be exactly the borrowed entry slice's count:
  /// treating one as authoritative for the other would let a stale count
  /// rename the vector's extent. The output may be larger than the request
  /// because `Launch.next` receives a maximum-sized buffer; only the exact
  /// canonical prefix is written. No byte is written on refusal.
  public static func write(
    header: LaunchRequestHeaderWireRecord,
    entries: UnsafeBufferPointer<LaunchRequestEntryWireRecord>,
    into output: UnsafeMutableRawBufferPointer
  ) -> LaunchRequestWireWriteOutcome {
    guard entries.count == header.entryCount else {
      return .refused(.entryCountMismatch(header: header.entryCount, entries: entries.count))
    }
    let requiredBytes = headerByteCount + entries.count * 16
    guard output.count >= requiredBytes else {
      return .refused(.outputTooSmall(required: requiredBytes, actual: output.count))
    }
    if let issue = validateEntries(entries) {
      return .refused(issue)
    }

    storeUInt64(header.id, into: output, at: 0)
    storeUInt64(header.parentProcess, into: output, at: 8)
    storeUInt64(header.parentJob, into: output, at: 16)
    storeUInt64(UInt64(header.flags) | UInt64(UInt32(entries.count)) << 32, into: output, at: 24)
    storeUInt64(header.stackSize, into: output, at: 32)
    storeUInt64(UInt64(header.name.byteCount), into: output, at: 40)
    for index in 0..<ProcessDiagnosticName.maximumByteCount {
      output[48 + index] = header.name.byte(at: index) ?? 0
    }
    for index in 112..<headerByteCount {
      output[index] = 0
    }
    for entryIndex in entries.indices {
      let entry = entries[entryIndex]
      let at = headerByteCount + entryIndex * 16
      storeUInt32(entry.tag, into: output, at: at)
      storeUInt32(entry.rights, into: output, at: at + 4)
      storeUInt64(entry.handle, into: output, at: at + 8)
    }
    return .written(byteCount: requiredBytes)
  }

  /// Validate a decoded entry vector with the same total ordering rules the
  /// wire parser proves. This is separate from byte decoding so production
  /// composition can validate the exact grant/vector facts it already holds
  /// without first serializing them.
  public static func validateEntries(
    _ entries: UnsafeBufferPointer<LaunchRequestEntryWireRecord>
  ) -> LaunchRequestWireIssue? {
    guard !entries.isEmpty else { return .missingExecutable(entry: 0, tag: 0) }
    for entryIndex in entries.indices {
      if entries[entryIndex].handle == 0 { return .invalidHandle(entry: entryIndex) }
      for priorIndex in 0..<entryIndex {
        let prior = entries[priorIndex]
        let entry = entries[entryIndex]
        if prior.tag == entry.tag {
          return .duplicateTag(entry: entryIndex, firstEntry: priorIndex, tag: entry.tag)
        }
        if prior.handle == entry.handle {
          return .duplicateHandle(entry: entryIndex, firstEntry: priorIndex, handle: entry.handle)
        }
      }
    }
    return validateEntryOrder(index: 0, count: entries.count) {
      entries[$0]
    }
  }

  private static func validateEntries(
    bytes: UnsafeRawBufferPointer, count: Int
  ) -> LaunchRequestWireIssue? {
    guard count > 0 else { return .missingExecutable(entry: 0, tag: 0) }
    for entryIndex in 0..<count {
      let record = entry(at: entryIndex, in: bytes)
      if record.handle == 0 { return .invalidHandle(entry: entryIndex) }
      for priorIndex in 0..<entryIndex {
        let prior = entry(at: priorIndex, in: bytes)
        if prior.tag == record.tag {
          return .duplicateTag(entry: entryIndex, firstEntry: priorIndex, tag: record.tag)
        }
        if prior.handle == record.handle {
          return .duplicateHandle(entry: entryIndex, firstEntry: priorIndex, handle: record.handle)
        }
      }
    }
    return validateEntryOrder(index: 0, count: count) {
      entry(at: $0, in: bytes)
    }
  }

  private static func validateEntryOrder(
    index first: Int, count: Int, entry: (Int) -> LaunchRequestEntryWireRecord
  ) -> LaunchRequestWireIssue? {
    var index = first
    guard index < count else { return .missingExecutable(entry: 0, tag: 0) }
    let executable = entry(index)
    guard executable.tag == executableTag else {
      return .missingExecutable(entry: index, tag: executable.tag)
    }
    guard executable.rights == 0 else {
      return .kernelEntryRightsNotZero(entry: index, tag: executable.tag)
    }
    index += 1

    if index < count && entry(index).tag == jobTag {
      guard entry(index).rights == 0 else {
        return .kernelEntryRightsNotZero(entry: index, tag: jobTag)
      }
      index += 1
    }
    if index < count && entry(index).tag == argumentsTag {
      guard entry(index).rights == 0 else {
        return .kernelEntryRightsNotZero(entry: index, tag: argumentsTag)
      }
      index += 1
    }

    while index < count {
      let record = entry(index)
      guard StartupMessageContract.parentMaySupplyTag(record.tag) else {
        if record.tag == argumentsTag || record.tag == jobTag || record.tag == executableTag {
          return .misorderedKernelEntry(entry: index, tag: record.tag)
        }
        return .reservedParentTag(entry: index, tag: record.tag)
      }
      index += 1
    }
    return nil
  }

  private static func entry(
    at index: Int, in bytes: UnsafeRawBufferPointer
  ) -> LaunchRequestEntryWireRecord {
    let at = headerByteCount + index * 16
    return LaunchRequestEntryWireRecord(
      tag: loadUInt32(bytes, at: at),
      rights: loadUInt32(bytes, at: at + 4),
      handle: loadUInt64(bytes, at: at + 8))
  }

  private static func loadUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    UInt32(bytes[offset])
      | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16
      | UInt32(bytes[offset + 3]) << 24
  }

  private static func loadUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    UInt64(loadUInt32(bytes, at: offset))
      | UInt64(loadUInt32(bytes, at: offset + 4)) << 32
  }

  private static func storeUInt32(
    _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    output[offset] = UInt8(truncatingIfNeeded: value)
    output[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    output[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    output[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func storeUInt64(
    _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    storeUInt32(UInt32(truncatingIfNeeded: value), into: output, at: offset)
    storeUInt32(UInt32(truncatingIfNeeded: value >> 32), into: output, at: offset + 4)
  }
}
