public enum TaskISA: UInt8, Sendable {
  case aarch64, x64, rv64

  public var pageSize: UInt64 {
    switch self {
    case .aarch64: 16 * 1024
    case .x64, .rv64: 4 * 1024
    }
  }
}

/// Immutable evidence of the trust-store lane that signed the process image.
/// The case names match section 25.3's signer classes and the loader's
/// independent authentication evidence. A developer-certificate image is a
/// development build accepted only in developer mode; the launch contract
/// preserves that relationship so later memory-tagging and restore policy
/// cannot be paired with a contradictory identity. The short aliases keep
/// source compatibility with the task package's first local names, but new
/// composition should use the exact signer-class cases.
public enum CodeSigningSource: UInt8, Sendable {
  case tesseraRelease = 0
  case userPlatform = 1
  case developer = 2
  case device = 3

  public static let tessera = Self.tesseraRelease
  public static let user = Self.userPlatform
  public static let debug = Self.developer
}

public enum MemoryTaggingMode: UInt8, Sendable {
  case disabled, synchronous, asymmetric
}

/// The launch-time subject whose heap memory-tag checking section 13.11
/// selects. This is Launcher/kernel classification evidence, not a process
/// preference: system processes, drivers and development builds require
/// synchronous checking on an MTE machine, while applications use asymmetric
/// checking. A development build is a developer-certificate signed image,
/// represented here by debug signing evidence and valid only in developer
/// mode; developer mode itself does not reclassify every release or system
/// process running on the machine. The mode it proves is the process-owned
/// state carried by later machine restores; the subject itself remains
/// immutable launch evidence because absence of a Startup message is defined
/// as early-system-process authority.
public enum ProcessMemoryTaggingSubject: UInt8, Sendable {
  case application
  case system
  case driver
  case development
}

extension MemoryTaggingMode {
  /// Exact mode required by the machine and launch subject. Memory tagging
  /// exists only when aarch64 machine evidence proves MTE on every processor;
  /// without that evidence every subject runs untagged rather than receiving
  /// a nominal mode the machine cannot enforce. A mismatch between this
  /// required mode and the mode supplied to process construction is malformed
  /// launch evidence and fails closed.
  public static func required(
    isa: TaskISA,
    machineMemoryTaggingPresent: Bool,
    subject: ProcessMemoryTaggingSubject
  ) -> Self {
    guard isa == .aarch64, machineMemoryTaggingPresent else { return .disabled }
    switch subject {
    case .application:
      return .asymmetric
    case .system, .driver, .development:
      return .synchronous
    }
  }
}

public struct ProcessIdentity: Equatable, Sendable {
  public let application, process, team: UInt64
  public let signingSource: CodeSigningSource
  public let developerMode: Bool
  /// Whether the Launcher designated this process as the application's main
  /// process. This is immutable identity, not launch-time object information
  /// that could be paired inconsistently with the rest of the contract.
  public let isMain: Bool

  public init(
    application: UInt64, process: UInt64, team: UInt64,
    signingSource: CodeSigningSource, developerMode: Bool, isMain: Bool
  ) {
    self.application = application
    self.process = process
    self.team = team
    self.signingSource = signingSource
    self.developerMode = developerMode
    self.isMain = isMain
  }
}

/// The inclusive-start, exclusive-end virtual-address span of LibTessera's
/// executable code in one process. User addresses are architectural 64-bit
/// values; truncating them would let a high LibTessera mapping share a control
/// range with unrelated low memory. Zero remains invalid because the null page
/// is never executable on Tarwin.
public struct SyscallRange: Equatable, Sendable {
  public let lowerBound, upperBound: UInt64

  public init?(lowerBound: UInt64, upperBound: UInt64) {
    guard lowerBound != 0, lowerBound < upperBound else { return nil }
    self.lowerBound = lowerBound
    self.upperBound = upperBound
  }

  /// Match the trap entry's architectural rule: the whole system-call
  /// instruction, not merely its first byte, must be inside LibTessera code.
  public func containsInstruction(at address: UInt64, width: UInt64) -> Bool {
    guard width == 2 || width == 4, address >= lowerBound, address < upperBound else {
      return false
    }
    return width <= upperBound - address
  }
}

