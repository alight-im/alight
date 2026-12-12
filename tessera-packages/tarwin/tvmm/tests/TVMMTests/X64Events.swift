import Testing

@testable import TVMM

// The x64 machine's platform events (§24.4 CPU hot-plug, VM-063): the I/O
// APIC and event registers a guest's ACPI interpreter works with, and the
// tables that name them.

private final class Messages {
  var sent: [(address: UInt64, data: UInt32)] = []
  var refuse = false
}

private func events(limit: Int = 4, boot: Int = 2, _ messages: Messages) throws -> TvmmX64Events {
  try #require(
    TvmmX64Events(processorLimit: limit, bootProcessors: boot) { address, data in
      guard !messages.refuse else { return false }
      messages.sent.append((address, data))
      return true
    })
}

/// Program the event line as a guest does: the high word, then the low
/// word with the mask as given.
private func route(
  _ events: TvmmX64Events, vector: UInt32, destination: UInt32, masked: Bool = false
) {
  let index = UInt64(0x10 + 2 * TvmmX64Events.eventLine)
  events.write(TvmmX64Events.ioApic, offset: 0, width: 4, value: index + 1)
  events.write(TvmmX64Events.ioApic, offset: 0x10, width: 4, value: UInt64(destination) << 24)
  events.write(TvmmX64Events.ioApic, offset: 0, width: 4, value: index)
  events.write(
    TvmmX64Events.ioApic, offset: 0x10, width: 4, value: UInt64(vector | (masked ? 1 << 16 : 0)))
}

private func register(_ events: TvmmX64Events, _ offset: UInt64) -> UInt32 {
  UInt32(events.read(TvmmX64Events.registers, offset: offset, width: 4))
}

/// What the tables' `_EVT` does: take and acknowledge the status, then the
/// arrivals; the processors that arrived.
private func handleEvent(_ events: TvmmX64Events) -> [Int] {
  let status = register(events, TvmmX64Events.statusOffset)
  events.write(
    TvmmX64Events.registers, offset: TvmmX64Events.statusOffset, width: 4, value: UInt64(status))
  var arrived: [Int] = []
  guard status & TvmmX64Events.processorEvent != 0 else { return arrived }
  for word in 0..<TvmmX64Events.processorWords {
    let offset = TvmmX64Events.arrivedOffset + UInt64(word * 4)
    let bits = register(events, offset)
    events.write(TvmmX64Events.registers, offset: offset, width: 4, value: UInt64(bits))
    for bit in 0..<32 where bits >> UInt32(bit) & 1 != 0 { arrived.append(word * 32 + bit) }
  }
  return arrived
}

private func present(_ events: TvmmX64Events, _ index: Int) -> Bool {
  register(events, TvmmX64Events.presentOffset + UInt64(index / 32 * 4)) >> UInt32(index % 32) & 1
    != 0
}

@Test func addedProcessorInterruptsTheGuestOnceWhereItRoutedTheEventLine() throws {
  let messages = Messages()
  let events = try events(messages)
  route(events, vector: 0x41, destination: 1)
  #expect(messages.sent.isEmpty)
  #expect(present(events, 0) && present(events, 1) && !present(events, 2))

  #expect(events.addProcessor(2))
  #expect(messages.sent.count == 1)
  let message = try #require(messages.sent.first)
  // An interrupt message to the processor the guest named, with its vector.
  #expect(message.address >> 20 == 0xfee && message.address >> 12 & 0xff == 1)
  #expect(message.data & 0xff == 0x41)
  #expect(present(events, 2))
  #expect(handleEvent(events) == [2])
  // Acknowledged: nothing is pending and nothing more is sent.
  #expect(handleEvent(events) == [])
  #expect(messages.sent.count == 1)

  // Not one the machine has to add.
  #expect(!events.addProcessor(2))
  #expect(!events.addProcessor(0))
  #expect(!events.addProcessor(4))
  #expect(!events.addProcessor(-1))
  #expect(messages.sent.count == 1)
  #expect(events.presentProcessors == 3)
}

