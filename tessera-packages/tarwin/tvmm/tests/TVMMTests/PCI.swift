import Testing

@testable import TVMM

class QueueTestRAM: PinnedQueueMemory {
  var bytes = Array(repeating: UInt8(0), count: 4096)
  var writes: [UInt64] = []
  func load16Acquire(_ g: UInt64) -> UInt16 { UInt16(vword(bytes, Int(g), 2)) }
  func put(_ g: UInt64, _ v: UInt64, _ width: Int) {
    for n in 0..<width { bytes[Int(g) + n] = UInt8(truncatingIfNeeded: v >> (n * 8)) }
  }
  func store16Release(_ g: UInt64, _ v: UInt16) {
    writes.append(g)
    put(g, UInt64(v), 2)
  }
  func store32(_ g: UInt64, _ v: UInt32) {
    writes.append(g)
    put(g, UInt64(v), 4)
  }
  func read(_ g: UInt64, count: Int) -> [UInt8] { Array(bytes[Int(g)..<(Int(g) + count)]) }
  var fences = 0
  var onFence: (() -> Void)?
  func beforeNotificationCheck() {
    fences += 1
    onFence?()
  }
}

private final class DoorbellBackend: VirtioPCIBackend {
  let ram = GuestAperture(base: 0, length: 4096)
  var kicks: [Int] = []
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool { true }
  func setBusMaster(_ enabled: Bool) -> Bool { true }
  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    kicks.append(queue)
    return true
  }
  func readConfig(offset: Int, width: Int) -> UInt64? { nil }
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }
  func inject(message: UInt64, data: UInt32) -> Bool { true }
  func setINTx(asserted: Bool) {}
}

@Test func pciKickCompletesBlockReadAndPublishesThenInterrupts() throws {
  let aperture = GuestAperture(base: 0, length: 4096)
  let m = QueueTestRAM()
  var bus = try #require(PCICommon(features: 1 << 32, sizes: [8, 8], vectors: 3))
  var pins = 0
  func write(_ offset: Int, _ width: Int, _ val: UInt64) -> Bool {
    bus.write(
      offset: offset, width: width, value: val, ram: aperture,
      pin: { _, _ in
        pins += 1
        return true
      }, reset: { true }, validateFeatures: { _ in true })
  }
  #expect(write(20, 1, 1))
  #expect(write(20, 1, 3))
  #expect(write(0, 4, 1))
  #expect(bus.read(offset: 4, width: 4) == 1)
  #expect(write(8, 4, 1))
  #expect(write(12, 4, 1))
  #expect(write(20, 1, 11))
  #expect(write(24, 2, 4))
  #expect(write(32, 4, 32))
  #expect(write(36, 4, 0))
  #expect(write(40, 8, 64))
  #expect(write(48, 8, 256))
  #expect(!write(28, 2, 1))
  #expect(pins == 0)  // descriptor/available overlap
  #expect(write(40, 8, 128))
  #expect(write(28, 2, 1))
  #expect(pins == 1)
  #expect(!write(48, 8, 512))
  #expect(write(20, 1, 15))
  let config = BlockFeatures(
    capacity: 1, readOnly: true, flush: false, discard: false,
    zero: false, maxRanges: 0, maxSectors: 0, unmapZeroes: false)
  // First descriptor: read header (sector zero); second: 512-byte block and status.
  m.put(32, 512, 8)
  m.put(40, 16, 4)
  m.put(44, 1, 2)
  m.put(46, 1, 2)
  m.put(48, 1024, 8)
  m.put(56, 513, 4)
  m.put(60, 2, 2)
  m.put(130, 1, 2)
  var pump = QueuePump(slots: 4)
  var interrupts = 0
  let done = bus.notify(slot: 0, queue: 0) { _, q in
    pump.notify(
      q, in: aperture, eventIndex: false, memory: m,
      transfer: { segments in
        guard let command = gatherDeviceRequest(segments, { m.bytes[Int($0)] }),
          let reply = executeBlock(
            command, 513, config, { _, n in Array(repeating: 77, count: Int(n)) },
            { _, _ in false }, { false }, { _, _ in false }),
          scatterDeviceReply(segments, reply, { m.bytes[Int($0)] = $1 })
        else { return nil }
        return UInt64(reply.count)
      },
      interrupt: {
        #expect(m.load16Acquire(258) == 1 && m.fences == 1)
        interrupts += 1
      }) == .progress
  }
  #expect(done && interrupts == 1)
  #expect(m.writes == [260, 264, 258])
  #expect(vword(m.bytes, 264, 4) == 513 && m.bytes[1024] == 77 && m.bytes[1536] == 0)
  #expect(!bus.notify(slot: 1, queue: 0, service: { _, _ in true }))
  #expect(write(20, 1, 0))
  #expect(!bus.notify(slot: 0, queue: 0, service: { _, _ in true }))
}

