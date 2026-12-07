import Tarboot
import TarwinBoot
import Testing

// AR-011's fixed discovery positions. The extension list is a wire contract:
// a parser that emits one position must not be read as another feature.
private let rvUserBits: [UInt64] = [
  0, 1, 2, 3, 4, 5, 10, 11, 13, 33, 31, 37, 26, 28, 25, 27, 9, 36,
  21, 22, 23, 24, 20, 40, 7, 44, 41, 48, 35, 32, 38, 17, 15, 18, 8, 50,
  29, 30,
]
private let rvSupervisorBits: [UInt64] = [
  34, 51, 62, 63, 64, 53, 60, 59, 55, 66, 75, 65, 58, 54, 56, 61, 6, 57,
  69, 70, 71, 72, 73, 74,
]
private let rvVectorCryptoBits: [UInt64] = [12, 42, 45, 46, 47, 49, 19, 43]

private func rvBootSnapshot() -> [UInt64] {
  var snapshot = [UInt64](repeating: 0, count: 7)
  snapshot[0] = 1
  for bit in rvUserBits + rvSupervisorBits + [UInt64(52)] {
    snapshot[1 + Int(bit / 64)] |= UInt64(1) << (bit % 64)
  }
  snapshot[4] = 2 << 24
  snapshot[5] = 1
  snapshot[6] = 16
  return snapshot
}

private func rvAdmission(
  _ words: [UInt64],
  interrupts: RV64InterruptEvidence = RV64InterruptEvidence(interruptFile: true, wiredDomain: true),
  integrity: RV64SupervisorIntegrityEvidence = RV64SupervisorIntegrityEvidence(
    landingPads: .grantable, shadowStacks: .grantable)
) -> RV64ProcessorAdmission? {
  words.withUnsafeBufferPointer {
    admitRV64ProcessorEvidence($0, interrupts: interrupts, integrity: integrity)
  }
}

private func rvShortfallText(_ text: StaticString) -> String {
  String(
    decoding: UnsafeBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount),
    as: UTF8.self)
}

private let notCalled = UInt64.max
private let notSupported = UInt64(bitPattern: -2)
private let deniedLocked = UInt64(bitPattern: -13)

/// One hart's record: what it enforces now, whether firmware has the
/// firmware-features extension, and its three answers for each feature.
private func integrity(
  enforced: UInt64 = 0, extension probe: [UInt64] = [0, 1],
  landingPads: [UInt64] = [0, 0, 0], shadowStacks: [UInt64] = [0, 0, 0]
) -> RV64SupervisorIntegrityEvidence? {
  ([enforced] + probe + landingPads + shadowStacks).withUnsafeBufferPointer {
    rv64SupervisorIntegrityEvidence($0)
  }
}

@Test func supervisorIntegrityIsWhatTheHartEnforcesOrItsFirmwareWillGrant() {
  // Firmware that leaves both off and answers for both, unlocked.
  #expect(
    integrity()
      == RV64SupervisorIntegrityEvidence(landingPads: .grantable, shadowStacks: .grantable))
  // A chain that switched both on: no firmware call is needed, or made.
  let absent = [notSupported, 0]
  let silent = [notCalled, notCalled, notCalled]
  #expect(
    integrity(enforced: 3, extension: absent, landingPads: silent, shadowStacks: silent)
      == RV64SupervisorIntegrityEvidence(landingPads: .inForce, shadowStacks: .inForce))
  // Each feature stands by itself.
  #expect(
    integrity(enforced: 1, shadowStacks: [notSupported, 0, notCalled])
      == RV64SupervisorIntegrityEvidence(landingPads: .inForce, shadowStacks: .unavailable))
  #expect(
    integrity(enforced: 2)
      == RV64SupervisorIntegrityEvidence(landingPads: .grantable, shadowStacks: .inForce))
}

