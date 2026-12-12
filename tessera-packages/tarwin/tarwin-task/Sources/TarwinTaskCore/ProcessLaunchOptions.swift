/// Fixed diagnostic name owned by one process-launch request. Launch names
/// are bounded UTF-8 byte strings like the Launcher's strict zero-copy
/// `LaunchRequest` view. The launch boundary copies the exact byte sequence
/// after validating whole UTF-8 scalars; embedded NUL is valid and is never
/// treated as termination.
public struct ProcessDiagnosticName: Equatable, Sendable {
  public static let maximumByteCount = 64

  private var storage: InlineArray<64, UInt8>
  public let byteCount: Int

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.byteCount == rhs.byteCount else { return false }
    for index in 0..<maximumByteCount where lhs.storage[index] != rhs.storage[index] {
      return false
    }
    return true
  }

  /// Copy one already fault-copied user byte range. The range must already
  /// have been bounded by the version-one 64-byte launch-name limit.
  public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count <= Self.maximumByteCount, DiagnosticUTF8.isValid(bytes) else { return nil }
    var copied = InlineArray<64, UInt8>(repeating: 0)
    for index in 0..<bytes.count {
      copied[index] = bytes[index]
    }
    storage = copied
    byteCount = bytes.count
  }

  public init() {
    storage = InlineArray<64, UInt8>(repeating: 0)
    byteCount = 0
  }

  /// Read one byte of the fixed copied name without exposing storage whose
  /// lifetime could escape the launch owner's serialization.
  public func byte(at index: Int) -> UInt8? {
    guard index >= 0, index < byteCount else { return nil }
    return storage[index]
  }
}

/// Semantic normalization of the fixed fields of version-one LibTessera
/// `LaunchOptions`. User-memory range validation, handle type/rights proof
/// and the copying of startup entries remain with the syscall and object
/// owners. This contract owns the launch-specific meaning after those bytes
/// have been copied: valid flags, nonzero resolved stack size, a bounded
/// startup-entry count and immutable booleans for suspension, QoS
/// inheritance and confinement. Because every input is copied or scalar,
/// validation cannot be changed by the caller after submission.
public struct ProcessLaunchOptionsContract: Equatable, Sendable {
  /// Version-one bit 0: create the process stopped; a later
  /// Manage-authorized resume starts user dispatch.
  public static let suspendedFlag: UInt32 = 1 << 0
  /// Version-one bit 1: the main thread inherits the launching thread's
  /// already proven QoS instead of receiving the platform default class.
  public static let inheritQoSFlag: UInt32 = 1 << 1
  /// Version-one bit 2: the child is confined to the platform runtime plus
  /// the bundle and container authority the Launcher supplies.
  public static let confinedFlag: UInt32 = 1 << 2
  public static let validFlagsMask: UInt32 = suspendedFlag | inheritQoSFlag | confinedFlag

  /// Fixed copied diagnostic name, possibly empty.
  public let name: ProcessDiagnosticName
  /// Raw handle of the optional LaunchInfo memory object. Zero means none;
  /// type, rights and read access are object-owner proofs.
  public let argumentsMemory: UInt64
  /// Number of startup entries the caller supplied. The entries themselves
  /// are validated separately before any handle move.
  public let initialEntryCount: UInt32
  public let startSuspended: Bool
  public let inheritQoS: Bool
  /// Immutable launch confinement classification. This is launch evidence
  /// rather than a sandbox preference toggled after creation.
  public let confined: Bool
  /// Raw handle of the requested job. Zero means the caller's job; object
  /// type and Manage authority are proved by the object owner.
  public let job: UInt64
  /// Resolved nonzero requested main-thread user-stack byte count. Wire zero
  /// has become the system-information owner's supplied default.
  public let requestedStackBytes: UInt64

  /// Normalize already copied launch options. `initialEntriesAddress` is
  /// validated only for intrinsic shape: a nonempty entry list must have a
  /// nonzero naturally aligned base because `[StartupEntry]` contains a
  /// 64-bit handle. Whether that range is readable user memory remains the
  /// syscall owner's proof. A zero-length list may carry any address because
  /// no bytes are read through it.
  public init?(
    name: ProcessDiagnosticName,
    argumentsMemory: UInt64,
    initialEntriesAddress: UInt64,
    initialEntryCount: UInt32,
    flags: UInt32,
    job: UInt64,
    stackSize: UInt64,
    reserved: UInt64,
    defaultStackSize: UInt64
  ) {
    let resolvedStack = stackSize == 0 ? defaultStackSize : stackSize
    guard resolvedStack != 0,
      initialEntryCount <= UInt32(StartupMessageContract.maximumLaunchParentEntryCount),
      initialEntryCount == 0 || (initialEntriesAddress != 0 && initialEntriesAddress & 7 == 0),
      flags & ~Self.validFlagsMask == 0,
      reserved == 0
    else { return nil }
    self.name = name
    self.argumentsMemory = argumentsMemory
    self.initialEntryCount = initialEntryCount
    startSuspended = flags & Self.suspendedFlag != 0
    inheritQoS = flags & Self.inheritQoSFlag != 0
    confined = flags & Self.confinedFlag != 0
    self.job = job
    requestedStackBytes = resolvedStack
  }