/// Immutable user shadow-stack configuration recorded at process creation.
///
/// This is machine capability evidence, not a per-process security preference:
/// x64 CET user shadow stacks and rv64 Zicfiss are part of the admitted baseline
/// and must always be active; aarch64 GCS is the specification's optional
/// supplement to pointer-authenticated returns, so it is active exactly when the
/// machine evidence says the hardware mechanism exists. There is deliberately
/// no initializer that can turn an available mechanism off for one process.
public struct ProcessShadowStackConfiguration: Equatable, Sendable {
  public let isa: TaskISA
  public let userShadowStackActive: Bool

  public init?(isa: TaskISA, hardwareShadowStackPresent: Bool) {
    switch isa {
    case .aarch64:
      self.isa = isa
      userShadowStackActive = hardwareShadowStackPresent
    case .x64, .rv64:
      guard hardwareShadowStackPresent else { return nil }
      self.isa = isa
      userShadowStackActive = true
    }
  }
}

public struct ProcessKey128: Equatable, Sendable {
  public let low, high: UInt64

  public init(low: UInt64, high: UInt64) {
    self.low = low
    self.high = high
  }

  fileprivate var nonzero: Bool { low != 0 || high != 0 }
}

public struct ProcessKeySet: Equatable, Sendable {
  public let ia, ib, da, db, ga: ProcessKey128

  public init(ia: ProcessKey128, ib: ProcessKey128, da: ProcessKey128, db: ProcessKey128, ga: ProcessKey128) {
    self.ia = ia
    self.ib = ib
    self.da = da
    self.db = db
    self.ga = ga
  }

  /// Generate one process's five architecturally independent 128-bit keys
  /// from kernel randomness. Generation is fail-closed: a randomness failure,
  /// an all-zero key, or a duplicated key refuses process creation rather
  /// than installing predictable control-flow authority. The caller invokes
  /// this once per process creation; keys are process state shared by its
  /// threads and are never inherited or supplied by userspace.
  public static func generate(randomWord: () -> UInt64?) -> ProcessKeySet? {
    func key() -> ProcessKey128? {
      guard let low = randomWord(), let high = randomWord() else { return nil }
      let value = ProcessKey128(low: low, high: high)
      return value.nonzero ? value : nil
    }
    guard let ia = key(), let ib = key(), let da = key(), let db = key(), let ga = key()
    else { return nil }
    let keys = ProcessKeySet(ia: ia, ib: ib, da: da, db: db, ga: ga)
    return keys.independent ? keys : nil
  }

  /// Distinctness is a fail-closed entropy sanity check, not a claim that
  /// random collisions are architecturally forbidden. Rejecting the negligible
  /// collision case also rejects broken constant entropy before it reaches a
  /// live process.
  fileprivate var independent: Bool {
    guard ia.nonzero, ib.nonzero, da.nonzero, db.nonzero, ga.nonzero else { return false }
    return ia != ib && ia != da && ia != db && ia != ga
      && ib != da && ib != db && ib != ga
      && da != db && da != ga
      && db != ga
  }
}