@Test func supervisorIntegrityIsUnavailableWhereNothingCanSwitchItOn() {
  let neither = RV64SupervisorIntegrityEvidence(
    landingPads: .unavailable, shadowStacks: .unavailable)
  let silent = [notCalled, notCalled, notCalled]
  // No firmware-features extension: the call failed, or answered "absent".
  #expect(
    integrity(extension: [notSupported, 0], landingPads: silent, shadowStacks: silent) == neither)
  #expect(integrity(extension: [0, 0], landingPads: silent, shadowStacks: silent) == neither)
  // The extension without these features.
  let unsupported = [notSupported, 0, notCalled]
  #expect(integrity(landingPads: unsupported, shadowStacks: unsupported) == neither)
  // Off and locked off.
  let locked = [0, 0, deniedLocked]
  #expect(integrity(landingPads: locked, shadowStacks: locked) == neither)
  // Firmware reporting a feature on that the hart does not enforce.
  let claimed = [0, 1, notCalled]
  #expect(integrity(landingPads: claimed, shadowStacks: claimed) == neither)
  // Answers for a feature count only from firmware that has the extension.
  #expect(integrity(extension: [notSupported, 1]) == neither)
  // A larger nonzero probe value is still architectural presence evidence
  // (BO-126's probe rule), never absence.
  #expect(
    integrity(extension: [0, 2])
      == RV64SupervisorIntegrityEvidence(landingPads: .grantable, shadowStacks: .grantable))
  // A firmware-feature value outside the architectural off/on pair is not
  // grantable evidence either.
  let malformedValue = [0, 2, notCalled]
  #expect(integrity(landingPads: malformedValue, shadowStacks: malformedValue) == neither)
  // A record cut short or carrying trailing words is no evidence: the probe
  // contract is fixed-width and malformed captures fail closed.
  #expect([UInt64](repeating: 0, count: 8).withUnsafeBufferPointer {
    rv64SupervisorIntegrityEvidence($0)
  } == nil)
  #expect([UInt64](repeating: 0, count: 10).withUnsafeBufferPointer {
    rv64SupervisorIntegrityEvidence($0)
  } == nil)
}

@Test func rv64BootAdmissionNeedsBothIntegrityFeaturesInSupervisorMode() {
  let snapshot = rvBootSnapshot()
  let states: [RV64SupervisorFeature] = [.inForce, .grantable, .unavailable]
  for pads in states {
    for stacks in states {
      let admitted = rvAdmission(
        snapshot,
        integrity: RV64SupervisorIntegrityEvidence(landingPads: pads, shadowStacks: stacks))
      #expect(admitted?.mandatory == (pads != .unavailable && stacks != .unavailable))
      #expect(admitted?.supervisorLandingPad == (pads != .unavailable))
      #expect(admitted?.supervisorShadowStack == (stacks != .unavailable))
      // The hart implements both whatever its firmware does.
      #expect(admitted?.landingPad == true && admitted?.shadowStack == true)
    }
  }
  // Firmware cannot grant what the hart does not implement.
  var noShadowStacks = snapshot
  noShadowStacks[1] &= ~(UInt64(1) << 29)
  let lacking = rvAdmission(
    noShadowStacks,
    integrity: RV64SupervisorIntegrityEvidence(landingPads: .inForce, shadowStacks: .inForce))
  #expect(lacking?.supervisorShadowStack == false && lacking?.mandatory == false)
}

@Test func rv64BootAdmissionRequiresEveryMandatoryFact() {
  let snapshot = rvBootSnapshot()
  let admitted = rvAdmission(snapshot)
  #expect(admitted?.mandatory == true)
  #expect(admitted?.profileBaseline == true)
  #expect(admitted?.supervisorProfile == true)
  #expect(admitted?.vectorLengthBytes == 16)

  for bit in rvUserBits + rvSupervisorBits + [UInt64(52)] {
    var lacking = snapshot
    lacking[1 + Int(bit / 64)] ^= UInt64(1) << (bit % 64)
    #expect(rvAdmission(lacking)?.mandatory == false)
  }

  var noSV48 = snapshot
  noSV48[5] = 0
  #expect(rvAdmission(noSV48)?.mandatory == false)
  var sbi1 = snapshot
  sbi1[4] = 1 << 24
  #expect(rvAdmission(sbi1)?.mandatory == false)
  var noVectorLength = snapshot
  noVectorLength[6] = 0
  #expect(rvAdmission(noVectorLength)?.mandatory == false)
  var unalignedVectorLength = snapshot
  unalignedVectorLength[6] = 24
  #expect(rvAdmission(unalignedVectorLength)?.mandatory == false)
}