@Test func maskedMessagesCoalesceAndFailedInjectionRetainsPending() throws {
  var msix = try #require(GuestMSIX(count: 65))
  var messages: [UInt32] = []
  func accept(_ address: UInt64, _ data: UInt32) -> Bool {
    #expect(address == 0x1_fee01000)
    messages.append(data)
    return true
  }
  let offset = 64 * 16
  #expect(msix.writeTable(offset: offset, value: 0xfee0_1000, inject: accept) == true)
  #expect(msix.writeTable(offset: offset + 4, value: 1, inject: accept) == true)
  #expect(msix.writeTable(offset: offset + 8, value: 33, inject: accept) == true)
  #expect(msix.control(enable: true, mask: true, inject: accept) == true)
  #expect(msix.signal(64, inject: accept) == true)
  #expect(msix.signal(64, inject: accept) == true)
  #expect(msix.control(enable: true, mask: false, inject: accept) == true)
  #expect(messages.isEmpty && msix.readPending(word: 1) == 1)
  #expect(msix.writeTable(offset: offset + 12, value: 0, inject: { _, _ in false }) == false)
  #expect(msix.readPending(word: 1) == 1)
  #expect(msix.control(enable: true, mask: false, inject: accept) == true)
  #expect(msix.readPending(word: 1) == 0 && messages == [33])
}

@Test func eventIndexPublishesKickThresholdAndRechecksAfterArming() throws {
  let ram = GuestAperture(base: 0, length: 4096)
  let m = QueueTestRAM()
  var bus = try #require(
    PCICommon(
      features: (1 << 32) | VirtioPCITransportFeature.eventIndex,
      sizes: [2], vectors: 0))
  func put(_ offset: Int, _ width: Int, _ value: UInt64) -> Bool {
    bus.write(
      offset: offset, width: width, value: value, ram: ram,
      pin: { _, _ in true }, reset: { true }, validateFeatures: { _ in true })
  }
  #expect(put(20, 1, 1))
  #expect(put(20, 1, 3))
  #expect(put(12, 4, 1 << 29))
  #expect(put(8, 4, 1))
  #expect(put(12, 4, 1))
  #expect(put(20, 1, 11))
  #expect(put(40, 8, 32))
  #expect(put(48, 8, 64))
  #expect(put(28, 2, 1))
  #expect(put(20, 1, 15))
  var pump = QueuePump(slots: 2)
  var interrupts = 0
  func kick() -> PumpResult {
    pump.notify(
      bus.queues[0], in: ram, eventIndex: true, memory: m, transfer: { _ in 0 },
      interrupt: { interrupts += 1 })
  }
  // Driver publishes while the device is enabling kicks.
  m.onFence = { if m.fences == 1 { m.put(34, 1, 2) } }
  #expect(kick() == .reschedule)
  #expect(kick() == .progress)
  #expect(m.load16Acquire(84) == 1 && interrupts == 1)
  #expect(kick() == .drained)
}

@Test func eventIndexBatchCompletionPublishesKickThresholdAndUsesInterruptThreshold() {
  let memory = QueueTestRAM()
  var layout = SplitQueueLayout(size: 4)
  layout.driver = 128
  layout.device = 256
  var pump = QueuePump(slots: 4)
  // The driver's used-event index already covers used index one, so the
  // completion arms the driver's kick threshold but does not interrupt.
  memory.put(140, 1, 2)
  pump.complete(layout, memory: memory, eventIndex: true, chains: [(head: 0, used: 0)])
  #expect(memory.load16Acquire(292) == 1)
  #expect(!pump.wantsInterrupt(layout, memory: memory, eventIndex: true, since: 0))
  // Moving the driver's threshold back across the completed index makes the
  // same publication require an interrupt.
  memory.put(140, 0, 2)
  #expect(pump.wantsInterrupt(layout, memory: memory, eventIndex: true, since: 0))
}

