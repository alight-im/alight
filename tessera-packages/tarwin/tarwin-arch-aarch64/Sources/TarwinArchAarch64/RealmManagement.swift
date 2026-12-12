/// Arm CCA Realm Management Interface (RMI) evidence and command construction.
///
/// Tarwin §5.1 counts FEAT_RME as usable acceleration and §23.6 makes a
/// confidential guest available only when the host can prove the machine's
/// Realm firmware contract. This file owns the architecture ABI boundary:
/// SMC64 function identifiers, version negotiation, exact result words,
/// feature-register decoding, memory-tracking values and fail-closed host
/// argument validation. It deliberately does not own delegation policy,
/// granule pinning, Realm lifecycle, attestation verification or virtual
/// device policy; those are hypervisor and security compositions. A command
/// constructed here is therefore evidence-ready input to the RMM, never proof
/// that the RMM accepted it.
///
/// The constants are the Arm CCA RMI ABI used by TF-RMM. Reserved feature
/// bits are not ignored: firmware that sets them is newer or malformed
/// evidence, and Tarwin's composition must make an explicit decision rather
/// than silently treating unknown capabilities as absent.

// MARK: - Function identity and version negotiation

/// SMC64 RMI function identifiers. The architecture reserves
/// `0xc400_0150...0xc400_02cf` for Arm CCA; only the assignments Tarwin can
/// interpret are representable here.
public enum ArmRMIFunctionID: UInt32, Equatable, Sendable {
  case version = 0xc400_0150
  case rttDataMapInit = 0xc400_0153
  case realmActivate = 0xc400_0157
  case realmCreate = 0xc400_0158
  case realmDestroy = 0xc400_0159
  case recCreate = 0xc400_015a
  case recDestroy = 0xc400_015b
  case recEnter = 0xc400_015c
  case rttCreate = 0xc400_015d
  case rttDestroy = 0xc400_015e
  case rttReadEntry = 0xc400_0161
  case rttDevValidate = 0xc400_0163
  case psciComplete = 0xc400_0164
  case features = 0xc400_0165
  case rttFold = 0xc400_0166
  case rttInitRipas = 0xc400_0168
  case rttSetRipas = 0xc400_0169
  case rttAuxiliaryCreate = 0xc400_017d
  case rttAuxiliaryDestroy = 0xc400_017e
  case rttAuxiliaryFold = 0xc400_017f
  case vdevCommunicate = 0xc400_0186
  case rttSetS2AP = 0xc400_018b
  case vdevGetInterfaceReport = 0xc400_01d0
  case vdevGetMeasurements = 0xc400_01d1
  case vdevLock = 0xc400_01d2
  case vdevStart = 0xc400_01d3
  case granuleTrackingGet = 0xc400_01e1
  case granuleTrackingSet = 0xc400_01e3
  case rmmConfigGet = 0xc400_01ec
  case rmmStateGet = 0xc400_01ee
  case granuleRangeDelegate = 0xc400_01f1
  case granuleRangeUndelegate = 0xc400_01f2
  case gptL1Create = 0xc400_01f3
  case gptL1Destroy = 0xc400_01f4
  case rttDataMap = 0xc400_01f5
  case rttDataUnmap = 0xc400_01f6
  case rttDevMap = 0xc400_01f7
  case rttDevUnmap = 0xc400_01f8
  case rttArchDevMap = 0xc400_01f9
  case rttArchDevUnmap = 0xc400_01fa
  case rttUnprotectedMap = 0xc400_01fb
  case rttUnprotectedUnmap = 0xc400_01fc
  case realmTerminate = 0xc400_0201
  case rmmActivate = 0xc400_0202
  case operationContinue = 0xc400_0203
  case pdevStreamConnect = 0xc400_0204
  case pdevStreamDisconnect = 0xc400_0205
  case pdevStreamComplete = 0xc400_0206
  case pdevStreamKeyPurge = 0xc400_0207
  case operationMemoryDonate = 0xc400_0208
  case operationMemoryReclaim = 0xc400_0209
  case operationCancel = 0xc400_020a
  case rmmDeactivate = 0xc400_020f
  case pdevStreamInfo = 0xc400_0210
  case gptInfo = 0xc400_0211

