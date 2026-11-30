public enum TaskISA: UInt8, Sendable {
  case aarch64, x64, rv64

  public var pageSize: UInt64 {
    switch self {
    case .aarch64: 16 * 1024
    case .x64, .rv64: 4 * 1024
    }
  }
}

public enum CodeSigningSource: UInt8, Sendable {
  case tessera, user, debug
}

public enum MemoryTaggingMode: UInt8, Sendable {
  case disabled, synchronous, asymmetric
}

public struct ProcessIdentity: Equatable, Sendable {
  public let application, process, team: UInt64
  public let signingSource: CodeSigningSource
  public let developerMode: Bool

  public init(
    application: UInt64, process: UInt64, team: UInt64,
    signingSource: CodeSigningSource, developerMode: Bool
  ) {
    self.application = application
    self.process = process
    self.team = team
    self.signingSource = signingSource
    self.developerMode = developerMode
  }
}

public struct SyscallRange: Equatable, Sendable {
  public let first, last: UInt32

  public init?(first: UInt32, last: UInt32) {
    guard first != 0, first <= last else { return nil }
    self.first = first
    self.last = last
  }
}

public struct ProcessKey128: Equatable, Sendable {
  public let low, high: UInt64

  public init(low: UInt64, high: UInt64) {
    self.low = low
    self.high = high
  }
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
}

/// Values the kernel records before loading the executable. startupHandles
/// excludes the sole bootstrap channel passed as the first-entry argument.
public struct ProcessLaunchContract: Equatable, Sendable {
  public let isa: TaskISA
  public let identity: ProcessIdentity
  public let entitlements: UInt64
  public let keys: ProcessKeySet
  public let memoryTagging: MemoryTaggingMode
  public let vscale: UInt16
  public let syscallRange: SyscallRange
  public let bootstrapChannel: UInt64
  public let startupHandles: UInt32
  public let launchResource: UInt64
  public let addressSpace: UInt64
  public let handleTable: UInt64
  public let processHandle: UInt64
  public let launcherChannel: UInt64
  /// Union of the optional ISA feature bits (TVISA section 30.4) every image
  /// in the process was built for, computed by the loader. Section 12.6
  /// confines the process's threads to CPUs carrying every bit; zero means
  /// no optional feature is required and placement is unconstrained.
  public let requiredIsaFeatures: UInt64

  public init?(
    isa: TaskISA,
    identity: ProcessIdentity,
    entitlements: UInt64,
    entitlementCeiling: UInt64,
    keys: ProcessKeySet,
    memoryTagging: MemoryTaggingMode,
    vscale: UInt16,
    syscallRange: SyscallRange,
    bootstrapChannel: UInt64,
    startupHandles: UInt32,
    launchResource: UInt64,
    addressSpace: UInt64,
    handleTable: UInt64,
    processHandle: UInt64,
    launcherChannel: UInt64,
    requiredIsaFeatures: UInt64 = 0
  ) {
    guard identity.process != 0, bootstrapChannel != 0, launchResource != 0, addressSpace != 0, handleTable != 0, processHandle != 0, launcherChannel != 0,
      entitlements & ~entitlementCeiling == 0
    else { return nil }
    if memoryTagging != .disabled {
      guard isa == .aarch64 else { return nil }
    }
    self.isa = isa
    self.identity = identity
    self.entitlements = entitlements
    self.keys = keys
    self.memoryTagging = memoryTagging
    self.vscale = vscale
    self.syscallRange = syscallRange
    self.bootstrapChannel = bootstrapChannel
    self.startupHandles = startupHandles
    self.launchResource = launchResource
    self.addressSpace = addressSpace
    self.handleTable = handleTable
    self.processHandle = processHandle
    self.launcherChannel = launcherChannel
    self.requiredIsaFeatures = requiredIsaFeatures
  }
}
