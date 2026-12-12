/// Memory-image codecs for the Arm CCA RMI parameter structures.
///
/// The RMM consumes these objects through delegated granules, so their byte
/// layout is architectural state rather than serialization convenience. All
/// multi-byte fields are little-endian, unused bytes are zero, and every
/// decoder validates the complete reserved shape before accepting the object.
/// The codecs perform no interpretation beyond the architectural encoding:
/// pinning, delegation, measurement policy and object lifetime remain proofs
/// of the hypervisor composition.

@_semantics("tarwin.context.any")
private func rmiLoad64(_ bytes: UnsafeBufferPointer<UInt8>, _ offset: Int) -> UInt64 {
  var value: UInt64 = 0
  var index = 0
  while index < 8 {
    unsafe value |= UInt64(bytes[offset + index]) << (8 * index)
    index += 1
  }
  return value
}

@_semantics("tarwin.context.any")
private func rmiStore64(_ bytes: UnsafeMutableBufferPointer<UInt8>, _ offset: Int, _ value: UInt64) {
  var index = 0
  while index < 8 {
    unsafe bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index))
    index += 1
  }
}

@_semantics("tarwin.context.any")
private func rmiAllZero(_ bytes: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Bool {
  var offset = range.lowerBound
  while offset < range.upperBound {
    if unsafe bytes[offset] != 0 { return false }
    offset += 1
  }
  return true
}

// MARK: - Realm parameters

public enum ArmRMIHashAlgorithm: UInt8, Equatable, Sendable {
  case sha256 = 0
  case sha512 = 1
  case sha384 = 2

  @_semantics("tarwin.context.any")
  public func supported(by features: ArmRMIFeatures1) -> Bool {
    switch self {
    case .sha256: features.sha256
    case .sha512: features.sha512
    case .sha384: features.sha384
    }
  }
}

public enum ArmRMIMECPolicy: UInt8, Equatable, Sendable {
  case shared = 0
  case `private` = 1
}

public enum ArmRMILFAPolicy: UInt8, Equatable, Sendable {
  case disallow = 0
  case allow = 1
}

/// The validated architectural content of `struct rmi_realm_params`, one
/// 4 KiB RMM granule. `rpv` remains exactly sixty-four bytes; equality of
/// the value includes every byte, so a shorter personalization value can
/// never alias a longer one.
public struct ArmRealmParameters: Equatable, Sendable {
  public static let byteCount = 4096
  public static let rpvByteCount = 64

  public let ipaBits: UInt8
  public let sve: Bool
  public let sveVectorLength: UInt8
  public let breakpoints: UInt8
  public let watchpoints: UInt8
  public let pmu: Bool
  public let pmuCounters: UInt8
  public let hashAlgorithm: ArmRMIHashAlgorithm
  public let deviceAssignment: Bool
  public let auxiliaryPlanes: UInt8
  public let mecPolicy: ArmRMIMECPolicy
  public let lfaPolicy: ArmRMILFAPolicy
  public let rpv: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)
  public let rttBase: UInt64
  public let rttLevelStart: Int64
  public let rttNumberStart: UInt32
  public let separateRTTPerPlane: Bool
  public let indirectS2AP: Bool
  public let maximumVDEVs: UInt64
  public let auxiliaryRTTBase0: UInt64
  public let auxiliaryRTTBase1: UInt64
  public let auxiliaryRTTBase2: UInt64

  @_semantics("tarwin.context.any")
  public init(
    ipaBits: UInt8, sve: Bool, sveVectorLength: UInt8, breakpoints: UInt8,
    watchpoints: UInt8, pmu: Bool, pmuCounters: UInt8,
    hashAlgorithm: ArmRMIHashAlgorithm, deviceAssignment: Bool, auxiliaryPlanes: UInt8,
    mecPolicy: ArmRMIMECPolicy, lfaPolicy: ArmRMILFAPolicy,
    rpv: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64),
    rttBase: UInt64 = 0, rttLevelStart: Int64 = 0, rttNumberStart: UInt32 = 0,
    separateRTTPerPlane: Bool = false, indirectS2AP: Bool = false,
    maximumVDEVs: UInt64 = 0, auxiliaryRTTBase0: UInt64 = 0,
    auxiliaryRTTBase1: UInt64 = 0, auxiliaryRTTBase2: UInt64 = 0
  ) {
    self.ipaBits = ipaBits
    self.sve = sve
    self.sveVectorLength = sveVectorLength
    self.breakpoints = breakpoints
    self.watchpoints = watchpoints
    self.pmu = pmu
    self.pmuCounters = pmuCounters
    self.hashAlgorithm = hashAlgorithm
    self.deviceAssignment = deviceAssignment
    self.auxiliaryPlanes = auxiliaryPlanes
    self.mecPolicy = mecPolicy
    self.lfaPolicy = lfaPolicy
    self.rpv = rpv
    self.rttBase = rttBase
    self.rttLevelStart = rttLevelStart
    self.rttNumberStart = rttNumberStart
    self.separateRTTPerPlane = separateRTTPerPlane
    self.indirectS2AP = indirectS2AP
    self.maximumVDEVs = maximumVDEVs
    self.auxiliaryRTTBase0 = auxiliaryRTTBase0
    self.auxiliaryRTTBase1 = auxiliaryRTTBase1
    self.auxiliaryRTTBase2 = auxiliaryRTTBase2
  }

  /// Semantic admission against machine capability evidence. This rejects a
  /// parameter set the RMM could accept only as a different realm shape; it
  /// does not replace the RMM's own validation of object state.
  @_semantics("tarwin.context.any")
  public func admitted(
    by machine: ArmRMIMachineCapabilities, granule: ArmRMIGranuleSize
  ) -> Bool {
    guard ipaBits == machine.translation.ipaBits,
      machine.memory.granules.supports(granule),
      hashAlgorithm.supported(by: machine.memory),
      auxiliaryPlanes <= machine.planes.maximumAuxiliaryPlanes,
      breakpoints <= machine.translation.breakpoints,
      watchpoints <= machine.translation.watchpoints
    else { return false }
    if sve {
      guard machine.translation.sve, sveVectorLength <= machine.translation.sveVectorLength
      else { return false }
    } else if sveVectorLength != 0 { return false }
    if pmu {
      guard machine.translation.pmu, pmuCounters <= machine.translation.pmuCounters
      else { return false }
    } else if pmuCounters != 0 { return false }
    if indirectS2AP && !machine.planes.indirectS2AP { return false }
    if mecPolicy == .private && machine.mecCount == 0 { return false }
    if !machine.planes.deviceAssignment || !deviceAssignment {
      guard maximumVDEVs == 0 else { return false }
    } else if machine.planes.realmMaximumVDEVsOrder < 64 {
      let limit = UInt64(1) << machine.planes.realmMaximumVDEVsOrder
      guard maximumVDEVs <= limit else { return false }
    }
    if auxiliaryPlanes == 0 {
      return auxiliaryRTTBase0 == 0 && auxiliaryRTTBase1 == 0 && auxiliaryRTTBase2 == 0
        && !separateRTTPerPlane
    }
    let aligned0 = armRMIGranuleAligned(auxiliaryRTTBase0, granule: granule)
    let aligned1 = auxiliaryPlanes < 2 || armRMIGranuleAligned(auxiliaryRTTBase1, granule: granule)
    let aligned2 = auxiliaryPlanes < 3 || armRMIGranuleAligned(auxiliaryRTTBase2, granule: granule)
    return aligned0 && aligned1 && aligned2
  }

  /// Encode a complete zero-filled 4 KiB parameter granule. Reserved bytes
  /// remain zero because the object is written as a whole, never patched in
  /// place. False leaves the output untouched.
  // Invariant: `out.count == 4096` is checked before stores at architecturally
  // fixed offsets below that bound. The caller of this `@unsafe` function
  // owns the output exclusively; overlapping input cannot exist because the
  // value type carries scalar copies, not references.
  @_semantics("tarwin.context.any")
  @unsafe public func write(to out: UnsafeMutableRawBufferPointer) -> Bool {
    guard out.count == Self.byteCount, let base = out.baseAddress else { return false }
    let bytes = unsafe UnsafeMutableBufferPointer<UInt8>(
      start: base.assumingMemoryBound(to: UInt8.self), count: out.count)
    var clear = 0
    while clear < Self.byteCount {
      unsafe bytes[clear] = 0
      clear += 1
    }
    var flags0: UInt64 = 0
    if sve { flags0 |= 1 << 1 }
    if pmu { flags0 |= 1 << 2 }
    if deviceAssignment { flags0 |= 1 << 3 }
    flags0 |= UInt64(lfaPolicy.rawValue) << 5
    flags0 |= UInt64(mecPolicy.rawValue) << 7
    rmiStore64(bytes, 0x0, flags0)
    rmiStore64(bytes, 0x8, UInt64(ipaBits))
    rmiStore64(bytes, 0x10, UInt64(sveVectorLength))
    rmiStore64(bytes, 0x18, UInt64(breakpoints))
    rmiStore64(bytes, 0x20, UInt64(watchpoints))
    rmiStore64(bytes, 0x28, UInt64(pmuCounters))
    rmiStore64(bytes, 0x30, UInt64(hashAlgorithm.rawValue))
    rmiStore64(bytes, 0x38, UInt64(auxiliaryPlanes))
    rmiStore64(bytes, 0x400, rpv.0)
    rmiStore64(bytes, 0x408, rpv.1)
    rmiStore64(bytes, 0x410, rpv.2)
    rmiStore64(bytes, 0x418, rpv.3)
    rmiStore64(bytes, 0x420, rpv.4)
    rmiStore64(bytes, 0x428, rpv.5)
    rmiStore64(bytes, 0x430, rpv.6)
    rmiStore64(bytes, 0x438, rpv.7)
    rmiStore64(bytes, 0x440, 0)  // ATS plane selection is not yet an admitted Tarwin shape.
    rmiStore64(bytes, 0x808, rttBase)
    rmiStore64(bytes, 0x810, UInt64(bitPattern: rttLevelStart))
    rmiStore64(bytes, 0x818, UInt64(rttNumberStart))
    var flags1: UInt64 = 0
    if separateRTTPerPlane { flags1 |= 1 }
    if indirectS2AP { flags1 |= 2 }
    rmiStore64(bytes, 0x820, flags1)
    rmiStore64(bytes, 0x828, maximumVDEVs)
    rmiStore64(bytes, 0xf80, auxiliaryRTTBase0)
    rmiStore64(bytes, 0xf88, auxiliaryRTTBase1)
    rmiStore64(bytes, 0xf90, auxiliaryRTTBase2)
    return true
  }

  /// Decode and validate one complete parameter granule. Any nonzero byte in
  /// an architecturally reserved interval makes the object malformed rather
  /// than silently ignored evidence.
  // Invariant: `input.count == 4096` is checked before loads at fixed offsets
  // below that bound. Only reads occur.
  @_semantics("tarwin.context.any")
  @unsafe public init?(reading input: UnsafeRawBufferPointer) {
    guard input.count == Self.byteCount, let base = input.baseAddress else { return nil }
    let bytes = unsafe UnsafeBufferPointer<UInt8>(
      start: base.assumingMemoryBound(to: UInt8.self), count: input.count)
    let flags0 = rmiLoad64(bytes, 0)
    let flags1 = rmiLoad64(bytes, 0x820)
    guard flags0 & ~UInt64(0x1ee) == 0, flags1 & ~UInt64(3) == 0,
      rmiAllZero(bytes, 0x40..<0x400), rmiAllZero(bytes, 0x448..<0x808),
      rmiAllZero(bytes, 0x830..<0xf80), rmiAllZero(bytes, 0xf98..<0x1000),
      let algorithm = ArmRMIHashAlgorithm(rawValue: UInt8(truncatingIfNeeded: rmiLoad64(bytes, 0x30))),
      let mec = ArmRMIMECPolicy(rawValue: UInt8(truncatingIfNeeded: flags0 >> 7)),
      let lfa = ArmRMILFAPolicy(rawValue: UInt8(truncatingIfNeeded: flags0 >> 5))
    else { return nil }
    var rpvWords: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0, 0, 0)
    var loaded = InlineArray<8, UInt64>(repeating: 0)
    var index = 0
    while index < 8 {
      loaded[index] = rmiLoad64(bytes, 0x400 + index * 8)
      index += 1
    }
    rpvWords = (loaded[0], loaded[1], loaded[2], loaded[3], loaded[4], loaded[5], loaded[6], loaded[7])
    self.init(
      ipaBits: UInt8(truncatingIfNeeded: rmiLoad64(bytes, 0x8)),
      sve: flags0 & 2 != 0,
      sveVectorLength: UInt8(truncatingIfNeeded: rmiLoad64(bytes, 0x10)),
      breakpoints: UInt8(truncatingIfNeeded: rmiLoad64(bytes, 0x18)),
      watchpoints: UInt8(truncatingIfNeeded: rmiLoad64(bytes, 0x20)),
      pmu: flags0 & 4 != 0,
      pmuCounters: UInt8(truncatingIfNeeded: rmiLoad64(bytes, 0x28)),
      hashAlgorithm: algorithm,
      deviceAssignment: flags0 & 8 != 0,
      auxiliaryPlanes: UInt8(truncatingIfNeeded: rmiLoad64(bytes, 0x38)),
      mecPolicy: mec,
      lfaPolicy: lfa,
      rpv: rpvWords,
      rttBase: rmiLoad64(bytes, 0x808),
      rttLevelStart: Int64(bitPattern: rmiLoad64(bytes, 0x810)),
      rttNumberStart: UInt32(truncatingIfNeeded: rmiLoad64(bytes, 0x818)),
      separateRTTPerPlane: flags1 & 1 != 0,
      indirectS2AP: flags1 & 2 != 0,
      maximumVDEVs: rmiLoad64(bytes, 0x828),
      auxiliaryRTTBase0: rmiLoad64(bytes, 0xf80),
      auxiliaryRTTBase1: rmiLoad64(bytes, 0xf88),
      auxiliaryRTTBase2: rmiLoad64(bytes, 0xf90))
  }
}