@Test func eventOnAMaskedOrRefusedLineIsKeptUntilItCanBeDelivered() throws {
  let messages = Messages()
  let events = try events(messages)
  // Before the guest has routed the line it is masked.
  #expect(events.addProcessor(2))
  #expect(messages.sent.isEmpty)
  route(events, vector: 0x50, destination: 0, masked: true)
  #expect(messages.sent.isEmpty)
  route(events, vector: 0x50, destination: 0)
  #expect(messages.sent.count == 1)
  #expect(handleEvent(events) == [2])

  // The hypervisor refuses the message: the edge waits for the next
  // change to the line.
  messages.refuse = true
  #expect(events.addProcessor(3))
  #expect(messages.sent.count == 1)
  messages.refuse = false
  route(events, vector: 0x50, destination: 0)
  #expect(messages.sent.count == 2)
  #expect(messages.sent[1].data & 0xff == 0x50)
  #expect(handleEvent(events) == [3])
}

@Test func processorAddedWhileTheGuestHandlesAnEventIsNotLost() throws {
  let messages = Messages()
  let events = try events(limit: 70, boot: 1, messages)
  route(events, vector: 0x41, destination: 0)
  #expect(events.addProcessor(1))
  // The guest has read the status and not acknowledged it yet.
  let status = register(events, TvmmX64Events.statusOffset)
  #expect(events.addProcessor(69))
  events.write(
    TvmmX64Events.registers, offset: TvmmX64Events.statusOffset, width: 4, value: UInt64(status))
  // The handler goes on to the arrivals and finds both; the interrupt of
  // the second runs it again, with nothing left to find.
  var found: [Int] = []
  for word in 0..<TvmmX64Events.processorWords {
    let offset = TvmmX64Events.arrivedOffset + UInt64(word * 4)
    let bits = register(events, offset)
    events.write(TvmmX64Events.registers, offset: offset, width: 4, value: UInt64(bits))
    for bit in 0..<32 where bits >> UInt32(bit) & 1 != 0 { found.append(word * 32 + bit) }
  }
  #expect(found == [1, 69])
  #expect(messages.sent.count == 2)
  #expect(handleEvent(events) == [])

  // One that arrives after the acknowledgement is a new event.
  #expect(events.addProcessor(40))
  #expect(messages.sent.count == 3)
  #expect(handleEvent(events) == [40])
}


@Test func pciTransitionsArePresentedAsTheNetEventsTheGuestHasNotSeen() throws {
  let messages = Messages()
  let events = try #require(
    TvmmX64Events(processorLimit: 4, bootProcessors: 1, initialPciSlots: 1) { address, data in
      messages.sent.append((address, data))
      return true
    })
  route(events, vector: 0x41, destination: 0)
  #expect(events.pciPresentMask == 1)
  #expect(register(events, TvmmX64Events.pciPresentOffset) == 1)

  #expect(events.addPci(slot: 2))
  #expect(events.pciPresentMask == 0b101)
  #expect(register(events, TvmmX64Events.statusOffset) & TvmmX64Events.pciEvent != 0)
  #expect(register(events, TvmmX64Events.pciArrivedOffset) == 4)
  // Acknowledging the arrival makes a later withdrawal a real withdrawal.
  events.write(
    TvmmX64Events.registers, offset: TvmmX64Events.pciArrivedOffset, width: 4, value: 4)
  #expect(register(events, TvmmX64Events.pciArrivedOffset) == 0)
  #expect(events.withdrawPci(slot: 2))
  #expect(events.pciPresentMask == 1)
  #expect(register(events, TvmmX64Events.pciWithdrawnOffset) == 4)

  // Reinsertion before the guest handles that withdrawal cancels it: the
  // guest never observed an empty slot, so there is no fresh arrival either.
  #expect(events.addPci(slot: 2))
  #expect(register(events, TvmmX64Events.pciWithdrawnOffset) == 0)
  #expect(register(events, TvmmX64Events.pciArrivedOffset) == 0)
  #expect(events.pciPresentMask == 0b101)

  // Once the removal is acknowledged, the next insertion is an arrival.
  #expect(events.withdrawPci(slot: 2))
  events.write(
    TvmmX64Events.registers, offset: TvmmX64Events.pciWithdrawnOffset, width: 4, value: 4)
  #expect(events.addPci(slot: 2))
  #expect(register(events, TvmmX64Events.pciArrivedOffset) == 4)

  // The eject-request word is write-one-to-request and never clears present,
  // arrival or withdrawal bits as a side effect.
  events.write(
    TvmmX64Events.registers, offset: TvmmX64Events.pciEjectRequestOffset, width: 4,
    value: 0b101)
  #expect(register(events, TvmmX64Events.pciEjectRequestOffset) == 0b101)
  #expect(register(events, TvmmX64Events.pciPresentOffset) == 0b101)
  #expect(messages.sent.isEmpty == false)
}

