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
  interrupts: RV64InterruptEvidence = RV64InterruptEvidence(interruptFile: true, wiredDomain: true)
) -> RV64ProcessorAdmission? {
  words.withUnsafeBufferPointer { admitRV64ProcessorEvidence($0, interrupts: interrupts) }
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
