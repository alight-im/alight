// rv64 processor-feature validation (Tarwin §5.1, decisions AR-010/AR-011).
//
// RISC-V has no architectural feature registers: the boot chain discovers
// ISA extensions through the device-tree `riscv,isa-extensions` list or the
// ACPI RHCT and the SBI spec version through `sbi_get_spec_version`. This
// port owns the exact snapshot encoding those discoveries feed, so every
// parser agrees on bit positions and validation is fail-closed in one place.
//
// Snapshot layout, eight bytes per word:
//   word 0: format version, must be exactly 1
//   word 1: extension presence bits 0...63
//   word 2: extension presence bits 64...127
//   word 3: extension presence bits 128...191
//   word 4: SBI specification version exactly as `sbi_get_spec_version`
//           returns it, zero-extended (major in bits 30...24)
//   word 5: mmu-type bitmask: bit 0 sv48 implemented, bit 1 sv57 implemented
//   word 6: architectural `vlenb` byte count read on this hart
//
// Presence bits are the fixed values of RvExtensionBit. They are a Tarwin
// discovery encoding, not a claim that RISC-V assigns extension numbers.
// IMSIC/APLIC topology is deliberately outside the snapshot: it is platform
// evidence carried by RvInterruptEvidence, never a hart ISA fact.
public enum RvExtensionBit {
  // Base and single-letter extensions.
  public static let i: UInt64 = 0
  public static let m: UInt64 = 1
  public static let a: UInt64 = 2
  public static let f: UInt64 = 3
  public static let d: UInt64 = 4
  public static let c: UInt64 = 5
  public static let h: UInt64 = 6
  public static let v: UInt64 = 7

  // Unprivileged multi-letter extensions. B is decomposed into zba/zbb/zbs
  // because those are the facts TVISA's rv64.base target names.
  public static let zawrs: UInt64 = 8
  public static let za64rs: UInt64 = 9
  public static let zba: UInt64 = 10
  public static let zbb: UInt64 = 11
  public static let zbc: UInt64 = 12
  public static let zbs: UInt64 = 13
  public static let zca: UInt64 = 14
  public static let zcb: UInt64 = 15
  public static let zcd: UInt64 = 16
  public static let zcmop: UInt64 = 17
  public static let zfa: UInt64 = 18
  public static let zfh: UInt64 = 19
  public static let zfhmin: UInt64 = 20
  public static let zic64b: UInt64 = 21
  public static let zicbom: UInt64 = 22
  public static let zicbop: UInt64 = 23
  public static let zicboz: UInt64 = 24
  public static let ziccamoa: UInt64 = 25
  public static let ziccif: UInt64 = 26
  public static let zicclsm: UInt64 = 27
  public static let ziccrse: UInt64 = 28
  public static let zicfiss: UInt64 = 29
  public static let zicfilp: UInt64 = 30
  public static let zicntr: UInt64 = 31
  public static let zicond: UInt64 = 32
  public static let zicsr: UInt64 = 33
  public static let zifencei: UInt64 = 34
  public static let zihintntl: UInt64 = 35
  public static let zihintpause: UInt64 = 36
  public static let zihpm: UInt64 = 37
  public static let zimop: UInt64 = 38
  public static let zkr: UInt64 = 39
  public static let zkt: UInt64 = 40
  public static let zvbb: UInt64 = 41
  public static let zvbc: UInt64 = 42
  public static let zvfh: UInt64 = 43
  public static let zvfhmin: UInt64 = 44
  public static let zvkg: UInt64 = 45
  public static let zvkned: UInt64 = 46
  public static let zvknhb: UInt64 = 47
  public static let zvkt: UInt64 = 48
  public static let zacas: UInt64 = 49
  public static let supm: UInt64 = 50

