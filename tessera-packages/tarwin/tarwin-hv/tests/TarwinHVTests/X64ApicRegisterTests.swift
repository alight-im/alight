import Testing

@testable import TarwinHV

// The guest-visible local APIC, exercised the way a guest kernel uses it:
// through the register page, the x2APIC MSRs and the command register.

private let svr: UInt64 = 0xf0
private let eoi: UInt64 = 0xb0
private let tpr: UInt64 = 0x80
private let ppr: UInt64 = 0xa0
private let esr: UInt64 = 0x280
private let icrLow: UInt64 = 0x300
private let icrHigh: UInt64 = 0x310
private func msr(_ offset: UInt64) -> UInt32 { 0x800 + UInt32(offset >> 4) }

private func wp(_ apic: inout X64LocalApicRegisters, _ offset: UInt64, _ value: UInt32)
  -> X64ApicWrite?
{ apic.writePage(offset: offset, value: value) }
private func rp(_ apic: inout X64LocalApicRegisters, _ offset: UInt64) -> UInt32? {
  apic.readPage(offset: offset)
}
private func wm(_ apic: inout X64LocalApicRegisters, _ index: UInt32, _ value: UInt64)
  -> X64ApicWrite
{ apic.writeMsr(index, value: value) }
private func wb(_ apic: inout X64LocalApicRegisters, _ value: UInt64) -> Bool {
  apic.writeBase(value)
}
private func acc(_ apic: inout X64LocalApicRegisters, _ vector: UInt8, _ level: Bool) -> Bool {
  apic.accept(vector: vector, levelTriggered: level)
}
private func ack(_ apic: inout X64LocalApicRegisters) -> UInt8? { apic.acknowledge() }
private func ackOn(_ bus: inout X64ApicBus, _ cpu: Int) -> UInt8? {
  bus.access(cpu: cpu) { $0.acknowledge() }
}
private func nmiOn(_ bus: inout X64ApicBus, _ cpu: Int) -> Bool {
  bus.access(cpu: cpu) { $0.takeNmi() }
}

private func enabled(_ identifier: UInt32 = 0, boot: Bool = true) throws -> X64LocalApicRegisters {
  var apic = try #require(X64LocalApicRegisters(identifier: identifier, bootProcessor: boot))
  #expect(wp(&apic, svr, 0x1ff) == .done)
  return apic
}

private func x2(_ apic: inout X64LocalApicRegisters) {
  #expect(wb(&apic, apic.base | 1 << 10))
}

/// A machine of `count` CPUs with identifiers 0..<count, all software
/// enabled, the first running and the rest waiting for startup.
private func machine(_ count: Int, extended: Bool = false) throws -> X64ApicBus {
  var bus = try #require(
    X64ApicBus(
      identifiers: (0..<count).map { UInt32($0) }, running: (0..<count).map { $0 == 0 }))
  for cpu in 0..<count {
    bus.access(cpu: cpu) { apic in
      if extended {
        x2(&apic)
        #expect(wm(&apic, msr(svr), 0x1ff) == .done)
      } else {
        #expect(wp(&apic, svr, 0x1ff) == .done)
      }
    }
  }
  return bus
}

private func send(_ bus: inout X64ApicBus, from cpu: Int, command: UInt64) -> [X64IpiEffect] {
  var effects: [X64IpiEffect] = []
  let wide = bus.apics[cpu].mode == .x2apic
  let result: X64ApicWrite? = bus.access(cpu: cpu) { apic in
    if wide { return wm(&apic, msr(icrLow), command) }
    _ = wp(&apic, icrHigh, UInt32(command >> 32))
    return wp(&apic, icrLow, UInt32(truncatingIfNeeded: command))
  }
  if case .send(let message)? = result { bus.send(message, from: cpu) { effects.append($0) } }
  return effects
}

@Test func apicDeliversByPriorityAndHoldsLowerClassesUntilEndOfInterrupt() throws {
  var apic = try enabled()
  #expect(acc(&apic, 0x31, false))
  #expect(acc(&apic, 0x52, true))
  #expect(ack(&apic) == 0x52)
  // 0x31 is a lower class than the one in service.
  #expect(apic.deliverable == nil)
  #expect(rp(&apic, ppr) == 0x50)
  // A higher class preempts.
  #expect(acc(&apic, 0x61, false))
  #expect(ack(&apic) == 0x61)
  #expect(wp(&apic, eoi, 0) == .endOfInterrupt(vector: 0x61, levelTriggered: false))
  #expect(wp(&apic, eoi, 0) == .endOfInterrupt(vector: 0x52, levelTriggered: true))
  #expect(ack(&apic) == 0x31)
  #expect(wp(&apic, eoi, 0) == .endOfInterrupt(vector: 0x31, levelTriggered: false))
  // Nothing in service: an end of interrupt ends nothing.
  #expect(wp(&apic, eoi, 0) == .done)
}

