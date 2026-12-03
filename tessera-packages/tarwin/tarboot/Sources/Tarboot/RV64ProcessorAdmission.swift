import TarwinBoot

/// Boot-time decoding of the rv64 extension-discovery evidence required by
/// section 5.1. The kernel's rv64 architecture package owns runtime use of
/// the same discovery contract; tarboot carries this no-allocation admission
/// decoder so its boot-half boundary does not depend on runtime kernel code.
///
/// RISC-V has no architectural feature registers. The caller must already
/// have reduced the device-tree `riscv,isa-extensions` list or ACPI RHCT,
/// `sbi_get_spec_version`, the mmu-type property and the hart's architectural
/// `vlenb` into this exact snapshot, on the hart being admitted:
///
/// - word 0: format version, exactly 1
/// - words 1...3: extension presence bits 0...191, using AR-011's numbering
/// - word 4: exact `sbi_get_spec_version` return, zero-extended
/// - word 5: mmu-type bitmask, bit 0 Sv48 and bit 1 Sv57
/// - word 6: architectural `vlenb` byte count
///
/// The snapshot says what the hart implements. Whether the platform gives
/// the hart an IMSIC interrupt file and an APLIC that delivers to it is not
/// a property of the hart's instruction set and has no word in the snapshot:
/// it is `RV64InterruptEvidence`, read from the same platform description
/// (decision BO-072).
///
/// This function establishes no SMP-wide uniformity by itself.
public struct RV64ProcessorAdmission: Equatable, Sendable {
  /// Whether this one hart satisfies every mandatory section 5.1 requirement
  /// for the rv64 target.
  public let mandatory: Bool
  /// Optional feature bits: Sv57, Smmtt, Zkr hardware entropy, the complete
  /// rv64.zvk vector-crypto closure, and Svvptc, in bits 0...4.
  public let optionalFeatures: UInt64
  /// Architectural bytes in one vector register on this hart. rv64.base
  /// includes the vector extension, so zero or a non-power-of-two value fails
  /// mandatory admission rather than being repaired later.
  public let vectorLengthBytes: UInt64

  // Individual mandatory evidence, retained for diagnostics and inventory.
  public let profileBaseline: Bool
  public let supervisorProfile: Bool
  public let hypervisor: Bool
  public let sstc: Bool
  public let svpbmt: Bool
  public let svinval: Bool
  public let svnapot: Bool
  public let sv48: Bool
  public let shadowStack: Bool
  public let landingPad: Bool
  /// All of section 5.1's "AIA (Ssaia, IMSIC, APLIC)": the three below.
  public let aia: Bool
  public let supervisorAIA: Bool
  public let interruptFile: Bool
  public let wiredDomain: Bool
  public let sbi2: Bool

  public init(
    mandatory: Bool, optionalFeatures: UInt64, vectorLengthBytes: UInt64,
    profileBaseline: Bool, supervisorProfile: Bool, hypervisor: Bool,
    sstc: Bool, svpbmt: Bool, svinval: Bool, svnapot: Bool, sv48: Bool,
    shadowStack: Bool, landingPad: Bool, supervisorAIA: Bool, interruptFile: Bool,
    wiredDomain: Bool, sbi2: Bool
  ) {
    self.mandatory = mandatory
    self.optionalFeatures = optionalFeatures
    self.vectorLengthBytes = vectorLengthBytes
    self.profileBaseline = profileBaseline
    self.supervisorProfile = supervisorProfile
    self.hypervisor = hypervisor
    self.sstc = sstc
    self.svpbmt = svpbmt
    self.svinval = svinval
    self.svnapot = svnapot
    self.sv48 = sv48
    self.shadowStack = shadowStack
    self.landingPad = landingPad
    self.supervisorAIA = supervisorAIA
    self.interruptFile = interruptFile
    self.wiredDomain = wiredDomain
    self.aia = supervisorAIA && interruptFile && wiredDomain
    self.sbi2 = sbi2
  }
}