  // Privileged and profile-defined extensions. Sha is decomposed into H and
  // its exact augmented-hypervisor facts, just as the RVA23 profile defines it.
  public static let ss1p13: UInt64 = 51
  public static let ssaia: UInt64 = 52
  public static let ssccptr: UInt64 = 53
  public static let sscofpmf: UInt64 = 54
  public static let sscounterenw: UInt64 = 55
  public static let ssnpm: UInt64 = 56
  public static let ssstateen: UInt64 = 57
  public static let sstc: UInt64 = 58
  public static let sstvala: UInt64 = 59
  public static let sstvecd: UInt64 = 60
  public static let ssu64xl: UInt64 = 61
  public static let svbare: UInt64 = 62
  public static let sv39: UInt64 = 63
  public static let svade: UInt64 = 64
  public static let svnapot: UInt64 = 65
  public static let svpbmt: UInt64 = 66
  public static let svvptc: UInt64 = 67
  public static let smmtt: UInt64 = 68
  public static let shcounterenw: UInt64 = 69
  public static let shvstvala: UInt64 = 70
  public static let shtvala: UInt64 = 71
  public static let shvstvecd: UInt64 = 72
  public static let shvsatpa: UInt64 = 73
  public static let shgatpa: UInt64 = 74
  public static let svinval: UInt64 = 75
  public static let svadu: UInt64 = 76

  // Later profile extensions whose architectural state or PTE encoding the
  // package implements explicitly. They remain optional: discovery never
  // infers them from the RVA23 profile closure.
  public static let ssqosid: UInt64 = 77
  public static let svrsw60t59b: UInt64 = 78
}

/// Optional rv64 CPU features exactly as Tarwin uses them. The raw bits are a
/// Tarwin evidence set, not the discovery snapshot's extension numbering.
public struct RvOptionalProcessorFeatures: OptionSet, Sendable {
  public let rawValue: UInt8
  @_semantics("tarwin.context.any")
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let sv57 = Self(rawValue: 1 << 0)
  public static let smmtt = Self(rawValue: 1 << 1)
  public static let hardwareEntropy = Self(rawValue: 1 << 2)
  public static let vectorCrypto = Self(rawValue: 1 << 3)
  public static let svvptc = Self(rawValue: 1 << 4)
  /// Svadu hardware accessed/dirty PTE updates. Use still requires the
  /// firmware ADUE evidence decoded by `rvAccessDirtyUpdateMode`.
  public static let hardwareAccessDirtyUpdate = Self(rawValue: 1 << 5)
  /// Ssqosid resource-control and monitoring identifiers in `srmcfg`.
  /// Use additionally requires proof that firmware delegates supervisor
  /// access to the CSR; the feature bit alone is not that proof.
  public static let qualityOfServiceIdentifiers = Self(rawValue: 1 << 6)
  /// Svrsw60t59b PTE bits 60:59 reserved for supervisor software.
  public static let extendedSoftwarePageTableBits = Self(rawValue: 1 << 7)
}

/// What the platform description says about one hart's place in the
/// Advanced Interrupt Architecture, beside the hart's own Ssaia extension.
/// Section 5.1 admits the architecture only as the triple Ssaia + IMSIC +
/// APLIC: the supervisor interrupt file is the hart's MSI target and the
/// wired domain delivers the board's wired interrupts into it as messages.
/// The evidence is separate from the instruction snapshot because it is
/// platform topology, never a hart ISA bit.
public struct RvInterruptEvidence: Equatable, Sendable {
  /// The hart has a supervisor-level interrupt file in an IMSIC.
  public let interruptFile: Bool
  /// An APLIC domain delivers its wired interrupts as messages to that
  /// file. A wired domain cannot exist without its interrupt file.
  public let wiredDomain: Bool

  @_semantics("tarwin.context.any")
  public init(interruptFile: Bool, wiredDomain: Bool) {
    self.interruptFile = interruptFile
    self.wiredDomain = interruptFile && wiredDomain
  }

  /// Malformed, ambiguous or silent platform evidence admits nothing.
  @_semantics("tarwin.context.any")
  public static var none: RvInterruptEvidence {
    RvInterruptEvidence(interruptFile: false, wiredDomain: false)
  }

  /// Both topology halves of section 5.1's AIA requirement.
  @_semantics("tarwin.context.any")
  public var complete: Bool { interruptFile && wiredDomain }
}

public struct RvProcessorFeatures {
  /// Every mandatory extension of the RVA23U64 user-profile closure plus the
  /// Zicfiss/Zicfilp pair TVISA adds to rv64.base, validated as one exact set.
  public let profileBaseline: Bool

  /// Every mandatory unprivileged and privileged extension of RVA23S64,
  /// including the decomposed augmented hypervisor closure Sha.
  public let supervisorProfile: Bool

  // Tarwin §5.1 mandatory facts beyond the profile's own user closure.
  public let hypervisor: Bool
  public let sstc: Bool
  public let svpbmt: Bool
  public let svinval: Bool
  public let svnapot: Bool
  public let sv48: Bool
  public let shadowStack: Bool
  public let landingPad: Bool
  public let aia: Bool
  public let sbi2: Bool

