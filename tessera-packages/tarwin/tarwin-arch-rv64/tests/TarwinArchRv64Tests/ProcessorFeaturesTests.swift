import Testing
import TarwinArchRv64

private let rva23UserBits: [UInt64] = [
  RvExtensionBit.i, RvExtensionBit.m, RvExtensionBit.a, RvExtensionBit.f,
  RvExtensionBit.d, RvExtensionBit.c, RvExtensionBit.zba, RvExtensionBit.zbb,
  RvExtensionBit.zbs, RvExtensionBit.zicsr, RvExtensionBit.zicntr,
  RvExtensionBit.zihpm, RvExtensionBit.ziccif, RvExtensionBit.ziccrse,
  RvExtensionBit.ziccamoa, RvExtensionBit.zicclsm, RvExtensionBit.za64rs,
  RvExtensionBit.zihintpause, RvExtensionBit.zic64b, RvExtensionBit.zicbom,
  RvExtensionBit.zicbop, RvExtensionBit.zicboz, RvExtensionBit.zfhmin,
  RvExtensionBit.zkt, RvExtensionBit.v, RvExtensionBit.zvfhmin,
  RvExtensionBit.zvbb, RvExtensionBit.zvkt, RvExtensionBit.zihintntl,
  RvExtensionBit.zicond, RvExtensionBit.zimop, RvExtensionBit.zcmop,
  RvExtensionBit.zcb, RvExtensionBit.zfa, RvExtensionBit.zawrs,
  RvExtensionBit.supm, RvExtensionBit.zicfiss, RvExtensionBit.zicfilp,
]

private let rva23SupervisorBits: [UInt64] = [
  RvExtensionBit.zifencei, RvExtensionBit.ss1p13, RvExtensionBit.svbare,
  RvExtensionBit.sv39, RvExtensionBit.svade, RvExtensionBit.ssccptr,
  RvExtensionBit.sstvecd, RvExtensionBit.sstvala, RvExtensionBit.sscounterenw,
  RvExtensionBit.svpbmt, RvExtensionBit.svinval, RvExtensionBit.svnapot,
  RvExtensionBit.sstc, RvExtensionBit.sscofpmf, RvExtensionBit.ssnpm,
  RvExtensionBit.ssu64xl, RvExtensionBit.h, RvExtensionBit.ssstateen,
  RvExtensionBit.shcounterenw, RvExtensionBit.shvstvala, RvExtensionBit.shtvala,
  RvExtensionBit.shvstvecd, RvExtensionBit.shvsatpa, RvExtensionBit.shgatpa,
]

private let zvkTargetBits: [UInt64] = [
  RvExtensionBit.zbc, RvExtensionBit.zvbc, RvExtensionBit.zvkg,
  RvExtensionBit.zvkned, RvExtensionBit.zvknhb, RvExtensionBit.zacas,
  RvExtensionBit.zfh, RvExtensionBit.zvfh,
]

private func rvFeatureSnapshot() -> [UInt64] {
  var snapshot = [UInt64](repeating: 0, count: 7)
  snapshot[0] = 1
  for bit in rva23UserBits + rva23SupervisorBits + [RvExtensionBit.ssaia] {
    snapshot[1 + Int(bit / 64)] |= UInt64(1) << (bit % 64)
  }
  snapshot[4] = 2 << 24  // SBI 2.0
  snapshot[5] = 1  // sv48
  snapshot[6] = 16  // VLEN=128, one architectural vector-register byte count
  return snapshot
}

private func read(_ words: [UInt64]) -> RvProcessorFeatures? {
  words.withUnsafeBufferPointer { RvProcessorFeatures($0) }
}

private let completeInterrupts = RvInterruptEvidence(interruptFile: true, wiredDomain: true)

@Test func discoveryBitNumbersAreFixed() {
  // These positions are the port's snapshot contract. They are deliberately
  // literal here so a careless edit of the public constants fails loudly.
  #expect(RvExtensionBit.i == 0 && RvExtensionBit.h == 6 && RvExtensionBit.v == 7)
  #expect(RvExtensionBit.za64rs == 9)
  #expect(RvExtensionBit.zicfiss == 29 && RvExtensionBit.zicfilp == 30)
  #expect(RvExtensionBit.zifencei == 34)
  #expect(RvExtensionBit.zvbb == 41 && RvExtensionBit.zvkt == 48)
  #expect(RvExtensionBit.supm == 50)
  #expect(RvExtensionBit.ssaia == 52 && RvExtensionBit.svinval == 75)
  #expect(RvExtensionBit.shgatpa == 74)
  #expect(RvExtensionBit.ssqosid == 77 && RvExtensionBit.svrsw60t59b == 78)
}