@Test func guestAccessesThatAreNotWholeRegistersChangeNothing() throws {
  let messages = Messages()
  let events = try events(messages)
  route(events, vector: 0x41, destination: 0)
  #expect(events.addProcessor(2))
  let before = events.stoppedState()
  for width in [1, 2, 8] {
    events.write(TvmmX64Events.registers, offset: 0, width: width, value: 0xff)
    events.write(TvmmX64Events.ioApic, offset: 0x10, width: width, value: 1 << 16)
    #expect(events.read(TvmmX64Events.registers, offset: 0, width: width) == 0)
  }
  events.write(TvmmX64Events.registers, offset: 2, width: 4, value: 0xff)
  // The present words are the machine's to change.
  events.write(TvmmX64Events.registers, offset: TvmmX64Events.presentOffset, width: 4, value: 0)
  events.write(TvmmX64Events.registers, offset: 0x800, width: 4, value: 0xffff_ffff)
  #expect(events.stoppedState() == before)
  #expect(TvmmX64Events.window(address: TvmmX64Events.ioApic.base + 0x10, byteCount: 4) != nil)
  #expect(
    TvmmX64Events.window(address: TvmmX64Events.registers.base + 4094, byteCount: 4) == nil)
}

@Test func eventStateOfASnapshotResumesWhereTheMachineStopped() throws {
  let messages = Messages()
  let events = try events(messages)
  route(events, vector: 0x41, destination: 1, masked: true)
  #expect(events.addProcessor(2))
  let state = events.stoppedState()

  // Restored into a machine made with the snapshot's processors, the
  // pending event is delivered when the guest unmasks the line.
  let restoredMessages = Messages()
  let restored = try TVMMTests.events(limit: 4, boot: 3, restoredMessages)
  #expect(restored.restoreStoppedState(state, processors: 3))
  #expect(restored.stoppedState() == state)
  route(restored, vector: 0x41, destination: 1)
  #expect(restoredMessages.sent.count == 1)
  #expect(handleEvent(restored) == [2])
  #expect(restored.addProcessor(3))
  #expect(handleEvent(restored) == [3])

  // Refused with nothing changed: another processor count, another
  // limit, a record that is not one.
  let other = try TVMMTests.events(limit: 4, boot: 2, Messages())
  let untouched = other.stoppedState()
  #expect(!other.restoreStoppedState(state, processors: 2))
  #expect(!other.restoreStoppedState(state, processors: 4))
  #expect(!other.restoreStoppedState(Array(state.dropLast()), processors: 3))
  #expect(!other.restoreStoppedState([9] + state.dropFirst(), processors: 3))
  #expect(other.stoppedState() == untouched)
  let wider = try TVMMTests.events(limit: 8, boot: 3, Messages())
  #expect(!wider.restoreStoppedState(state, processors: 3))
}


