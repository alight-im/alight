import Foundation
import Testing

@testable import TarwinArchAarch64

@Test func powerStatesKeepTheirLayoutApart() {
  // The same word is a power-down state in one layout and not in the other.
  let originalDown = ArmPSCIPowerState(rawValue: 1 << 16, extendedFormat: false)
  let extendedDown = ArmPSCIPowerState(rawValue: 1 << 30, extendedFormat: true)
  #expect(originalDown?.losesContext == true)
  #expect(extendedDown?.losesContext == true)
  #expect(ArmPSCIPowerState(rawValue: 1 << 16, extendedFormat: true)?.losesContext == false)
  // A word with a bit the layout reserves is not a state of that layout.
  #expect(ArmPSCIPowerState(rawValue: 1 << 30, extendedFormat: false) == nil)
  #expect(ArmPSCIPowerState(rawValue: 1 << 31, extendedFormat: true) == nil)
  #expect(ArmPSCIPowerState(rawValue: 1 << 17, extendedFormat: false) == nil)
  #expect(ArmPSCIPowerState(rawValue: 1 << 28, extendedFormat: true) == nil)
}

@Test func builtPowerStatesAreAdmittedAsFirmwareWords() throws {
  for level in UInt8(0)...3 {
    for down in [false, true] {
      let built = try #require(
        ArmPSCIPowerState(stateID: 0xbeef, powerLevel: level, powerDown: down))
      #expect(ArmPSCIPowerState(rawValue: built.rawValue, extendedFormat: false) == built)
      #expect(built.losesContext == down)
    }
  }
  #expect(ArmPSCIPowerState(stateID: 1, powerLevel: 4, powerDown: false) == nil)
  for down in [false, true] {
    let built = try #require(ArmPSCIPowerState(extendedStateID: 0x0fff_ffff, powerDown: down))
    #expect(ArmPSCIPowerState(rawValue: built.rawValue, extendedFormat: true) == built)
    #expect(built.losesContext == down)
  }
  #expect(ArmPSCIPowerState(extendedStateID: 0x1000_0000, powerDown: false) == nil)
  // Two states that differ only in what they do to the context differ.
  #expect(
    ArmPSCIPowerState(stateID: 7, powerLevel: 1, powerDown: false)
      != ArmPSCIPowerState(stateID: 7, powerLevel: 1, powerDown: true))
}

@Test func suspendFeaturesComeOnlyFromAnAvailableCall() {
  #expect(ArmPSCISuspendFeatures(.notSupported) == nil)
  #expect(ArmPSCISuspendFeatures(.failure(.denied)) == nil)
  #expect(ArmPSCISuspendFeatures(nil) == nil)
  let plain = ArmPSCISuspendFeatures(armPSCIDecodeFeaturesReturn(0))
  #expect(plain?.extendedFormat == false)
  #expect(plain?.osInitiatedMode == false)
  let extended = ArmPSCISuspendFeatures(armPSCIDecodeFeaturesReturn(2))
  #expect(extended?.extendedFormat == true)
  #expect(extended?.osInitiatedMode == false)
  #expect(ArmPSCISuspendFeatures(armPSCIDecodeFeaturesReturn(1))?.osInitiatedMode == true)
  // NOT_SUPPORTED as firmware returns it in w0.
  #expect(ArmPSCISuspendFeatures(armPSCIDecodeFeaturesReturn(0xffff_ffff)) == nil)
}

@Test func idleOutcomeFollowsTheRoutineAndThenFirmware() {
  // A refusal and a restored wake never consult the firmware word.
  for firmware in [UInt64(0), UInt64.max, 7] {
    #expect(armDecodeFirmwareIdle(routine: 0, firmware: firmware) == .refused)
    #expect(armDecodeFirmwareIdle(routine: 2, firmware: firmware) == .woke(contextLost: true))
  }
  #expect(armDecodeFirmwareIdle(routine: 1, firmware: 0) == .woke(contextLost: false))
  #expect(
    armDecodeFirmwareIdle(routine: 1, firmware: UInt64(bitPattern: -2))
      == .failure(.invalidParameters))
  #expect(armDecodeFirmwareIdle(routine: 1, firmware: UInt64(bitPattern: -3)) == .failure(.denied))
  // CPU_SUSPEND returns zero or a negative error; anything else is not it.
  #expect(armDecodeFirmwareIdle(routine: 1, firmware: 5) == .malformed)
  #expect(armDecodeFirmwareIdle(routine: 3, firmware: 0) == .malformed)
}

@Test func registerBanksFollowTheProcessorFeatures() {
  #expect(ArmSuspendRegisterBanks(ArmOptionalProcessorFeatures(rawValue: 0)).isEmpty)
  let features: ArmOptionalProcessorFeatures = [
    .translationControl2, .stage1PermissionIndirection, .gcs, .mte2, .sve2, .sme2,
    .stage1PermissionOverlay,
  ]
  #expect(ArmSuspendRegisterBanks(features) == ArmSuspendRegisterBanks.all)
  // Features with no register of their own in the block name no bank.
  #expect(ArmSuspendRegisterBanks([.fpac, .epan, .tlbiRange, .lpa2Stage1]).isEmpty)
  #expect(ArmSuspendRegisterBanks(.gcs) == .guardedControlStack)
  #expect(ArmSuspendRegisterBanks(.stage1PermissionOverlay) == .permissionOverlay)
}