extension ArmRealmParameters {
  @_semantics("tarwin.context.any")
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.ipaBits == rhs.ipaBits && lhs.sve == rhs.sve
      && lhs.sveVectorLength == rhs.sveVectorLength && lhs.breakpoints == rhs.breakpoints
      && lhs.watchpoints == rhs.watchpoints && lhs.pmu == rhs.pmu
      && lhs.pmuCounters == rhs.pmuCounters && lhs.hashAlgorithm == rhs.hashAlgorithm
      && lhs.deviceAssignment == rhs.deviceAssignment && lhs.auxiliaryPlanes == rhs.auxiliaryPlanes
      && lhs.mecPolicy == rhs.mecPolicy && lhs.lfaPolicy == rhs.lfaPolicy
      && lhs.rpv.0 == rhs.rpv.0 && lhs.rpv.1 == rhs.rpv.1 && lhs.rpv.2 == rhs.rpv.2
      && lhs.rpv.3 == rhs.rpv.3 && lhs.rpv.4 == rhs.rpv.4 && lhs.rpv.5 == rhs.rpv.5
      && lhs.rpv.6 == rhs.rpv.6 && lhs.rpv.7 == rhs.rpv.7
      && lhs.rttBase == rhs.rttBase && lhs.rttLevelStart == rhs.rttLevelStart
      && lhs.rttNumberStart == rhs.rttNumberStart && lhs.separateRTTPerPlane == rhs.separateRTTPerPlane
      && lhs.indirectS2AP == rhs.indirectS2AP && lhs.maximumVDEVs == rhs.maximumVDEVs
      && lhs.auxiliaryRTTBase0 == rhs.auxiliaryRTTBase0
      && lhs.auxiliaryRTTBase1 == rhs.auxiliaryRTTBase1
      && lhs.auxiliaryRTTBase2 == rhs.auxiliaryRTTBase2
  }
}