@Test func apicTaskPriorityMasksItsClassAndBelow() throws {
  var apic = try enabled()
  #expect(wp(&apic, tpr, 0x40) == .done)
  #expect(acc(&apic, 0x4f, false))
  #expect(apic.deliverable == nil)
  #expect(acc(&apic, 0x50, false))
  #expect(ack(&apic) == 0x50)
  _ = wp(&apic, eoi, 0)
  #expect(wp(&apic, tpr, 0) == .done)
  #expect(ack(&apic) == 0x4f)
}

@Test func apicPendingAndInServiceVectorsAreVisibleInTheirRegisters() throws {
  var apic = try enabled()
  #expect(acc(&apic, 0xa5, true))
  let word = UInt64(0xa5 / 32) * 0x10
  #expect(rp(&apic, 0x200 + word) == 1 << (0xa5 % 32))
  #expect(rp(&apic, 0x180 + word) == 1 << (0xa5 % 32))
  #expect(rp(&apic, 0x100 + word) == 0)
  #expect(ack(&apic) == 0xa5)
  #expect(rp(&apic, 0x200 + word) == 0)
  #expect(rp(&apic, 0x100 + word) == 1 << (0xa5 % 32))
}

@Test func softwareDisabledApicAcceptsNoFixedInterruptAndHoldsItsVectorsMasked() throws {
  var apic = try #require(X64LocalApicRegisters(identifier: 0, bootProcessor: true))
  #expect(!acc(&apic, 0x40, false))
  // An unmask does not take while disabled.
  #expect(wp(&apic, 0x350, 0x700) == .done)
  #expect(try #require(rp(&apic, 0x350)) & (1 << 16) != 0)
  #expect(wp(&apic, svr, 0x1ff) == .done)
  #expect(wp(&apic, 0x350, 0x700) == .done)
  #expect(rp(&apic, 0x350) == 0x700)
  #expect(acc(&apic, 0x40, false))
  // Disabling again masks what was unmasked and stops delivery.
  #expect(wp(&apic, svr, 0xff) == .done)
  #expect(try #require(rp(&apic, 0x350)) & (1 << 16) != 0)
  #expect(apic.deliverable == nil)
}

@Test func apicModeFollowsTheArchitecturalTransitionsOnly() throws {
  var apic = try enabled(0x123, boot: false)
  let base = apic.base
  // The page cannot move and the boot flag cannot change.
  #expect(!wb(&apic, base + 0x1000))
  #expect(!wb(&apic, base | 1 << 8))
  // xAPIC to x2APIC: the page is gone, the MSRs appear, the identifier is whole.
  #expect(apic.readMsr(msr(0x20)) == nil)
  #expect(wb(&apic, base | 1 << 10))
  #expect(rp(&apic, 0x20) == nil)
  #expect(wp(&apic, tpr, 0) == nil)
  #expect(apic.readMsr(msr(0x20)) == 0x123)
  #expect(apic.readMsr(msr(0xd0)) == UInt64(0x12) << 16 | 1 << 3)
  // No way back to xAPIC except through disabled.
  #expect(!wb(&apic, base))
  #expect(wb(&apic, base & ~(1 << 11)))
  #expect(apic.mode == .disabled)
  #expect(!wb(&apic, base | 1 << 10))
  #expect(wb(&apic, base))
  #expect(apic.mode == .xapic)
  // Passing through disabled reset the registers.
  #expect(!apic.softwareEnabled)
}

@Test func x2apicFaultsOnWhatTheModeDoesNotHave() throws {
  var apic = try enabled()
  x2(&apic)
  // Destination format and the second command word do not exist.
  #expect(apic.readMsr(msr(0xe0)) == nil)
  #expect(apic.readMsr(msr(icrHigh)) == nil)
  #expect(wm(&apic, msr(0xe0), 0) == .fault)
  // Read-only registers, write-only registers, reserved bits.
  #expect(wm(&apic, msr(0x20), 1) == .fault)
  #expect(wm(&apic, msr(0x30), 0) == .fault)
  #expect(apic.readMsr(msr(eoi)) == nil)
  #expect(wm(&apic, msr(eoi), 1) == .fault)
  #expect(wm(&apic, msr(tpr), 1 << 32) == .fault)
  #expect(wm(&apic, msr(tpr), 0x100) == .fault)
  #expect(wm(&apic, msr(icrLow), 1 << 12 | 0x40) == .fault)
  #expect(wm(&apic, 0x900, 0) == .fault)
  // What does exist works.
  #expect(wm(&apic, msr(tpr), 0x20) == .done)
  #expect(apic.readMsr(msr(tpr)) == 0x20)
  // The self-interrupt register.
  #expect(wm(&apic, msr(0x3f0), 0x77) == .done)
  #expect(ack(&apic) == 0x77)
}

