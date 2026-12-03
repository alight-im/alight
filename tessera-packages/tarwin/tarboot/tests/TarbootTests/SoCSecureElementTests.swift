import Tarboot
import TarwinBoot
import Testing

/// The counters of a secure element behind its mailbox, answering at once.
/// The whole part, with its measurement chain, sealed slots and resets, is
/// the hosted machine's; `tests/SecureElement` runs tarboot against that.
private final class CounterPart {
  var counters = [UInt64](repeating: 0, count: 2)
  var buffer = [UInt8](repeating: 0, count: 256)
  var length: UInt32 = 0
  var ready = false
  var commands: [UInt32] = []

  private func word(_ at: Int) -> UInt32 {
    (0..<4).reduce(0) { $0 | UInt32(buffer[at + $1]) << UInt32(8 * $1) }
  }

  private func answer(_ status: UInt32, _ value: UInt64? = nil) {
    var bytes = (0..<4).map { UInt8(truncatingIfNeeded: status >> UInt32(8 * $0)) }
    if let value { bytes += (0..<8).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) } }
    buffer.replaceSubrange(0..<bytes.count, with: bytes)
    length = UInt32(bytes.count)
    ready = true
  }

  func submit() {
    let command = word(0)
    commands.append(command)
    let index = Int(word(4))
    guard command == SecureElementCommand.readCounter.rawValue
      || command == SecureElementCommand.advanceCounter.rawValue
    else { return answer(SecureElementStatus.unknownCommand.rawValue) }
    guard index < counters.count else { return answer(SecureElementStatus.outOfRange.rawValue) }
    if command == SecureElementCommand.advanceCounter.rawValue {
      let value = UInt64(word(8)) | UInt64(word(12)) << 32
      guard value >= counters[index] else {
        return answer(SecureElementStatus.wouldDecrease.rawValue)
      }
      counters[index] = value
    }
    answer(0, counters[index])
  }
}

private struct CounterRegisters: SecureElementRegisters {
  let part: CounterPart

  mutating func load(_ offset: UInt32) -> UInt32 {
    switch offset {
    case SecureElementRegister.identity: return SecureElementRegister.identityValue
    case SecureElementRegister.status: return part.ready ? 2 : 0
    case SecureElementRegister.length: return part.length
    default:
      let at = Int(offset - SecureElementRegister.buffer)
      return (0..<4).reduce(0) { $0 | UInt32(part.buffer[at + $1]) << UInt32(8 * $1) }
    }
  }

  mutating func store(_ offset: UInt32, _ value: UInt32) {
    switch offset {
    case SecureElementRegister.control:
      if value == 1 { part.submit() } else { part.ready = false }
    case SecureElementRegister.length: part.length = value
    default:
      let at = Int(offset - SecureElementRegister.buffer)
      for i in 0..<4 { part.buffer[at + i] = UInt8(truncatingIfNeeded: value >> UInt32(8 * i)) }
    }
  }

  mutating func pause() {}
}

private func withElement<T>(
  _ part: CounterPart, _ body: (inout SecureElementMailbox<CounterRegisters>) -> T
) -> T? {
  var scratch = [UInt8](repeating: 0, count: 256)
  return scratch.withUnsafeMutableBytes { scratch in
    guard
      var element = SecureElementMailbox(
        registers: CounterRegisters(part: part), scratch: scratch, pollLimit: 4)
    else { return nil }
    return body(&element)
  }
}

@Test func confirmedAdmissionRaisesTheSecureElementFloorOnlyForTheSameSlot() {
  var digestCount = 0
  var store = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 0, confirmed: true),
    b: SlotState(tries: 3, confirmed: false)))
  let archive = inventoryArchive(extraMembers: admissionDrivers())
  let admission = admitInventory(
    archive: archive, store: &store, securityFloor: 5, digestCount: &digestCount)
  guard case .normal(.a, let bootSet) = admission else {
    Issue.record("expected confirmed A admission")
    return
  }
  let version = bootSet.configuration.securityVersion
  let floor = Int(socSecureElementFloorCounter)

  let part = CounterPart()
  part.counters[floor] = 5
  #expect(withElement(part) {
    advanceConfirmedBootFloor(for: admission, store: &store, secureElement: &$0)
  } == .floorAtConfirmedVersion)
  #expect(part.counters[floor] == version)
  // A floor already there is read and not written again.
  let before = part.commands.count
  #expect(withElement(part) {
    advanceConfirmedBootFloor(for: admission, store: &store, secureElement: &$0)
  } == .floorAtConfirmedVersion)
  #expect(part.commands[before...] == [SecureElementCommand.readCounter.rawValue])

  // Not confirmed, or another slot active: the part is not asked anything.
  let untouched = CounterPart()
  var unconfirmed = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 2, confirmed: false),
    b: SlotState(tries: 3, confirmed: false)))
  #expect(withElement(untouched) {
    advanceConfirmedBootFloor(for: admission, store: &unconfirmed, secureElement: &$0)
  } == .notConfirmed)
  var other = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 1,
    a: SlotState(tries: 0, confirmed: true),
    b: SlotState(tries: 0, confirmed: true)))
  #expect(withElement(untouched) {
    advanceConfirmedBootFloor(for: admission, store: &other, secureElement: &$0)
  } == .slotStateUnavailable)
  #expect(withElement(untouched) {
    advanceConfirmedBootFloor(for: .rollback, store: &store, secureElement: &$0)
  } == .inadmissible)
  #expect(untouched.commands.isEmpty)
  #expect(untouched.counters[floor] == 0)

  // A floor past the boot set's version is never lowered to it.
  let ahead = CounterPart()
  ahead.counters[floor] = version + 1
  let refused = withElement(ahead) {
    advanceConfirmedBootFloor(for: admission, store: &store, secureElement: &$0)
  }
  #expect(refused == .advanceFailed)
  #expect(refused.map(confirmedBootFloorAdvancePermitsBoot) == false)
  #expect(ahead.counters[floor] == version + 1)
}

@Test func slotStateInACounterIsWhatSelectionAndChargingRunOn() {
  let part = CounterPart()
  let outcome: Bool? = withElement(part) { element in
    withUnsafeMutablePointer(to: &element) { element in
      var store = SoCSecureElementSlotStore(element: element)
      guard store.read() == nil,
        store.write(ProtectedSlotConfiguration(
          active: 0,
          a: SlotState(tries: 0, confirmed: true),
          b: SlotState(tries: 0, confirmed: true)))
      else { return false }
      // A confirmed slot whose boot set is refused loses its confirmation
      // and is counted down until the other slot is selected.
      var selected: [ProtectedBootSelection] = []
      for _ in 0..<4 {
        let selection = selectProtectedBootSlot(&store, recoveryRequested: false)
        selected.append(selection)
        guard chargeRefusedBootSet(&store, selection: selection) == .restart else { return false }
      }
      return selected == [.slot(.a), .slot(.a), .slot(.a), .slot(.b)]
    }
  }
  #expect(outcome == true)
}