  /// Exact main-thread QoS selected by these options. `INHERIT_QOS` copies
  /// the launching thread's already proven class; without it launch selects
  /// LibTessera's default class. The caller's class is input evidence, so a
  /// malformed class is refusal rather than a clamp.
  public func initialMainThreadQoS(callingThreadQoS: UInt8) -> UInt8? {
    guard callingThreadQoS <= 5 else { return nil }
    return inheritQoS ? callingThreadQoS : 2
  }

  /// Validate the complete copied startup-entry list before any handle is
  /// consumed. The count must be the exact count carried by the normalized
  /// options; validating a different list would be authority substitution,
  /// not merely a type error. Entry authority itself is the shared Startup
  /// contract: parent-visible tags, nonzero distinct handles, no widened
  /// rights and no duplicate tags.
  public func validateCopiedInitialEntries(
    _ entries: UnsafeBufferPointer<ParentStartupEntry>
  ) -> ProcessLaunchInitialEntriesAssessment {
    guard entries.count == Int(initialEntryCount) else {
      return .refused(.countMismatch(options: initialEntryCount, copied: entries.count))
    }
    switch StartupMessageContract.validateLaunchParentEntries(entries) {
    case .valid:
      return .valid
    case .refused(let issue):
      return .refused(.entries(issue))
    }
  }
}

public enum ProcessLaunchInitialEntriesIssue: Equatable, Sendable {
  case countMismatch(options: UInt32, copied: Int)
  case entries(ParentStartupEntriesIssue)
}

public enum ProcessLaunchInitialEntriesAssessment: Equatable, Sendable {
  case valid
  case refused(ProcessLaunchInitialEntriesIssue)
}

/// One decoded fixed-size version-one `LaunchOptions` input record. This
/// value preserves every user-memory address, count, handle word and zero
/// selector exactly while proving the fixed-shape rules that need neither a
/// copied name nor machine default evidence. It exists so a syscall provider
/// can copy the variable extents the record names without privately
/// restating the wire offsets or fixed validation.
public struct ProcessLaunchOptionsWireRequest: Equatable, Sendable {
  /// User address of the diagnostic-name bytes. Zero is valid only when
  /// `nameCount` is zero; range and accessibility are syscall-owner proofs.
  public let nameAddress: UInt64
  /// Exact byte count of the diagnostic name, at most 64.
  public let nameCount: UInt64
  /// Raw handle of the optional LaunchInfo memory object. Zero means none;
  /// type, rights and read access are object-owner proofs.
  public let argumentsMemory: UInt64
  /// User address of the startup-entry vector. A nonempty vector must be
  /// nonzero and eight-byte aligned because every entry contains a handle.
  public let initialEntriesAddress: UInt64
  /// Number of startup entries, bounded by the canonical startup contract.
  public let initialEntryCount: UInt32
  /// Version-one launch flags; only suspension, QoS inheritance and
  /// confinement bits are representable.
  public let flags: UInt32
  /// Raw handle of the requested job. Zero means the caller's job.
  public let job: UInt64
  /// Requested main-thread stack bytes, or zero for the system default.
  public let stackSize: UInt64
  /// Version-one reserved word, which must be zero.
  public let reserved: UInt64

  /// Validate every fixed-shape rule that needs neither copied variable
  /// input nor machine default evidence. The semantic constructor repeats
  /// this domain check so a malformed value cannot exist even if fixed parsing
  /// and normalization drift apart.
  public init?(
    nameAddress: UInt64,
    nameCount: UInt64,
    argumentsMemory: UInt64,
    initialEntriesAddress: UInt64,
    initialEntryCount: UInt32,
    flags: UInt32,
    job: UInt64,
    stackSize: UInt64,
    reserved: UInt64
  ) {
    guard nameCount <= UInt64(ProcessDiagnosticName.maximumByteCount),
      nameCount == 0 || nameAddress != 0,
      initialEntryCount <= UInt32(StartupMessageContract.maximumLaunchParentEntryCount),
      initialEntryCount == 0 || (initialEntriesAddress != 0 && initialEntriesAddress & 7 == 0),
      flags & ~ProcessLaunchOptionsContract.validFlagsMask == 0,
      reserved == 0
    else { return nil }
    self.nameAddress = nameAddress
    self.nameCount = nameCount
    self.argumentsMemory = argumentsMemory
    self.initialEntriesAddress = initialEntriesAddress
    self.initialEntryCount = initialEntryCount
    self.flags = flags
    self.job = job
    self.stackSize = stackSize
    self.reserved = reserved
  }