@Test func illegalVectorsAndRegistersAreRecordedAndRaiseTheErrorVector() throws {
  var apic = try enabled()
  #expect(wp(&apic, 0x370, 0xfe) == .done)
  // Sending vector 3 sends nothing.
  #expect(wp(&apic, icrLow, 3) == .done)
  #expect(ack(&apic) == 0xfe)
  // The status is latched by a write, then read.
  #expect(rp(&apic, esr) == 0)
  #expect(wp(&apic, esr, 0) == .done)
  let sendError = try #require(rp(&apic, esr))
  #expect(sendError != 0)
  // Receiving one, and touching a register that is not there, are
  // different errors.
  #expect(!acc(&apic, 7, false))
  _ = wp(&apic, esr, 0)
  let receiveError = try #require(rp(&apic, esr))
  #expect(rp(&apic, 0x3f0) == 0)
  _ = wp(&apic, esr, 0)
  let registerError = try #require(rp(&apic, esr))
  #expect(Set([sendError, receiveError, registerError]).count == 3)
  _ = wp(&apic, esr, 0)
  #expect(rp(&apic, esr) == 0)
}

@Test func apicTimerExpiryArrivesThroughItsVectorEntry() throws {
  var apic = try enabled()
  #expect(wp(&apic, 0x3e0, 0xb) == .done)  // divide by 1
  #expect(wp(&apic, 0x320, 0x90) == .done)  // one-shot, vector 0x90
  #expect(wp(&apic, 0x380, 1000) == .done)
  apic.advanceTimer(elapsedBusCycles: 400, tsc: 0)
  #expect(rp(&apic, 0x390) == 600)
  #expect(apic.deliverable == nil)
  apic.advanceTimer(elapsedBusCycles: 600, tsc: 0)
  #expect(ack(&apic) == 0x90)

  // Deadline mode: the deadline register is live only in that mode.
  apic.writeTscDeadline(5000)
  #expect(apic.tscDeadline == 0)
  #expect(wp(&apic, 0x320, 0x91 | 2 << 17) == .done)
  apic.writeTscDeadline(5000)
  #expect(apic.tscDeadline == 5000)
  apic.advanceTimer(elapsedBusCycles: 0, tsc: 4999)
  #expect(apic.deliverable == nil)
  apic.advanceTimer(elapsedBusCycles: 0, tsc: 5000)
  _ = wp(&apic, eoi, 0)
  #expect(ack(&apic) == 0x91)
}

// MARK: Interprocessor interrupts

@Test(arguments: [false, true])
func guestStartsItsOtherProcessorsWithInitThenStartup(extended: Bool) throws {
  var bus = try machine(4, extended: extended)
  func to(_ cpu: UInt64) -> UInt64 { cpu << (extended ? 32 : 56) }
  // A startup message before INIT reaches a CPU that already waits.
  #expect(send(&bus, from: 0, command: to(2) | 5 << 8 | 1 << 14) == [.initialized(cpu: 2)])
  // The level de-assert form sends nothing.
  #expect(send(&bus, from: 0, command: to(2) | 5 << 8 | 1 << 15).isEmpty)
  #expect(send(&bus, from: 0, command: to(2) | 6 << 8 | 0x9a) == [.started(cpu: 2, vector: 0x9a)])
  // The customary second startup message is ignored by a started CPU.
  #expect(send(&bus, from: 0, command: to(2) | 6 << 8 | 0x9a).isEmpty)
  #expect(bus.startupWaits == [false, true, false, true])

  // INIT stops a running CPU and resets its APIC; it starts again.
  bus.access(cpu: 2) { apic in
    if extended {
      #expect(wm(&apic, msr(svr), 0x1ff) == .done)
    } else {
      #expect(wp(&apic, svr, 0x1ff) == .done)
    }
    #expect(acc(&apic, 0x44, false))
  }
  #expect(send(&bus, from: 0, command: to(2) | 5 << 8 | 1 << 14) == [.initialized(cpu: 2)])
  #expect(bus.waitingForStartup[2])
  #expect(!bus.apics[2].softwareEnabled)
  #expect(bus.apics[2].deliverable == nil)
  #expect(bus.apics[2].mode == (extended ? .x2apic : .xapic))
  // A waiting CPU takes no NMI.
  #expect(send(&bus, from: 0, command: to(2) | 4 << 8).isEmpty)
  #expect(send(&bus, from: 0, command: to(2) | 6 << 8 | 0x10) == [.started(cpu: 2, vector: 0x10)])
  #expect(send(&bus, from: 0, command: to(2) | 4 << 8) == [.nmi(cpu: 2)])
  #expect(nmiOn(&bus, 2))
  #expect(!nmiOn(&bus, 2))
}

