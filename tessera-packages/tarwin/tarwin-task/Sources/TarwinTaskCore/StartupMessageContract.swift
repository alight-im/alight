/// Validated header of the version-one Startup message. The message body is
/// little-endian and exactly 48 bytes plus eight bytes per entry; the handles
/// themselves travel in the channel message's handle array rather than in
/// these bytes.
public struct StartupMessageHeader: Equatable, Sendable {
  public let flags: UInt32
  public let application: UInt64
  public let process: UInt64
  public let job: UInt64
  public let entryCount: Int

  public init(flags: UInt32, application: UInt64, process: UInt64, job: UInt64, entryCount: Int) {
    self.flags = flags
    self.application = application
    self.process = process
    self.job = job
    self.entryCount = entryCount
  }
}

public enum StartupMessageWireIssue: Equatable, Sendable {
  case shortHeader
  case badMagic
  case unsupportedVersion(UInt32)
  case tooManyEntries(UInt32)
  case inexactByteCount(expected: Int, actual: Int)
  case handleCountMismatch(entries: Int, handles: Int)
  case nonzeroReserved
  case handleIndexOutOfRange(entry: Int, index: UInt32)
  case handleIndexReused(entry: Int, firstEntry: Int, index: UInt32)
}

public enum StartupMessageWireAssessment: Equatable, Sendable {
  case valid(StartupMessageHeader)
  case refused(StartupMessageWireIssue)
}

public enum StartupMessageLaunchIssue: Equatable, Sendable {
  case wire(StartupMessageWireIssue)
  /// The bootstrap-channel fact or the contract's exact startup-handle count
  /// did not match the message that arrived. This is distinct from malformed
  /// wire bytes because the channel/count facts belong to launch authority.
  case authorityMismatch
  case unknownFlags(UInt32)
  case identityMismatch
  /// Zero and tags 15 through 4095 are reserved Tessera authority in a
  /// version-one message. Tag 15 (`SystemRoot`) is early-system authority
  /// synthesized when no Startup message exists, not an entry such a message
  /// may carry.
  case invalidTag(entry: Int, tag: UInt32)
  case duplicateTag(entry: Int, firstEntry: Int, tag: UInt32)
}

public enum StartupMessageLaunchAssessment: Equatable, Sendable {
  case valid(StartupMessageHeader)
  case refused(StartupMessageLaunchIssue)
}

/// One parent-supplied StartupEntry after the object owner has attached the
/// source handle's current rights. `rights` is the wire field: zero passes
/// the handle unchanged, while a nonzero mask narrows the source rights and
/// may never create authority the source did not already carry.
public struct ParentStartupEntry: Equatable, Sendable {
  public let tag: UInt32
  public let rights: UInt32
  public let handle: UInt64
  public let sourceRights: UInt64

  public init(tag: UInt32, rights: UInt32, handle: UInt64, sourceRights: UInt64) {
    self.tag = tag
    self.rights = rights
    self.handle = handle
    self.sourceRights = sourceRights
  }
}

/// One parent-supplied StartupEntry exactly as decoded from the launch
/// record's wire bytes. Unlike `ParentStartupEntry`, this value deliberately
/// carries no source-rights evidence: the object owner has not proved the
/// handle yet. It is therefore wire input, never authority-bearing launch
/// state. Tag, nonzero-handle and duplicate validation are performed by the
/// vector codec before it writes decoded output.
public struct ParentStartupEntryWireRecord: Equatable, Sendable {
  public let tag: UInt32
  /// The public narrowing mask. Zero passes the source handle unchanged;
  /// nonzero bits are interpreted only after the object owner attaches the
  /// source rights, because the wire alone cannot prove widening.
  public let rights: UInt32
  /// Raw handle value in the launching process's table. Zero is malformed
  /// input, but type, rights and existence remain object-owner proof.
  public let handle: UInt64

  public init(tag: UInt32, rights: UInt32, handle: UInt64) {
    self.tag = tag
    self.rights = rights
    self.handle = handle
  }

  /// Attach the object owner's exact current-rights evidence for `handle`.
  /// The result is the first authority-aware form of the entry; calling this
  /// before the owner has proved the handle is a composition error, not a
  /// wire-validation shortcut.
  public func attachingSourceRights(_ sourceRights: UInt64) -> ParentStartupEntry {
    ParentStartupEntry(
      tag: tag, rights: rights, handle: handle, sourceRights: sourceRights)
  }
}