@Test func pciEventStateOfASnapshotResumesExactly() throws {
  let events = try #require(
    TvmmX64Events(processorLimit: 4, bootProcessors: 2, initialPciSlots: 0b101) { _, _ in true })
  #expect(events.addPci(slot: 3))
  events.write(
    TvmmX64Events.registers, offset: TvmmX64Events.pciEjectRequestOffset, width: 4,
    value: 1 << 3)
  let state = events.stoppedState()

  let restored = try #require(
    TvmmX64Events(processorLimit: 4, bootProcessors: 2, initialPciSlots: 0b101) { _, _ in true })
  #expect(restored.restoreStoppedState(state, processors: 2))
  #expect(restored.stoppedState() == state)
  #expect(restored.pciPresentMask == 0b1101)
  #expect(register(restored, TvmmX64Events.pciArrivedOffset) == 1 << 3)
  #expect(register(restored, TvmmX64Events.pciEjectRequestOffset) == 1 << 3)

  let absent = try #require(
    TvmmX64Events(processorLimit: 4, bootProcessors: 2, initialPciSlots: 0) { _, _ in true })
  #expect(absent.restoreStoppedState(state, processors: 2))
  // The record is authoritative for the slots: a destination whose static
  // device population is wrong is refused later by the missing device record,
  // not by silently inventing or dropping slot state.
  #expect(absent.pciPresentMask == 0b1101)
}

@Test func pciEventStateWithTransitionsTheMachineNeverMadeIsRefused() throws {
  let events = try #require(
    TvmmX64Events(processorLimit: 4, bootProcessors: 2, initialPciSlots: 1) { _, _ in true })
  let state = events.stoppedState()
  // Header, redirection table and processor words, then the four slot words:
  // present, arrived, withdrawn and eject requests, little-endian.
  let words = 16 + 8 * TvmmX64Events.pinCount + 8 * TvmmX64Events.processorWords
  func corrupting(_ word: Int, _ value: UInt32) -> [UInt8] {
    var bytes = state
    for index in 0..<4 { bytes[words + 4 * word + index] = UInt8(value >> UInt32(8 * index) & 0xff) }
    return bytes
  }
  func restored(_ bytes: [UInt8]) -> TvmmX64Events? {
    let events = try! #require(
      TvmmX64Events(processorLimit: 4, bootProcessors: 2, initialPciSlots: 1) { _, _ in true })
    return events.restoreStoppedState(bytes, processors: 2) ? events : nil
  }
  #expect(restored(state) != nil)
  // An arrival for a slot that is not present, a withdrawal of a present
  // slot and a slot both arriving and withdrawn are all transitions the
  // event registers cannot have produced.
  #expect(restored(corrupting(1, 2)) == nil)
  #expect(restored(corrupting(2, 1)) == nil)
  var both = corrupting(1, 1)
  for index in 0..<4 { both[words + 8 + index] = UInt8(1 << (8 * index) & 0xff) }
  #expect(restored(both) == nil)
}

@Test func eventsAreRefusedForMachinesTheyCannotDescribe() {
  #expect(TvmmX64Events(processorLimit: 4, bootProcessors: 0) { _, _ in true } == nil)
  #expect(TvmmX64Events(processorLimit: 2, bootProcessors: 3) { _, _ in true } == nil)
  #expect(
    TvmmX64Events(
      processorLimit: Int(TvmmX64Events.ioApicIdentifier) + 1, bootProcessors: 1
    ) { _, _ in true } == nil)
}


private final class HotplugBackend: VirtioPCIBackend {
  let ram = GuestAperture(base: 0, length: 1 << 28)
  var failReset = false
  var resets = 0
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool {
    resets += 1
    return !failReset
  }
  func setBusMaster(_ enabled: Bool) -> Bool { true }
  func kick(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func readConfig(offset: Int, width: Int) -> UInt64? { 0 }
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { true }
  func inject(message: UInt64, data: UInt32) -> Bool { true }
  func setINTx(asserted: Bool) {}
}

private func hotplugFunction(_ backend: HotplugBackend) throws -> VirtioPCIFunction {
  try #require(
    VirtioPCIFunction(
      device: 2, classCode: 0x010000, features: 1 << 32,
      queues: [8], vectors: 1, configLength: 0, backend: backend))
}

// MARK: The runtime