private func writeTestDescriptor(
  _ memory: QueueTestRAM, at: UInt64, address: UInt64, length: UInt64, flags: UInt64,
  next: UInt64 = 0
) {
  memory.put(at, address, 8)
  memory.put(at + 8, length, 4)
  memory.put(at + 12, flags, 2)
  memory.put(at + 14, next, 2)
}

@Test func indirectDescriptorTablesExpandAfterNormalPrefixes() throws {
  let ram = GuestAperture(base: 0, length: 4096)
  let memory = QueueTestRAM()
  // A normal readable prefix, then the indirect-table reference. The
  // reference's WRITE bit is architecturally ignored rather than making the
  // reference itself a writable payload descriptor.
  writeTestDescriptor(memory, at: 0, address: 1536, length: 8, flags: 1, next: 1)
  writeTestDescriptor(memory, at: 16, address: 1024, length: 48, flags: 4 | 2)
  writeTestDescriptor(memory, at: 1024, address: 1600, length: 8, flags: 1, next: 1)
  writeTestDescriptor(memory, at: 1040, address: 1664, length: 8, flags: 1 | 2, next: 2)
  writeTestDescriptor(memory, at: 1056, address: 1728, length: 4, flags: 2)
  let decoded = descriptorChain(
    8, 0, ram,
    indirectAllowed: true,
    readIndirect: { memory.read($0, count: $1) }
  ) { index in
    memory.read(UInt64(index * 16), count: 16)
  }
  guard case .success(let segments) = decoded else {
    Issue.record("indirect descriptor chain did not decode")
    return
  }
  #expect(
    segments == [
      Segment(address: 1536, length: 8, writable: false),
      Segment(address: 1600, length: 8, writable: false),
      Segment(address: 1664, length: 8, writable: true),
      Segment(address: 1728, length: 4, writable: true),
    ])
}

@Test func indirectDescriptorMalformedFormsBreakTheQueue() throws {
  let ram = GuestAperture(base: 0, length: 4096)

  func decode(
    indirectAllowed: Bool = true,
    indirectFlags: UInt64 = 0,
    referenceFlags: UInt64 = 4,
    referenceLength: UInt64 = 16,
    tableAddress: UInt64 = 1024
  ) -> Result<[Segment], QueueError> {
    let memory = QueueTestRAM()
    writeTestDescriptor(
      memory, at: 0, address: tableAddress, length: referenceLength, flags: referenceFlags)
    // An out-of-range table is never read; there is no descriptor to place.
    if tableAddress + 16 <= UInt64(memory.bytes.count) {
      writeTestDescriptor(memory, at: tableAddress, address: 1536, length: 8, flags: indirectFlags)
    }
    return descriptorChain(
      4, 0, ram,
      indirectAllowed: indirectAllowed,
      readIndirect: { memory.read($0, count: $1) }
    ) { index in
      memory.read(UInt64(index * 16), count: 16)
    }
  }

  func failed(_ error: QueueError, _ result: Result<[Segment], QueueError>) -> Bool {
    switch (result, error) {
    case (.failure(.invalidQueue), .invalidQueue),
      (.failure(.invalidDescriptor), .invalidDescriptor),
      (.failure(.invalidAddress), .invalidAddress),
      (.failure(.direction), .direction),
      (.failure(.invalidChain), .invalidChain):
      return true
    default:
      return false
    }
  }

  #expect(failed(.invalidDescriptor, decode(indirectAllowed: false)))
  #expect(failed(.invalidDescriptor, decode(referenceFlags: 4 | 1)))
  #expect(failed(.invalidDescriptor, decode(referenceLength: 24)))
  #expect(failed(.invalidAddress, decode(tableAddress: 4096 - 8)))
  #expect(failed(.invalidDescriptor, decode(indirectFlags: 4)))

  // Once a writable payload appears, a later readable payload violates the
  // chain direction even when the indirect reference sits between them.
  let memory = QueueTestRAM()
  writeTestDescriptor(memory, at: 0, address: 1536, length: 8, flags: 2 | 1, next: 1)
  writeTestDescriptor(memory, at: 16, address: 1024, length: 16, flags: 4)
  writeTestDescriptor(memory, at: 1024, address: 1600, length: 8, flags: 0)
  #expect(
    failed(
      .direction,
      descriptorChain(
        4, 0, ram,
        indirectAllowed: true,
        readIndirect: { memory.read($0, count: $1) }
      ) { index in
        memory.read(UInt64(index * 16), count: 16)
      }))

  // Every linked descriptor spends the queue-size budget, including the
  // indirect-table reference. The reference plus five payload descriptors
  // never completes as one chain in a four-entry queue.
  let longMemory = QueueTestRAM()
  writeTestDescriptor(longMemory, at: 0, address: 1024, length: 80, flags: 4)
  for index in 0..<5 {
    writeTestDescriptor(
      longMemory, at: 1024 + UInt64(index * 16), address: 1536 + UInt64(index * 16),
      length: 1, flags: index == 4 ? 0 : 1, next: UInt64(index + 1))
  }
  #expect(
    failed(
      .invalidChain,
      descriptorChain(
        4, 0, ram,
        indirectAllowed: true,
        readIndirect: { longMemory.read($0, count: $1) }
      ) { index in
        longMemory.read(UInt64(index * 16), count: 16)
      }))
}

