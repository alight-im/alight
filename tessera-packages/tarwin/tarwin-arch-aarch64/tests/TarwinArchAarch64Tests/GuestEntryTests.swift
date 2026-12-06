import Foundation
import TarwinArchAarch64
import Testing

/// The `.equ` values of the assembly layout header, by name.
private func guestAssemblyLayout() throws -> [String: Int] {
  let header = try String(
    contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(
        "Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"), encoding: .utf8)
  var values: [String: Int] = [:]
  for line in header.split(separator: "\n") {
    let parts = line.split(whereSeparator: { $0 == " " || $0 == "," })
    if parts.count == 3, parts[0] == ".equ", let value = Int(parts[2]) {
      values[String(parts[1])] = value
    }
  }
  return values
}

/// Parity: the Swift state indices and outcome values are the byte contract
/// the freestanding guest-entry assembly reads and writes.
@Test func guestRunLayoutMatchesTheEntryAssemblyContract() throws {
  let assembly = try guestAssemblyLayout()
  let fields: [(String, ArmGuestRunWord)] = [
    ("TARWIN_GUEST_SP_EL0", .spEL0),
    ("TARWIN_GUEST_SP_EL1", .spEL1),
    ("TARWIN_GUEST_ELR", .exceptionLink),
    ("TARWIN_GUEST_SPSR", .savedProgramState),
    ("TARWIN_GUEST_HCR", .hypervisorControl),
    ("TARWIN_GUEST_ESR", .exceptionSyndrome),
    ("TARWIN_GUEST_FAR", .faultAddress),
    ("TARWIN_GUEST_HPFAR", .hypervisorFaultAddress),
    ("TARWIN_GUEST_SLOT", .exitSlot),
  ]
  var exact = ArmGuestRunWord.byteCount == assembly["TARWIN_GUEST_SIZE"]
  for (name, word) in fields {
    exact = exact && word.byteOffset == assembly[name]
  }
  exact = exact && Int(ArmGuestExitSlot.synchronous.rawValue) == assembly["TARWIN_GUEST_SLOT_SYNC"]
  exact = exact && Int(ArmGuestExitSlot.irq.rawValue) == assembly["TARWIN_GUEST_SLOT_IRQ"]
  exact = exact && Int(ArmGuestExitSlot.fiq.rawValue) == assembly["TARWIN_GUEST_SLOT_FIQ"]
  exact = exact && Int(ArmGuestExitSlot.serror.rawValue) == assembly["TARWIN_GUEST_SLOT_SERROR"]
  exact = exact && assembly["TARWIN_GUEST_REFUSED"] == 0 && assembly["TARWIN_GUEST_EXIT"] == 1
  #expect(exact)
}

@Test func guestRunWordsCoverRegistersThenControlAndExitEvidenceWithoutGaps() {
  var covered = [Bool](repeating: false, count: ArmGuestRunWord.count)
  for index in 0..<ArmGuestRunWord.count {
    guard let word = ArmGuestRunWord(rawValue: index) else {
      Issue.record("missing guest state word \(index)")
      return
    }
    covered[word.byteOffset / 8] = true
  }
  #expect(covered.allSatisfy { $0 })
}

@Test func guestRunGeneralRegisterLookupMatchesArchitecturalRegisterNumbering() {
  var ordered = true
  for index in 0..<31 {
    ordered = ordered && ArmGuestRunWord.generalRegister(index)?.rawValue == index
  }
  ordered = ordered && ArmGuestRunWord.generalRegister(-1) == nil
  ordered = ordered && ArmGuestRunWord.generalRegister(31) == nil
  #expect(ordered)
}

@Test func guestHypervisorControlAdmissionPreservesTheHostRegimeAndAArch64Width() {
  let admitted = (UInt64(1) << 34) | (UInt64(1) << 31)
  let withoutE2H = UInt64(1) << 31
  let withoutRW = UInt64(1) << 34
  let withTGE = admitted | (UInt64(1) << 27)
  #expect(
    ArmGuestHypervisorControl.admitsGuest(admitted)
      && !ArmGuestHypervisorControl.admitsGuest(withoutE2H)
      && !ArmGuestHypervisorControl.admitsGuest(withoutRW)
      && !ArmGuestHypervisorControl.admitsGuest(withTGE))
}

@Test func guestProgramStateAdmissionAcceptsOnlyImplementedAArch64Levels() {
  let validLevels = [UInt64(0), 4, 5]
  let invalidLevels: [UInt64] = [1, 2, 3, 6, 7, 8, 15, 1 << 4, 1 << 20, 4 | (1 << 20)]
  let valid = validLevels.allSatisfy { ArmGuestSavedProgramState.admitsGuest($0) }
  let invalidRejected = invalidLevels.allSatisfy { !ArmGuestSavedProgramState.admitsGuest($0) }
  #expect(valid && invalidRejected)
}

@Test func guestRunStateAdmissionRequiresTheCompleteExactShape() {
  let hcr = (UInt64(1) << 34) | (UInt64(1) << 31)
  #expect(
    armGuestRunStateAdmits(
      wordCount: ArmGuestRunWord.count, hypervisorControl: hcr, savedProgramState: 5)
      && !armGuestRunStateAdmits(
        wordCount: ArmGuestRunWord.count - 1, hypervisorControl: hcr, savedProgramState: 5)
      && !armGuestRunStateAdmits(
        wordCount: ArmGuestRunWord.count, hypervisorControl: 0, savedProgramState: 5)
      && !armGuestRunStateAdmits(
        wordCount: ArmGuestRunWord.count, hypervisorControl: hcr, savedProgramState: 1 << 20))
}

@Test func guestExitSlotsExposeWhetherSyndromeEvidenceIsArchitectural() {
  #expect(
    ArmGuestExitSlot.synchronous.carriesSyndrome
      && !ArmGuestExitSlot.irq.carriesSyndrome
      && !ArmGuestExitSlot.fiq.carriesSyndrome
      && !ArmGuestExitSlot.serror.carriesSyndrome)
}

@Test func guestRunOutcomeDecodesOnlyTheAssemblyContract() {
  let exit = armGuestRunOutcome(
    returnWord: 1, exitSlot: ArmGuestExitSlot.synchronous.rawValue,
    exceptionSyndrome: 0x9600_0046, faultAddress: 0x4000, hypervisorFaultAddress: 0)
  let refused = armGuestRunOutcome(
    returnWord: 0, exitSlot: 0, exceptionSyndrome: 0, faultAddress: 0, hypervisorFaultAddress: 0)
  let wrongSlot = armGuestRunOutcome(
    returnWord: 1, exitSlot: 7, exceptionSyndrome: 0, faultAddress: 0, hypervisorFaultAddress: 0)
  let wrongReturn = armGuestRunOutcome(
    returnWord: 2, exitSlot: ArmGuestExitSlot.irq.rawValue,
    exceptionSyndrome: 0, faultAddress: 0, hypervisorFaultAddress: 0)
  #expect(
    exit == .exited(
      ArmGuestExit(
        slot: .synchronous, exceptionSyndrome: 0x9600_0046,
        faultAddress: 0x4000, hypervisorFaultAddress: 0))
      && refused == .refused && wrongSlot == .malformed && wrongReturn == .malformed)
}
