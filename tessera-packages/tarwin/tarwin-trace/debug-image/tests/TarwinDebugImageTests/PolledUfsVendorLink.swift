import TarwinDebugImage
import Testing

// Behavioral evidence for composition-supplied UFS vendor link programming:
// a controller model whose high-speed power mode is unreachable until its
// proprietary unlock register is written at the exact link phase.

private final class UfsVendorComposition: @unchecked Sendable {
  var model: UfsModel?
  var phases: [PolledUfsVendorLinkPhase] = []
  var failAt: PolledUfsVendorLinkPhase?

  static func setup(
    context: UnsafeMutableRawPointer?, registers: UInt64,
    phase: PolledUfsVendorLinkPhase
  ) -> Bool {
    guard let context else { return false }
    let composition = Unmanaged<UfsVendorComposition>.fromOpaque(context)
      .takeUnretainedValue()
    composition.phases.append(phase)
    if composition.failAt == phase { return false }
    if phase == .beforeHighSpeedConfiguration {
      composition.model?.store(registers + 0x100, width: 4, 0x755f_6c69)
    }
    return true
  }
}

private func vendorDumpSetup(
  _ vendor: UfsVendorComposition
) -> DumpSetup {
  var setup = DumpSetup(device: .ufs, partition: partition, extents: someExtents)
  setup.ufsLink = PolledUfsLink(
    vendorSetupContext: Unmanaged.passUnretained(vendor).toOpaque(),
    vendorSetup: UfsVendorComposition.setup)
  setup.ufs = {
    $0.vendorSetupRequired = true
    vendor.model = $0
  }
  return setup
}

@Test func ufsVendorSetupRunsAtExactLinkPhasesAndRaisesHighSpeed() {
  let rig = rig()
  let vendor = UfsVendorComposition()
  let run = runDump(vendorDumpSetup(vendor), on: rig)
  #expect(run.result == .written)
  #expect(vendor.phases == [
    .afterControllerReset, .afterLinkStartUp, .beforeHighSpeedConfiguration,
    .afterHighSpeedChange,
  ])
  #expect((vendor.model?.gear ?? 0) != 0)
  #expect(vendor.model?.lowSpeedWrites == 0)
  #expect(StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes).verified)
}

@Test func ufsVendorSetupRepeatsForEveryResetGeneration() {
  let rig = rig()
  let vendor = UfsVendorComposition()
  var setup = vendorDumpSetup(vendor)
  setup.ufs = {
    $0.vendorSetupRequired = true
    $0.linkStartUpFailures = 1
    vendor.model = $0
  }
  let run = runDump(setup, on: rig)
  #expect(run.result == .written)
  #expect(vendor.phases == [
    .afterControllerReset, .afterControllerReset, .afterLinkStartUp,
    .beforeHighSpeedConfiguration, .afterHighSpeedChange,
  ])
  #expect(vendor.model?.linkStartUps == 2)
  #expect(StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes).verified)
}

@Test func ufsVendorControlledLinkWithoutCompositionSetupIsNotDriven() {
  let rig = rig()
  let before = rig.disk
  var setup = DumpSetup(device: .ufs, partition: partition, extents: someExtents)
  setup.ufs = { $0.vendorSetupRequired = true }
  let run = runDump(setup, on: rig)
  #expect(run.result == nil)
  #expect(run.requests == 0)
  #expect(rig.disk == before)
}

@Test func ufsVendorSetupFailureFailsBringUpBeforeAnyWrite() {
  let rig = rig()
  let before = rig.disk
  let vendor = UfsVendorComposition()
  vendor.failAt = .beforeHighSpeedConfiguration
  let run = runDump(vendorDumpSetup(vendor), on: rig)
  #expect(run.result == nil)
  #expect(run.requests == 0)
  #expect(vendor.phases == [
    .afterControllerReset, .afterLinkStartUp, .beforeHighSpeedConfiguration,
  ])
  #expect(rig.disk == before)
}