// AR-011 extension positions used by the admission decoder. They are a
// Tarwin discovery encoding; RISC-V assigns no architectural extension numbers.
private enum RvBootExtensionBit {
  static let i: UInt64 = 0
  static let m: UInt64 = 1
  static let a: UInt64 = 2
  static let f: UInt64 = 3
  static let d: UInt64 = 4
  static let c: UInt64 = 5
  static let h: UInt64 = 6
  static let v: UInt64 = 7
  static let zawrs: UInt64 = 8
  static let za64rs: UInt64 = 9
  static let zba: UInt64 = 10
  static let zbb: UInt64 = 11
  static let zbc: UInt64 = 12
  static let zbs: UInt64 = 13
  static let zcb: UInt64 = 15
  static let zcmop: UInt64 = 17
  static let zfa: UInt64 = 18
  static let zfh: UInt64 = 19
  static let zfhmin: UInt64 = 20
  static let zic64b: UInt64 = 21
  static let zicbom: UInt64 = 22
  static let zicbop: UInt64 = 23
  static let zicboz: UInt64 = 24
  static let ziccamoa: UInt64 = 25
  static let ziccif: UInt64 = 26
  static let zicclsm: UInt64 = 27
  static let ziccrse: UInt64 = 28
  static let zicfiss: UInt64 = 29
  static let zicfilp: UInt64 = 30
  static let zicntr: UInt64 = 31
  static let zicond: UInt64 = 32
  static let zicsr: UInt64 = 33
  static let zifencei: UInt64 = 34
  static let zihintntl: UInt64 = 35
  static let zihintpause: UInt64 = 36
  static let zihpm: UInt64 = 37
  static let zimop: UInt64 = 38
  static let zkr: UInt64 = 39
  static let zkt: UInt64 = 40
  static let zvbb: UInt64 = 41
  static let zvbc: UInt64 = 42
  static let zvfh: UInt64 = 43
  static let zvfhmin: UInt64 = 44
  static let zvkg: UInt64 = 45
  static let zvkned: UInt64 = 46
  static let zvknhb: UInt64 = 47
  static let zvkt: UInt64 = 48
  static let zacas: UInt64 = 49
  static let supm: UInt64 = 50
  static let ss1p13: UInt64 = 51
  static let ssaia: UInt64 = 52
  static let ssccptr: UInt64 = 53
  static let sscofpmf: UInt64 = 54
  static let sscounterenw: UInt64 = 55
  static let ssnpm: UInt64 = 56
  static let ssstateen: UInt64 = 57
  static let sstc: UInt64 = 58
  static let sstvala: UInt64 = 59
  static let sstvecd: UInt64 = 60
  static let ssu64xl: UInt64 = 61
  static let svbare: UInt64 = 62
  static let sv39: UInt64 = 63
  static let svade: UInt64 = 64
  static let svnapot: UInt64 = 65
  static let svpbmt: UInt64 = 66
  static let svvptc: UInt64 = 67
  static let smmtt: UInt64 = 68
  static let shcounterenw: UInt64 = 69
  static let shvstvala: UInt64 = 70
  static let shtvala: UInt64 = 71
  static let shvstvecd: UInt64 = 72
  static let shvsatpa: UInt64 = 73
  static let shgatpa: UInt64 = 74
  static let svinval: UInt64 = 75
}