  /// Resolve this fixed request against the exact copied name byte range it
  /// names and the system-information owner's default-stack evidence. A
  /// count mismatch is authority substitution rather than malformed text:
  /// the syscall owner copied a different extent than the fixed record asked
  /// it to copy, so no normalized options may exist.
  public func normalizedOptions(
    copiedName: UnsafeRawBufferPointer,
    defaultStackSize: UInt64
  ) -> ProcessLaunchOptionsNormalizationAssessment {
    guard copiedName.count == Int(nameCount) else {
      return .refused(.copiedNameCountMismatch(expected: Int(nameCount), copied: copiedName.count))
    }
    guard DiagnosticUTF8.isValid(copiedName) else { return .refused(.malformedNameUTF8) }
    guard let name = ProcessDiagnosticName(copiedName) else {
      return .refused(.inconsistentOptions)
    }
    guard stackSize != 0 || defaultStackSize != 0 else { return .refused(.absentDefaultStack) }
    guard let contract = ProcessLaunchOptionsContract(
      name: name,
      argumentsMemory: argumentsMemory,
      initialEntriesAddress: initialEntriesAddress,
      initialEntryCount: initialEntryCount,
      flags: flags,
      job: job,
      stackSize: stackSize,
      reserved: reserved,
      defaultStackSize: defaultStackSize)
    else {
      // Fixed validation and the checks above cover the complete constructor
      // domain. Reaching this branch means the two validations drifted apart;
      // fail closed rather than guessing which rule is true.
      return .refused(.inconsistentOptions)
    }
    return .valid(contract)
  }
}

/// Fixed 64-byte version-one `LaunchOptions` input record. The syscall
/// copies exactly these bytes before copying the variable-length name and
/// startup-entry list. This codec validates all fixed-shape rules that do
/// not require object ownership; user-memory range proof and handle proof
/// deliberately remain outside it.
public enum ProcessLaunchOptionsWire {
  public static let byteCount = 64

  /// Parse exactly one fixed input record. Unlike object-information output
  /// buffers, this is a copied syscall input shape: trailing bytes are not a
  /// larger receiving buffer and accepting them would make the provider's
  /// copy size part of the ABI. The returned request exposes the variable
  /// name and startup-entry extents exactly so the caller can copy them
  /// without restating offsets or fixed validation.
  public static func parse(
    _ bytes: UnsafeRawBufferPointer
  ) -> ProcessLaunchOptionsWireParseAssessment {
    guard bytes.count == byteCount else {
      return .refused(.inexactByteCount(expected: byteCount, actual: bytes.count))
    }
    let nameAddress = loadUInt64(bytes, at: 0)
    let nameCount = loadUInt64(bytes, at: 8)
    guard nameCount <= UInt64(ProcessDiagnosticName.maximumByteCount) else {
      return .refused(.nameTooLong(nameCount))
    }
    guard nameCount == 0 || nameAddress != 0 else { return .refused(.invalidNameAddress) }

    let argumentsMemory = loadUInt64(bytes, at: 16)
    let initialEntriesAddress = loadUInt64(bytes, at: 24)
    let initialEntryCount = loadUInt32(bytes, at: 32)
    let flags = loadUInt32(bytes, at: 36)
    let job = loadUInt64(bytes, at: 40)
    let stackSize = loadUInt64(bytes, at: 48)
    let reserved = loadUInt64(bytes, at: 56)

    guard initialEntryCount <= UInt32(StartupMessageContract.maximumLaunchParentEntryCount) else {
      return .refused(.tooManyInitialEntries(initialEntryCount))
    }
    guard initialEntryCount == 0 || (initialEntriesAddress != 0 && initialEntriesAddress & 7 == 0)
    else { return .refused(.invalidInitialEntriesAddress) }
    let unknownFlags = flags & ~ProcessLaunchOptionsContract.validFlagsMask
    guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
    guard reserved == 0 else { return .refused(.nonzeroReserved) }
    guard let request = ProcessLaunchOptionsWireRequest(
      nameAddress: nameAddress,
      nameCount: nameCount,
      argumentsMemory: argumentsMemory,
      initialEntriesAddress: initialEntriesAddress,
      initialEntryCount: initialEntryCount,
      flags: flags,
      job: job,
      stackSize: stackSize,
      reserved: reserved)
    else {
      // The detailed validation above is the complete fixed-input rule.
      // Reaching this branch means codec and request validation drifted;
      // fail closed rather than choosing one interpretation.
      return .refused(.inconsistentFixedInput)
    }
    return .valid(request)
  }