private final class EventCpu: TvmmCpuBackend {
  var loaded: [UInt64] = []
  func integerRegister(_ index: Int) -> UInt64? { 0 }
  func writeIntegerRegister(_ index: Int, value: UInt64) -> Bool { true }
  func completeMmioRead(register: Int, width: Int, value: UInt64) -> Bool {
    loaded.append(value)
    return true
  }
  func completeMmioWrite(width: Int, data: UInt64) -> Bool { true }
  func completePortInput(port: UInt16, width: Int, value: UInt64) -> Bool { true }
  func completePortOutput(port: UInt16, width: Int, data: UInt64) -> Bool { true }
  func completeHypercall(returnValue: UInt64) -> Bool { true }
  func start(entry: UInt64, context: UInt64) -> Bool { true }
  func stop() -> Bool { true }
}

private func topology(cpus: Int, boot: Int) throws -> MachineCpuTopology {
  let host = try #require(MachineCpuGeometry(sockets: 1, coresPerSocket: 8, threadsPerCore: 1))
  let guest = try #require(MachineCpuGeometry(sockets: 1, coresPerSocket: cpus, threadsPerCore: 1))
  return try #require(
    MachineCpuTopology(
      architecture: .x64, hostCount: 8, hostGeometry: host, hostCommonFeatures: 0,
      geometry: guest, bootCount: boot, selectedFeatures: 0))
}

private var ecam: GuestAperture { GuestAperture(base: 0xe000_0000, length: 1 << 20) }
private var pciMemory: GuestAperture {
  GuestAperture(base: 0xe010_0000, length: 0x1000_0000 - 0x10_0000)
}

private func runtime(
  cpus: Int, boot: Int, events: TvmmX64Events?, bootCpus: [EventCpu]
) throws -> TvmmMachineRuntime? {
  TvmmMachineRuntime(
    topology: try topology(cpus: cpus, boot: boot), ram: GuestAperture(base: 0, length: 1 << 28),
    ecam: ecam, pciMemory: pciMemory, executable: [],
    bridge: try #require(VirtioPCIBridge(aperture: pciMemory)), bootCpus: bootCpus, events: events)
}

private func mmio(_ address: UInt64, write: Bool, data: UInt64 = 0) throws -> TvmmCpuExit {
  try #require(
    TvmmCpuExit(
      reason: .mmio, address: address, width: 4, write: write, data: data, registerIndex: 0))
}

@Test func runtimeAddsAnX64ProcessorThroughTheEventsItsGuestReads() throws {
  let messages = Messages()
  let events = try events(messages)
  let boot = [EventCpu(), EventCpu()]
  let runtime = try #require(try runtime(cpus: 4, boot: 2, events: events, bootCpus: boot))
  let registers = TvmmX64Events.registers.base
  let ioApic = TvmmX64Events.ioApic.base

  // The guest routes the event line through the machine's exits.
  let index = UInt64(0x10 + 2 * TvmmX64Events.eventLine)
  #expect(runtime.service(exit: try mmio(ioApic, write: true, data: index), cpuIndex: 0) == .resume)
  #expect(
    runtime.service(exit: try mmio(ioApic + 0x10, write: true, data: 0x33), cpuIndex: 0)
      == .resume)

  // In order, never a boot processor's place, never the same vCPU twice.
  let added = EventCpu()
  #expect(!runtime.installCpu(index: 1, backend: EventCpu()))
  #expect(!runtime.installCpu(index: 2, backend: boot[0]))
  #expect(runtime.installCpu(index: 2, backend: added))
  #expect(!runtime.installCpu(index: 2, backend: EventCpu()))
  #expect(!runtime.installCpu(index: 3, backend: added))
  #expect(messages.sent.count == 1)
  #expect(messages.sent.first.map { $0.data & 0xff } == 0x33)

  // What the guest's handler reads on the vCPU it runs on.
  #expect(runtime.service(exit: try mmio(registers, write: false), cpuIndex: 1) == .resume)
  #expect(
    runtime.service(
      exit: try mmio(registers + TvmmX64Events.presentOffset, write: false), cpuIndex: 1)
      == .resume)
  #expect(
    runtime.service(
      exit: try mmio(registers + TvmmX64Events.arrivedOffset, write: false), cpuIndex: 1)
      == .resume)
  #expect(boot[1].loaded == [UInt64(TvmmX64Events.processorEvent), 0b111, 0b100])
  #expect(
    runtime.service(exit: try mmio(registers, write: true, data: 1), cpuIndex: 1) == .resume)
  #expect(runtime.service(exit: try mmio(registers, write: false), cpuIndex: 1) == .resume)
  #expect(boot[1].loaded.last == 0)
}