@Test func descriptorChainsAllowExactlyThirtyTwoBitsOfPayloadButNoMore() {
  let ram = GuestAperture(base: 0, length: UInt64(1) << 33)

  func decode(secondLength: UInt64) -> Result<[Segment], QueueError> {
    let memory = QueueTestRAM()
    writeTestDescriptor(
      memory, at: 0, address: 4096, length: UInt64(UInt32.max), flags: 1, next: 1)
    writeTestDescriptor(memory, at: 16, address: 4096, length: secondLength, flags: 0)
    return descriptorChain(4, 0, ram) { index in
      memory.read(UInt64(index * 16), count: 16)
    }
  }

  if case .failure(let error) = decode(secondLength: 1) {
    Issue.record("2^32-byte descriptor chain failed: \(error)")
  }
  guard case .failure(.invalidChain) = decode(secondLength: 2) else {
    Issue.record("descriptor chain longer than 2^32 bytes was accepted")
    return
  }
}

@Test func indirectReferenceSpendsQueueSizeBudget() throws {
  let ram = GuestAperture(base: 0, length: 4096)

  func decode(entries: Int) -> Result<[Segment], QueueError> {
    let memory = QueueTestRAM()
    writeTestDescriptor(memory, at: 0, address: 1024, length: UInt64(entries * 16), flags: 4)
    for index in 0..<entries {
      writeTestDescriptor(
        memory, at: 1024 + UInt64(index * 16), address: 1536 + UInt64(index * 16),
        length: 1, flags: index + 1 == entries ? 0 : 1, next: UInt64(index + 1))
    }
    return descriptorChain(
      4, 0, ram,
      indirectAllowed: true,
      readIndirect: { memory.read($0, count: $1) }
    ) { index in
      memory.read(UInt64(index * 16), count: 16)
    }
  }

  // Three payload descriptors plus the one indirect reference exactly fill a
  // four-entry queue's descriptor budget; a fourth payload descriptor is one
  // over the architectural limit even though the table has room for it.
  if case .failure(let error) = decode(entries: 3) {
    Issue.record("queue-size boundary chain failed: \(error)")
  }
  guard case .failure(.invalidChain) = decode(entries: 4) else {
    Issue.record("overlong indirect chain was accepted")
    return
  }
}