/// Admit one hart's fixed rv64 discovery snapshot together with the
/// platform's interrupt evidence for that hart. Presence bits outside the
/// three-word discovery extent cannot satisfy any mandatory or optional fact.
public func admitRV64ProcessorEvidence(
  _ raw: UnsafeBufferPointer<UInt64>, interrupts: RV64InterruptEvidence
) -> RV64ProcessorAdmission? {
  guard raw.count >= 7, raw[0] == 1 else { return nil }
  func has(_ bit: UInt64) -> Bool {
    let word = 1 + bit / 64
    return word < 4 && raw[Int(word)] & (UInt64(1) << (bit % 64)) != 0
  }

  typealias Bit = RvBootExtensionBit
  let profileBaseline = has(Bit.i) && has(Bit.m) && has(Bit.a)
    && has(Bit.f) && has(Bit.d) && has(Bit.c)
    && has(Bit.zba) && has(Bit.zbb) && has(Bit.zbs)
    && has(Bit.zicsr) && has(Bit.zicntr) && has(Bit.zihpm)
    && has(Bit.ziccif) && has(Bit.ziccrse)
    && has(Bit.ziccamoa) && has(Bit.zicclsm)
    && has(Bit.za64rs) && has(Bit.zihintpause)
    && has(Bit.zic64b) && has(Bit.zicbom)
    && has(Bit.zicbop) && has(Bit.zicboz)
    && has(Bit.zfhmin) && has(Bit.zkt) && has(Bit.v)
    && has(Bit.zvfhmin) && has(Bit.zvbb) && has(Bit.zvkt)
    && has(Bit.zihintntl) && has(Bit.zicond)
    && has(Bit.zimop) && has(Bit.zcmop) && has(Bit.zcb)
    && has(Bit.zfa) && has(Bit.zawrs) && has(Bit.supm)
    && has(Bit.zicfiss) && has(Bit.zicfilp)

  let supervisorClosure = has(Bit.zifencei) && has(Bit.ss1p13)
    && has(Bit.svbare) && has(Bit.sv39) && has(Bit.svade)
    && has(Bit.ssccptr) && has(Bit.sstvecd)
    && has(Bit.sstvala) && has(Bit.sscounterenw)
    && has(Bit.svpbmt) && has(Bit.svinval)
    && has(Bit.svnapot) && has(Bit.sstc)
    && has(Bit.sscofpmf) && has(Bit.ssnpm)
    && has(Bit.ssu64xl) && has(Bit.h) && has(Bit.ssstateen)
    && has(Bit.shcounterenw) && has(Bit.shvstvala)
    && has(Bit.shtvala) && has(Bit.shvstvecd)
    && has(Bit.shvsatpa) && has(Bit.shgatpa)
  let supervisorProfile = profileBaseline && supervisorClosure

  let hypervisor = has(Bit.h)
  let sstc = has(Bit.sstc)
  let svpbmt = has(Bit.svpbmt)
  let svinval = has(Bit.svinval)
  let svnapot = has(Bit.svnapot)
  let sv48 = raw[5] & 1 != 0
  let shadowStack = has(Bit.zicfiss)
  let landingPad = has(Bit.zicfilp)
  let aia = has(Bit.ssaia) && interrupts.interruptFile && interrupts.wiredDomain
  let sbiMajor = (raw[4] >> 24) & 0x7f
  let sbi2 = sbiMajor >= 2
  let vectorLength = raw[6]
  let vectorLengthValid = vectorLength != 0 && vectorLength & (vectorLength - 1) == 0

  var optional: UInt64 = 0
  if raw[5] & 2 != 0 { optional |= 1 << 0 }
  if has(Bit.smmtt) { optional |= 1 << 1 }
  if has(Bit.zkr) { optional |= 1 << 2 }
  let vectorCrypto = has(Bit.zbc) && has(Bit.zvbc) && has(Bit.zvkg)
    && has(Bit.zvkned) && has(Bit.zvknhb) && has(Bit.zacas)
    && has(Bit.zfh) && has(Bit.zvfh)
  if vectorCrypto { optional |= 1 << 3 }
  if has(Bit.svvptc) { optional |= 1 << 4 }

  let mandatory = profileBaseline && supervisorProfile && hypervisor && sstc
    && svpbmt && svinval && svnapot && sv48 && shadowStack && landingPad
    && aia && sbi2 && vectorLengthValid
  return RV64ProcessorAdmission(
    mandatory: mandatory, optionalFeatures: optional,
    vectorLengthBytes: vectorLength,
    profileBaseline: profileBaseline, supervisorProfile: supervisorProfile,
    hypervisor: hypervisor, sstc: sstc, svpbmt: svpbmt, svinval: svinval,
    svnapot: svnapot, sv48: sv48, shadowStack: shadowStack,
    landingPad: landingPad, supervisorAIA: has(Bit.ssaia),
    interruptFile: interrupts.interruptFile, wiredDomain: interrupts.wiredDomain, sbi2: sbi2)
}