  /// Validate and normalize one fixed options record plus the exact copied
  /// name byte range named inside it. Validation order is fixed parsing and
  /// then copied-name/default normalization; no input is partially
  /// normalized and no private field decoding is needed by the caller.
  public static func assess(
    bytes: UnsafeRawBufferPointer,
    copiedName: UnsafeRawBufferPointer,
    defaultStackSize: UInt64
  ) -> ProcessLaunchOptionsWireAssessment {
    switch parse(bytes) {
    case .refused(let issue):
      return .refused(ProcessLaunchOptionsWireIssue(fixed: issue))
    case .valid(let request):
      switch request.normalizedOptions(
        copiedName: copiedName, defaultStackSize: defaultStackSize)
      {
      case .valid(let contract): return .valid(contract)
      case .refused(let issue):
        return .refused(ProcessLaunchOptionsWireIssue(normalization: issue))
      }
    }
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
}

public enum ProcessLaunchOptionsWireParseIssue: Equatable, Sendable {
  case inexactByteCount(expected: Int, actual: Int)
  case nameTooLong(UInt64)
  case invalidNameAddress
  case tooManyInitialEntries(UInt32)
  case invalidInitialEntriesAddress
  case unknownFlags(UInt32)
  case nonzeroReserved
  case inconsistentFixedInput
}

public enum ProcessLaunchOptionsWireParseAssessment: Equatable, Sendable {
  case valid(ProcessLaunchOptionsWireRequest)
  case refused(ProcessLaunchOptionsWireParseIssue)
}

public enum ProcessLaunchOptionsNormalizationIssue: Equatable, Sendable {
  case copiedNameCountMismatch(expected: Int, copied: Int)
  case malformedNameUTF8
  case absentDefaultStack
  case inconsistentOptions
}

public enum ProcessLaunchOptionsNormalizationAssessment: Equatable, Sendable {
  case valid(ProcessLaunchOptionsContract)
  case refused(ProcessLaunchOptionsNormalizationIssue)
}

public enum ProcessLaunchOptionsWireIssue: Equatable, Sendable {
  case inexactByteCount(expected: Int, actual: Int)
  case nameTooLong(UInt64)
  case invalidNameAddress
  case copiedNameCountMismatch(expected: Int, copied: Int)
  case malformedNameUTF8
  case tooManyInitialEntries(UInt32)
  case invalidInitialEntriesAddress
  case unknownFlags(UInt32)
  case nonzeroReserved
  case absentDefaultStack
  case inconsistentOptions

  init(fixed issue: ProcessLaunchOptionsWireParseIssue) {
    switch issue {
    case .inexactByteCount(let expected, let actual):
      self = .inexactByteCount(expected: expected, actual: actual)
    case .nameTooLong(let count):
      self = .nameTooLong(count)
    case .invalidNameAddress:
      self = .invalidNameAddress
    case .tooManyInitialEntries(let count):
      self = .tooManyInitialEntries(count)
    case .invalidInitialEntriesAddress:
      self = .invalidInitialEntriesAddress
    case .unknownFlags(let flags):
      self = .unknownFlags(flags)
    case .nonzeroReserved:
      self = .nonzeroReserved
    case .inconsistentFixedInput:
      self = .inconsistentOptions
    }
  }

  init(normalization issue: ProcessLaunchOptionsNormalizationIssue) {
    switch issue {
    case .copiedNameCountMismatch(let expected, let copied):
      self = .copiedNameCountMismatch(expected: expected, copied: copied)
    case .malformedNameUTF8:
      self = .malformedNameUTF8
    case .absentDefaultStack:
      self = .absentDefaultStack
    case .inconsistentOptions:
      self = .inconsistentOptions
    }
  }
}

public enum ProcessLaunchOptionsWireAssessment: Equatable, Sendable {
  case valid(ProcessLaunchOptionsContract)
  case refused(ProcessLaunchOptionsWireIssue)
}