  // Optional features are exact hart-local facts. Before use, the SMP
  // composition intersects this set across every online hart: Tarwin §5.1
  // counts a feature as present only when every hart has it.
  public let optionalFeatures: RvOptionalProcessorFeatures
  public let sv57: Bool
  public let smmtt: Bool
  public let hardwareEntropy: Bool
  /// Every feature TVISA's rv64.zvk target adds to rv64.base.
  public let vectorCrypto: Bool
  public let svvptc: Bool
  /// Svadu is implemented on this hart. The feature says the ADUE control
  /// is writable; it does not itself say firmware enabled hardware updates.
  public let svadu: Bool
  /// Ssqosid is implemented on this hart. The feature says the architectural
  /// `srmcfg` interface exists; it does not prove firmware permits S-mode to
  /// reach it through `mstateen0.SRMCFG`.
  public let qualityOfServiceIdentifiers: Bool
  /// PTE bits 60:59 are reserved for supervisor software rather than being
  /// nonzero-reserved encodings that must fault.
  public let extendedSoftwarePageTableBits: Bool

  /// Architectural bytes in one vector register on this hart. It is discovery
  /// evidence, not an optional feature width: rv64.base contains RVV, so the
  /// machine context cannot be built without one nonzero power-of-two value.
  public let vectorLengthBytes: UInt64
  @_semantics("tarwin.context.any")
  public var vectorLengthValid: Bool {
    vectorLengthBytes != 0 && vectorLengthBytes & (vectorLengthBytes - 1) == 0
  }

  /// Whether the hart's own discovery snapshot carries every mandatory
  /// instruction-set, translation, firmware and vector-length fact. This is
  /// not machine admission by itself: the AIA triple also needs platform
  /// topology evidence, which no snapshot word can represent.
  @_semantics("tarwin.context.any")
  public var instructionSetMandatoryComplete: Bool {
    profileBaseline && supervisorProfile && hypervisor && sstc && svpbmt && svinval
      && svnapot && sv48 && shadowStack && landingPad && aia && sbi2 && vectorLengthValid
  }

  /// Mandatory once both the hart snapshot and the platform's interrupt
  /// topology satisfy section 5.1. The evidence parameter is deliberately
  /// non-optional: a caller that has not resolved the hart's IMSIC file and
  /// wired APLIC domain cannot accidentally admit the machine from the ISA
  /// bit alone.
  @_semantics("tarwin.context.any")
  public func mandatoryComplete(interrupts: RvInterruptEvidence) -> Bool {
    instructionSetMandatoryComplete && interrupts.complete
  }