// MARK: - REC creation parameters

/// Validated content of `struct rmi_rec_params`, also one 4 KiB granule.
public struct ArmRECParameters: Equatable, Sendable {
  public static let byteCount = 4096
  public let runnable: Bool
  public let mpidr: UInt64
  public let pc: UInt64
  public let gprs: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)

  @_semantics("tarwin.context.any")
  public init(
    runnable: Bool, mpidr: UInt64, pc: UInt64,
    gprs: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)
  ) {
    self.runnable = runnable
    self.mpidr = mpidr
    self.pc = pc
    self.gprs = gprs
  }

  /// Architectural scalar admission. A Realm entry PC is instruction aligned
  /// and inside the admitted IPA width; MPIDR affinity bits are constrained
  /// to the architectural three-level 8-bit form with the MT bit representable.
  @_semantics("tarwin.context.any")
  public func admitted(ipaBits: UInt8) -> Bool {
    guard ipaBits >= 32 && ipaBits <= 52, pc & 3 == 0, pc < UInt64(1) << ipaBits,
      mpidr & ~UInt64(0x8000_0000_01ff_ffff) == 0
    else { return false }
    return true
  }

  // Invariant: `out.count == 4096` is checked before stores at fixed offsets
  // below that bound. The caller owns the output exclusively.
  @_semantics("tarwin.context.any")
  @unsafe public func write(to out: UnsafeMutableRawBufferPointer) -> Bool {
    guard out.count == Self.byteCount, let base = out.baseAddress else { return false }
    let bytes = unsafe UnsafeMutableBufferPointer<UInt8>(
      start: base.assumingMemoryBound(to: UInt8.self), count: out.count)
    var clear = 0
    while clear < Self.byteCount {
      unsafe bytes[clear] = 0
      clear += 1
    }
    rmiStore64(bytes, 0, runnable ? 1 : 0)
    rmiStore64(bytes, 0x100, mpidr)
    rmiStore64(bytes, 0x200, pc)
    rmiStore64(bytes, 0x300, gprs.0)
    rmiStore64(bytes, 0x308, gprs.1)
    rmiStore64(bytes, 0x310, gprs.2)
    rmiStore64(bytes, 0x318, gprs.3)
    rmiStore64(bytes, 0x320, gprs.4)
    rmiStore64(bytes, 0x328, gprs.5)
    rmiStore64(bytes, 0x330, gprs.6)
    rmiStore64(bytes, 0x338, gprs.7)
    return true
  }

  // Invariant: `input.count == 4096` is checked before loads at fixed offsets
  // below that bound. Only reads occur.
  @_semantics("tarwin.context.any")
  @unsafe public init?(reading input: UnsafeRawBufferPointer) {
    guard input.count == Self.byteCount, let base = input.baseAddress else { return nil }
    let bytes = unsafe UnsafeBufferPointer<UInt8>(
      start: base.assumingMemoryBound(to: UInt8.self), count: input.count)
    let flags = rmiLoad64(bytes, 0)
    guard flags & ~UInt64(1) == 0,
      rmiAllZero(bytes, 0x8..<0x100), rmiAllZero(bytes, 0x108..<0x200),
      rmiAllZero(bytes, 0x208..<0x300), rmiAllZero(bytes, 0x340..<0x1000)
    else { return nil }
    var words = InlineArray<8, UInt64>(repeating: 0)
    var index = 0
    while index < 8 {
      words[index] = rmiLoad64(bytes, 0x300 + index * 8)
      index += 1
    }
    self.init(
      runnable: flags & 1 != 0,
      mpidr: rmiLoad64(bytes, 0x100),
      pc: rmiLoad64(bytes, 0x200),
      gprs: (words[0], words[1], words[2], words[3], words[4], words[5], words[6], words[7]))
  }
}