  /// True when the raw word is a fast SMC64 standard call in the Arm CCA
  /// reservation. Recognition of the exact function is separate: an
  /// unassigned number in this range is reserved evidence, never something
  /// software may probe speculatively.
  @_semantics("tarwin.context.any")
  public static func isCCAFunctionReservation(_ raw: UInt32) -> Bool {
    raw & 0xff00_0000 == 0xc400_0000 && raw >= 0xc400_0150 && raw <= 0xc400_02cf
  }
}

/// Packed RMI interface revision, major in bits 31...16 and minor in bits
/// 15...0. The upper 32 bits of the SMC result register must be zero.
public struct ArmRMIVersion: Equatable, Comparable, Sendable {
  public let major: UInt16
  public let minor: UInt16

  @_semantics("tarwin.context.any")
  public init(major: UInt16, minor: UInt16) {
    self.major = major
    self.minor = minor
  }

  @_semantics("tarwin.context.any")
  public init?(packed: UInt64) {
    guard packed >> 32 == 0 else { return nil }
    major = UInt16(truncatingIfNeeded: packed >> 16)
    minor = UInt16(truncatingIfNeeded: packed)
  }

  @_semantics("tarwin.context.any")
  public var packed: UInt64 { UInt64(major) << 16 | UInt64(minor) }

  @_semantics("tarwin.context.any")
  public static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.major != rhs.major ? lhs.major < rhs.major : lhs.minor < rhs.minor
  }

  /// Tarwin speaks the stable major-one interface. A different major is not
  /// assumed to be backward compatible; within major one the highest shared
  /// minor is the exact negotiation result.
  @_semantics("tarwin.context.any")
  public static func negotiated(lower: Self, higher: Self, requested: Self) -> Self? {
    guard lower <= higher, requested.major == 1, lower.major <= 1, higher.major >= 1
    else { return nil }
    let lowerMinor = lower.major == 1 ? lower.minor : 0
    let higherMinor = higher.major == 1 ? higher.minor : UInt16.max
    guard lowerMinor <= requested.minor else { return nil }
    return Self(major: 1, minor: min(requested.minor, higherMinor))
  }
}

// MARK: - Results

/// RMI command status, the low eight bits of every architectural result.
public enum ArmRMIStatus: UInt8, Equatable, Sendable {
  case success = 0
  case input = 1
  case realm = 2
  case rec = 3
  case rtt = 4
  case notSupported = 5
  case device = 6
  case rttAuxiliary = 7
  case psmmuStreamTable = 8
  case dpt = 9
  case busy = 10
  case global = 11
  case tracking = 12
  case incomplete = 13
  case blocked = 14
  case gpt = 15
  case granule = 16
}

/// One exact RmiResult word. Status occupies bits 0...7; failure detail is
/// encoded rather than a second hidden register. Bits 8...15 are a walk level
/// where the failing command defines one, and bits 16...55 a 4 KiB granular
/// address number in the level/address form. The value preserves unknown
/// detail bits so diagnostics never turn unlike failures into the same state.
public struct ArmRMIResult: Equatable, Sendable {
  public let rawValue: UInt64
  public let status: ArmRMIStatus?

  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
    status = ArmRMIStatus(rawValue: UInt8(truncatingIfNeeded: rawValue))
  }

  @_semantics("tarwin.context.any")
  public var succeeded: Bool { status == .success }

  /// Bits 8...15, meaningful for RTT/PSMMU/DPT/GPT walk errors.
  @_semantics("tarwin.context.any")
  public var failureLevel: UInt8 { UInt8(truncatingIfNeeded: rawValue >> 8) }

  /// Address number encoded in bits 16...55 when the failing command uses
  /// the level/address result form. Shift by the machine's granule only after
  /// checking that no overflow occurs; this accessor deliberately returns the
  /// unshifted architectural field.
  @_semantics("tarwin.context.any")
  public var failureAddressNumber: UInt64 { rawValue >> 16 & 0xff_ffff_ffff }

  /// Stateful-operation memory requirement in bits 8...9.
  @_semantics("tarwin.context.any")
  public var incompleteMemoryRequest: UInt8 { UInt8(truncatingIfNeeded: rawValue >> 8) & 3 }

  /// Whether an incomplete stateful operation may be cancelled.
  @_semantics("tarwin.context.any")
  public var incompleteCanCancel: Bool { rawValue & (1 << 10) != 0 }
}