@Test func runtimePublishesPciInsertionAndWithdrawalAtomicallyWithVisibility() throws {
  let messages = Messages()
  let events = try events(messages)
  let boot = [EventCpu(), EventCpu()]
  let runtime = try #require(try runtime(cpus: 4, boot: 2, events: events, bootCpus: boot))
  let backend = HotplugBackend()
  let function = try hotplugFunction(backend)

  #expect(runtime.installPciFunction(function, slot: 3))
  #expect(events.pciPresentMask == 1 << 3)
  #expect(runtime.bridge.presentSlotMask == 1 << 3)
  #expect(register(events, TvmmX64Events.pciArrivedOffset) == 1 << 3)
  #expect(runtime.bridge.configRead(offset: 3 << 15, width: 4) == 0x1042_1af4)
  #expect(!runtime.installPciFunction(function, slot: 4))

  #expect(runtime.removePciFunction(slot: 3))
  #expect(events.pciPresentMask == 0)
  #expect(runtime.bridge.presentSlotMask == 0)
  #expect(register(events, TvmmX64Events.pciWithdrawnOffset) == 1 << 3)
  #expect(runtime.bridge.configRead(offset: 3 << 15, width: 4) == 0xffff_ffff)
  #expect(backend.resets == 1)
}

@Test func guestEjectRequestRemovesTheSlotAndAQuarantinedCleanupCanBeRetried() throws {
  let messages = Messages()
  let events = try events(messages)
  let runtime = try #require(
    try runtime(cpus: 4, boot: 2, events: events, bootCpus: [EventCpu(), EventCpu()]))
  let backend = HotplugBackend()
  let function = try hotplugFunction(backend)
  #expect(runtime.installPciFunction(function, slot: 5))

  let at = TvmmX64Events.registers.base + TvmmX64Events.pciEjectRequestOffset
  backend.failReset = true
  #expect(runtime.service(exit: try mmio(at, write: true, data: 1 << 5), cpuIndex: 0) == .resume)
  // The slot is hidden immediately even though cleanup failed; its eject
  // request is retained as the retry ownership record.
  #expect(runtime.bridge.configRead(offset: 5 << 15, width: 4) == 0xffff_ffff)
  #expect(runtime.bridge.isQuarantined(slot: 5))
  #expect(register(events, TvmmX64Events.pciEjectRequestOffset) == 1 << 5)
  #expect(register(events, TvmmX64Events.pciWithdrawnOffset) == 1 << 5)
  let withdrawals = register(events, TvmmX64Events.pciWithdrawnOffset)

  // A repeated write does not publish a second withdrawal. Once the backend
  // can finish, the same pending request completes and clears.
  backend.failReset = false
  #expect(runtime.service(exit: try mmio(at, write: true, data: 1 << 5), cpuIndex: 0) == .resume)
  #expect(!runtime.bridge.isQuarantined(slot: 5))
  #expect(register(events, TvmmX64Events.pciEjectRequestOffset) == 0)
  #expect(register(events, TvmmX64Events.pciWithdrawnOffset) == withdrawals)
  #expect(backend.resets == 2)

  // A request for an empty, unquarantined slot is stale and clears itself.
  #expect(runtime.service(exit: try mmio(at, write: true, data: 1 << 6), cpuIndex: 0) == .resume)
  #expect(register(events, TvmmX64Events.pciEjectRequestOffset) == 0)
}