public enum ParentStartupEntryWireIssue: Equatable, Sendable {
  case inexactByteCount(actual: Int)
  case tooManyEntries(Int)
  case outputTooSmall(required: Int, actual: Int)
  case reservedTag(entry: Int, tag: UInt32)
  case invalidHandle(entry: Int)
  case duplicateTag(entry: Int, firstEntry: Int, tag: UInt32)
  case duplicateHandle(entry: Int, firstEntry: Int, handle: UInt64)
}

public enum ParentStartupEntryWireParseOutcome: Equatable, Sendable {
  case written(count: Int)
  case refused(ParentStartupEntryWireIssue)
}

/// Validation of a copied parent-entry vector that does not need a decoded
/// copy. Launch admission must make this decision before any handle moves and
/// under a fixed 256-entry bound, but the syscall edge already owns the exact
/// canonical bytes it will forward; allocating parallel decoded scratch solely
/// to prove those bytes would double the transient kernel-stack footprint.
public enum ParentStartupEntryWireValidationOutcome: Equatable, Sendable {
  case valid(count: Int)
  case refused(ParentStartupEntryWireIssue)
}

public enum ParentStartupEntriesIssue: Equatable, Sendable {
  case tooManyEntries(Int)
  case invalidHandle(entry: Int)
  case reservedTag(entry: Int, tag: UInt32)
  case duplicateTag(entry: Int, firstEntry: Int, tag: UInt32)
  /// The same handle cannot be moved into the child twice. Because every
  /// StartupEntry consumes its source handle on submission, repeating the
  /// value would either fail midway or silently duplicate authority.
  case duplicateHandle(entry: Int, firstEntry: Int, handle: UInt64)
  case rightsWiden(entry: Int, requested: UInt32)
}

public enum ParentStartupEntriesAssessment: Equatable, Sendable {
  case valid
  case refused(ParentStartupEntriesIssue)
}

/// One entry the Launcher intends to place in a Startup message, together
/// with the exact parent entry whose moved authority it conveys. nil parent
/// provenance means Launcher-minted authority. A nonnil index is not a claim
/// made by the parent or by spare wire bytes: it is kernel-side transfer
/// evidence assembled when the launch request moved the handle into the
/// Launcher's table, and it is what prevents the Launcher from validating one
/// set of parent entries while writing another set into the child.
public struct StartupMessageAssemblyEntry: Equatable, Sendable {
  public let tag: UInt32
  public let handleIndex: UInt32
  public let parentEntry: Int?

  public init(tag: UInt32, handleIndex: UInt32, parentEntry: Int? = nil) {
    self.tag = tag
    self.handleIndex = handleIndex
    self.parentEntry = parentEntry
  }
}

/// Kernel-side evidence for one handle-array position of the channel write
/// that will carry the Startup message. `handle` is the exact nonzero
/// Launcher-table handle the write consumes and `rights` is the exact rights
/// value after every narrowing already applied to that handle. The evidence
/// is parallel to the message handle array, not part of the wire bytes: it is
/// what lets assembly prove that parent provenance became the same moved
/// authority the channel owner is about to transfer.
public struct StartupHandleTransferEvidence: Equatable, Sendable {
  public let handle: UInt64
  public let rights: UInt64

  public init(handle: UInt64, rights: UInt64) {
    self.handle = handle
    self.rights = rights
  }
}

