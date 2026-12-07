/// Semantic normalization of the train-private `ProcessCreateOptions` input
/// after the syscall owner has copied its fixed 64-byte record. The record is
/// authority-bearing launch input, not a preferences struct: every field is
/// copied before validation, zero-valued handles are impossible input rather
/// than optional values and a zero stack size resolves only through the
/// system-information owner's nonzero default.
///
/// Object type, rights, executable authentication, job admission and user
/// memory access remain with their owners. This contract owns only the exact
/// meaning of the copied scalar evidence so the syscall decoder and process
/// construction cannot validate two different interpretations of one launch.
public struct ProcessCreateOptionsContract: Equatable, Sendable {
  /// Version-one bit 0: the machine is in developer mode for this creation.
  /// This is evidence needed to admit developer-signed code; it does not by
  /// itself reclassify release or system software as a development build.
  public static let developerModeFlag: UInt32 = 1 << 0
  /// Version-one bit 1: the Launcher designates the process as its
  /// application's main process, the only process that may receive Presence.
  public static let mainProcessFlag: UInt32 = 1 << 1
  public static let validFlagsMask: UInt32 = developerModeFlag | mainProcessFlag

  /// Raw handle of the executable node in the Launcher's table. Zero is never
  /// a valid handle; Read and Execute rights are proved by the object owner.
  public let executable: UInt64
  /// Raw handle of the child end of the bootstrap channel in the Launcher's
  /// table. Creation moves it into the child exactly once; Transfer rights
  /// and the move itself are object-owner edges.
  public let bootstrapChannel: UInt64
  /// Application and team identifiers asserted by the Launcher and retained
  /// as immutable process identity. Zero remains meaningful for early or
  /// platform-internal identities, so this layer does not invent a nonzero
  /// requirement the specification does not state.
  public let application: UInt64
  public let team: UInt64
  /// Entitlement bits the Launcher asked the process to hold before the
  /// executable declaration and job ceiling are applied.
  public let requestedEntitlements: UInt64
  /// Resolved nonzero main-thread user-stack byte count. A wire zero has
  /// already become the exact system default supplied by the caller.
  public let requestedStackBytes: UInt64
  /// Whether the original wire requested the system default. Preserving this
  /// fact keeps canonical re-encoding exact instead of rewriting the caller's
  /// zero selector into an explicit size.
  public let usesDefaultStack: Bool
  public let signingSource: CodeSigningSource
  public let developerMode: Bool
  public let isMain: Bool

  /// Normalize copied scalar input. Construction is write-nothing in the
  /// usual value-semantics sense: either every rule passes and one immutable
  /// contract exists, or no launch authority has been interpreted at all.
  public init?(
    executable: UInt64,
    bootstrapChannel: UInt64,
    application: UInt64,
    team: UInt64,
    requestedEntitlements: UInt64,
    stackSize: UInt64,
    signingSource: CodeSigningSource,
    developerMode: Bool,
    isMain: Bool,
    defaultStackSize: UInt64
  ) {
    let resolvedStack = stackSize == 0 ? defaultStackSize : stackSize
    guard executable != 0, bootstrapChannel != 0, resolvedStack != 0,
      signingSource != .developer || developerMode
    else { return nil }
    self.executable = executable
    self.bootstrapChannel = bootstrapChannel
    self.application = application
    self.team = team
    self.requestedEntitlements = requestedEntitlements
    requestedStackBytes = resolvedStack
    usesDefaultStack = stackSize == 0
    self.signingSource = signingSource
    self.developerMode = developerMode
    self.isMain = isMain
  }

  /// Exact entitlement set creation may install. The Launcher request is not
  /// authority by itself: a bit survives only when the executable's signed
  /// note declares it and the job's inherited ceiling offers it. Intersection
  /// is total rather than a failure because a process with no surviving
  /// entitlement bits is still a valid process.
  public func effectiveEntitlements(
    declaredByExecutable: UInt64,
    jobCeiling: UInt64
  ) -> UInt64 {
    requestedEntitlements & declaredByExecutable & jobCeiling
  }

  /// Form the immutable identity half of a `ProcessLaunchContract` after the
  /// object owner assigns the process koid. The kernel-assigned identifier is
  /// deliberately not part of the user-supplied options record; accepting it
  /// there would let the Launcher claim the identity of another process.
  public func identity(process: UInt64) -> ProcessIdentity? {
    guard process != 0 else { return nil }
    return ProcessIdentity(
      application: application,
      process: process,
      team: team,
      signingSource: signingSource,
      developerMode: developerMode,
      isMain: isMain)
  }
}

/// Fixed 64-byte version-one `ProcessCreateOptions` wire codec used by the
/// train-private `Process.create` call. The syscall layer still performs user
/// range validation, copies the bytes and proves every handle's type and
/// rights. This codec is the canonical parity-tested interpretation of the
/// copied record: layout, reserved words, flags, signer-class encoding and
/// default-stack resolution are validated here rather than privately inside
/// one provider.
public enum ProcessCreateOptionsWire {
  public static let byteCount = 64