@Test func runtimeAdmitsOnlyEventsWhosePciPopulationIsTheBridge() throws {
  let bridge = try #require(VirtioPCIBridge(aperture: pciMemory))
  let function = try hotplugFunction(HotplugBackend())
  #expect(bridge.install(function, slot: 1))
  func make(initialSlots: UInt32) throws -> TvmmMachineRuntime? {
    let events = try #require(
      TvmmX64Events(processorLimit: 4, bootProcessors: 2, initialPciSlots: initialSlots) {
        _, _ in true
      })
    return TvmmMachineRuntime(
      topology: try topology(cpus: 4, boot: 2), ram: GuestAperture(base: 0, length: 1 << 28),
      ecam: ecam, pciMemory: pciMemory, executable: [], bridge: bridge,
      bootCpus: [EventCpu(), EventCpu()], events: events)
  }
  #expect(try make(initialSlots: 1 << 1) != nil)
  #expect(try make(initialSlots: 0) == nil)
  #expect(try make(initialSlots: 1 << 2) == nil)
}

@Test func runtimeRefusesPciHotplugItHasNoEventsFor() throws {
  // No events: the machine has no firmware hot-plug control plane, so a
  // function installed anyway would be a device the guest cannot ever
  // learn about or eject. Refusal is what keeps visibility and population
  // the same fact.
  let plain = try #require(
    try runtime(cpus: 4, boot: 2, events: nil, bootCpus: [EventCpu(), EventCpu()]))
  let function = try hotplugFunction(HotplugBackend())
  #expect(!plain.installPciFunction(function, slot: 3))
  #expect(!plain.removePciFunction(slot: 3))
  #expect(plain.bridge.presentSlotMask == 0)
}

@Test func runtimeRefusesProcessorsItHasNoEventsFor() throws {
  // No events: an x64 machine has the processors it booted with.
  let plain = try #require(
    try runtime(cpus: 4, boot: 2, events: nil, bootCpus: [EventCpu(), EventCpu()]))
  #expect(!plain.installCpu(index: 2, backend: EventCpu()))

  // Events made for another machine.
  let narrow = try events(limit: 3, boot: 2, Messages())
  #expect(try runtime(cpus: 4, boot: 2, events: narrow, bootCpus: [EventCpu(), EventCpu()]) == nil)
  let ahead = try events(limit: 4, boot: 3, Messages())
  #expect(try runtime(cpus: 4, boot: 2, events: ahead, bootCpus: [EventCpu(), EventCpu()]) == nil)
}

// MARK: The tables

private func le(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  (0..<width).reduce(0) { $0 | UInt64(bytes[at + $1]) << (8 * UInt64($1)) }
}

private func contains(_ bytes: ArraySlice<UInt8>, _ pattern: [UInt8]) -> Bool {
  guard bytes.count >= pattern.count else { return false }
  return (bytes.startIndex...bytes.endIndex - pattern.count).contains {
    bytes[$0..<$0 + pattern.count].elementsEqual(pattern)
  }
}