extension ArmRECParameters {
  @_semantics("tarwin.context.any")
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.runnable == rhs.runnable && lhs.mpidr == rhs.mpidr && lhs.pc == rhs.pc
      && lhs.gprs.0 == rhs.gprs.0 && lhs.gprs.1 == rhs.gprs.1 && lhs.gprs.2 == rhs.gprs.2
      && lhs.gprs.3 == rhs.gprs.3 && lhs.gprs.4 == rhs.gprs.4 && lhs.gprs.5 == rhs.gprs.5
      && lhs.gprs.6 == rhs.gprs.6 && lhs.gprs.7 == rhs.gprs.7
  }
}

// MARK: - REC run/exit image

public enum ArmRMIRecExitReason: UInt8, Equatable, Sendable {
  case synchronous = 0
  case irq = 1
  case fiq = 2
  case psci = 3
  case ripasChange = 4
  case hostCall = 5
  case serror = 6
  case s2apChange = 7
  case vdevValidateMapping = 8
  case vsmmuCommand = 10
  case vdevP2PBinding = 11
}

/// Architectural offsets of the 4 KiB `struct rmi_rec_run` shared object.
public enum ArmRMIRecRunLayout {
  public static let byteCount = 4096
  public static let enterFlags = 0x000
  public static let enterGPRs = 0x200
  public static let exitReason = 0x800
  public static let exitESR = 0x900
  public static let exitFAR = 0x908
  public static let exitHPFAR = 0x910
  public static let exitRTTTree = 0x918
  public static let exitRTTLevel = 0x920
  public static let exitGPRs = 0xa00
  public static let exitCNTPCtl = 0xc00
  public static let exitCNTPCval = 0xc08
  public static let exitCNTVCtl = 0xc10
  public static let exitCNTVCval = 0xc18
  public static let exitRIPASBase = 0xd00
  public static let exitRIPASTop = 0xd08
  public static let exitRIPASValue = 0xd10
  public static let exitS2APBase = 0xd20
  public static let exitS2APTop = 0xd28
  public static let exitVDEVID1 = 0xd30
  public static let exitVDEVID2 = 0xd38
  public static let exitDevMemoryBase = 0xd40
  public static let exitDevMemoryTop = 0xd48
  public static let exitDevMemoryPA = 0xd50
  public static let exitHostCallImmediate = 0xe00
  public static let exitPlane = 0xe08
  public static let exitPMUOverflow = 0xf00
}