@Test func mandatoryCompleteRequiresEveryFact() {
  let snapshot = rvFeatureSnapshot()
  #expect(read(snapshot)?.mandatoryComplete(interrupts: completeInterrupts) == true)
  #expect(read(snapshot)?.profileBaseline == true)
  #expect(read(snapshot)?.supervisorProfile == true)
  #expect(read(snapshot)?.sv57 == false)

  // Dropping any single RVA23 or Tarwin-mandatory extension bit fails completion.
  for bit in rva23UserBits + rva23SupervisorBits + [RvExtensionBit.ssaia] {
    var lacking = snapshot
    lacking[1 + Int(bit / 64)] ^= UInt64(1) << (bit % 64)
    #expect(read(lacking)?.mandatoryComplete(interrupts: completeInterrupts) == false)
  }

  // In particular, the vector and pointer-masking parts of RVA23 cannot be
  // relabeled optional by the boot-chain parser.
  for bit in [RvExtensionBit.v, RvExtensionBit.zvfhmin, RvExtensionBit.zvbb,
    RvExtensionBit.zvkt, RvExtensionBit.supm, RvExtensionBit.za64rs]
  {
    var lacking = snapshot
    lacking[1 + Int(bit / 64)] ^= UInt64(1) << (bit % 64)
    #expect(read(lacking)?.profileBaseline == false)
  }

  // sv48 missing from the mmu-type mask fails completion.
  var noSv48 = snapshot
  noSv48[5] = 0
  #expect(read(noSv48)?.mandatoryComplete(interrupts: completeInterrupts) == false)

  // Zero or non-power-of-two vector lengths cannot size a machine context.
  var noVectorLength = snapshot
  noVectorLength[6] = 0
  #expect(read(noVectorLength)?.mandatoryComplete(interrupts: completeInterrupts) == false)
  var badVectorLength = snapshot
  badVectorLength[6] = 24
  #expect(read(badVectorLength)?.mandatoryComplete(interrupts: completeInterrupts) == false)
  #expect(read(snapshot)?.vectorLengthBytes == 16)

  // SBI 1.x or a missing version fails completion.
  var sbi1 = snapshot
  sbi1[4] = 1 << 24
  #expect(read(sbi1)?.mandatoryComplete(interrupts: completeInterrupts) == false)
  var sbi0 = snapshot
  sbi0[4] = 0
  #expect(read(sbi0)?.mandatoryComplete(interrupts: completeInterrupts) == false)

  // Reserved bits of the SBI version word are malformed evidence even when
  // the major field itself reads as 2. Bit 31 and the zero-extension bits
  // above the 32-bit return are both architectural reserved zero space.
  for reservedBit in [31, 32, 63] {
    var malformed = snapshot
    malformed[4] |= UInt64(1) << reservedBit
    #expect(read(malformed)?.mandatoryComplete(interrupts: completeInterrupts) == false)
  }

  // A future minor version inside the architected low 24 bits remains valid
  // version evidence; admission is keyed on the major number alone.
  var laterMinor = snapshot
  laterMinor[4] |= 0x00ff_ffff
  #expect(read(laterMinor)?.mandatoryComplete(interrupts: completeInterrupts) == true)
}

@Test func snapshotFormatIsExact() {
  let snapshot = rvFeatureSnapshot()
  #expect(read(Array(snapshot.dropLast())) == nil)
  var badFormat = snapshot
  badFormat[0] = 2
  #expect(read(badFormat) == nil)
  badFormat[0] = 0
  #expect(read(badFormat) == nil)
}

@Test func optionalFeaturesAreExactHartFacts() {
  var snapshot = rvFeatureSnapshot()
  snapshot[1 + Int(RvExtensionBit.zkr / 64)] |= UInt64(1) << (RvExtensionBit.zkr % 64)
  for bit in zvkTargetBits {
    snapshot[1 + Int(bit / 64)] |= UInt64(1) << (bit % 64)
  }
  snapshot[1 + Int(RvExtensionBit.svvptc / 64)] |= UInt64(1) << (RvExtensionBit.svvptc % 64)
  snapshot[1 + Int(RvExtensionBit.svadu / 64)] |= UInt64(1) << (RvExtensionBit.svadu % 64)
  snapshot[1 + Int(RvExtensionBit.smmtt / 64)] |= UInt64(1) << (RvExtensionBit.smmtt % 64)
  snapshot[1 + Int(RvExtensionBit.ssqosid / 64)] |= UInt64(1) << (RvExtensionBit.ssqosid % 64)
  snapshot[1 + Int(RvExtensionBit.svrsw60t59b / 64)] |= UInt64(1) << (RvExtensionBit.svrsw60t59b % 64)
  snapshot[5] |= 2  // sv57
  let features = read(snapshot)
  #expect(features?.hardwareEntropy == true)
  #expect(features?.vectorCrypto == true)
  #expect(features?.svvptc == true)
  #expect(features?.svadu == true)
  #expect(features?.smmtt == true)
  #expect(features?.qualityOfServiceIdentifiers == true)
  #expect(features?.extendedSoftwarePageTableBits == true)
  #expect(features?.optionalFeatures.contains(.qualityOfServiceIdentifiers) == true)
  #expect(features?.optionalFeatures.contains(.extendedSoftwarePageTableBits) == true)
  #expect(features?.sv57 == true)
  #expect(features?.mandatoryComplete(interrupts: completeInterrupts) == true)

  // Every rv64.zvk delta is required before the target fact is true.
  for bit in zvkTargetBits {
    var lackingOne = snapshot
    lackingOne[1 + Int(bit / 64)] ^= UInt64(1) << (bit % 64)
    #expect(read(lackingOne)?.vectorCrypto == false)
  }

  // Optional bits never substitute for mandatory ones.
  var lacking = snapshot
  lacking[1] &= ~(UInt64(1) << RvExtensionBit.h)
  #expect(read(lacking)?.mandatoryComplete(interrupts: completeInterrupts) == false)
  #expect(read(lacking)?.sv57 == true)
}