@Test func x64AcpiWithEventsNamesTheIoApicAndTheProcessorsThatCanBeAdded() throws {
  let topology = try topology(cpus: 4, boot: 2)
  let power = try #require(TvmmX64PowerControl(sleepControlPort: 0x600, resetPort: 0x604))
  let base: UInt64 = 0xe_0000
  func compose(events: Bool) throws -> (bytes: [UInt8], madt: Range<Int>, dsdt: Range<Int>) {
    let acpi = try #require(
      TvmmX64Acpi.compose(
        base: base, capacity: 0x2_0000, topology: topology, ecam: ecam, pciMemory: pciMemory,
        power: power, events: events))
    let bytes = acpi.bytes
    let xsdt = Int(le(bytes, 24, 8) - base)
    var madt: Range<Int>?
    var dsdt: Range<Int>?
    for entry in stride(from: xsdt + 36, to: xsdt + Int(le(bytes, xsdt + 4, 4)), by: 8) {
      let at = Int(le(bytes, entry, 8) - base)
      let length = Int(le(bytes, at + 4, 4))
      #expect(bytes[at..<at + length].reduce(0, &+) == 0)
      switch String(decoding: bytes[at..<at + 4], as: UTF8.self) {
      case "APIC": madt = at..<at + length
      case "FACP":
        let block = Int(le(bytes, at + 140, 8) - base)
        dsdt = block..<block + Int(le(bytes, block + 4, 4))
      default: break
      }
    }
    return (bytes, try #require(madt), try #require(dsdt))
  }

  let with = try compose(events: true)
  #expect(with.bytes[with.dsdt].reduce(0, &+) == 0)
  var processors: [(uid: UInt8, apic: UInt8, flags: UInt64)] = []
  var ioApics: [(identifier: UInt8, address: UInt64, base: UInt64)] = []
  var entry = with.madt.lowerBound + 44
  while entry < with.madt.upperBound {
    switch with.bytes[entry] {
    case 0:
      processors.append((with.bytes[entry + 2], with.bytes[entry + 3], le(with.bytes, entry + 4, 4)))
    case 1:
      ioApics.append((with.bytes[entry + 2], le(with.bytes, entry + 4, 4), le(with.bytes, entry + 8, 4)))
    default: Issue.record("unexpected interrupt controller structure \(with.bytes[entry])")
    }
    entry += Int(with.bytes[entry + 1])
  }
  // One I/O APIC, where the machine decodes it, whose lines include the
  // event device's.
  #expect(ioApics.count == 1)
  #expect(ioApics.first?.address == TvmmX64Events.ioApic.base)
  #expect(ioApics.first?.identifier == TvmmX64Events.ioApicIdentifier)
  #expect(ioApics.first.map { Int($0.base) <= TvmmX64Events.eventLine } == true)
  #expect(processors.count == 4)
  for (index, processor) in processors.enumerated() {
    #expect(topology.identifier(index) == .x64ApicId(UInt32(processor.apic)))
    // Boot processors are enabled; the others only can be made so.
    #expect(processor.flags == (topology.isBootCpu(index) ? 1 : 2))
    // Its device carries the structure of the processor once it is there.
    #expect(
      contains(
        with.bytes[with.dsdt], [0, 8, processor.uid, processor.apic, 1, 0, 0, 0]))
  }
  #expect(contains(with.bytes[with.dsdt], Array("ACPI0013".utf8)))
  #expect(contains(with.bytes[with.dsdt], Array("ACPI0007".utf8)))
  for segment in ["PCIP", "PCIA", "PCIW", "EJRQ", "S00_", "S1F_", "_EJ0"] {
    #expect(contains(with.bytes[with.dsdt], Array(segment.utf8)))
  }

  // Without events the machine has neither, and its other processors do
  // not exist for the guest.
  let without = try compose(events: false)
  #expect(!contains(without.bytes[without.dsdt], Array("ACPI0013".utf8)))
  #expect(!contains(without.bytes[without.dsdt], Array("ACPI0007".utf8)))
  #expect(!contains(without.bytes[without.dsdt], Array("_EJ0".utf8)))
  entry = without.madt.lowerBound + 44
  var flags: [UInt64] = []
  while entry < without.madt.upperBound {
    #expect(without.bytes[entry] == 0)
    flags.append(le(without.bytes, entry + 4, 4))
    entry += Int(without.bytes[entry + 1])
  }
  #expect(flags == [1, 1, 0, 0])
}

/// Benchmark: adding a processor and the guest's handling of the event
/// cost the same on a machine that can have 4 processors and on one that
/// can have 250, and taking the stopped state costs the same after any
/// number of events.
@Test func processorEventCostDoesNotGrowWithTheProcessorsOfTheMachine() throws {
  func round(limit: Int) throws -> Duration {
    var best = Duration.seconds(1000)
    for _ in 0..<15 {
      let events = try events(limit: limit, boot: 1, Messages())
      route(events, vector: 0x41, destination: 0)
      let start = ContinuousClock.now
      for index in 1..<4 {
        #expect(events.addProcessor(index))
        #expect(handleEvent(events) == [index])
        #expect(events.stoppedState().count < 1024)
      }
      best = min(best, ContinuousClock.now - start)
    }
    return best
  }
  let small = try round(limit: 4)
  let large = try round(limit: 250)
  print("processor event, 3 adds: limit 4 \(small), limit 250 \(large)")
  #expect(large <= small * 3 + .milliseconds(2))
}