@Test func rv64ShortfallEvidenceSeparatesMissingMandatoryRows() {
  let snapshot = rvBootSnapshot()
  var admissions: [RV64ProcessorAdmission] = []
  func damaged(_ bit: UInt64) {
    var lacking = snapshot
    lacking[1 + Int(bit / 64)] &= ~(UInt64(1) << (bit % 64))
    if let admitted = rvAdmission(lacking) { admissions.append(admitted) }
  }
  damaged(29)  // Zicfiss
  damaged(30)  // Zicfilp
  damaged(6)  // H
  damaged(58)  // Sstc

  var noSV48 = snapshot
  noSV48[5] = 0
  if let admitted = rvAdmission(noSV48) { admissions.append(admitted) }
  var sbi1 = snapshot
  sbi1[4] = 1 << 24
  if let admitted = rvAdmission(sbi1) { admissions.append(admitted) }
  if let admitted = rvAdmission(snapshot, interrupts: .none) { admissions.append(admitted) }
  if let admitted = rvAdmission(
    snapshot,
    integrity: RV64SupervisorIntegrityEvidence(landingPads: .unavailable, shadowStacks: .unavailable))
  {
    admissions.append(admitted)
  }
  var noVectorLength = snapshot
  noVectorLength[6] = 0
  if let admitted = rvAdmission(noVectorLength) { admissions.append(admitted) }

  #expect(admissions.count == 9)
  let diagnostics = admissions.map { admitted -> String in
    #expect(!admitted.mandatory)
    return rvShortfallText(rv64ProcessorShortfall(admitted))
  }
  #expect(Set(diagnostics).count == diagnostics.count)
}

@Test func rv64BootAdmissionNeedsTheInterruptFileAndTheWiredDomainBesideSsaia() {
  let snapshot = rvBootSnapshot()
  // The extension alone, on a platform without the two controllers.
  let bare = rvAdmission(snapshot, interrupts: .none)
  #expect(bare?.mandatory == false && bare?.aia == false && bare?.supervisorAIA == true)
  let fileOnly = rvAdmission(
    snapshot, interrupts: RV64InterruptEvidence(interruptFile: true, wiredDomain: false))
  #expect(fileOnly?.mandatory == false && fileOnly?.interruptFile == true)
  #expect(fileOnly?.wiredDomain == false)
  // A domain cannot stand without a file to deliver to.
  let domainOnly = rvAdmission(
    snapshot, interrupts: RV64InterruptEvidence(interruptFile: false, wiredDomain: true))
  #expect(domainOnly?.mandatory == false && domainOnly?.wiredDomain == false)
  // The controllers without the extension.
  var noExtension = snapshot
  noExtension[1] &= ~(UInt64(1) << 52)
  let controllers = rvAdmission(noExtension)
  #expect(controllers?.mandatory == false && controllers?.aia == false)
  #expect(rvAdmission(snapshot)?.aia == true)
}

@Test func rv64BootAdmissionRejectsMalformedSnapshots() {
  let snapshot = rvBootSnapshot()
  #expect(rvAdmission(Array(snapshot.dropLast())) == nil)
  var version = snapshot
  version[0] = 0
  #expect(rvAdmission(version) == nil)
  version[0] = 2
  #expect(rvAdmission(version) == nil)
  // Version one defines a seven-word snapshot. An unversioned tail is
  // malformed evidence, never forward-compatible padding.
  #expect(rvAdmission(snapshot + [0]) == nil)

  // The exact successful SBI version value is a 32-bit encoding whose
  // reserved bit and zero-extension bits cannot carry firmware evidence.
  var reservedSBI = snapshot
  reservedSBI[4] |= UInt64(1) << 31
  #expect(rvAdmission(reservedSBI) == nil)
  var extendedSBI = snapshot
  extendedSBI[4] |= UInt64(1) << 32
  #expect(rvAdmission(extendedSBI) == nil)
  // A valid later major version in the architectural field still passes by
  // ordering rather than equality to the SBI 2.0 floor.
  var sbi3 = snapshot
  sbi3[4] = 3 << 24
  #expect(rvAdmission(sbi3)?.mandatory == true)
}

@Test func rv64BootAdmissionDecodesOptionalFactsWithoutWeakeningMandatoryOnes() {
  var snapshot = rvBootSnapshot()
  for bit in rvVectorCryptoBits + [UInt64(39), UInt64(67), UInt64(68)] {
    snapshot[1 + Int(bit / 64)] |= UInt64(1) << (bit % 64)
  }
  snapshot[5] |= 2

  #expect(rvAdmission(snapshot)?.optionalFeatures == 0x1f)
  #expect(rvAdmission(snapshot)?.mandatory == true)

  for bit in rvVectorCryptoBits {
    var lacking = snapshot
    lacking[1 + Int(bit / 64)] ^= UInt64(1) << (bit % 64)
    #expect((rvAdmission(lacking)?.optionalFeatures ?? 0) & 0x8 == 0)
    #expect(rvAdmission(lacking)?.mandatory == true)
  }

  var noHypervisor = snapshot
  noHypervisor[1] &= ~(UInt64(1) << 6)
  #expect((rvAdmission(noHypervisor)?.optionalFeatures ?? 0) & 1 != 0)
  #expect(rvAdmission(noHypervisor)?.mandatory == false)
}