@Test func interruptEvidenceCannotHaveAWiredDomainWithoutAnInterruptFile() {
  #expect(!RvInterruptEvidence(interruptFile: false, wiredDomain: true).wiredDomain)
}

@Test func aiaIsaEvidenceAloneDoesNotCompleteAdmission() {
  #expect(read(rvFeatureSnapshot())?.mandatoryComplete(interrupts: .none) == false)
}

@Test func aiaAdmissionNeedsAWiredDomainBesideTheInterruptFile() {
  let fileOnly = RvInterruptEvidence(interruptFile: true, wiredDomain: false)
  #expect(read(rvFeatureSnapshot())?.mandatoryComplete(interrupts: fileOnly) == false)
}

@Test func machineAdmissionRefusesOneHartWithIncompleteInterruptEvidence() {
  guard let admitted = read(rvFeatureSnapshot()) else {
    Issue.record("missing feature snapshot")
    return
  }
  var machine = RvProcessorSetFeatures()
  machine.insert(admitted, interrupts: completeInterrupts)
  machine.insert(
    admitted,
    interrupts: RvInterruptEvidence(interruptFile: true, wiredDomain: false))
  #expect(!machine.supportsTarwin)
}

@Test func machineWideAdmissionIntersectsOptionalFactsAndRequiresOneVectorLength() {
  func features(optionalBits: [UInt64], vectorLength: UInt64, dropMandatory: UInt64? = nil) -> RvProcessorFeatures {
    var snapshot = rvFeatureSnapshot()
    for bit in optionalBits {
      snapshot[1 + Int(bit / 64)] |= UInt64(1) << (bit % 64)
    }
    if let dropMandatory {
      snapshot[1 + Int(dropMandatory / 64)] ^= UInt64(1) << (dropMandatory % 64)
    }
    snapshot[6] = vectorLength
    return read(snapshot)!
  }

  let zkr = RvExtensionBit.zkr
  let svadu = RvExtensionBit.svadu
  let qos = RvExtensionBit.ssqosid
  let first = features(optionalBits: [zkr, svadu, qos], vectorLength: 16)
  let second = features(optionalBits: [svadu, qos], vectorLength: 16)
  var machine = RvProcessorSetFeatures()
  machine.insert(first, interrupts: completeInterrupts)
  #expect(machine.featureIsMachineWide(.hardwareEntropy))
  machine.insert(second, interrupts: completeInterrupts)

  #expect(machine.hartCount == 2)
  #expect(machine.supportsTarwin)
  #expect(!machine.featureIsMachineWide(.hardwareEntropy))
  #expect(machine.featureIsMachineWide(.hardwareAccessDirtyUpdate))
  #expect(machine.featureIsMachineWide(.qualityOfServiceIdentifiers))
  #expect(machine.uniformVectorLengthBytes == 16)

  var heterogeneous = RvProcessorSetFeatures()
  heterogeneous.insert(first, interrupts: completeInterrupts)
  heterogeneous.insert(features(optionalBits: [zkr, svadu], vectorLength: 32), interrupts: completeInterrupts)
  #expect(!heterogeneous.supportsTarwin)
  #expect(heterogeneous.uniformVectorLengthBytes == nil)

  var missingMandatory = RvProcessorSetFeatures()
  missingMandatory.insert(first, interrupts: completeInterrupts)
  missingMandatory.insert(
    features(optionalBits: [zkr, svadu], vectorLength: 16, dropMandatory: RvExtensionBit.h),
    interrupts: completeInterrupts)
  #expect(!missingMandatory.supportsTarwin)
  #expect(RvProcessorSetFeatures().supportsTarwin == false)
}