/// Why canonical Startup-message assembly was refused. Refusal happens before
/// the first output byte is written: assembly is launch authority, so a
/// malformed partial message must never become visible even in caller-owned
/// scratch that a later mistake might enqueue.
public enum StartupMessageAssemblyIssue: Equatable, Sendable {
  case tooManyEntries(Int)
  case outputTooSmall(required: Int, actual: Int)
  case authorityMismatch
  case invalidTag(entry: Int, tag: UInt32)
  case duplicateTag(entry: Int, firstEntry: Int, tag: UInt32)
  case handleIndexOutOfRange(entry: Int, index: UInt32)
  case handleIndexReused(entry: Int, firstEntry: Int, index: UInt32)
  case parentEntries(ParentStartupEntriesIssue)
  case parentReferenceOutOfRange(entry: Int, parentEntry: Int)
  case parentReferenceReused(entry: Int, firstEntry: Int, parentEntry: Int)
  case parentTagMismatch(entry: Int, parentEntry: Int, messageTag: UInt32, parentTag: UInt32)
  /// A validated parent entry had no message entry marked as carrying it.
  /// Because tags are unique, this is exact evidence of dropped authority
  /// rather than an ordering preference.
  case parentEntryMissing(parentEntry: Int, tag: UInt32)
  /// The channel-transfer evidence is not parallel to the exact handle array
  /// the write will carry. Because handle indexes are validated against the
  /// array, mismatched evidence cannot be interpreted safely.
  case transferCountMismatch(handles: Int, transfers: Int)
  /// A handle-array position cannot be the zero absence sentinel regardless
  /// of which entry names it.
  case invalidTransferHandle(handle: Int)
  /// The handle at a parent-provenance position is not the exact moved handle
  /// launch-request admission recorded for that parent entry.
  case parentTransferHandleMismatch(
    parentEntry: Int, handleIndex: Int, expected: UInt64, actual: UInt64)
  /// The rights at a parent-provenance position are not exactly the source
  /// rights after the entry's pass-as-is or narrowing rule.
  case parentTransferRightsMismatch(
    parentEntry: Int, handleIndex: Int, expected: UInt64, actual: UInt64)
}

public enum StartupMessageAssemblyOutcome: Equatable, Sendable {
  case written(byteCount: Int)
  case refused(StartupMessageAssemblyIssue)
}

/// Borrowed evidence of one present Startup message and its channel handle
/// array. The launch owner keeps the underlying message storage alive for the
/// validation edge; the value itself performs no copy and owns nothing. nil
/// evidence at launch validation is the early-system no-message shape, never
/// a zero-handle ordinary launch.
public struct StartupMessageEvidence {
  public let bytes: UnsafeRawBufferPointer
  public let handles: UnsafeBufferPointer<UInt64>

  public init(bytes: UnsafeRawBufferPointer, handles: UnsafeBufferPointer<UInt64>) {
    self.bytes = bytes
    self.handles = handles
  }
}

/// Kernel-side validation of the Startup message and the parent entries the
/// Launcher may accept. LibTessera's user-side parser is deliberately the
/// parity reference for the wire shape: exact version-one byte count, at
/// most 64 handles, one entry per received handle and every handle index
/// used exactly once. Launch admission then adds the kernel-owned facts the
/// parser cannot know: immutable process identity, exact job membership,
/// bootstrap-channel identity, the count recorded before launch and the
/// authority boundaries of parent-supplied entries.
public enum StartupMessageContract {
  public static let magic: UInt32 = 0x5453_5254
  public static let version: UInt32 = 1
  public static let headerByteCount = 48
  public static let maximumHandleCount = 64
  /// EX-125's bound on the parent-supplied vector of one launch request.
  /// This is deliberately separate from the 64-handle Startup-message channel
  /// capacity: launch admission bounds its copied input before the Launcher
  /// later assembles the smaller message that the child receives.
  public static let maximumLaunchParentEntryCount = 256
  public static let isMainProcessFlag: UInt32 = 1 << 0
  public static let debugImageFlag: UInt32 = 1 << 1
  public static let certifiedDeviceFlag: UInt32 = 1 << 2
  public static let validFlagsMask: UInt32 = isMainProcessFlag | debugImageFlag | certifiedDeviceFlag

  /// Whether a parent may supply this tag in `LaunchOptions.initialHandles`.
  /// Standard streams are explicitly parent-shape authority and tags 4096
  /// and above are application protocols. Every other numbered tag is either
  /// Launcher-minted authority or reserved Tessera authority.
  public static func parentMaySupplyTag(_ tag: UInt32) -> Bool {
    (tag >= 9 && tag <= 11) || tag >= 4096
  }

  private static func validMessageTag(_ tag: UInt32) -> Bool {
    (tag >= 1 && tag <= 14) || tag >= 4096
  }

  private static func startupWireByte(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
    UInt32(bytes[at])
  }