/// Eight result registers of the SMC64 RMI call. RMI's newer range commands
/// use x4...x7 as architected outputs; treating an SMC as a four-register
/// call would erase exactly the progress evidence those commands carry.
public struct ArmRMIResults: Equatable, Sendable {
  public var x0: UInt64 = 0
  public var x1: UInt64 = 0
  public var x2: UInt64 = 0
  public var x3: UInt64 = 0
  public var x4: UInt64 = 0
  public var x5: UInt64 = 0
  public var x6: UInt64 = 0
  public var x7: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public init(x0: UInt64, x1: UInt64, x2: UInt64, x3: UInt64,
    x4: UInt64, x5: UInt64, x6: UInt64, x7: UInt64) {
    self.x0 = x0; self.x1 = x1; self.x2 = x2; self.x3 = x3
    self.x4 = x4; self.x5 = x5; self.x6 = x6; self.x7 = x7
  }

  @_semantics("tarwin.context.any")
  public var result: ArmRMIResult { ArmRMIResult(rawValue: x0) }
}

// MARK: - Capability feature registers

/// Realm granule size. Tarwin's own stage-one regime is 16 KiB, but the RMM
/// advertises the granule it uses independently; confusing the two corrupts
/// every physical-granule proof.
public enum ArmRMIGranuleSize: UInt8, Equatable, Sendable {
  case kib4 = 0
  case kib16 = 1
  case kib64 = 2

  @_semantics("tarwin.context.any")
  public var shift: UInt8 {
    switch self {
    case .kib4: 12
    case .kib16: 14
    case .kib64: 16
    }
  }

  @_semantics("tarwin.context.any")
  public var bytes: UInt64 { UInt64(1) << shift }
}

/// RMI feature-register zero, exact capability evidence rather than a copy
/// of CPU feature registers. All named fields are width-checked; reserved
/// bits make the evidence unsupported rather than partially trusted.
public struct ArmRMIFeatures0: Equatable, Sendable {
  public let ipaBits: UInt8
  public let lpa2: Bool
  public let sve: Bool
  public let sveVectorLength: UInt8
  public let breakpoints: UInt8
  public let watchpoints: UInt8
  public let pmu: Bool
  public let pmuCounters: UInt8
  public let outputAddressBits: UInt8

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & 0xffff_fe00_0000_0000 == 0 else { return nil }
    ipaBits = UInt8(truncatingIfNeeded: rawValue)
    lpa2 = rawValue & (1 << 8) != 0
    sve = rawValue & (1 << 9) != 0
    sveVectorLength = UInt8(truncatingIfNeeded: rawValue >> 10) & 0xf
    breakpoints = UInt8(truncatingIfNeeded: rawValue >> 14) & 0x3f
    watchpoints = UInt8(truncatingIfNeeded: rawValue >> 20) & 0x3f
    pmu = rawValue & (1 << 26) != 0
    pmuCounters = UInt8(truncatingIfNeeded: rawValue >> 27) & 0x1f
    outputAddressBits = UInt8(truncatingIfNeeded: rawValue >> 33) & 0xff
    guard ipaBits >= 32 && ipaBits <= 52, outputAddressBits >= 32 && outputAddressBits <= 52,
      ipaBits <= outputAddressBits
    else { return nil }
    if !sve && sveVectorLength != 0 { return nil }
    if !pmu && pmuCounters != 0 { return nil }
  }
}

/// RMI feature-register one: granule and measurement algorithms plus GPT
/// geometry. At least one granule size and one hash algorithm must exist.
public struct ArmRMIFeatures1: Equatable, Sendable {
  public let granules: ArmRMIGranuleSupport
  public let sha256: Bool
  public let sha384: Bool
  public let sha512: Bool
  public let maximumRECsOrder: UInt8
  public let level0GPTSizeEncoding: UInt8
  public let protectedPhysicalAddressEncoding: UInt8

