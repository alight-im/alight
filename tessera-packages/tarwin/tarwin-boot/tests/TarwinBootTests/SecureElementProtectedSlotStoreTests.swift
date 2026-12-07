@testable import TarwinBoot
import Testing

private func withRuntimeSecureElement<Result>(
  _ registers: DiceRuntimeRegisters,
  _ body: (UnsafeMutablePointer<SecureElementMailbox<DiceRuntimeRegisters>>) -> Result
) -> Result? {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 4)
  defer { scratch.deallocate() }
  guard var mailbox = SecureElementMailbox(
    registers: registers, scratch: scratch, pollLimit: 8)
  else { return nil }
  return withUnsafeMutablePointer(to: &mailbox) { body($0) }
}

@Test func secureElementSlotCounterProvisionsAndPublishesCompleteStates() {
  let registers = DiceRuntimeRegisters()
  let outcome = withRuntimeSecureElement(registers) { element in
    var store = SecureElementProtectedSlotStore(element: element)
    guard store.read() == nil else { return 1 }
    guard selectProtectedBootSlot(&store, recoveryRequested: false) == .recovery else { return 2 }

    let provisioned = ProtectedSlotConfiguration(
      active: 1,
      a: SlotState(tries: 0, confirmed: true),
      b: SlotState(tries: 1, confirmed: false),
      recoveryRequested: false,
      developerMode: true)
    guard store.write(provisioned) else { return 3 }
    guard store.read() == provisioned else { return 4 }

    // An invalid typed state consumes no generation and leaves the durable
    // object untouched.
    let commandsBeforeInvalid = registers.commands.count
    let counterBeforeInvalid = registers.counters[Int(secureElementProtectedSlotCounter)]
    let invalid = ProtectedSlotConfiguration(
      active: 2,
      a: SlotState(tries: 0, confirmed: true),
      b: SlotState(tries: 0, confirmed: true))
    guard !store.write(invalid) else { return 5 }
    guard registers.commands.count == commandsBeforeInvalid else { return 7 }
    guard store.read() == provisioned else { return 6 }
    guard registers.counters[Int(secureElementProtectedSlotCounter)] == counterBeforeInvalid
    else { return 7 }

    // Selection and confirmation run on the runtime store without a tarboot
    // type in the dependency graph.
    guard case .slot(.b) = selectProtectedBootSlot(&store, recoveryRequested: false)
    else { return 8 }
    guard confirmProtectedBootSuccess(&store, slot: .b) == .confirmed else { return 9 }
    guard store.read()?.b.confirmed == true else { return 10 }
    return 0
  }
  #expect(outcome == 0)
}

@Test func everySecureElementSlotStateRoundTripsAndCounterNeverReturns() {
  let registers = DiceRuntimeRegisters()
  let outcome = withRuntimeSecureElement(registers) { element in
    var store = SecureElementProtectedSlotStore(element: element)
    var counterValues: [UInt64] = []
    for index in 0..<512 {
      let state = ProtectedSlotConfiguration(
        active: UInt8(index & 1),
        a: SlotState(tries: UInt8((index >> 1) & 3), confirmed: (index >> 3) & 1 != 0),
        b: SlotState(tries: UInt8((index >> 4) & 3), confirmed: (index >> 6) & 1 != 0),
        recoveryRequested: (index >> 7) & 1 != 0,
        developerMode: (index >> 8) & 1 != 0)
      guard store.write(state), store.read() == state else { return false }
      guard let counter = element.pointee.counter(secureElementProtectedSlotCounter)
      else { return false }
      counterValues.append(counter)
    }
    guard counterValues.count == 512 else { return false }
    for index in 1..<counterValues.count where counterValues[index] <= counterValues[index - 1] {
      return false
    }
    let last = store.read()
    for earlier in counterValues.dropLast()
    where element.pointee.advanceCounter(secureElementProtectedSlotCounter, to: earlier) {
      return false
    }
    return store.read() == last
  }
  #expect(outcome == true)
}

@Test func reservedCounterBitsAreCorruptionButDoNotConsumeTheMonotonicObject() {
  let registers = DiceRuntimeRegisters()
  let outcome = withRuntimeSecureElement(registers) { element in
    var store = SecureElementProtectedSlotStore(element: element)
    // Simulate foreign or corrupted use of the counter: generation one with
    // reserved low bits set. The typed store must fail closed, while a later
    // valid write can still advance the monotonic object because it does not
    // trust or reuse the corrupted low bits.
    guard element.pointee.advanceCounter(
      secureElementProtectedSlotCounter, to: (UInt64(1) << 16) | 0xfe00)
    else { return false }
    guard store.read() == nil else { return false }
    let valid = ProtectedSlotConfiguration(
      active: 0,
      a: SlotState(tries: 3, confirmed: false),
      b: SlotState(tries: 0, confirmed: true))
    return store.write(valid) && store.read() == valid
  }
  #expect(outcome == true)
}

@Test func secureElementRootOfTrustRequiresBothBootCounters() {
  let registers = DiceRuntimeRegisters()
  let admitted = withRuntimeSecureElement(registers) { element -> Bool in
    guard let description = admitSecureElementRootOfTrust(&element.pointee)
    else { return false }
    return description.interfaceVersion == SecureElementRegister.interfaceVersion
      && description.counters == 4
  }
  #expect(admitted == true)

  let floor = withRuntimeSecureElement(registers) { element in
    readSecureElementSecurityFloor(&element.pointee)
  }
  #expect(floor != nil && floor! != nil)

  registers.reportedCounters = 1
  let refused = withRuntimeSecureElement(registers) { element in
    admitSecureElementRootOfTrust(&element.pointee) == nil
  }
  #expect(refused == true)
}

@Test func secureElementSlotWritesStayConstantAsGenerationGrows() {
  let registers = DiceRuntimeRegisters()
  let outcome = withRuntimeSecureElement(registers) { element in
    var store = SecureElementProtectedSlotStore(element: element)
    let clock = ContinuousClock()
    func writeBatch(_ count: Int, startingAt start: Int) -> Duration {
      clock.measure {
        for index in start..<(start + count) {
          _ = store.write(
            ProtectedSlotConfiguration(
              active: UInt8(index & 1),
              a: SlotState(tries: 1, confirmed: false),
              b: SlotState(tries: 0, confirmed: true)))
        }
      }
    }
    let early = writeBatch(1_000, startingAt: 0)
    _ = writeBatch(10_000, startingAt: 1_000)
    let late = writeBatch(1_000, startingAt: 11_000)
    print("secure-element runtime slot store: 1000 writes \(early) early, \(late) after 11000")
    // Every write is exactly one counter read plus one advance, regardless of
    // how many generations came before it. The timing print is evidence for
    // hosts; the command count is the portable scale assertion.
    return registers.commands.count == 24_000
  }
  #expect(outcome == true)
}
