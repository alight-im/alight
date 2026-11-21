import TarwinBoot
import Testing

private struct RuntimeSuccessStore: ProtectedSlotStore {
  var state: ProtectedSlotConfiguration?
  var loseReadback = false
  var writes = 0

  mutating func read() -> ProtectedSlotConfiguration? { state }

  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    writes += 1
    state = loseReadback ? nil : configuration
    return true
  }
}

private func runtimeBootInfo(slot: UInt8) -> BootInfo {
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = 0x10000
  info.mapCount = 2
  info.rsdp = 0x3000
  info.bootSet = 0x100000
  info.bootSetSize = 8000
  info.entropy0 = 1
  info.slot = slot
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x400000
  return info
}

private func runtimeSlotState() -> ProtectedSlotConfiguration {
  ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 2, confirmed: false),
    b: SlotState(tries: 3, confirmed: true))
}

@Test func runtimeSuccessConfirmationUsesTheTBIBBootedSlot() {
  var store = RuntimeSuccessStore(state: runtimeSlotState())
  #expect(confirmRuntimeBootSuccess(info: runtimeBootInfo(slot: 0), store: &store) == .confirmed)
  #expect(store.state?.a.confirmed == true)
  #expect(store.state?.active == 0 && store.state?.b.confirmed == true)
  #expect(store.writes == 1)
}

@Test func runtimeSuccessConfirmationRejectsRecoveryInvalidTBIBOrWrongActiveSlot() {
  var store = RuntimeSuccessStore(state: runtimeSlotState())
  let original = store.state
  #expect(confirmRuntimeBootSuccess(info: runtimeBootInfo(slot: 2), store: &store) == .rejected)
  var invalid = runtimeBootInfo(slot: 0)
  invalid.bootSetSize = 0
  #expect(confirmRuntimeBootSuccess(info: invalid, store: &store) == .rejected)
  #expect(confirmRuntimeBootSuccess(info: runtimeBootInfo(slot: 1), store: &store) == .rejected)
  #expect(store.state == original && store.writes == 0)
}

@Test func uncertainRuntimeSuccessWriteIsNotReportedConfirmed() {
  var store = RuntimeSuccessStore(state: runtimeSlotState(), loseReadback: true)
  #expect(confirmRuntimeBootSuccess(info: runtimeBootInfo(slot: 0), store: &store) == .persistenceUncertain)
  #expect(store.writes == 1)
}