@Test func pciTransportNegotiatesAndServicesIndirectDescriptors() throws {
  let ram = GuestAperture(base: 0, length: 4096)
  let memory = QueueTestRAM()
  var bus = try #require(
    PCICommon(
      features: (1 << 32) | VirtioPCITransportFeature.indirectDescriptors,
      sizes: [4], vectors: 1))
  #expect((bus.transport.offered & VirtioPCITransportFeature.indirectDescriptors) != 0)

  func write(_ offset: Int, _ width: Int, _ value: UInt64) -> Bool {
    bus.write(
      offset: offset, width: width, value: value, ram: ram,
      pin: { _, _ in true }, reset: { true }, validateFeatures: { _ in true })
  }
  #expect(write(20, 1, 1))
  #expect(write(20, 1, 3))
  #expect(write(12, 4, UInt64(1) << 28))
  #expect(write(8, 4, 1))
  #expect(write(12, 4, 1))
  #expect(write(20, 1, 11))
  #expect((bus.transport.accepted & VirtioPCITransportFeature.indirectDescriptors) != 0)
  #expect(write(32, 8, 32))
  #expect(write(40, 8, 128))
  #expect(write(48, 8, 256))
  #expect(write(28, 2, 1))
  #expect(write(20, 1, 15))

  writeTestDescriptor(memory, at: 32, address: 1024, length: 32, flags: 4)
  writeTestDescriptor(memory, at: 1024, address: 1536, length: 8, flags: 1, next: 1)
  writeTestDescriptor(memory, at: 1040, address: 1664, length: 8, flags: 2)
  memory.put(130, 1, 2)
  memory.put(132, 0, 2)

  var pump = QueuePump(slots: 4)
  var serviced: [[Segment]] = []
  var interrupts = 0
  let result = bus.notify(slot: 0, queue: 0) { _, layout in
    pump.notify(
      layout, in: ram, eventIndex: false,
      indirectDescriptors: (bus.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: memory,
      transfer: { segments in
        serviced.append(segments)
        return 0
      },
      interrupt: { interrupts += 1 }) == .progress
  }
  #expect(result)
  #expect(interrupts == 1)
  #expect(
    serviced == [
      [
        Segment(address: 1536, length: 8, writable: false),
        Segment(address: 1664, length: 8, writable: true),
      ]
    ])
  #expect(memory.load16Acquire(258) == 1)
  #expect(vword(memory.bytes, 260, 4) == 0)
}

@Test func pciNotificationDataUsesWideIdentityDoorbellsAndConfigData() throws {
  let backend = DoorbellBackend()
  let function = try #require(
    VirtioPCIFunction(
      device: 1, classCode: 0x010000,
      features: VirtioPCITransportFeature.version1
        | VirtioPCITransportFeature.standardRingFeatures,
      queues: [8, 8], vectors: 1, configLength: 0, backend: backend))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))

  // Before negotiation the notification-config field does not exist.
  #expect(put(22, 2, 1))
  #expect(bridge.read(address: base + 56, width: 2) == 0)
  #expect(put(20, 1, 1) && put(20, 1, 3))
  #expect(put(8, 4, 0) && put(12, 4, VirtioPCITransportFeature.standardRingFeatures & 0xffff_ffff))
  #expect(
    put(8, 4, 1)
      && put(12, 4, ((VirtioPCITransportFeature.standardRingFeatures >> 32) | 1)))
  #expect(put(20, 1, 11))
  #expect(function.common.transport.accepted & VirtioPCITransportFeature.inOrder != 0)

  // The trivial lawful config-data mapping is the queue index itself.
  #expect(bridge.read(address: base + 56, width: 2) == 1)
  #expect(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 128) && put(48, 8, 256))
  #expect(put(28, 2, 1) && put(20, 1, 15))

  // Once NOTIFICATION_DATA is accepted the doorbell is exactly 32 bits. Its
  // upper bits carry next_off/next_wrap; the queue identity remains the low
  // half and must still match the queue's notify address.
  #expect(!put(4096, 2, 0))
  #expect(!put(4096, 4, 1 | (1 << 16)))
  #expect(put(4096, 4, 0 | (1 << 16)))
  #expect(backend.kicks == [0])
  #expect(put(4096, 4, 0 | (1 << 16) | (1 << 31)))
  #expect(backend.kicks == [0, 0])
}