/// Entry flags the host may set before `REC_ENTER`: emulated MMIO complete,
/// injected synchronous external abort, WFI/WFE traps, RIPAS/S2AP/device
/// responses and forced return to plane zero. Every other bit is reserved.
public struct ArmRMIRecEntryFlags: OptionSet, Sendable {
  public let rawValue: UInt64
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt64) { self.rawValue = rawValue }
  @_semantics("tarwin.context.any")
  public init() { rawValue = 0 }
  public static let emulatedMMIO = Self(rawValue: 1 << 0)
  public static let injectSEA = Self(rawValue: 1 << 1)
  public static let trapWFI = Self(rawValue: 1 << 2)
  public static let trapWFE = Self(rawValue: 1 << 3)
  public static let acceptRIPAS = Self(rawValue: 1 << 4)
  public static let acceptS2AP = Self(rawValue: 1 << 5)
  public static let acceptDeviceMemory = Self(rawValue: 1 << 6)
  public static let forcePlaneZero = Self(rawValue: 1 << 7)
}

/// The architectural output facts of one REC exit. The raw memory remains
/// authoritative for uncommon vendor extensions; this value preserves every
/// standardized field needed by ordinary host completion.
public struct ArmRMIRecExit: Equatable, Sendable {
  public let reason: ArmRMIRecExitReason?
  public let esr: UInt64
  public let far: UInt64
  public let hpfar: UInt64
  public let rttTree: UInt64
  public let rttLevel: Int64
  public let hostCallImmediate: UInt32
  public let plane: UInt64
  public let pmuOverflowActive: Bool
}