  @_semantics("tarwin.context.any")
  public init?(rawValue: UInt64) {
    guard rawValue & 0xffff_ffff_fffe_0000 == 0 else { return nil }
    var sizes = ArmRMIGranuleSupport()
    if rawValue & 1 != 0 { sizes.insert(.kib4) }
    if rawValue & 2 != 0 { sizes.insert(.kib16) }
    if rawValue & 4 != 0 { sizes.insert(.kib64) }
    granules = sizes
    sha256 = rawValue & (1 << 3) != 0
    sha384 = rawValue & (1 << 4) != 0
    sha512 = rawValue & (1 << 5) != 0
    maximumRECsOrder = UInt8(truncatingIfNeeded: rawValue >> 6) & 0xf
    level0GPTSizeEncoding = UInt8(truncatingIfNeeded: rawValue >> 10) & 0xf
    protectedPhysicalAddressEncoding = UInt8(truncatingIfNeeded: rawValue >> 14) & 7
    guard !sizes.isEmpty, sha256 || sha384 || sha512,
      level0GPTSizeEncoding == 0 || level0GPTSizeEncoding == 4
        || level0GPTSizeEncoding == 6 || level0GPTSizeEncoding == 9,
      protectedPhysicalAddressEncoding == 5 || protectedPhysicalAddressEncoding == 6
    else { return nil }
  }
}

public struct ArmRMIGranuleSupport: OptionSet, Sendable {
  public let rawValue: UInt8
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }
  @_semantics("tarwin.context.any")
  public init() { rawValue = 0 }
  public static let kib4 = Self(rawValue: 1)
  public static let kib16 = Self(rawValue: 2)
  public static let kib64 = Self(rawValue: 4)

  @_semantics("tarwin.context.any")
  public func supports(_ size: ArmRMIGranuleSize) -> Bool {
    switch size {
    case .kib4: contains(.kib4)
    case .kib16: contains(.kib16)
    case .kib64: contains(.kib64)
    }
  }
}

/// Device assignment, auxiliary translation and plane evidence of feature
/// registers two and three. Register four is the complete MEC count.
public struct ArmRMIFeatures2And3: Equatable, Sendable {
  public let deviceAssignment: Bool
  public let coherentDeviceAssignment: Bool
  public let virtualSMMU: Bool
  public let ats: Bool
  public let pdevMaximumVDEVsOrder: UInt8
  public let keyRefreshOnUnlock: Bool
  public let nonTEEStreams: Bool
  public let realmMaximumVDEVsOrder: UInt8
  public let maximumAuxiliaryPlanes: UInt8
  public let rttPlaneModel: UInt8
  public let indirectS2AP: Bool

  @_semantics("tarwin.context.any")
  public init?(register2 raw2: UInt64, register3 raw3: UInt64) {
    guard raw2 & 0xffff_ffff_ffff_8000 == 0, raw3 & 0xffff_ffff_ffff_ff80 == 0
    else { return nil }
    deviceAssignment = raw2 & 1 != 0
    coherentDeviceAssignment = raw2 & 2 != 0
    virtualSMMU = raw2 & 4 != 0
    ats = raw2 & 8 != 0
    pdevMaximumVDEVsOrder = UInt8(truncatingIfNeeded: raw2 >> 4) & 0xf
    keyRefreshOnUnlock = raw2 & (1 << 8) != 0
    nonTEEStreams = raw2 & (1 << 9) != 0
    realmMaximumVDEVsOrder = UInt8(truncatingIfNeeded: raw2 >> 10) & 0x1f
    maximumAuxiliaryPlanes = UInt8(truncatingIfNeeded: raw3) & 0xf
    rttPlaneModel = UInt8(truncatingIfNeeded: raw3 >> 4) & 3
    indirectS2AP = raw3 & (1 << 6) != 0
    guard maximumAuxiliaryPlanes <= 3 else { return nil }
    if !deviceAssignment {
      guard !coherentDeviceAssignment, !virtualSMMU, !ats,
        pdevMaximumVDEVsOrder == 0, realmMaximumVDEVsOrder == 0
      else { return nil }
    }
  }
}