@Test func shorthandsAndBroadcastAddressTheRightProcessors() throws {
  var bus = try machine(4)
  func targets(_ command: UInt64, from cpu: Int = 1) -> [Int] {
    send(&bus, from: cpu, command: command).compactMap {
      if case .interrupt(let cpu) = $0 { return cpu }
      return nil
    }
  }
  #expect(targets(1 << 18 | 0x40) == [1])
  #expect(targets(2 << 18 | 0x41) == [0, 1, 2, 3])
  #expect(targets(3 << 18 | 0x42) == [0, 2, 3])
  #expect(targets(0xff << 56 | 0x43) == [0, 1, 2, 3])
  #expect(targets(3 << 56 | 0x44) == [3])
  // No CPU has identifier 9.
  #expect(targets(9 << 56 | 0x45).isEmpty)
  #expect(bus.access(cpu: 3) { $0.acknowledge() } == 0x44)
}

@Test func logicalDestinationsFollowTheFlatClusterAndX2apicModels() throws {
  func targets(_ bus: inout X64ApicBus, _ command: UInt64) -> [Int] {
    send(&bus, from: 0, command: command | 1 << 11 | 0x50).compactMap {
      if case .interrupt(let cpu) = $0 { return cpu }
      return nil
    }
  }
  // Flat: one bit per CPU.
  var flat = try machine(4)
  for cpu in 0..<4 {
    flat.access(cpu: cpu) { _ = wp(&$0, 0xd0, UInt32(1 << cpu) << 24) }
  }
  #expect(targets(&flat, 0b0110 << 56) == [1, 2])
  #expect(targets(&flat, 0b1000_0000 << 56).isEmpty)

  // Cluster: high nibble the cluster, low nibble a member bit.
  var cluster = try machine(4)
  for cpu in 0..<4 {
    cluster.access(cpu: cpu) { apic in
      _ = wp(&apic, 0xe0, 0)
      _ = wp(&apic, 0xd0, UInt32((cpu / 2 + 1) << 4 | 1 << (cpu % 2)) << 24)
    }
  }
  #expect(targets(&cluster, 0x23 << 56) == [2, 3])
  #expect(targets(&cluster, 0x11 << 56) == [0])
  #expect(targets(&cluster, 0xff << 56) == [0, 1, 2, 3])

  // A reserved destination-format encoding is neither the flat nor cluster
  // model. It has no logical membership, including the cluster-mode
  // all-cluster broadcast form.
  var reserved = try machine(4)
  for cpu in 0..<4 {
    reserved.access(cpu: cpu) { apic in
      _ = wp(&apic, 0xe0, 1 << 28)
      _ = wp(&apic, 0xd0, UInt32((cpu / 2 + 1) << 4 | 1 << (cpu % 2)) << 24)
    }
  }
  #expect(targets(&reserved, 0x23 << 56).isEmpty)
  #expect(targets(&reserved, 0xff << 56).isEmpty)

  // x2APIC: the logical identifier is derived from the identifier.
  var wide = try #require(
    X64ApicBus(identifiers: [0, 1, 17, 18, 35], running: [true, true, true, true, true]))
  for cpu in 0..<5 {
    wide.access(cpu: cpu) { apic in
      x2(&apic)
      _ = wm(&apic, msr(svr), 0x1ff)
    }
  }
  #expect(targets(&wide, (1 << 16 | 0b110) << 32) == [2, 3])
  #expect(targets(&wide, (0 << 16 | 0b11) << 32) == [0, 1])
  #expect(targets(&wide, (2 << 16 | 0b1000) << 32) == [4])
  #expect(targets(&wide, (3 << 16 | 0xffff) << 32).isEmpty)
}

