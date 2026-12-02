import Tarboot
import TarwinBoot
import Testing

@Suite struct BootDiagnosticsTests {
  private func state(
    active: UInt8, a: (UInt8, Bool), b: (UInt8, Bool), recovery: Bool = false
  ) -> ProtectedSlotConfiguration {
    ProtectedSlotConfiguration(
      active: active, a: SlotState(tries: a.0, confirmed: a.1),
      b: SlotState(tries: b.0, confirmed: b.1), recoveryRequested: recovery)
  }

  private struct Store: ProtectedSlotStore {
    var value: ProtectedSlotConfiguration?
    mutating func read() -> ProtectedSlotConfiguration? { value }
    mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
      value = configuration
      return true
    }
  }

  /// Run real selection on `before` and report the diagnostic for it.
  private func selecting(_ before: ProtectedSlotConfiguration?, key: Bool = false)
    -> (ProtectedBootSelection, BootDiagnostic?)
  {
    var store = Store(value: before)
    let selection = selectProtectedBootSlot(&store, recoveryRequested: key)
    return (selection, bootDiagnostic(forSelection: selection, before: key ? nil : before))
  }

  @Test func exhaustedActiveSlotFallsBackWithDiagnostic() {
    let (selection, diagnostic) = selecting(state(active: 0, a: (0, false), b: (3, false)))
    #expect(selection == .slot(.b))
    #expect(diagnostic == .slotTriesExhausted)
    #expect(diagnostic.map(bootDiagnosticResponse) == .fallBackToOtherSlot)

    let mirrored = selecting(state(active: 1, a: (0, true), b: (0, false)))
    #expect(mirrored.0 == .slot(.a))
    #expect(mirrored.1 == .slotTriesExhausted)
  }

  @Test func bothSlotsExhaustedFallBackToRecoveryWithDiagnostic() {
    let (selection, diagnostic) = selecting(state(active: 0, a: (0, false), b: (0, false)))
    #expect(selection == .recovery)
    #expect(diagnostic == .slotTriesExhausted)
  }

  @Test func ordinarySelectionsRaiseNothing() {
    // An unconfirmed slot with tries left, and a confirmed slot whose counter
    // is spent, both boot the active slot.
    #expect(selecting(state(active: 0, a: (3, false), b: (3, false))).1 == nil)
    #expect(selecting(state(active: 1, a: (3, false), b: (1, false))).1 == nil)
    let confirmed = selecting(state(active: 0, a: (0, true), b: (3, false)))
    #expect(confirmed.0 == .slot(.a))
    #expect(confirmed.1 == nil)
  }

  @Test func recoveryWithoutAFallbackDecisionRaisesNothing() {
    // Key request, persistent request, missing state and malformed state all
    // select recovery, but none is a slot abandoned for exhausted tries.
    #expect(selecting(state(active: 0, a: (0, false), b: (3, false)), key: true).1 == nil)
    #expect(selecting(state(active: 0, a: (0, false), b: (3, false), recovery: true)).1 == nil)
    #expect(selecting(nil).1 == nil)
    #expect(selecting(state(active: 2, a: (0, false), b: (0, false))).1 == nil)
    #expect(selecting(state(active: 0, a: (0, false), b: (4, false))).1 == nil)
    #expect(
      bootDiagnostic(
        forSelection: .persistenceUncertain,
        before: state(active: 0, a: (0, false), b: (3, false))) == nil)
  }

  @Test func preparationOutcomesMapOnlyToTheirNormativeCodes() {
    let signature = bootDiagnostic(for: .authenticationRefused(.archiveSignatureInvalid))
    #expect(signature == .bootSetSignatureInvalid)
    #expect(signature.map(bootDiagnosticResponse) == .rejectBootSet)
    let rollback = bootDiagnostic(for: .rollback)
    #expect(rollback == .bootSetBelowRollbackFloor)
    #expect(rollback.map(bootDiagnosticResponse) == .rejectBootSet)
    #expect(signature != rollback)

    #expect(bootDiagnostic(for: .authenticationRefused(.invalidArchive)) == nil)
    #expect(bootDiagnostic(for: .authenticationRefused(.digestInvalid(.kernel))) == nil)
    #expect(bootDiagnostic(for: .authenticationRefused(.scratchUnavailable)) == nil)
    #expect(bootDiagnostic(for: .selectionUnavailable) == nil)
    #expect(bootDiagnostic(for: .slotMismatch) == nil)
    #expect(bootDiagnostic(for: .securityFloorUnavailable) == nil)
    #expect(bootDiagnostic(for: .measurementFailed) == nil)
  }

  @Test func refusedPlatformAdmissionIsMandatoryHardwareMissing() {
    let facts = PlatformFacts(
      mobile: false, uefi: true, verified: true, firmwareMajor: 2, firmwareMinor: 9,
      tableMajor: 6, tableMinor: 4, iommuCoversAll: true, protectedRoot: true,
      monotonicCounter: true, sealedStorage: true, entropySource: true,
      memoryBytes: 17_179_869_184, storageBytes: 256_000_000_000, nvme: true,
      storageMajor: 1, storageMinor: 4)
    var admitted = CpuIntersection(count: 0, common: 0, refused: false)
    #expect(addProcessor(&admitted, mandatory: true, optional: 0))
    #expect(bootDiagnostic(forAdmission: admitTarwinPlatform(facts: facts, processors: admitted)) == nil)

    // One core without the mandatory column refuses the whole machine.
    var mixed = admitted
    #expect(!addProcessor(&mixed, mandatory: false, optional: 0))
    let refusedCore = bootDiagnostic(
      forAdmission: admitTarwinPlatform(facts: facts, processors: mixed))
    #expect(refusedCore == .mandatoryHardwareMissing)
    #expect(refusedCore.map(bootDiagnosticResponse) == .refuseBoot)

    // So does a platform without an IOMMU covering every DMA-capable device.
    var uncovered = facts
    uncovered.iommuCoversAll = false
    #expect(
      bootDiagnostic(forAdmission: admitTarwinPlatform(facts: uncovered, processors: admitted))
        == .mandatoryHardwareMissing)
  }

  @Test func consoleLinesAreCompleteDistinctAndNeverTruncated() {
    let all: [BootDiagnostic] = [
      .bootSetSignatureInvalid, .bootSetBelowRollbackFloor, .slotTriesExhausted,
      .mandatoryHardwareMissing,
    ]
    var lines = Set<String>()
    for diagnostic in all {
      var storage = [UInt16](repeating: 0xffff, count: bootDiagnosticLineUnits + 4)
      let written = storage.withUnsafeMutableBufferPointer {
        writeBootDiagnostic(diagnostic, into: $0)
      }
      #expect(written == bootDiagnosticLineUnits)
      guard let written else { continue }
      // NUL-terminated for the firmware text protocol; nothing after it touched.
      #expect(storage[written - 1] == 0)
      #expect(!storage[..<(written - 1)].contains(0))
      #expect(storage[written...].allSatisfy { $0 == 0xffff })
      // Carriage return and line feed end the line, in that order.
      let units = Array(storage[..<(written - 1)])
      #expect(units.suffix(2) == [13, 10])
      // The line names the section 35 area and this diagnostic's number.
      let text = String(decoding: units, as: UTF16.self)
      let code = String(decoding: units.dropLast(2), as: UTF16.self)
      #expect(code.hasPrefix("TARWIN-B"))
      #expect(Int(code.dropFirst(8)) == Int(diagnostic.rawValue))
      lines.insert(text)

      var short = [UInt16](repeating: 0xffff, count: bootDiagnosticLineUnits - 1)
      let refused = short.withUnsafeMutableBufferPointer { writeBootDiagnostic(diagnostic, into: $0) }
      #expect(refused == nil)
      #expect(short.allSatisfy { $0 == 0xffff })
    }
    #expect(lines.count == all.count)
  }

  /// Diagnostics sit on every boot's selection path. Classification and
  /// formatting are constant work on fixed storage: a million rounds finish
  /// far inside one firmware console call, however large the boot set is.
  @Test func classificationAndFormattingBenchmark() {
    let before = state(active: 0, a: (0, false), b: (3, false))
    var line = [UInt16](repeating: 0, count: bootDiagnosticLineUnits)
    var raised = 0
    let clock = ContinuousClock()
    let elapsed = clock.measure {
      for round in 0..<1_000_000 {
        let selection: ProtectedBootSelection = round & 1 == 0 ? .slot(.b) : .slot(.a)
        guard let diagnostic = bootDiagnostic(forSelection: selection, before: before) else {
          continue
        }
        line.withUnsafeMutableBufferPointer { _ = writeBootDiagnostic(diagnostic, into: $0) }
        raised += 1
      }
    }
    #expect(raised == 500_000)
    #expect(elapsed < .seconds(2))
  }
}