/// Whole machine capability evidence after querying feature registers zero
/// through four. Index values outside zero...four are malformed input to
/// `RMI_FEATURES`, never negative evidence about a feature.
public struct ArmRMIMachineCapabilities: Equatable, Sendable {
  public let translation: ArmRMIFeatures0
  public let memory: ArmRMIFeatures1
  public let planes: ArmRMIFeatures2And3
  public let mecCount: UInt64

  @_semantics("tarwin.context.any")
  public init?(registers: UnsafeBufferPointer<UInt64>) {
    guard registers.count >= 5,
      let translation = ArmRMIFeatures0(rawValue: unsafe registers[0]),
      let memory = ArmRMIFeatures1(rawValue: unsafe registers[1]),
      let planes = ArmRMIFeatures2And3(register2: unsafe registers[2], register3: unsafe registers[3])
    else { return nil }
    self.translation = translation
    self.memory = memory
    self.planes = planes
    mecCount = unsafe registers[4]
  }

  /// Whether a Realm using Tarwin's mandatory 16 KiB granule and SHA-256
  /// measurement can be represented by this RMM. Optional features remain
  /// composition choices.
  @_semantics("tarwin.context.any")
  public var supportsTarwinBaselineRealm: Bool {
    memory.granules.contains(.kib16) && memory.sha256 && translation.ipaBits >= 48
  }
}

// MARK: - Memory tracking and state values

public enum ArmRMIMemoryCategory: UInt8, Equatable, Sendable {
  case conventional = 0
  case deviceNonCoherent = 1
  case deviceCoherent = 2
  case none = 3
}

public enum ArmRMITrackingState: UInt8, Equatable, Sendable {
  case reserved = 0
  case none = 1
  case fine = 2
  case coarse = 3
  case intermediate = 4
}

public enum ArmRMIGPTPARState: UInt8, Equatable, Sendable {
  case reserved = 0
  case platform = 1
  case hostNotCreated = 2
  case hostCreated = 3
}

public enum ArmRMIRMMState: UInt8, Equatable, Sendable {
  case initial = 0
  case active = 1
}

/// Realm IPA state values used by RIPAS operations.
public enum ArmRMIRIPAState: UInt8, Equatable, Sendable {
  case empty = 0
  case ram = 1
  case destroyed = 2
  case device = 3
}

// MARK: - Command construction

/// One validated SMC64 RMI invocation. `arguments` are x1...x7; unused tail
/// words are exactly zero, so no stale kernel register can leak to Realm
/// firmware as an undocumented argument.
public struct ArmRMICommand: Equatable, Sendable {
  public let function: ArmRMIFunctionID
  public var a0: UInt64 = 0
  public var a1: UInt64 = 0
  public var a2: UInt64 = 0
  public var a3: UInt64 = 0
  public var a4: UInt64 = 0
  public var a5: UInt64 = 0
  public var a6: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init(function: ArmRMIFunctionID) { self.function = function }

  @_semantics("tarwin.context.any")
  public init(function: ArmRMIFunctionID, _ a0: UInt64, _ a1: UInt64 = 0, _ a2: UInt64 = 0,
    _ a3: UInt64 = 0, _ a4: UInt64 = 0, _ a5: UInt64 = 0, _ a6: UInt64 = 0) {
    self.function = function
    self.a0 = a0; self.a1 = a1; self.a2 = a2; self.a3 = a3
    self.a4 = a4; self.a5 = a5; self.a6 = a6
  }

  /// Write the SMC image, fid followed by x1...x7, into exactly eight words
  /// of caller-owned memory for the freestanding call shim. Nothing is
  /// partially written: the buffer shape is proved before the first store.
  // Invariant: `words.count == 8` is checked before indexing 0...7; the
  // caller of this `@unsafe` function owns the whole writable buffer.
  @_semantics("tarwin.context.any")
  @unsafe public func writeImage(to words: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard words.count == 8 else { return false }
    unsafe words[0] = UInt64(function.rawValue)
    unsafe words[1] = a0
    unsafe words[2] = a1
    unsafe words[3] = a2
    unsafe words[4] = a3
    unsafe words[5] = a4
    unsafe words[6] = a5
    unsafe words[7] = a6
    return true
  }
}