@Test func lowestPriorityGoesToTheLeastBusyAddressedProcessor() throws {
  var bus = try machine(3)
  bus.access(cpu: 0) { _ = wp(&$0, tpr, 0x80) }
  bus.access(cpu: 1) { _ = wp(&$0, tpr, 0x20) }
  bus.access(cpu: 2) { _ = wp(&$0, tpr, 0x60) }
  #expect(send(&bus, from: 0, command: 0xff << 56 | 1 << 8 | 0x90) == [.interrupt(cpu: 1)])
  // The same message once that CPU is busier goes elsewhere.
  bus.access(cpu: 1) { _ = wp(&$0, tpr, 0x70) }
  #expect(send(&bus, from: 0, command: 0xff << 56 | 1 << 8 | 0x90) == [.interrupt(cpu: 2)])
}

@Test func deviceMessagesReachTheProcessorTheyAddress() throws {
  var bus = try machine(4)
  var effects: [X64IpiEffect] = []
  let delivered = bus.deliver(address: 0xfee0_0000 | 2 << 12, data: 0x66) { effects.append($0) }
  #expect(delivered)
  #expect(effects == [.interrupt(cpu: 2)])
  #expect(bus.access(cpu: 2) { $0.acknowledge() } == 0x66)
  // Not an interrupt message at all.
  let refused = bus.deliver(address: 0xfec0_0000, data: 0x66) { effects.append($0) }
  #expect(!refused)
  #expect(effects.count == 1)
}

@Test func apicBusRefusesDuplicateIdentifiers() {
  #expect(X64ApicBus(identifiers: [0, 1, 1], running: [true, false, false]) == nil)
  #expect(X64ApicBus(identifiers: [], running: []) == nil)
  #expect(X64ApicBus(identifiers: [0, 1], running: [true]) == nil)
  // More CPUs than a machine may have, storage too small, and storage
  // that is not aligned are all refused before anything is written.
  #expect(X64ApicBus.storageBytes(cpus: X64ApicBus.cpuLimit + 1) == 0)
  let bytes = X64ApicBus.storageBytes(cpus: 2)
  let storage = UnsafeMutableRawBufferPointer.allocate(
    byteCount: bytes + X64ApicBus.storageAlignment, alignment: X64ApicBus.storageAlignment)
  defer { storage.deallocate() }
  storage.initializeMemory(as: UInt8.self, repeating: 0xa5)
  let short = UnsafeMutableRawBufferPointer(rebasing: storage[..<(bytes - 1)])
  #expect(unsafe X64ApicBus(storage: short, cpus: 2, identifier: { UInt32($0) }, running: { _ in true }) == nil)
  let skewed = UnsafeMutableRawBufferPointer(rebasing: storage[1...])
  #expect(unsafe X64ApicBus(storage: skewed, cpus: 2, identifier: { UInt32($0) }, running: { _ in true }) == nil)
  #expect(storage.allSatisfy { $0 == 0xa5 })
}

@Test func busFindsEveryCpuWhateverOrderTheMachineNumbersThemIn() throws {
  // Identifiers in an order that is neither ascending nor descending.
  let identifiers: [UInt32] = (0..<257).map { UInt32(($0 * 101) % 257) * 3 }
  var bus = try #require(
    X64ApicBus(identifiers: identifiers, running: identifiers.map { _ in true }))
  for (cpu, identifier) in identifiers.enumerated() {
    #expect(bus.cpu(identifier: identifier) == cpu)
    #expect(bus.cpu(identifier: identifier + 1) == nil)
  }
  // A copy names the same machine.
  let copy = bus
  #expect(!copy.apics[5].softwareEnabled)
  bus.access(cpu: 5) { apic in #expect(wp(&apic, svr, 0x1ff) == .done) }
  #expect(copy.apics[5].softwareEnabled)
}

/// A message to one processor costs the same in a machine of 512 as in a
/// machine of 4: it does not visit the processors it is not for.
@Test func directedInterruptCostDoesNotGrowWithTheNumberOfProcessors() throws {
  func cost(_ count: Int) throws -> Duration {
    var bus = try machine(count, extended: true)
    let rounds = 200_000
    var delivered = 0
    let start = ContinuousClock.now
    for round in 0..<rounds {
      let target = UInt64(round % count)
      let result = bus.access(cpu: 0) { wm(&$0, msr(icrLow), target << 32 | 0x80) }
      if case .send(let message) = result {
        bus.send(message, from: 0) { _ in delivered += 1 }
      }
    }
    let elapsed = ContinuousClock.now - start
    #expect(delivered == rounds)
    return elapsed
  }
  let small = try cost(4)
  let large = try cost(512)
  print("apic directed ipi: \(small / 200_000) at 4 cpus, \(large / 200_000) at 512 cpus")
  #expect(large < small * 4)
}