@Test func pciRingResetDiscardsOneQueuesStateAndPermitsReenable() throws {
  let aperture = GuestAperture(base: 0, length: 4096)
  var bus = try #require(
    PCICommon(
      features: VirtioPCITransportFeature.version1 | VirtioPCITransportFeature.ringReset,
      sizes: [8, 4], vectors: 2))
  var pins: [Int] = []
  var resets: [Int] = []
  var failReset = false
  func write(_ offset: Int, _ width: Int, _ value: UInt64) -> Bool {
    bus.write(
      offset: offset, width: width, value: value, ram: aperture,
      pin: { queue, _ in
        pins.append(queue)
        return true
      },
      reset: { true },
      validateFeatures: { _ in true },
      resetQueue: { queue in
        resets.append(queue)
        return !failReset
      })
  }

  // Before the feature is accepted the register is an inert zero: a write
  // cannot reset a queue through a transport that never negotiated bit 40.
  #expect(bus.read(offset: 58, width: 2) == 0)
  #expect(!write(58, 2, 1))
  #expect(write(20, 1, 1))
  #expect(write(20, 1, 3))
  #expect(write(0, 4, 1))
  #expect((bus.read(offset: 4, width: 4) ?? 0) & 0x101 == 0x101)
  #expect(write(8, 4, 1))
  #expect(write(12, 4, 0x101))  // VERSION_1 in bit 32 and RING_RESET in bit 40
  #expect(write(20, 1, 11))
  #expect(bus.transport.accepted & VirtioPCITransportFeature.ringReset != 0)
  #expect(bus.read(offset: 58, width: 2) == 0)

  // Enable both queues. Queue zero is deliberately smaller than its maximum;
  // queue reset returns size, placement and interrupt vector to the same
  // defaults initial queue discovery exposes.
  #expect(write(24, 2, 4))
  #expect(write(26, 2, 0))
  #expect(write(32, 8, 32))
  #expect(write(40, 8, 128))
  #expect(write(48, 8, 256))
  #expect(write(28, 2, 1))
  #expect(write(22, 2, 1))
  #expect(write(32, 8, 512))
  #expect(write(40, 8, 640))
  #expect(write(48, 8, 768))
  #expect(write(28, 2, 1))
  #expect(pins == [0, 1])
  #expect(write(20, 1, 15))

  // A backend failure is exact: no queue-enable or device-side ring state
  // changes. Once it succeeds, only the selected queue is disabled and reset;
  // the sibling queue remains live.
  #expect(write(22, 2, 0))
  failReset = true
  #expect(!write(58, 2, 1))
  #expect(bus.read(offset: 28, width: 2) == 1)
  failReset = false
  #expect(write(58, 2, 1))
  #expect(resets == [0, 0])
  #expect(bus.read(offset: 28, width: 2) == 0)
  #expect(bus.read(offset: 58, width: 2) == 0)
  #expect(bus.read(offset: 24, width: 2) == 8)
  #expect(bus.read(offset: 26, width: 2) == 0xffff)
  #expect(bus.read(offset: 32, width: 8) == 0)
  #expect(bus.read(offset: 40, width: 8) == 0)
  #expect(bus.read(offset: 48, width: 8) == 0)
  #expect(!bus.notify(slot: 0, queue: 0, service: { _, _ in true }))
  #expect(bus.notify(slot: 1, queue: 1, service: { _, _ in true }))

  // Re-enable is the initialization of one queue: the driver writes every
  // placement field again, optionally with different values. It is a fresh
  // pin because the backend dropped every position and retained chain of the
  // old queue epoch.
  #expect(write(24, 2, 4))
  #expect(write(32, 8, 1024))
  #expect(write(40, 8, 1152))
  #expect(write(48, 8, 1280))
  #expect(write(28, 2, 1))
  #expect(pins == [0, 1, 0])
  #expect(bus.notify(slot: 0, queue: 0, service: { _, _ in true }))

  // Resetting queue one does not disturb the re-enabled queue zero.
  #expect(write(22, 2, 1))
  #expect(write(58, 2, 1))
  #expect(resets == [0, 0, 1])
  #expect(bus.read(offset: 28, width: 2) == 0)
  #expect(write(22, 2, 0))
  #expect(bus.read(offset: 28, width: 2) == 1)
}