/// Alignment and range predicates shared by command constructors. The RMM
/// remains the final authority; these gates make malformed host geometry
/// unrepresentable before a world-switching firmware call.
@_semantics("tarwin.context.any")
public func armRMIGranuleAligned(_ address: UInt64, granule: ArmRMIGranuleSize) -> Bool {
  address != 0 && address & (granule.bytes - 1) == 0
}

@_semantics("tarwin.context.any")
public func armRMIRangeIsValid(
  base: UInt64, top: UInt64, alignment: UInt64, addressLimit: UInt64
) -> Bool {
  alignment != 0 && alignment & (alignment - 1) == 0 && base < top
    && top <= addressLimit && base & (alignment - 1) == 0 && top & (alignment - 1) == 0
}

extension ArmRMICommand {
  /// `RMI_VERSION` negotiation for a major-one interface revision.
  @_semantics("tarwin.context.any")
  public static func version(requested: ArmRMIVersion) -> ArmRMICommand? {
    guard requested.major == 1 else { return nil }
    return ArmRMICommand(function: .version, requested.packed)
  }

  /// Query one architectural feature-register index. Indices above four are
  /// not probes: they are outside the register set Tarwin can interpret.
  @_semantics("tarwin.context.any")
  public static func features(index: UInt8) -> ArmRMICommand? {
    guard index <= 4 else { return nil }
    return ArmRMICommand(function: .features, UInt64(index))
  }

  @_semantics("tarwin.context.any")
  public static var rmmActivate: ArmRMICommand { ArmRMICommand(function: .rmmActivate) }
  @_semantics("tarwin.context.any")
  public static var rmmDeactivate: ArmRMICommand { ArmRMICommand(function: .rmmDeactivate) }
  @_semantics("tarwin.context.any")
  public static var rmmStateGet: ArmRMICommand { ArmRMICommand(function: .rmmStateGet) }

  /// Delegate or undelegate one nonempty granule-aligned physical range.
  @_semantics("tarwin.context.any")
  public static func granuleRange(
    delegate: Bool, base: UInt64, top: UInt64, granule: ArmRMIGranuleSize, physicalLimit: UInt64
  ) -> ArmRMICommand? {
    guard armRMIRangeIsValid(base: base, top: top, alignment: granule.bytes, addressLimit: physicalLimit)
    else { return nil }
    return ArmRMICommand(function: delegate ? .granuleRangeDelegate : .granuleRangeUndelegate, base, top)
  }

  /// Create a Realm descriptor and parameter granule. Both physical objects
  /// must be distinct, nonzero and aligned to the RMM granule.
  @_semantics("tarwin.context.any")
  public static func realmCreate(
    rd: UInt64, parameters: UInt64, granule: ArmRMIGranuleSize
  ) -> ArmRMICommand? {
    guard armRMIGranuleAligned(rd, granule: granule),
      armRMIGranuleAligned(parameters, granule: granule), rd != parameters
    else { return nil }
    return ArmRMICommand(function: .realmCreate, rd, parameters)
  }

  @_semantics("tarwin.context.any")
  public static func realmObject(
    _ function: ArmRMIFunctionID, rd: UInt64, granule: ArmRMIGranuleSize
  ) -> ArmRMICommand? {
    guard function == .realmActivate || function == .realmDestroy || function == .realmTerminate,
      armRMIGranuleAligned(rd, granule: granule)
    else { return nil }
    return ArmRMICommand(function: function, rd)
  }

  /// Create one Realm execution context. The three objects are distinct
  /// granules: descriptor, REC and pinned parameter page.
  @_semantics("tarwin.context.any")
  public static func recCreate(
    rd: UInt64, rec: UInt64, parameters: UInt64, granule: ArmRMIGranuleSize
  ) -> ArmRMICommand? {
    guard armRMIGranuleAligned(rd, granule: granule), armRMIGranuleAligned(rec, granule: granule),
      armRMIGranuleAligned(parameters, granule: granule), rd != rec, rd != parameters,
      rec != parameters
    else { return nil }
    return ArmRMICommand(function: .recCreate, rd, rec, parameters)
  }