  // Invariant: `v.count >= 7` is checked before the first read. `has` reads
  // word `1 + bit / 64` only when it is below 4, and the direct reads are of
  // words 0, 4, 5 and 6.
  @_semantics("tarwin.context.any")
  public init?(_ v: UnsafeBufferPointer<UInt64>) {
    guard v.count >= 7, unsafe v[0] == 1 else { return nil }
    @_semantics("tarwin.context.any")
    func has(_ bit: UInt64) -> Bool {
      let word = 1 + bit / 64
      return unsafe word < 4 && v[Int(word)] & (UInt64(1) << (bit % 64)) != 0
    }

    // RVA23U64's mandatory closure in decomposed form, followed by TVISA's
    // rv64.base control-flow additions. This chain deliberately includes the
    // vector extension and the pointer-masking/reservation facts that a plain
    // "RVA23" label would otherwise make easy to drop. It is not a temporary
    // array: kernel feature validation runs in no-allocation Embedded Swift.
    profileBaseline = has(RvExtensionBit.i) && has(RvExtensionBit.m) && has(RvExtensionBit.a)
      && has(RvExtensionBit.f) && has(RvExtensionBit.d) && has(RvExtensionBit.c)
      && has(RvExtensionBit.zba) && has(RvExtensionBit.zbb) && has(RvExtensionBit.zbs)
      && has(RvExtensionBit.zicsr) && has(RvExtensionBit.zicntr) && has(RvExtensionBit.zihpm)
      && has(RvExtensionBit.ziccif) && has(RvExtensionBit.ziccrse)
      && has(RvExtensionBit.ziccamoa) && has(RvExtensionBit.zicclsm)
      && has(RvExtensionBit.za64rs) && has(RvExtensionBit.zihintpause)
      && has(RvExtensionBit.zic64b) && has(RvExtensionBit.zicbom)
      && has(RvExtensionBit.zicbop) && has(RvExtensionBit.zicboz)
      && has(RvExtensionBit.zfhmin) && has(RvExtensionBit.zkt) && has(RvExtensionBit.v)
      && has(RvExtensionBit.zvfhmin) && has(RvExtensionBit.zvbb) && has(RvExtensionBit.zvkt)
      && has(RvExtensionBit.zihintntl) && has(RvExtensionBit.zicond)
      && has(RvExtensionBit.zimop) && has(RvExtensionBit.zcmop) && has(RvExtensionBit.zcb)
      && has(RvExtensionBit.zfa) && has(RvExtensionBit.zawrs) && has(RvExtensionBit.supm)
      && has(RvExtensionBit.zicfiss) && has(RvExtensionBit.zicfilp)

    // RVA23S64 adds Zifencei, the supervisor-architecture version and page
    // table behavior, counter/timer/pointer-masking facts, and every fact in
    // the augmented hypervisor extension Sha. Ssaia is Tarwin-mandatory but
    // not part of the profile, so it is not in this closure. Like the user
    // closure, this is a straight boolean chain rather than implicit storage.
    let supervisorClosure = has(RvExtensionBit.zifencei) && has(RvExtensionBit.ss1p13)
      && has(RvExtensionBit.svbare) && has(RvExtensionBit.sv39) && has(RvExtensionBit.svade)
      && has(RvExtensionBit.ssccptr) && has(RvExtensionBit.sstvecd)
      && has(RvExtensionBit.sstvala) && has(RvExtensionBit.sscounterenw)
      && has(RvExtensionBit.svpbmt) && has(RvExtensionBit.svinval)
      && has(RvExtensionBit.svnapot) && has(RvExtensionBit.sstc)
      && has(RvExtensionBit.sscofpmf) && has(RvExtensionBit.ssnpm)
      && has(RvExtensionBit.ssu64xl) && has(RvExtensionBit.h) && has(RvExtensionBit.ssstateen)
      && has(RvExtensionBit.shcounterenw) && has(RvExtensionBit.shvstvala)
      && has(RvExtensionBit.shtvala) && has(RvExtensionBit.shvstvecd)
      && has(RvExtensionBit.shvsatpa) && has(RvExtensionBit.shgatpa)
    supervisorProfile = profileBaseline && supervisorClosure

    hypervisor = has(RvExtensionBit.h)
    sstc = has(RvExtensionBit.sstc)
    svpbmt = has(RvExtensionBit.svpbmt)
    svinval = has(RvExtensionBit.svinval)
    svnapot = has(RvExtensionBit.svnapot)
    shadowStack = has(RvExtensionBit.zicfiss)
    landingPad = has(RvExtensionBit.zicfilp)
    // AIA is the pair: the supervisor-architecture extension fact and the
    // interrupt-file hardware the platform description names. The bit here
    // is Ssaia alone; IMSIC/APLIC topology is platform evidence the device
    // composition binds, never a CPU bit.
    aia = has(RvExtensionBit.ssaia)
    sv57 = unsafe v[5] & 2 != 0
    sv48 = unsafe v[5] & 1 != 0
    smmtt = has(RvExtensionBit.smmtt)
    hardwareEntropy = has(RvExtensionBit.zkr)
    vectorCrypto = has(RvExtensionBit.zbc) && has(RvExtensionBit.zvbc)
      && has(RvExtensionBit.zvkg) && has(RvExtensionBit.zvkned)
      && has(RvExtensionBit.zvknhb) && has(RvExtensionBit.zacas)
      && has(RvExtensionBit.zfh) && has(RvExtensionBit.zvfh)
    svvptc = has(RvExtensionBit.svvptc)
    svadu = has(RvExtensionBit.svadu)
    qualityOfServiceIdentifiers = has(RvExtensionBit.ssqosid)
    extendedSoftwarePageTableBits = has(RvExtensionBit.svrsw60t59b)
    var optional = RvOptionalProcessorFeatures()
    if sv57 { optional.insert(.sv57) }
    if smmtt { optional.insert(.smmtt) }
    if hardwareEntropy { optional.insert(.hardwareEntropy) }
    if vectorCrypto { optional.insert(.vectorCrypto) }
    if svvptc { optional.insert(.svvptc) }
    if svadu { optional.insert(.hardwareAccessDirtyUpdate) }
    if qualityOfServiceIdentifiers { optional.insert(.qualityOfServiceIdentifiers) }
    if extendedSoftwarePageTableBits { optional.insert(.extendedSoftwarePageTableBits) }
    optionalFeatures = optional
    vectorLengthBytes = unsafe v[6]

    // SBI 2.0: the spec-version return carries minor in bits 23...0 and
    // major in bits 30...24. Bit 31 and every bit above it are reserved zero;
    // a nonzero reserved bit is malformed firmware evidence, not a large major
    // version or a value admission may ignore.
    let sbiVersion = unsafe v[4]
    let sbiMajor = (sbiVersion >> 24) & 0x7f
    sbi2 = sbiVersion <= 0x7fff_ffff && sbiMajor >= 2
  }
}