/// Values the kernel records before loading the executable. startupHandles
/// excludes the sole bootstrap channel passed as the first-entry argument.
public struct ProcessLaunchContract: Equatable, Sendable {
  public let isa: TaskISA
  public let identity: ProcessIdentity
  public let entitlements: UInt64
  public let keys: ProcessKeySet
  public let memoryTagging: MemoryTaggingMode
  /// Immutable section 13.11 role evidence from which `memoryTagging` was
  /// derived. The machine restore installs only the mode, but startup
  /// authority still needs the subject because a process with no Startup
  /// message is definitionally a system process.
  public let memoryTaggingSubject: ProcessMemoryTaggingSubject
  public let vscale: UInt16
  public let shadowStackConfiguration: ProcessShadowStackConfiguration
  public let syscallRange: SyscallRange
  public let bootstrapChannel: UInt64
  public let startupHandles: UInt32
  public let launchResource: UInt64
  public let addressSpace: UInt64
  public let handleTable: UInt64
  public let processHandle: UInt64
  public let launcherChannel: UInt64
  /// ISA feature bits the signed image requires. The scheduler may place the
  /// process only on CPUs satisfying every bit; unlike optional feature use,
  /// these bits are part of launch admission and immutable process state.
  public let requiredIsaFeatures: UInt64
  /// Exact QoS class selected for the main thread by launch admission. When
  /// LibTessera INHERIT_QOS is clear this is the platform default class; when
  /// it is set this is the launching thread's already proven class. Recording
  /// the result here prevents a separate lifecycle input from diverging from
  /// the launch decision.
  public let initialMainThreadQoS: UInt8
  /// Immutable launch confinement classification selected from the validated
  /// LaunchOptions flags. Namespace and sandbox owners consume this bit when
  /// deciding which platform-runtime, bundle and container authority the
  /// child may observe; it is recorded here because those owners must agree
  /// about one launch decision rather than carrying independent copies that
  /// can diverge during process construction.
  public let confined: Bool
  /// Immutable SUSPENDED launch decision. When true, creation produces a
  /// process-wide user-dispatch veto that remains after the Launcher finishes
  /// bootstrap construction and starts the main thread; only a later
  /// Manage-authorized resume clears it. Recording the bit here prevents the
  /// execution owner from being paired with a second initial-suspension input.
  public let startSuspended: Bool

  /// Validate immutable process admission before any object or execution state
  /// is published. `machineMemoryTaggingPresent` is architecture-owner proof
  /// that every processor provides MTE, not a per-CPU observation; asymmetric
  /// and synchronous modes would otherwise be unenforceable on part of the
  /// placement set. `memoryTaggingSubject` is the Launcher/kernel's exact
  /// section 13.11 role classification. Construction accepts only the mode
  /// those two pieces of evidence require, so the retained `memoryTagging`
  /// field is authoritative immutable process access-control state rather
  /// than a mode requested by userspace.
  public init?(
    isa: TaskISA,
    identity: ProcessIdentity,
    entitlements: UInt64,
    entitlementCeiling: UInt64,
    keys: ProcessKeySet,
    memoryTagging: MemoryTaggingMode,
    machineMemoryTaggingPresent: Bool,
    memoryTaggingSubject: ProcessMemoryTaggingSubject,
    vscale: UInt16,
    shadowStackConfiguration: ProcessShadowStackConfiguration,
    syscallRange: SyscallRange,
    bootstrapChannel: UInt64,
    startupHandles: UInt32,
    launchResource: UInt64,
    addressSpace: UInt64,
    handleTable: UInt64,
    processHandle: UInt64,
    launcherChannel: UInt64,
    requiredIsaFeatures: UInt64 = 0,
    initialMainThreadQoS: UInt8 = 2,
    confined: Bool = false,
    startSuspended: Bool = false
  ) {
    guard identity.process != 0, bootstrapChannel != 0, launchResource != 0, addressSpace != 0, handleTable != 0, processHandle != 0, launcherChannel != 0,
      keys.independent, entitlements & ~entitlementCeiling == 0,
      memoryTagging == MemoryTaggingMode.required(
        isa: isa,
        machineMemoryTaggingPresent: machineMemoryTaggingPresent,
        subject: memoryTaggingSubject),
      (identity.signingSource == .developer) == (memoryTaggingSubject == .development),
      identity.signingSource != .developer || identity.developerMode,
      shadowStackConfiguration.isa == isa, initialMainThreadQoS <= 5
    else { return nil }
    self.isa = isa
    self.identity = identity
    self.entitlements = entitlements
    self.keys = keys
    self.memoryTagging = memoryTagging
    self.memoryTaggingSubject = memoryTaggingSubject
    self.vscale = vscale
    self.shadowStackConfiguration = shadowStackConfiguration
    self.syscallRange = syscallRange
    self.bootstrapChannel = bootstrapChannel
    self.startupHandles = startupHandles
    self.launchResource = launchResource
    self.addressSpace = addressSpace
    self.handleTable = handleTable
    self.processHandle = processHandle
    self.launcherChannel = launcherChannel
    self.requiredIsaFeatures = requiredIsaFeatures
    self.initialMainThreadQoS = initialMainThreadQoS
    self.confined = confined
    self.startSuspended = startSuspended
  }
}