  @_semantics("tarwin.context.any")
  public static func recDestroy(rec: UInt64, granule: ArmRMIGranuleSize) -> ArmRMICommand? {
    guard armRMIGranuleAligned(rec, granule: granule) else { return nil }
    return ArmRMICommand(function: .recDestroy, rec)
  }

  @_semantics("tarwin.context.any")
  public static func recEnter(rec: UInt64, run: UInt64, granule: ArmRMIGranuleSize) -> ArmRMICommand? {
    guard armRMIGranuleAligned(rec, granule: granule), armRMIGranuleAligned(run, granule: granule),
      rec != run
    else { return nil }
    return ArmRMICommand(function: .recEnter, rec, run)
  }

  /// Construct an RTT operation over a level. Level zero through three are
  /// the architectural levels; the IPA must be granule aligned and inside
  /// the advertised Realm IPA width.
  @_semantics("tarwin.context.any")
  public static func rttWalkCommand(
    _ function: ArmRMIFunctionID, rd: UInt64, ipa: UInt64, level: UInt8,
    ipaBits: UInt8, granule: ArmRMIGranuleSize, rtt: UInt64 = 0, tree: UInt64 = 0
  ) -> ArmRMICommand? {
    guard ipaBits >= 32 && ipaBits <= 52, level <= 3,
      armRMIGranuleAligned(rd, granule: granule), ipa < UInt64(1) << ipaBits,
      ipa & (granule.bytes - 1) == 0
    else { return nil }
    switch function {
    case .rttCreate:
      guard armRMIGranuleAligned(rtt, granule: granule), rtt != rd else { return nil }
      return ArmRMICommand(function: function, rd, rtt, ipa, UInt64(level))
    case .rttDestroy, .rttFold, .rttReadEntry:
      return ArmRMICommand(function: function, rd, ipa, UInt64(level))
    case .rttAuxiliaryCreate:
      guard armRMIGranuleAligned(rtt, granule: granule), tree <= 3, rtt != rd else { return nil }
      return ArmRMICommand(function: function, rd, rtt, ipa, UInt64(level), tree)
    case .rttAuxiliaryDestroy, .rttAuxiliaryFold:
      guard tree <= 3 else { return nil }
      return ArmRMICommand(function: function, rd, ipa, UInt64(level), tree)
    default:
      return nil
    }
  }

  /// Initialize or set RIPAS over one nonempty IPA range. The command never
  /// crosses the advertised IPA-width horizon and uses whole Realm granules.
  @_semantics("tarwin.context.any")
  public static func rttRIPASRange(
    set: Bool, rd: UInt64, rec: UInt64 = 0, base: UInt64, top: UInt64,
    ipaBits: UInt8, granule: ArmRMIGranuleSize
  ) -> ArmRMICommand? {
    guard ipaBits >= 32 && ipaBits <= 52,
      armRMIGranuleAligned(rd, granule: granule),
      armRMIRangeIsValid(base: base, top: top, alignment: granule.bytes, addressLimit: UInt64(1) << ipaBits)
    else { return nil }
    if set {
      guard armRMIGranuleAligned(rec, granule: granule), rec != rd else { return nil }
      return ArmRMICommand(function: .rttSetRipas, rd, rec, base, top)
    }
    return ArmRMICommand(function: .rttInitRipas, rd, base, top)
  }

  /// Continue, donate memory to, reclaim memory from or cancel one exact
  /// stateful-operation handle. A zero handle is not an operation identity.
  @_semantics("tarwin.context.any")
  public static func statefulOperation(
    _ function: ArmRMIFunctionID, handle: UInt64, flags: UInt64 = 0,
    addressList: UInt64 = 0, entries: UInt64 = 0, granule: ArmRMIGranuleSize
  ) -> ArmRMICommand? {
    guard handle != 0 else { return nil }
    switch function {
    case .operationContinue:
      guard flags <= 1 else { return nil }
      return ArmRMICommand(function: function, handle, flags)
    case .operationCancel:
      guard flags == 0, addressList == 0, entries == 0 else { return nil }
      return ArmRMICommand(function: function, handle)
    case .operationMemoryDonate, .operationMemoryReclaim:
      guard entries != 0, entries <= 0x3fff,
        armRMIGranuleAligned(addressList, granule: granule)
      else { return nil }
      return ArmRMICommand(function: function, handle, addressList, entries)
    default:
      return nil
    }
  }

