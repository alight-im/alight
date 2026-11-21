import TarwinBoot
import Testing

private struct ConfirmationStore: ProtectedSlotStore {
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

private func confirmationBootInfo(slot: UInt8) -> BootInfo {
  var info = emptyBootInfo()
  info.year = 26
  info.month = 11
  info.week = 1
  info.mapAddress = 0x1_0000
  info.mapCount = 2
  info.deviceTree = 0x2_0000
  info.bootSet = 0x10_0000
  info.bootSetSize = 0x4000
  info.kernelVirtual = 0xffff_8000_0000_4000
  info.kernelPhysical = 0x20_0000
  info.slot = slot
  info.security = 1
  return info
}

@Test func runtimeSuccessConfirmsOnlyTheActiveNormalSlotFromTBIB() {
  let initial = ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 2, confirmed: false),
    b: SlotState(tries: 3, confirmed: true))
  var store = ConfirmationStore(state: initial)

  #expect(confirmRuntimeBootSuccess(info: confirmationBootInfo(slot: 0), store: &store) == .confirmed)
  #expect(store.state?.active == 0)
  #expect(store.state?.a == SlotState(tries: 2, confirmed: true))
  #expect(store.state?.b == initial.b)
  #expect(store.writes == 1)

  // Success evidence is not transferable: recovery, the non-active slot and a
  // malformed boot-information block are all refused without a write.
  let confirmed = store.state
  #expect(confirmRuntimeBootSuccess(info: confirmationBootInfo(slot: 2), store: &store) == .rejected)
  #expect(confirmRuntimeBootSuccess(info: confirmationBootInfo(slot: 1), store: &store) == .rejected)
  var invalid = confirmationBootInfo(slot: 0)
  invalid.bootSetSize = 0
  #expect(confirmRuntimeBootSuccess(info: invalid, store: &store) == .rejected)
  #expect(store.state == confirmed)
  #expect(store.writes == 1)
}

@Test func uncertainRuntimeSuccessWriteNeverBecomesSuccessEvidence() {
  let initial = ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 2, confirmed: false),
    b: SlotState(tries: 3, confirmed: true))
  var store = ConfirmationStore(state: initial, loseReadback: true)
  #expect(confirmRuntimeBootSuccess(info: confirmationBootInfo(slot: 0), store: &store)
    == .persistenceUncertain)
  #expect(store.writes == 1)
}

private struct FloorPort: TpmPort {
  var data = [UInt8](repeating: 0xa5, count: 64)
  var replies: [[UInt8]]
  var commands: [[UInt8]] = []

  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
  mutating func submit(_ size: UInt64) -> UInt64 {
    commands.append(Array(data[..<Int(size)]))
    guard !replies.isEmpty else { return 0 }
    let reply = replies.removeFirst()
    data.replaceSubrange(0..<reply.count, with: reply)
    return UInt64(reply.count)
  }
}

private func floorName() -> [UInt8] { (0..<32).map(UInt8.init) }

private func floorPublicResponse(name: [UInt8]) -> [UInt8] {
  [128, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 14, 1, 128, 240, 1, 0, 11, 98, 4, 0, 17, 0, 0, 0, 8, 0, 34, 0, 11] + name
}

private func floorValueResponse(_ version: UInt8) -> [UInt8] {
  [128, 2, 0, 0, 0, 29, 0, 0, 0, 0, 0, 0, 0, 10, 0, 8, 0, 0, 0, 0, 0, 0, 0, version, 0, 0, 1, 0, 0]
}

private func floorIncrementResponse() -> [UInt8] {
  [128, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
}

private func advanceFloor(
  slot: SlotState, authenticated: Bool, version: UInt64, budget: UInt64, replies: [[UInt8]]
) -> (Bool, FloorPort) {
  var port = FloorPort(replies: replies)
  let name = floorName()
  let authorization: [UInt8] = []
  let ok = name.withUnsafeBytes { n in
    authorization.withUnsafeBytes { a in
      advanceConfirmedSlotSecurityFloor(
        &port, slot: slot, authenticated: authenticated, version: version,
        index: 0x0180_f001, name: n, platformAuthorization: a, incrementBudget: budget)
    }
  }
  return (ok, port)
}

@Test func rollbackFloorAdvancesOnlyForTheSameConfirmedAuthenticatedBoot() {
  for (slot, authenticated) in [
    (SlotState(tries: 3, confirmed: false), true),
    (SlotState(tries: 3, confirmed: true), false),
    (SlotState(tries: 4, confirmed: true), true),
  ] {
    let (ok, port) = advanceFloor(slot: slot, authenticated: authenticated, version: 4, budget: 1, replies: [])
    #expect(!ok)
    #expect(port.commands.isEmpty)
    #expect(port.data.allSatisfy { $0 == 0xa5 })
  }

  let name = floorName()
  let initialReplies = [floorPublicResponse(name: name), floorValueResponse(3)]
  let (overBudget, budgetPort) = advanceFloor(
    slot: SlotState(tries: 0, confirmed: true), authenticated: true, version: 4,
    budget: 0, replies: initialReplies)
  #expect(!overBudget)
  // The floor is read before deciding, but no irreversible increment is issued
  // when the authenticated transition exceeds its budget.
  #expect(budgetPort.commands.count == 2)
  #expect(!budgetPort.commands.contains { command in
    command.count >= 10 && command[6] == 0 && command[7] == 0 && command[8] == 1 && command[9] == 0x34
  })

  let replies = [
    floorPublicResponse(name: name), floorValueResponse(3), floorIncrementResponse(),
    floorPublicResponse(name: name), floorValueResponse(4),
  ]
  let (ok, port) = advanceFloor(
    slot: SlotState(tries: 0, confirmed: true), authenticated: true, version: 4,
    budget: 1, replies: replies)
  #expect(ok)
  #expect(port.commands.count == 5)
  #expect(port.commands[2].count >= 10)
  #expect(port.commands[2][6] == 0 && port.commands[2][7] == 0)
  #expect(port.commands[2][8] == 1 && port.commands[2][9] == 0x34)
  // TPM authorization material never remains in the reusable transport buffer.
  #expect(port.data.allSatisfy { $0 == 0 })
}