  private static func loadUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
    startupWireByte(bytes, offset)
      | startupWireByte(bytes, offset + 1) << 8
      | startupWireByte(bytes, offset + 2) << 16
      | startupWireByte(bytes, offset + 3) << 24
  }

  private static func loadUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
    UInt64(loadUInt32(bytes, at: offset))
      | UInt64(loadUInt32(bytes, at: offset + 4)) << 32
  }

  private static func storeUInt32(
    _ value: UInt32, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    bytes[offset] = UInt8(truncatingIfNeeded: value)
    bytes[offset + 1] = UInt8(truncatingIfNeeded: value >> 8)
    bytes[offset + 2] = UInt8(truncatingIfNeeded: value >> 16)
    bytes[offset + 3] = UInt8(truncatingIfNeeded: value >> 24)
  }

  private static func storeUInt64(
    _ value: UInt64, into bytes: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    storeUInt32(UInt32(truncatingIfNeeded: value), into: bytes, at: offset)
    storeUInt32(UInt32(truncatingIfNeeded: value >> 32), into: bytes, at: offset + 4)
  }

  /// Byte count of the canonical message prefix for an entry count within
  /// the channel's fixed handle capacity. Returning nil rather than wrapping
  /// or clamping keeps oversized input a refusal at the boundary that names it.
  public static func serializedByteCount(entryCount: Int) -> Int? {
    guard entryCount >= 0, entryCount <= maximumHandleCount else { return nil }
    return headerByteCount + entryCount * 8
  }

  /// The exact rights a parent entry carries into the child after its wire
  /// narrowing rule. Zero means pass as-is; otherwise the mask can only remove
  /// bits because `validateParentEntries` has already refused widening.
  public static func effectiveRights(of entry: ParentStartupEntry) -> UInt64 {
    entry.rights == 0 ? entry.sourceRights : entry.sourceRights & UInt64(entry.rights)
  }

  /// Validate the exact version-one wire shape in parity with LibTessera's
  /// user-side `StartupMessage` parser. The function performs no allocation
  /// and reads only the supplied message bytes; because the entry count is
  /// bounded before entry validation, the index bitmap pass has a fixed
  /// 64-entry worst case rather than user-controlled amplification.
  public static func validateWire(
    bytes: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<UInt64>
  ) -> StartupMessageWireAssessment {
    guard bytes.count >= headerByteCount else { return .refused(.shortHeader) }
    guard loadUInt32(bytes, at: 0) == magic else { return .refused(.badMagic) }
    let version = loadUInt32(bytes, at: 4)
    guard version == Self.version else { return .refused(.unsupportedVersion(version)) }
    let rawEntryCount = loadUInt32(bytes, at: 8)
    guard rawEntryCount <= UInt32(maximumHandleCount) else {
      return .refused(.tooManyEntries(rawEntryCount))
    }
    let entryCount = Int(rawEntryCount)
    let expectedByteCount = headerByteCount + entryCount * 8
    guard bytes.count == expectedByteCount else {
      return .refused(.inexactByteCount(expected: expectedByteCount, actual: bytes.count))
    }
    guard handles.count == entryCount else {
      return .refused(.handleCountMismatch(entries: entryCount, handles: handles.count))
    }
    guard loadUInt64(bytes, at: 40) == 0 else { return .refused(.nonzeroReserved) }

    var seenIndices: UInt64 = 0
    for entry in 0..<entryCount {
      let index = loadUInt32(bytes, at: headerByteCount + entry * 8 + 4)
      guard index < rawEntryCount else {
        return .refused(.handleIndexOutOfRange(entry: entry, index: index))
      }
      let bit = UInt64(1) << UInt64(index)
      guard seenIndices & bit == 0 else {
        var firstEntry = 0
        for candidate in 0..<entry
          where loadUInt32(bytes, at: headerByteCount + candidate * 8 + 4) == index
        {
          firstEntry = candidate
          break
        }
        return .refused(.handleIndexReused(entry: entry, firstEntry: firstEntry, index: index))
      }
      seenIndices |= bit
    }

    return .valid(StartupMessageHeader(
      flags: loadUInt32(bytes, at: 12),
      application: loadUInt64(bytes, at: 16),
      process: loadUInt64(bytes, at: 24),
      job: loadUInt64(bytes, at: 32),
      entryCount: entryCount))
  }

  /// Validate a present Startup message as authority for one exact process
  /// launch. This composes the user-side wire shape with facts only the
  /// kernel-side launcher can know: the child-local bootstrap channel must
  /// be the contract's sole initial handle, the message's handle count must
  /// equal the immutable launch contract's count, identity fields must match
  /// the process and job being created, no reserved or duplicate tag may be
  /// present, and the flags must agree with immutable signing and main-process
  /// identity. Validation is deliberately performed before the main thread
  /// becomes runnable; once user code can read the message it is too late to
  /// refuse malformed startup authority without terminating a process that
  /// already escaped.
  public static func validateForLaunch(
    contract: ProcessLaunchContract,
    job: UInt64,
    bytes: UnsafeRawBufferPointer,
    handles: UnsafeBufferPointer<UInt64>,
    channelInHandleTable: UInt64
  ) -> StartupMessageLaunchAssessment {
    let wire = validateWire(bytes: bytes, handles: handles)
    guard case .valid(let header) = wire else {
      if case .refused(let issue) = wire {
        return .refused(.wire(issue))
      }
      return .refused(.wire(.shortHeader))
    }
    guard ProcessLaunchValidation.validateStartupAuthority(
      contract: contract,
      channelInHandleTable: channelInHandleTable,
      startupMessagePresent: true,
      handlesInMessage: UInt32(handles.count))
    else { return .refused(.authorityMismatch) }

    let unknownFlags = header.flags & ~validFlagsMask
    guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
    let isMain = header.flags & isMainProcessFlag != 0
    let debugImage = header.flags & debugImageFlag != 0
    let certifiedDevice = header.flags & certifiedDeviceFlag != 0
    guard isMain == contract.identity.isMain,
      debugImage == (contract.identity.signingSource == .developer),
      certifiedDevice == (contract.identity.signingSource == .device),
      header.application == contract.identity.application,
      header.process == contract.identity.process,
      header.job == job
    else { return .refused(.identityMismatch) }

    for entry in 0..<header.entryCount {
      let tag = loadUInt32(bytes, at: headerByteCount + entry * 8)
      guard validMessageTag(tag) else {
        return .refused(.invalidTag(entry: entry, tag: tag))
      }
      for prior in 0..<entry
        where loadUInt32(bytes, at: headerByteCount + prior * 8) == tag
      {
        return .refused(.duplicateTag(entry: entry, firstEntry: prior, tag: tag))
      }
    }
    return .valid(header)
  }

  /// Assemble the canonical Startup message for one exact launch into
  /// caller-pinned output. Identity and flags are derived only from the
  /// immutable launch contract and the exact job, never copied from assembly
  /// input, so the producer cannot disagree with the validator about which
  /// process the message describes. `entries` is the complete authority list
  /// in wire order; every parent-owned entry validated at launch-request
  /// admission must be referenced exactly once through `parentEntry`, while
  /// Launcher-minted entries use nil provenance. `handleCount` is the exact
  /// channel handle-array count the write will carry, and `transferEvidence`
  /// is the parallel kernel-side evidence for each handle-array position.
  /// For a parent-backed position the evidence must name the exact moved
  /// Launcher-table handle recorded in the parent entry and exactly the
  /// rights produced by that entry's pass-as-is or narrowing rule.
  ///
  /// The function validates the whole assembly before writing byte one. On
  /// every refusal `output` is unchanged. On success it writes exactly the
  /// returned prefix: 48 little-endian header bytes, zero reserved bytes and
  /// eight bytes per entry, in input order. Handle indexes are required to be
  /// a permutation of the message's handle array, matching the user-side
  /// parser's exact-one-use invariant rather than merely staying in range.
  public static func assemble(
    contract: ProcessLaunchContract,
    job: UInt64,
    entries: UnsafeBufferPointer<StartupMessageAssemblyEntry>,
    parentEntries: UnsafeBufferPointer<ParentStartupEntry>,
    transferEvidence: UnsafeBufferPointer<StartupHandleTransferEvidence>,
    handleCount: Int,
    channelInHandleTable: UInt64,
    output: UnsafeMutableRawBufferPointer
  ) -> StartupMessageAssemblyOutcome {
    guard entries.count <= maximumHandleCount else {
      return .refused(.tooManyEntries(entries.count))
    }
    guard let requiredBytes = serializedByteCount(entryCount: entries.count) else {
      return .refused(.tooManyEntries(entries.count))
    }
    guard output.count >= requiredBytes else {
      return .refused(.outputTooSmall(required: requiredBytes, actual: output.count))
    }
    guard handleCount == entries.count,
      ProcessLaunchValidation.validateStartupAuthority(
        contract: contract,
        channelInHandleTable: channelInHandleTable,
        startupMessagePresent: true,
        handlesInMessage: UInt32(handleCount))
    else { return .refused(.authorityMismatch) }
    guard transferEvidence.count == handleCount else {
      return .refused(.transferCountMismatch(
        handles: handleCount, transfers: transferEvidence.count))
    }
    switch validateParentEntries(parentEntries) {
    case .valid:
      break
    case .refused(let issue):
      return .refused(.parentEntries(issue))
    }

    var seenHandleIndices: UInt64 = 0
    var seenParentEntries: UInt64 = 0
    for entryIndex in entries.indices {
      let entry = entries[entryIndex]
      guard validMessageTag(entry.tag) else {
        return .refused(.invalidTag(entry: entryIndex, tag: entry.tag))
      }
      guard entry.handleIndex < UInt32(entries.count) else {
        return .refused(.handleIndexOutOfRange(entry: entryIndex, index: entry.handleIndex))
      }
      let handleBit = UInt64(1) << UInt64(entry.handleIndex)
      guard seenHandleIndices & handleBit == 0 else {
        var firstEntry = 0
        for candidate in 0..<entryIndex where entries[candidate].handleIndex == entry.handleIndex {
          firstEntry = candidate
          break
        }
        return .refused(.handleIndexReused(
          entry: entryIndex, firstEntry: firstEntry, index: entry.handleIndex))
      }
      seenHandleIndices |= handleBit

      let transferIndex = Int(entry.handleIndex)
      let transfer = transferEvidence[transferIndex]
      guard transfer.handle != 0 else {
        return .refused(.invalidTransferHandle(handle: transferIndex))
      }

      if let parentEntry = entry.parentEntry {
        guard parentEntry >= 0, parentEntry < parentEntries.count else {
          return .refused(.parentReferenceOutOfRange(entry: entryIndex, parentEntry: parentEntry))
        }
        guard parentEntries[parentEntry].tag == entry.tag else {
          return .refused(.parentTagMismatch(
            entry: entryIndex, parentEntry: parentEntry,
            messageTag: entry.tag, parentTag: parentEntries[parentEntry].tag))
        }
        let parent = parentEntries[parentEntry]
        guard transfer.handle == parent.handle else {
          return .refused(.parentTransferHandleMismatch(
            parentEntry: parentEntry, handleIndex: transferIndex,
            expected: parent.handle, actual: transfer.handle))
        }
        let expectedRights = effectiveRights(of: parent)
        guard transfer.rights == expectedRights else {
          return .refused(.parentTransferRightsMismatch(
            parentEntry: parentEntry, handleIndex: transferIndex,
            expected: expectedRights, actual: transfer.rights))
        }
        let parentBit = UInt64(1) << UInt64(parentEntry)
        guard seenParentEntries & parentBit == 0 else {
          var firstEntry = 0
          for candidate in 0..<entryIndex where entries[candidate].parentEntry == parentEntry {
            firstEntry = candidate
            break
          }
          return .refused(.parentReferenceReused(
            entry: entryIndex, firstEntry: firstEntry, parentEntry: parentEntry))
        }
        seenParentEntries |= parentBit
      }

      for priorIndex in 0..<entryIndex where entries[priorIndex].tag == entry.tag {
        return .refused(.duplicateTag(entry: entryIndex, firstEntry: priorIndex, tag: entry.tag))
      }
    }
    for parentEntry in parentEntries.indices {
      let parentBit = UInt64(1) << UInt64(parentEntry)
      guard seenParentEntries & parentBit != 0 else {
        return .refused(.parentEntryMissing(
          parentEntry: parentEntry, tag: parentEntries[parentEntry].tag))
      }
    }

    var flags: UInt32 = 0
    if contract.identity.isMain { flags |= isMainProcessFlag }
    if contract.identity.signingSource == .developer { flags |= debugImageFlag }
    if contract.identity.signingSource == .device { flags |= certifiedDeviceFlag }

    storeUInt32(magic, into: output, at: 0)
    storeUInt32(version, into: output, at: 4)
    storeUInt32(UInt32(entries.count), into: output, at: 8)
    storeUInt32(flags, into: output, at: 12)
    storeUInt64(contract.identity.application, into: output, at: 16)
    storeUInt64(contract.identity.process, into: output, at: 24)
    storeUInt64(job, into: output, at: 32)
    storeUInt64(0, into: output, at: 40)
    for entryIndex in entries.indices {
      let at = headerByteCount + entryIndex * 8
      storeUInt32(entries[entryIndex].tag, into: output, at: at)
      storeUInt32(entries[entryIndex].handleIndex, into: output, at: at + 4)
    }
    return .written(byteCount: requiredBytes)
  }

  /// Scan a parent-entry vector whose shape and count have already been
  /// bounded. The scan is shared by decoding and validation-only callers and
  /// performs no write, so it cannot create a partially decoded vector that a
  /// later error path might mistake for launch authority.
  private static func parentEntryWireSemanticIssue(
    bytes: UnsafeRawBufferPointer,
    count: Int
  ) -> ParentStartupEntryWireIssue? {
    let entryByteCount = 16
    for entryIndex in 0..<count {
      let at = entryIndex * entryByteCount
      let record = ParentStartupEntryWireRecord(
        tag: loadUInt32(bytes, at: at),
        rights: loadUInt32(bytes, at: at + 4),
        handle: loadUInt64(bytes, at: at + 8))
      guard parentMaySupplyTag(record.tag) else {
        return .reservedTag(entry: entryIndex, tag: record.tag)
      }
      guard record.handle != 0 else { return .invalidHandle(entry: entryIndex) }
      for priorIndex in 0..<entryIndex {
        let priorAt = priorIndex * entryByteCount
        let prior = ParentStartupEntryWireRecord(
          tag: loadUInt32(bytes, at: priorAt),
          rights: loadUInt32(bytes, at: priorAt + 4),
          handle: loadUInt64(bytes, at: priorAt + 8))
        if prior.tag == record.tag {
          return .duplicateTag(
            entry: entryIndex, firstEntry: priorIndex, tag: record.tag)
        }
        if prior.handle == record.handle {
          return .duplicateHandle(
            entry: entryIndex, firstEntry: priorIndex, handle: record.handle)
        }
      }
    }
    return nil
  }

  /// Validate a copied canonical parent-entry vector without decoding it.
  /// This is the launch syscall edge's validation-only form: the exact copied
  /// bytes are what the launch implementation forwards, so validation must be
  /// total but need not spend fixed kernel storage on a second representation.
  /// The cost remains independent of system population because both the entry
  /// bound and the duplicate scan are properties of the bounded input vector.
  public static func validateParentEntryWire(
    bytes: UnsafeRawBufferPointer
  ) -> ParentStartupEntryWireValidationOutcome {
    let entryByteCount = 16
    guard bytes.count % entryByteCount == 0 else {
      return .refused(.inexactByteCount(actual: bytes.count))
    }
    let count = bytes.count / entryByteCount
    guard count <= maximumLaunchParentEntryCount else { return .refused(.tooManyEntries(count)) }
    if let issue = parentEntryWireSemanticIssue(bytes: bytes, count: count) {
      return .refused(issue)
    }
    return .valid(count: count)
  }

  /// Decode one complete parent-supplied StartupEntry vector. Each entry is
  /// exactly sixteen little-endian bytes: tag (u32), rights mask (u32) and
  /// handle (u64), with no implicit padding. The input is the exact copied
  /// vector slice, so a trailing partial entry is malformed rather than a
  /// shorter vector. Decoding is byte-wise and therefore independent of the
  /// alignment of the caller's scratch storage.
  ///
  /// Validation is total before the first output write: the vector must be
  /// a whole number of entries within EX-125's fixed launch-input
  /// capacity, every tag must be parent-suppliable, every handle nonzero and
  /// neither tags nor handles may repeat. Rights masks are not interpreted
  /// here because widening is meaningful only against source rights attached
  /// later by the object owner. `output` may be larger than the vector; only
  /// its first returned `count` elements are written.
  public static func parseParentEntryWire(
    bytes: UnsafeRawBufferPointer,
    into output: UnsafeMutableBufferPointer<ParentStartupEntryWireRecord>
  ) -> ParentStartupEntryWireParseOutcome {
    let entryByteCount = 16
    guard bytes.count % entryByteCount == 0 else {
      return .refused(.inexactByteCount(actual: bytes.count))
    }
    let count = bytes.count / entryByteCount
    guard count <= maximumLaunchParentEntryCount else { return .refused(.tooManyEntries(count)) }
    guard output.count >= count else {
      return .refused(.outputTooSmall(required: count, actual: output.count))
    }
    if let issue = parentEntryWireSemanticIssue(bytes: bytes, count: count) {
      return .refused(issue)
    }

    for entryIndex in 0..<count {
      let at = entryIndex * entryByteCount
      output[entryIndex] = ParentStartupEntryWireRecord(
        tag: loadUInt32(bytes, at: at),
        rights: loadUInt32(bytes, at: at + 4),
        handle: loadUInt64(bytes, at: at + 8))
    }
    return .written(count: count)
  }

  /// Write one validated parent-entry vector in the same canonical sixteen
  /// byte entry order consumed by launch. The output may be larger than the
  /// vector because launch composes these bytes into a larger record; only
  /// the exact entry prefix is written. Validation is total before byte one,
  /// including the nonzero-handle and duplicate rules that do not depend on
  /// object ownership.
  @discardableResult
  public static func writeParentEntryWire(
    _ entries: UnsafeBufferPointer<ParentStartupEntryWireRecord>,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard entries.count <= maximumLaunchParentEntryCount else { return false }
    let requiredBytes = entries.count * 16
    guard output.count >= requiredBytes else { return false }
    for entryIndex in entries.indices {
      let entry = entries[entryIndex]
      guard parentMaySupplyTag(entry.tag), entry.handle != 0 else { return false }
      for priorIndex in 0..<entryIndex {
        let prior = entries[priorIndex]
        guard prior.tag != entry.tag, prior.handle != entry.handle else { return false }
      }
    }
    for entryIndex in entries.indices {
      let entry = entries[entryIndex]
      let at = entryIndex * 16
      storeUInt32(entry.tag, into: output, at: at)
      storeUInt32(entry.rights, into: output, at: at + 4)
      storeUInt64(entry.handle, into: output, at: at + 8)
    }
    return true
  }

  /// Validate the parent-owned portion of one launch's StartupEntry array.
  /// The Launcher still mints and appends its own entries; this pass is the
  /// fail-closed boundary for authority the parent asked to move. Validation
  /// is linear in the fixed at-most-64 entry list for rights and handles,
  /// with a bounded duplicate check whose worst case is fixed by the same
  /// channel handle capacity. A refusal is made before any source handle is
  /// consumed, so a malformed list cannot become a partial transfer.
  public static func validateParentEntries(
    _ entries: UnsafeBufferPointer<ParentStartupEntry>
  ) -> ParentStartupEntriesAssessment {
    validateParentEntries(entries, maximumCount: maximumHandleCount)
  }

  /// Validate the raw parent-supplied vector carried by one launch request.
  /// This is the same authority rule as the Startup-message portion with
  /// EX-125's larger 256-entry input bound. The separate bound matters at
  /// admission: the launch request has not yet become the child's smaller
  /// Startup message, so applying the channel capacity here would reject
  /// input the public launch contract explicitly accepts for the Launcher to
  /// answer.
  public static func validateLaunchParentEntries(
    _ entries: UnsafeBufferPointer<ParentStartupEntry>
  ) -> ParentStartupEntriesAssessment {
    validateParentEntries(entries, maximumCount: maximumLaunchParentEntryCount)
  }

  private static func validateParentEntries(
    _ entries: UnsafeBufferPointer<ParentStartupEntry>, maximumCount: Int
  ) -> ParentStartupEntriesAssessment {
    guard entries.count <= maximumCount else {
      return .refused(.tooManyEntries(entries.count))
    }
    for entryIndex in entries.indices {
      let entry = entries[entryIndex]
      guard parentMaySupplyTag(entry.tag) else {
        return .refused(.reservedTag(entry: entryIndex, tag: entry.tag))
      }
      guard entry.handle != 0 else { return .refused(.invalidHandle(entry: entryIndex)) }
      if entry.rights != 0 {
        let requested = UInt64(entry.rights)
        guard sourceRightsInclude(entry.sourceRights, requested: requested) else {
          return .refused(.rightsWiden(entry: entryIndex, requested: entry.rights))
        }
      }
      for priorIndex in 0..<entryIndex {
        let prior = entries[priorIndex]
        if prior.tag == entry.tag {
          return .refused(.duplicateTag(
            entry: entryIndex, firstEntry: priorIndex, tag: entry.tag))
        }
        if prior.handle == entry.handle {
          return .refused(.duplicateHandle(
            entry: entryIndex, firstEntry: priorIndex, handle: entry.handle))
        }
      }
    }
    return .valid
  }

  private static func sourceRightsInclude(_ source: UInt64, requested: UInt64) -> Bool {
    source & requested == requested
  }
}