  /// Validate and normalize exactly one copied options record. `bytes` must
  /// be precisely the fixed record: accepting trailing bytes would make the
  /// kernel's copied input shape depend on the caller rather than on version
  /// one of the private ABI.
  public static func assess(
    bytes: UnsafeRawBufferPointer,
    defaultStackSize: UInt64
  ) -> ProcessCreateOptionsWireAssessment {
    guard bytes.count == byteCount else {
      return .refused(.inexactByteCount(expected: byteCount, actual: bytes.count))
    }
    let executable = loadUInt64(bytes, at: 0)
    let bootstrap = loadUInt64(bytes, at: 8)
    let application = loadUInt64(bytes, at: 16)
    let team = loadUInt64(bytes, at: 24)
    let entitlements = loadUInt64(bytes, at: 32)
    let stackSize = loadUInt64(bytes, at: 40)
    let signingSourceWord = loadUInt32(bytes, at: 48)
    let flags = loadUInt32(bytes, at: 52)
    let reserved = loadUInt64(bytes, at: 56)

    guard executable != 0 else { return .refused(.zeroExecutableHandle) }
    guard bootstrap != 0 else { return .refused(.zeroBootstrapHandle) }
    guard let signingSource = CodeSigningSource(rawValue: UInt8(truncatingIfNeeded: signingSourceWord)),
      UInt64(signingSourceWord) == UInt64(signingSource.rawValue)
    else { return .refused(.unknownSigningSource(signingSourceWord)) }
    let unknownFlags = flags & ~ProcessCreateOptionsContract.validFlagsMask
    guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
    guard reserved == 0 else { return .refused(.nonzeroReserved) }
    guard stackSize != 0 || defaultStackSize != 0 else { return .refused(.absentDefaultStack) }

    let developerMode = flags & ProcessCreateOptionsContract.developerModeFlag != 0
    guard signingSource != .developer || developerMode else {
      return .refused(.developerSignatureWithoutDeveloperMode)
    }
    guard let contract = ProcessCreateOptionsContract(
      executable: executable,
      bootstrapChannel: bootstrap,
      application: application,
      team: team,
      requestedEntitlements: entitlements,
      stackSize: stackSize,
      signingSource: signingSource,
      developerMode: developerMode,
      isMain: flags & ProcessCreateOptionsContract.mainProcessFlag != 0,
      defaultStackSize: defaultStackSize)
    else {
      // The detailed validation above is the complete normalization rule.
      // Reaching this branch means that rule and the constructor drifted;
      // fail closed rather than guessing which input was malformed.
      return .refused(.inconsistentOptions)
    }
    return .valid(contract)
  }

  /// Emit one normalized contract in the canonical little-endian version-one
  /// record shape. This is primarily parity evidence: user-side launch code,
  /// the syscall provider and the kernel-side validator must agree byte for
  /// byte on the train-private wire.
  public static func encode(
    _ contract: ProcessCreateOptionsContract,
    into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard output.count == byteCount else { return false }
    output.initializeMemory(as: UInt8.self, repeating: 0)
    storeUInt64(contract.executable, into: output, at: 0)
    storeUInt64(contract.bootstrapChannel, into: output, at: 8)
    storeUInt64(contract.application, into: output, at: 16)
    storeUInt64(contract.team, into: output, at: 24)
    storeUInt64(contract.requestedEntitlements, into: output, at: 32)
    storeUInt64(contract.usesDefaultStack ? 0 : contract.requestedStackBytes, into: output, at: 40)
    storeUInt32(UInt32(contract.signingSource.rawValue), into: output, at: 48)
    var flags: UInt32 = 0
    if contract.developerMode { flags |= ProcessCreateOptionsContract.developerModeFlag }
    if contract.isMain { flags |= ProcessCreateOptionsContract.mainProcessFlag }
    storeUInt32(flags, into: output, at: 52)
    return true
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

  private static func storeUInt32(_ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int) {
    for index in 0..<4 {
      output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
    }
  }

  private static func storeUInt64(_ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int) {
    storeUInt32(UInt32(truncatingIfNeeded: value), into: output, at: offset)
    storeUInt32(UInt32(truncatingIfNeeded: value >> 32), into: output, at: offset + 4)
  }
}

public enum ProcessCreateOptionsWireIssue: Equatable, Sendable {
  case inexactByteCount(expected: Int, actual: Int)
  case zeroExecutableHandle
  case zeroBootstrapHandle
  case unknownSigningSource(UInt32)
  case unknownFlags(UInt32)
  case nonzeroReserved
  case absentDefaultStack
  case developerSignatureWithoutDeveloperMode
  case inconsistentOptions
}

public enum ProcessCreateOptionsWireAssessment: Equatable, Sendable {
  case valid(ProcessCreateOptionsContract)
  case refused(ProcessCreateOptionsWireIssue)
}