/// Cross-hart admission evidence for one rv64 SMP machine. Tarwin §5.1 makes
/// a machine unsupported when any hart misses the mandatory closure, and an
/// optional feature usable only when every online hart has it. RVV adds one
/// stronger architectural constraint: the machine context is sized by the
/// implementation's `vlenb`, so migration requires one nonzero power-of-two
/// length on every hart (decision AR-022).
///
/// The accumulator is fixed storage and performs no allocation. The hart
/// enumerator folds each online hart's validated snapshot into it before
/// optional hardware behavior is published.
public struct RvProcessorSetFeatures: Sendable {
  public private(set) var hartCount: UInt32 = 0
  public private(set) var mandatoryOnEveryHart = true
  public private(set) var commonOptionalFeatures = RvOptionalProcessorFeatures()
  public private(set) var uniformVectorLengthBytes: UInt64? = nil

  @_semantics("tarwin.context.any")
  public init() {}

  /// Fold one online hart into the machine-wide evidence. Membership in the
  /// online-hart set is enumerator composition state; this value treats every
  /// insertion as one distinct hart and fails closed on count overflow. The
  /// interrupt evidence belongs to the same hart and is mandatory because
  /// section 5.1's AIA row is Ssaia, IMSIC and APLIC together.
  @_semantics("tarwin.context.any")
  public mutating func insert(_ hart: RvProcessorFeatures, interrupts: RvInterruptEvidence) {
    if hartCount == UInt32.max {
      mandatoryOnEveryHart = false
      return
    }
    let first = hartCount == 0
    hartCount += 1
    mandatoryOnEveryHart = mandatoryOnEveryHart && hart.mandatoryComplete(interrupts: interrupts)

    if first {
      commonOptionalFeatures = hart.optionalFeatures
      uniformVectorLengthBytes = hart.vectorLengthValid ? hart.vectorLengthBytes : nil
    } else {
      commonOptionalFeatures.formIntersection(hart.optionalFeatures)
      if uniformVectorLengthBytes != hart.vectorLengthBytes || !hart.vectorLengthValid {
        uniformVectorLengthBytes = nil
      }
    }
  }

  /// No empty or heterogeneous-VLEN set is a supported Tarwin machine. A
  /// nonnil uniform length is already valid: invalid per-hart evidence and
  /// heterogeneous evidence both clear the optional during insertion.
  @_semantics("tarwin.context.any")
  public var supportsTarwin: Bool {
    hartCount != 0 && mandatoryOnEveryHart && uniformVectorLengthBytes != nil
  }

  /// Machine-wide optional-feature evidence. Feature use additionally needs
  /// the controlling composition to enable and validate that feature.
  @_semantics("tarwin.context.any")
  public func featureIsMachineWide(_ feature: RvOptionalProcessorFeatures) -> Bool {
    supportsTarwin && !feature.isEmpty && commonOptionalFeatures.isSuperset(of: feature)
  }
}


#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_sbi_spec_version")
  @_semantics("tarwin.context.any")
  private func sbiSpecVersion() -> UInt64

  /// The executing firmware's exact `sbi_get_spec_version` value, or nil
  /// when the BASE call fails. Discovery never guesses a version: SBI 2.0
  /// is part of Tarwin's mandatory rv64 platform closure (§5.1).
  @_semantics("tarwin.context.any")
  public func rvReadSBISpecVersion() -> UInt64? {
    let version = sbiSpecVersion()
    return version == 0 ? nil : version
  }
#endif