@Test func suspendBlockAddressesAreChecked() {
  func valid(
    physical: UInt64 = 0x4701_0000, entry: UInt64 = 0x4008_1000,
    root: UInt64 = 0x4110_0000, keys: UInt64 = 0x4008_8008,
    format: ArmDescriptorFormat = .bits48
  ) -> Bool {
    ArmSuspendContextLayout.addressesAreValid(
      physical: physical, entry: entry, transitionRoot: root, keys: keys, format: format)
  }
  #expect(valid())
  #expect(!valid(physical: 0))
  #expect(!valid(physical: 0x4701_0020))
  #expect(!valid(entry: 0))
  #expect(!valid(entry: 0x4008_1002))
  #expect(!valid(root: 0))
  #expect(!valid(root: 0x4110_1000))
  #expect(!valid(keys: 0))
  #expect(!valid(keys: 0x4008_8004))
  #expect(!valid(physical: 1 << 48))
  #expect(!valid(keys: 1 << 52))
}

@Test func suspendBlockPinnedAddressesUseTheSelectedPhysicalOutputWidth() {
  func valid(
    physical: UInt64 = 0x4701_0000, entry: UInt64 = 0x4008_1000,
    root: UInt64 = 0x4110_0000, keys: UInt64 = 0x4008_8008,
    format: ArmDescriptorFormat
  ) -> Bool {
    ArmSuspendContextLayout.addressesAreValid(
      physical: physical, entry: entry, transitionRoot: root, keys: keys, format: format)
  }
  #expect(valid(physical: 1 << 48, format: .bits52))
  #expect(valid(entry: 1 << 48, format: .bits52))
  #expect(valid(keys: 1 << 48, format: .bits52))
  #expect(!valid(physical: 1 << 48, format: .bits48))
  #expect(!valid(entry: 1 << 48, format: .bits48))
  #expect(!valid(keys: 1 << 48, format: .bits48))
  #expect(!valid(physical: 1 << 52, format: .bits52))
  #expect(!valid(entry: 1 << 52, format: .bits52))
  #expect(!valid(keys: 1 << 52, format: .bits52))
  // The transition root is translation-table backing, not ordinary pinned
  // memory, so it keeps AA-059's narrower bound in either regime.
  #expect(!valid(root: 1 << 48, format: .bits52))
}

@Test func suspendBlockLayoutAgreesWithTheAssemblyHeader() throws {
  let packageRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  let layout = try String(
    contentsOf: packageRoot.appendingPathComponent(
      "Sources/TarwinArchAarch64Asm/include/TarwinArchAarch64Layout.h"), encoding: .utf8)
  func stated(_ name: String, _ value: Int) -> Bool {
    layout.contains(".equ TARWIN_SUSPEND_\(name), \(value)\n")
  }
  #expect(stated("STATE", ArmSuspendContextLayout.state))
  #expect(stated("RESULT", ArmSuspendContextLayout.result))
  #expect(stated("ENTRY", ArmSuspendContextLayout.entry))
  #expect(stated("PHYSICAL", ArmSuspendContextLayout.physical))
  #expect(stated("TRANSITION", ArmSuspendContextLayout.transitionRoot))
  #expect(stated("KEYS", ArmSuspendContextLayout.keys))
  #expect(stated("FEATURES", ArmSuspendContextLayout.banks))
  #expect(stated("VIRTUAL", ArmSuspendContextLayout.registers))
  #expect(stated("SIZE", ArmSuspendContextLayout.size))
  #expect(
    stated("HAS_TCR2", ArmSuspendRegisterBanks.translationControl2.rawValue.trailingZeroBitCount))
  #expect(
    stated("HAS_PIE", ArmSuspendRegisterBanks.permissionIndirection.rawValue.trailingZeroBitCount))
  #expect(
    stated("HAS_GCS", ArmSuspendRegisterBanks.guardedControlStack.rawValue.trailingZeroBitCount))
  #expect(stated("HAS_MTE", ArmSuspendRegisterBanks.memoryTagging.rawValue.trailingZeroBitCount))
  #expect(stated("HAS_SVE", ArmSuspendRegisterBanks.scalableVector.rawValue.trailingZeroBitCount))
  #expect(stated("HAS_SME", ArmSuspendRegisterBanks.scalableMatrix.rawValue.trailingZeroBitCount))
  #expect(
    stated("HAS_POE", ArmSuspendRegisterBanks.permissionOverlay.rawValue.trailingZeroBitCount))
  // Every register word the assembly names lies inside the block.
  var offsets: [Int] = []
  for line in layout.split(separator: "\n") where line.hasPrefix(".equ TARWIN_SUSPEND_") {
    let parts = line.split(separator: ",")
    guard parts.count == 2, let value = Int(parts[1].trimmingCharacters(in: .whitespaces))
    else { continue }
    let name = parts[0].dropFirst(".equ TARWIN_SUSPEND_".count)
    if name == "SIZE" || name.hasPrefix("HAS_") || name == "REFUSED" || name == "RETURNED"
      || name == "RESTORED"
    {
      continue
    }
    offsets.append(value)
  }
  #expect(offsets.count == ArmSuspendContextLayout.size / 8)
  #expect(Set(offsets).count == offsets.count)
  #expect(offsets.allSatisfy { $0 % 8 == 0 && $0 < ArmSuspendContextLayout.size })
}