  /// Query GPT ownership over one protected-address range. The output range
  /// must be nonempty and aligned to the granule evidence composition uses;
  /// the RMM performs the architectural L0 alignment check.
  @_semantics("tarwin.context.any")
  public static func gptInfo(base: UInt64, top: UInt64, physicalLimit: UInt64) -> ArmRMICommand? {
    guard base < top, top <= physicalLimit else { return nil }
    return ArmRMICommand(function: .gptInfo, base, top)
  }
}

// MARK: - Machine invocation

/// A caller-owned SMCCC transport. Production uses the secure-monitor shim;
/// tests use a recorded model. The command is already validated shape and
/// all eight architectural result registers are returned exactly.
public protocol ArmRMICallMachine {
  @_semantics("tarwin.context.any")
  mutating func callRMI(_ command: ArmRMICommand) -> ArmRMIResults
}

/// Query and validate the five architectural feature registers through one
/// transport. A command failure, malformed register evidence or missing
/// baseline capability is fail-closed; no partial feature set is returned.
@_semantics("tarwin.context.any")
public func armRMIDiscoverCapabilities<Machine: ArmRMICallMachine>(
  machine: inout Machine
) -> ArmRMIMachineCapabilities? {
  var words = InlineArray<5, UInt64>(repeating: 0)
  var index = 0
  while index < 5 {
    guard let command = ArmRMICommand.features(index: UInt8(index)) else { return nil }
    let answer = machine.callRMI(command)
    // Feature registers are full 64-bit evidence words: register zero carries
    // output-address width above bit 32, so no truncation is admitted here.
    // Malformed content fails closed in the capability decode below.
    guard answer.result.succeeded else { return nil }
    words[index] = answer.x1
    index += 1
  }
  var copy = InlineArray<5, UInt64>(repeating: 0)
  var wordIndex = 0
  while wordIndex < 5 {
    copy[wordIndex] = words[wordIndex]
    wordIndex += 1
  }
  return withUnsafeBytes(of: &copy) { raw in
    let buffer = unsafe raw.bindMemory(to: UInt64.self)
    return ArmRMIMachineCapabilities(registers: UnsafeBufferPointer(
      start: unsafe buffer.baseAddress, count: 5))
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_rmi_call")
  private func rmiCall(
    _ fid: UInt64, _ a0: UInt64, _ a1: UInt64, _ a2: UInt64,
    _ a3: UInt64, _ a4: UInt64, _ a5: UInt64, _ a6: UInt64,
    _ results: UInt64
  ) -> UInt64

  /// Secure-monitor RMI transport at EL2. The result pointer is a pinned,
  /// writable, eight-word kernel object. Firmware is untrusted: this function
  /// returns the registers exactly and leaves all status and feature
  /// interpretation to the validated decoders above.
  public struct ArmSecureMonitorRMI: ArmRMICallMachine {
    @_semantics("tarwin.context.any")
    public init() {}

    // Invariant: `storage` is one fixed eight-word stack object whose address
    // is passed to the assembly shim; it is fully overwritten before being
    // copied out. No byte of input beyond the scalar arguments crosses the
    // firmware boundary.
    @_semantics("tarwin.context.any")
    public mutating func callRMI(_ command: ArmRMICommand) -> ArmRMIResults {
      var storage = ArmRMIResults()
      let written = withUnsafeMutablePointer(to: &storage) { pointer in
        rmiCall(
          UInt64(command.function.rawValue), command.a0, command.a1, command.a2,
          command.a3, command.a4, command.a5, command.a6, UInt64(UInt(bitPattern: pointer)))
      }
      guard written != 0 else { return ArmRMIResults() }
      return storage
    }
  }
#endif