// Invariant: `run.count == 4096`, the base is nonnil and every fixed offset
// used is below 4096. The caller of these `@unsafe` functions owns the object
// exclusively for writing or borrows it immutably for reading.
@_semantics("tarwin.context.any")
@unsafe public func armRMIWriteRecEntry(
  to run: UnsafeMutableRawBufferPointer, flags: ArmRMIRecEntryFlags,
  gprs: UnsafeBufferPointer<UInt64>
) -> Bool {
  guard run.count == ArmRMIRecRunLayout.byteCount, gprs.count == 31,
    flags.rawValue & ~UInt64(0xff) == 0, let base = run.baseAddress
  else { return false }
  let bytes = unsafe UnsafeMutableBufferPointer<UInt8>(
    start: base.assumingMemoryBound(to: UInt8.self), count: run.count)
  rmiStore64(bytes, ArmRMIRecRunLayout.enterFlags, flags.rawValue)
  var index = 0
  while index < 31 {
    rmiStore64(bytes, ArmRMIRecRunLayout.enterGPRs + index * 8, unsafe gprs[index])
    index += 1
  }
  return true
}

// Invariant: shape is proved before fixed-offset reads; no write occurs.
@_semantics("tarwin.context.any")
@unsafe public func armRMIReadRecExit(from run: UnsafeRawBufferPointer) -> ArmRMIRecExit? {
  guard run.count == ArmRMIRecRunLayout.byteCount, let base = run.baseAddress else { return nil }
  let bytes = unsafe UnsafeBufferPointer<UInt8>(
    start: base.assumingMemoryBound(to: UInt8.self), count: run.count)
  let reasonWord = rmiLoad64(bytes, ArmRMIRecRunLayout.exitReason)
  guard reasonWord <= 0xff else { return nil }
  return ArmRMIRecExit(
    reason: ArmRMIRecExitReason(rawValue: UInt8(truncatingIfNeeded: reasonWord)),
    esr: rmiLoad64(bytes, ArmRMIRecRunLayout.exitESR),
    far: rmiLoad64(bytes, ArmRMIRecRunLayout.exitFAR),
    hpfar: rmiLoad64(bytes, ArmRMIRecRunLayout.exitHPFAR),
    rttTree: rmiLoad64(bytes, ArmRMIRecRunLayout.exitRTTTree),
    rttLevel: Int64(bitPattern: rmiLoad64(bytes, ArmRMIRecRunLayout.exitRTTLevel)),
    hostCallImmediate: UInt32(truncatingIfNeeded: rmiLoad64(bytes, ArmRMIRecRunLayout.exitHostCallImmediate)),
    plane: rmiLoad64(bytes, ArmRMIRecRunLayout.exitPlane),
    pmuOverflowActive: rmiLoad64(bytes, ArmRMIRecRunLayout.exitPMUOverflow) == 1)
}
