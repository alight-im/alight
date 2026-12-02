import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinDevice
import TarwinGPU
import TarwinObject
import TarwinSyscall
import Testing

// The device bank (Tarwin.md sections 19 and 22) against the kernel's own
// providers for it. The register-range calls run over the kernel's handle
// table, job tree and hardware registry; for the calls whose kernel query is
// opaque outside its package the kernel's provider still decodes the words
// (arity, access, sizes) and the test supplies the answer of the locked
// query, which is what LibTessera has to decode.

/// The trap in front of any kernel provider.
struct ProviderGate<P: CallProvider>: NativeGate {
  let isa: CallISA
  var provider: P
  var entries = 0
  mutating func enter(number: UInt64, registers: CallRegisters) -> CallResult {
    entries += 1
    var scratch = [UInt64](repeating: 0, count: 16)
    let outcome = scratch.withUnsafeMutableBufferPointer { scratch in
      dispatchCall(
        isa: isa, savedPC: 0x1010, libraryCode: 0x1000..<0x2000, userRange: wholeUserRange,
        number: number, registers: registers, scratch: scratch, provider: &provider)
    }
    guard case .returned(let result) = outcome else { return CallResult(status: 90 | 1 << 32) }
    return result
  }
}

private struct NoTeardown: GroupTeardown {
  func maskInterrupts(group: UInt64) -> Bool { true }
  func revokeMaps(group: UInt64) -> Bool { true }
  func retireDma(group: UInt64) -> Bool { true }
  func reset(group: UInt64) -> Bool { true }
}

/// A driver process holding one slot with a register aperture and a
/// frame-buffer aperture, in the kernel's registry and handle table.
private final class RangeKernel: MmioCallContext {
  var process: ProcessExecution
  let tree: JobTree
  var registry: HardwareRegistry
  var inventory: SlotMmioInventory?
  var bindings: [SlotMmioRangeBinding] = []
  var mapped: [(base: UInt64, length: UInt64, cache: DeviceCache)] = []
  var slot = Handle.invalid
  static let registers = DeviceRange(base: 0x1_0000_0000, length: 0x4000)
  static let frames = DeviceRange(base: 0x1_0001_0000, length: 0x8000)

  init?() {
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
    let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
    let h = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 5)
    jobs.initialize(repeating: .init())
    members.initialize(repeating: .init())
    threads.initialize(repeating: .init())
    let ids = KoidSource()
    for (i, kind) in [
      TarwinKind.job, TarwinKind.process, TarwinKind.deviceSlot, TarwinKind.mmioRange,
      TarwinKind.mmioRange,
    ].enumerated() {
      (h + i).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: i == 0 ? 0 : h.pointee.koid, kind: kind, maximumRights: 0x7ff)!)
    }
    let limits = JobLimits(
      processes: 1, threadsPerProcess: 1, handlesPerProcess: 8, footprint: 1 << 20, cpuShare: 1,
      maxQos: 5, jetsamBand: 1, ioRank: 1, entitlements: 0, denials: 0, killOnClose: false)
    guard let tree = JobTree(jobs: jobs, members: members, root: h.pointee, limits: limits),
      let p = ProcessExecution(
        header: .init(h + 1), job: tree.root, tree: tree, slots: threads, cells: cells, salt: 77),
      var registry = HardwareRegistry(limit: 1)
    else { return nil }
    let device = HardwareDevice(
      location: .firmware(1), parent: nil, stable: .init(high: 7, low: 2), identity: 11,
      deviceClass: 0, group: 7,
      mmio: [
        MmioAperture(range: Self.registers, frameBuffer: false),
        MmioAperture(range: Self.frames, frameBuffer: true),
      ],
      wiredInterrupts: 0, powerStates: 1, wakeCapable: false)
    var teardown = NoTeardown()
    guard registry.stage([device], reason: .orderly), registry.commit(&teardown) else { return nil }
    self.process = consume p
    self.tree = consume tree
    self.registry = consume registry
    guard
      let lease = self.registry.assign(
        deviceRoot: true, node: 1, process: process.member.id, isolate: { _, _ in true })
    else { return nil }
    inventory = SlotMmioInventory(
      slot: UnsafePointer(h + 2), lease: lease, ranges: [UnsafePointer(h + 3), UnsafePointer(h + 4)])
    for index in 0..<2 {
      guard
        let binding = SlotMmioRangeBinding(
          range: UnsafePointer(h + 3 + index), lease: lease, node: 1, apertureIndex: index)
      else { return nil }
      bindings.append(binding)
    }
    let name = process.withHandlesWriter { table -> UInt64 in
      guard case .installed(let name) = table.install(UnsafePointer(h + 2), rights: 0x7ff) else {
        return 0
      }
      return name
    }
    guard name != 0 else { return nil }
    slot = Handle(raw: name)
  }

  func withLockedMmioRanges(_ query: SlotMmioRangesQuery) -> CallResult {
    query.issue(
      to: &process, tree: tree, registry: registry,
      lookup: { [self] header in inventory?.slot == header ? inventory : nil },
      copyOut: { address, bytes in poke(address, from: bytes) })
  }

  func withLockedMmioMap(_ query: SlotMmioMapQuery) -> CallResult {
    query.issue(
      to: &process, tree: tree, registry: registry, pageSize: 4096,
      lookup: { [self] header in bindings.first { $0.range == header } },
      mapNx: { [self] _, base, length, cache in
        mapped.append((base, length, cache))
        return .mapped(0x7000_0000 + UInt64(mapped.count) * 0x10_0000)
      })
  }
}

private var everyDeviceISA: [CallISA] { [.aarch64, .x64, .rv64] }

@Test func aSlotsRegisterRangesAreCountedHandedOutAndMapped() throws {
  for isa in everyDeviceISA {
    let kernel = try #require(RangeKernel())
    var tessera = LibTessera(gate: ProviderGate(isa: isa, provider: MmioCalls(kernel)))
    let none = UnsafeMutableBufferPointer<Handle>(start: nil, count: 0)
    #expect(
      try tessera.deviceSlotMmioRanges(kernel.slot, into: none)
        == DeviceInventory(total: 2, written: 0))

    var one = [Handle.invalid]
    let short = try one.withUnsafeMutableBufferPointer {
      try tessera.deviceSlotMmioRanges(kernel.slot, into: $0)
    }
    #expect(short == DeviceInventory(total: 2, written: 1))
    #expect(one[0].isValid)

    // A destination larger than a slot can ever fill is still accepted.
    var many = [Handle](repeating: .invalid, count: 40)
    let all = try many.withUnsafeMutableBufferPointer {
      try tessera.deviceSlotMmioRanges(kernel.slot, into: $0)
    }
    #expect(all == DeviceInventory(total: 2, written: 2))
    #expect(many[0].isValid && many[1].isValid && many[0] != many[1] && !many[2].isValid)

    let registers = try tessera.mmioRangeMap(many[0], offset: 0x1000, length: 0x2000)
    let frames = try tessera.mmioRangeMap(
      many[1], offset: 0, length: 0x8000, cache: .frameBuffer)
    #expect(registers != 0 && frames != 0 && registers != frames)
    #expect(kernel.mapped.count == 2)
    #expect(kernel.mapped[0].base == RangeKernel.registers.base + 0x1000)
    #expect(kernel.mapped[0].length == 0x2000 && kernel.mapped[0].cache == .register)
    #expect(kernel.mapped[1].base == RangeKernel.frames.base)
    #expect(kernel.mapped[1].cache == .frameBuffer)

    // Write-combining is refused for registers, a range past the aperture
    // and a slot name where a range is expected by the kernel.
    #expect(throws: TesseraError(.accessDenied, subsystem: .devices)) {
      try tessera.mmioRangeMap(many[0], offset: 0, length: 0x1000, cache: .frameBuffer)
    }
    #expect(throws: TesseraError(.invalidArgument, subsystem: .devices)) {
      try tessera.mmioRangeMap(many[0], offset: 0x3000, length: 0x2000)
    }
    #expect(throws: TesseraError(.wrongType, subsystem: .devices)) {
      try tessera.mmioRangeMap(kernel.slot, offset: 0, length: 0x1000)
    }
    #expect(throws: TesseraError(.invalidHandle, subsystem: .devices)) {
      try tessera.deviceSlotMmioRanges(Handle(raw: 0x77), into: none)
    }
    // An empty mapping never reaches the kernel.
    let entries = tessera.gate.entries
    #expect(throws: TesseraError(.invalidArgument)) {
      try tessera.mmioRangeMap(many[0], offset: 0, length: 0)
    }
    #expect(tessera.gate.entries == entries && kernel.mapped.count == 2)
  }
}

/// The kernel provider's context for DeviceRoot calls. It answers one fixed
/// record and records the words the provider decoded.
private final class DeviceRootKernel: DeviceRootCallContext {
  var asked: [[UInt64]] = []
  var eventKind = DeviceRootRecord.eventAddition
  var eventNode: UInt64 = 0
  var changeSecond: UInt64 = 1
  var mutateNode: ((inout [UInt64], Int) -> Void)?
  var mutateEvent: ((inout [UInt64]) -> Void)?

  private func writeNode(_ words: inout [UInt64], at base: Int) {
    words[base] = DeviceRootRecord.version
    words[base + 1] = 7
    words[base + 2] = 3
    words[base + 3] = DeviceRootRecord.locationFirmware
    words[base + 4] = 41
    words[base + 6] = 11
    words[base + 7] = 12
    words[base + 8] = 13
    words[base + 9] = 2
    words[base + 10] = 4
    words[base + 11] = 2
    words[base + 12] = 6
    words[base + 13] = 9
    words[base + 14] = DeviceRootRecord.deviceWakeCapable
    words[base + 15] = 0x42
    words[base + 16] = 0x1000
    words[base + 17] = 0x2000
    words[base + 18] = DeviceRootRecord.apertureFrameBuffer
    words[base + 19] = 0x4000
    words[base + 20] = 0x5000
    words[base + 21] = 0
  }

  private func write(_ words: [UInt64], to output: UInt64) -> CallResult {
    let copied = words.withUnsafeBytes { bytes in poke(output, from: bytes) }
    return copied ? CallResult() : CallResult(status: syscallStatus(12, 5))
  }

  func createSlot(root: UInt64, node: UInt64, driver: UInt64) -> CallResult {
    asked.append([root, node, driver])
    return CallResult(first: 0x99)
  }

  func change(root: UInt64, after: UInt64) -> CallResult {
    asked.append([root, after])
    return CallResult(detail: DeviceRootChangeQuery.changes, first: 9, second: changeSecond)
  }

  func snapshotNode(root: UInt64, revision: UInt64, index: UInt64, output: UInt64) -> CallResult {
    asked.append([root, revision, index, output])
    var words = [UInt64](repeating: 0, count: DeviceRootRecord.nodeWords)
    writeNode(&words, at: 0)
    mutateNode?(&words, 0)
    return write(words, to: output)
  }

  func changeEvent(root: UInt64, revision: UInt64, index: UInt64, output: UInt64) -> CallResult {
    asked.append([root, revision, index, output])
    var words = [UInt64](repeating: 0, count: DeviceRootRecord.eventWords)
    words[0] = eventKind
    words[1] = eventNode
    if eventKind == DeviceRootRecord.eventAddition { writeNode(&words, at: 2) }
    mutateEvent?(&words)
    return write(words, to: output)
  }
}

@Test func deviceRootCallsCarryTheirWordsAndDecodeTheirRecords() throws {
  for isa in everyDeviceISA {
    let kernel = DeviceRootKernel()
    var tessera = LibTessera(gate: ProviderGate(isa: isa, provider: DeviceRootCalls(kernel)))
    let root = Handle(raw: 0x31)
    let driver = Handle(raw: 0x32)
    let slot = try tessera.deviceRootCreateSlot(root, node: 7, driver: driver)
    #expect(slot == Handle(raw: 0x99))
    #expect(kernel.asked[0] == [root.raw, 7, driver.raw])

    let summary = try tessera.deviceRootChange(root)
    #expect(summary.kind == .changes && summary.revision == 9 && summary.count == 1)
    #expect(kernel.asked[1] == [root.raw, UInt64.max])

    let node = try tessera.deviceRootSnapshotNode(root, revision: 9, index: 2)
    #expect(node.id == 7 && node.parent == 3)
    #expect(node.location == .firmware(41))
    #expect(node.stableHigh == 11 && node.stableLow == 12 && node.identity == 13)
    #expect(node.deviceClass == 2 && node.revision == 0x42 && node.group == 4)
    #expect(node.mmio.count == 2)
    #expect(node.mmio[0] == DeviceRootAperture(base: 0x1000, length: 0x2000, frameBuffer: true))
    #expect(node.mmio[1] == DeviceRootAperture(base: 0x4000, length: 0x5000, frameBuffer: false))
    #expect(node.wiredInterrupts == 6 && node.powerStates == 9 && node.wakeCapable)

    let event = try tessera.deviceRootChangeEvent(root, revision: 9, index: 0)
    #expect(event == .addition(node))
    #expect(kernel.asked[2][0...2] == [root.raw, 9, 2])
    #expect(kernel.asked[3][0...2] == [root.raw, 9, 0])

    // A negative record index is rejected in the library and never enters.
    let entries = tessera.gate.entries
    #expect(throws: TesseraError(.invalidArgument)) {
      try tessera.deviceRootSnapshotNode(root, revision: 9, index: -1)
    }
    #expect(tessera.gate.entries == entries)
  }
}

@Test func deviceRootRecordsRejectOutOfRangeScalarsAndIgnoreReservedWords() throws {
  let kernel = DeviceRootKernel()
  var tessera = LibTessera(gate: ProviderGate(isa: .aarch64, provider: DeviceRootCalls(kernel)))
  let root = Handle(raw: 0x31)

  let corruptions: [(Int, UInt64)] = [
    (0, 2), // version
    (3, 9), // location kind
    (9, UInt64(UInt32.max) + 1), // class
    (11, 17), // aperture count
    (12, UInt64(Int.max) + 1), // wired interrupts
    (13, UInt64(UInt32.max) + 1), // power-state mask
    (15, UInt64(UInt8.max) + 1), // bus revision
  ]
  for (word, value) in corruptions {
    kernel.mutateNode = { words, base in words[base + word] = value }
    #expect(throws: TesseraError(.badState)) {
      try tessera.deviceRootSnapshotNode(root, revision: 9, index: 0)
    }
  }

  kernel.mutateNode = { words, base in
    words[base + 3] = DeviceRootRecord.locationPci
    words[base + 4] = UInt64(UInt16.max) + 1
  }
  #expect(throws: TesseraError(.badState)) {
    try tessera.deviceRootSnapshotNode(root, revision: 9, index: 0)
  }

  kernel.changeSecond = UInt64(Int.max) + 1
  #expect(throws: TesseraError(.badState)) {
    try tessera.deviceRootChange(root)
  }
  kernel.changeSecond = 1

  // Reserved location bits, unknown flag bits and aperture words outside the
  // count are not part of version 1's decoded facts. Ignoring them keeps the
  // reader compatible with additive uses of the fixed record shape.
  kernel.mutateNode = { words, base in
    words[base + 5] = 1
    words[base + 14] = 3
    words[base + 18] = 3
    words[base + 22] = 1
  }
  #expect(try tessera.deviceRootSnapshotNode(root, revision: 9, index: 0).mmio.count == 2)

  kernel.mutateNode = nil
  kernel.eventKind = DeviceRootRecord.eventOrderlyRemoval
  kernel.eventNode = 42
  kernel.mutateEvent = { words in words[2] = 1 }
  #expect(try tessera.deviceRootChangeEvent(root, revision: 9, index: 0) == .orderlyRemoval(node: 42))

  kernel.eventKind = DeviceRootRecord.eventAddition
  kernel.mutateEvent = { words in words[1] = 1 }
  let expected = try tessera.deviceRootSnapshotNode(root, revision: 9, index: 0)
  #expect(try tessera.deviceRootChangeEvent(root, revision: 9, index: 0) == .addition(expected))
}

/// The kernel's fence provider over a timeline the test keeps.
private final class Timeline: FenceCallContext {
  var value: UInt64 = 0
  var waits: [UInt64] = []
  let fence: UInt64 = 0x51
  func fenceCall(wait: Bool, name: UInt64, value target: UInt64) -> CallResult {
    guard name == fence else { return CallResult(status: syscallStatus(2, 5)) }
    if wait {
      waits.append(target)
      return target <= value ? CallResult() : CallResult(status: syscallStatus(70, 5))
    }
    guard target > value else { return CallResult(status: syscallStatus(1, 5)) }
    value = target
    return CallResult()
  }
}

@Test func aFenceIsSignalledAndWaitedThroughTheKernelsFenceCalls() throws {
  for isa in everyDeviceISA {
    let timeline = Timeline()
    var tessera = LibTessera(gate: ProviderGate(isa: isa, provider: FenceCalls(timeline)))
    let fence = Handle(raw: timeline.fence)
    try tessera.fenceSignal(fence, value: 9)
    try tessera.fenceWait(fence, value: 4)
    #expect(timeline.value == 9 && timeline.waits == [4])
    // A value behind the timeline advances nothing; a wait the driver's
    // loss ends says so; another name is no fence.
    #expect(throws: TesseraError(.invalidArgument, subsystem: .devices)) {
      try tessera.fenceSignal(fence, value: 9)
    }
    #expect(throws: TesseraError(.deviceLost, subsystem: .devices)) {
      try tessera.fenceWait(fence, value: 10)
    }
    #expect(throws: TesseraError(.invalidHandle, subsystem: .devices)) {
      try tessera.fenceWait(Handle(raw: 3), value: 1)
    }
  }
}

/// What a GPU driver's kernel context is asked by the providers of the
/// driver calls (decision GP-060): the words as the kernel decoded them.
private final class GpuDriverKernel: FenceDriverCallContext, DeviceMemoryCallContext,
  AddressReservationCallContext
{
  var asked: [[UInt64]] = []
  var answer = CallResult()
  func take(_ words: UInt64...) -> CallResult {
    asked.append(words)
    return answer
  }
  func createFence(slot: UInt64, memory: UInt64, offset: UInt64, initial: UInt64) -> CallResult {
    take(slot, memory, offset, initial)
  }
  func setCompletionThread(slot: UInt64, register: Bool) -> CallResult {
    take(slot, register ? 1 : 0)
  }
  func describeMemory(range: UInt64, client: UInt64, offset: UInt64, bytes: UInt64) -> CallResult {
    take(range, client, offset, bytes)
  }
  func releaseMemory(range: UInt64, memory: UInt64) -> CallResult { take(range, memory) }
  func mapMemory(range: UInt64, memory: UInt64, client: UInt64, writable: Bool) -> CallResult {
    take(range, memory, client, writable ? 1 : 0)
  }
  func unmapMemory(range: UInt64, mapping: UInt64) -> CallResult { take(range, mapping) }
  func reserveAddresses(slot: UInt64, client: UInt64, bytes: UInt64) -> CallResult {
    take(slot, client, bytes)
  }
  func releaseAddresses(slot: UInt64, client: UInt64, base: UInt64) -> CallResult {
    take(slot, client, base)
  }
}

@Test func aDriversAddressPlacementCallsReachTheKernelsProvider() throws {
  for isa in everyDeviceISA {
    let kernel = GpuDriverKernel()
    var tessera = LibTessera(
      gate: ProviderGate(isa: isa, provider: AddressReservationCalls(kernel)))
    let slot = Handle(raw: 0x21), client = Handle(raw: 0x24)
    kernel.answer = CallResult(first: 0x4000_0020_0000)
    #expect(
      try tessera.deviceSlotReserveAddresses(slot, client: client, length: 0x40_0000)
        == 0x4000_0020_0000)
    kernel.answer = CallResult()
    try tessera.deviceSlotReleaseAddresses(slot, client: client, base: 0x4000_0020_0000)
    #expect(kernel.asked == [[0x21, 0x24, 0x40_0000], [0x21, 0x24, 0x4000_0020_0000]])

    // The kernel's refusals come back as the Devices errors they are, and
    // a length that cannot exist is not sent.
    kernel.asked = []
    #expect(throws: TesseraError(.invalidArgument)) {
      _ = try tessera.deviceSlotReserveAddresses(slot, client: client, length: 0)
    }
    #expect(kernel.asked.isEmpty)
    kernel.answer = CallResult(status: syscallStatus(22, 5))
    #expect(throws: TesseraError(.busy, subsystem: .devices)) {
      _ = try tessera.deviceSlotReserveAddresses(slot, client: client, length: 0x20_0000)
    }
    kernel.answer = CallResult(status: syscallStatus(70, 5))
    #expect(throws: TesseraError(.deviceLost, subsystem: .devices)) {
      try tessera.deviceSlotReleaseAddresses(slot, client: client, base: 0x4000_0020_0000)
    }
  }
}

@Test func aDriversFenceAndDeviceMemoryCallsReachTheKernelsProviders() throws {
  for isa in everyDeviceISA {
    let kernel = GpuDriverKernel()
    let provider = CallProviderRouter(
      first: FenceDriverCalls(kernel), second: DeviceMemoryCalls(kernel))
    var tessera = LibTessera(gate: ProviderGate(isa: isa, provider: provider))
    let slot = Handle(raw: 0x21), memory = Handle(raw: 0x22), range = Handle(raw: 0x23)
    let client = Handle(raw: 0x24)

    kernel.answer = CallResult(first: 0x31)
    #expect(try tessera.fenceCreate(slot: slot, memory: memory, offset: 24, initial: 7).raw == 0x31)
    kernel.answer = CallResult()
    try tessera.deviceSlotSetCompletionThread(slot, registered: true)
    try tessera.deviceSlotSetCompletionThread(slot, registered: false)
    kernel.answer = CallResult(first: 5)
    #expect(try tessera.mmioRangeDescribeMemory(range, client: client, offset: 0x4000, length: 0x2000) == 5)
    kernel.answer = CallResult(first: 0x7000_0000, second: 9)
    #expect(
      try tessera.mmioRangeMapMemory(range, memory: 5, client: client, writable: false)
        == DeviceMemoryMapping(address: 0x7000_0000, mapping: 9))
    #expect(
      try tessera.mmioRangeMapMemory(range, memory: 5, client: client, writable: true).mapping == 9)
    kernel.answer = CallResult()
    try tessera.mmioRangeUnmapMemory(range, mapping: 9)
    try tessera.mmioRangeReleaseMemory(range, memory: 5)
    // The kernel saw each call's words in the order its provider decodes.
    #expect(
      kernel.asked == [
        [0x21, 0x22, 24, 7], [0x21, 1], [0x21, 0], [0x23, 0x24, 0x4000, 0x2000],
        [0x23, 5, 0x24, 0], [0x23, 5, 0x24, 1], [0x23, 9], [0x23, 5],
      ])

    // The kernel's refusals come back as the Devices errors they are, and
    // a span that cannot exist is not sent.
    kernel.asked = []
    kernel.answer = CallResult(status: syscallStatus(30, 5))
    #expect(throws: TesseraError(.outOfMemory, subsystem: .devices)) {
      _ = try tessera.mmioRangeDescribeMemory(range, client: client, offset: 0, length: 0x1000)
    }
    kernel.answer = CallResult(status: syscallStatus(22, 5))
    #expect(throws: TesseraError(.busy, subsystem: .devices)) {
      try tessera.mmioRangeUnmapMemory(range, mapping: 9)
    }
    kernel.answer = CallResult(status: syscallStatus(70, 5))
    #expect(throws: TesseraError(.deviceLost, subsystem: .devices)) {
      _ = try tessera.fenceCreate(slot: slot, memory: memory, offset: 0, initial: 0)
    }
    #expect(kernel.asked.count == 3)
    #expect(throws: TesseraError(.invalidArgument)) {
      _ = try tessera.mmioRangeDescribeMemory(range, client: client, offset: .max, length: 2)
    }
    #expect(kernel.asked.count == 3)
  }
}

/// The answer of the kernel's locked query for the calls whose query type is
/// opaque here. The kernel's provider has decoded and checked the words
/// before it asks.
private final class Answers: InterruptsCallContext, SlotDomainCallContext, DoorbellCallContext,
  DmaCreateContext, FirmwareCallContext
{
  var asked = 0
  var answer = CallResult()
  func take() -> CallResult {
    asked += 1
    return answer
  }
  func withLockedInterrupts(_ query: SlotInterruptsQuery) -> CallResult { take() }
  func withLockedVectorAllocation(_ query: SlotAllocateVectorsQuery) -> CallResult { take() }
  func withLockedCaller(_ query: SlotDomainQuery) -> CallResult { take() }
  func withLockedCaller(_ query: DoorbellGrantQuery) -> CallResult { take() }
  func withLockedCaller(_ query: DmaCreateQuery) -> CallResult { take() }
  func withLockedFirmwareCall(_ query: SlotFirmwareCallQuery) -> CallResult { take() }
}

@Test func slotInterruptDomainDmaDoorbellAndFirmwareCallsReachTheirProviders() throws {
  for isa in everyDeviceISA {
    let answers = Answers()
    let provider = CallProviderRouter(
      first: CallProviderRouter(
        first: InterruptsCalls(answers), second: SlotDomainCall(answers)),
      second: CallProviderRouter(
        first: CallProviderRouter(first: DoorbellGrantCall(answers), second: DmaCreateCall(answers)),
        second: FirmwareCalls(answers)))
    var tessera = LibTessera(gate: ProviderGate(isa: isa, provider: provider))
    let slot = Handle(raw: 0x21)
    var handles = [Handle](repeating: .invalid, count: 4)

    answers.answer = CallResult(first: 6, second: 4)
    let wired = try handles.withUnsafeMutableBufferPointer {
      try tessera.deviceSlotInterrupts(slot, into: $0)
    }
    #expect(wired == DeviceInventory(total: 6, written: 4) && answers.asked == 1)

    answers.answer = CallResult(first: 3, second: 3)
    let vectors = try handles.withUnsafeMutableBufferPointer {
      try tessera.deviceSlotAllocateVectors(slot, count: 3, into: $0)
    }
    #expect(vectors == 3 && answers.asked == 2)

    answers.answer = CallResult(first: 0x99)
    #expect(try tessera.deviceSlotIommuDomain(slot) == Handle(raw: 0x99))

    answers.answer = CallResult()
    try tessera.mmioRangeGrantDoorbell(Handle(raw: 0x31), to: Handle(raw: 0x41), offset: 0x40)

    answers.answer = CallResult(first: 0x55, second: 0x8000_0000)
    let buffer = try tessera.dmaBufferCreate(
      domain: Handle(raw: 0x99), memory: Handle(raw: 0x61), offset: 0x1000, length: 0x4000,
      access: .both)
    #expect(buffer == DmaBuffer(buffer: Handle(raw: 0x55), deviceAddress: 0x8000_0000))

    // Six words: the firmware call fills every argument register.
    answers.answer = CallResult(first: 2)
    var output: [UInt64] = [0, 0]
    let written = try [UInt64(1), 2, 3].withUnsafeBufferPointer { input in
      try output.withUnsafeMutableBufferPointer { output in
        try tessera.deviceSlotFirmwareCall(slot, service: 1, input: input, output: output)
      }
    }
    #expect(written == 2 && answers.asked == 6)

    // The kernel's refusal comes back typed.
    answers.answer = CallResult(status: syscallStatus(70, 5))
    #expect(throws: TesseraError(.deviceLost, subsystem: .devices)) {
      _ = try tessera.deviceSlotIommuDomain(slot)
    }

    // What can never succeed is refused before the kernel is entered.
    let entries = tessera.gate.entries
    #expect(throws: TesseraError(.invalidArgument)) {
      _ = try handles.withUnsafeMutableBufferPointer {
        try tessera.deviceSlotAllocateVectors(slot, count: 5, into: $0)
      }
    }
    #expect(throws: TesseraError(.invalidArgument)) {
      _ = try tessera.dmaBufferCreate(
        domain: Handle(raw: 0x99), memory: Handle(raw: 0x61), offset: 0, length: 0,
        access: .deviceRead)
    }
    #expect(tessera.gate.entries == entries)
  }
}

/// One function's configuration space with a single driver-writable byte.
private struct ConfigRegisters: SlotConfigSpace {
  var bytes = [UInt8](repeating: 0, count: 4096)
  static let writable: UInt32 = 0x80
  func policy(offset: UInt32, width: UInt32) -> ConfigPolicy {
    let open = offset == Self.writable && width == 1
    return ConfigPolicy(writable: open ? 0xff : 0, plainReadWrite: open)
  }
  mutating func read(offset: UInt32, width: UInt32) -> ConfigReply {
    var value: UInt32 = 0
    for index in 0..<Int(width) { value |= UInt32(bytes[Int(offset) + index]) << (8 * index) }
    return .value(value)
  }
  mutating func write(offset: UInt32, width: UInt32, value: UInt32) -> Bool {
    for index in 0..<Int(width) {
      bytes[Int(offset) + index] = UInt8(truncatingIfNeeded: value >> (8 * index))
    }
    return true
  }
}

private struct PowerRail: DevicePowerHardware {
  var state: TarwinDevice.DevicePowerState = .d0
  mutating func configurePowerDomain(for target: TarwinDevice.DevicePowerState)
    -> DeviceControlCompletion
  { .complete }
  mutating func writeBusPower(_ target: TarwinDevice.DevicePowerState) -> DeviceControlCompletion {
    state = target
    return .complete
  }
  mutating func readBusPower() -> DevicePowerRead { .state(state) }
}

private struct ResetLine: DeviceResetHardware {
  var started: [TarwinDevice.DeviceResetKind] = []
  mutating func startReset(_ kind: TarwinDevice.DeviceResetKind) -> DeviceControlCompletion {
    started.append(kind)
    return .complete
  }
  mutating func pollReset(_ kind: TarwinDevice.DeviceResetKind) -> DeviceControlCompletion {
    .complete
  }
}

/// A driver's slot and one of its interrupts in the kernel's handle table,
/// behind the kernel's configuration, power, reset and completion calls.
private final class SlotKernel: SlotConfigContext, SlotPowerContext, InterruptCallContext
{
  static let d0AndD3 =
    TarwinDevice.DevicePowerState.d0.bit | TarwinDevice.DevicePowerState.d3hot.bit
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let headers = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 2)
  var table: HandleTable
  let process: UInt64 = 7
  var slot = DeviceSlotState(group: 3)
  var config = ConfigRegisters()
  var power = DevicePowerController(supported: SlotKernel.d0AndD3)!
  var rail = PowerRail()
  var reset = DeviceResetController()
  var line = ResetLine()
  var delivered = false
  var completions = 0
  var full = Handle.invalid, readOnly = Handle.invalid, interrupt = Handle.invalid

  init?() {
    guard let table = HandleTable(storage: cells, salt: 91) else { return nil }
    self.table = consume table
    let ids = KoidSource()
    for (index, kind) in [TarwinKind.deviceSlot, TarwinKind.interrupt].enumerated() {
      (headers + index).initialize(
        to: ObjectHeader(source: ids, ownerJob: 1, kind: kind, maximumRights: 0x7ff)!)
    }
    guard case .installed(let full) = self.table.install(headers, rights: 516),
      case .installed(let readOnly) = self.table.install(headers, rights: 4),
      case .installed(let interrupt) = self.table.install(headers + 1, rights: 64),
      slot.assign(true, process, { _, _ in true })
    else { return nil }
    self.full = Handle(raw: full)
    self.readOnly = Handle(raw: readOnly)
    self.interrupt = Handle(raw: interrupt)
  }

  func pinCaller(_ visit: (UInt64, HandleReadView) -> PinResult) -> PinResult {
    visit(process, table.reader)
  }
  func retire(_ header: UnsafePointer<ObjectHeader>) {}
  func recordConfig(lease: GroupLease, payload: DeviceRecordingPayload) {}
  func withConfig(
    _ header: UnsafePointer<ObjectHeader>,
    _ visit: (GroupLease, DeviceSlotState, inout ConfigRegisters) -> ConfigReply
  ) -> ConfigReply {
    visit(GroupLease(node: 5, group: slot.group, process: process, epoch: 1), slot, &config)
  }
  func withPower(
    _ header: UnsafePointer<ObjectHeader>,
    _ visit: (UInt64, DeviceSlotState, UInt8, inout DevicePowerController, inout PowerRail)
      -> DeviceControlReply
  ) -> DeviceControlReply { visit(1, slot, SlotKernel.d0AndD3, &power, &rail) }
  func withLockedLine(_ object: UnsafePointer<ObjectHeader>, rearm: borrowing InterruptRearm)
    -> UInt32
  {
    guard delivered else { return 23 }
    delivered = false
    completions += 1
    return 0
  }
}

/// The same slot behind the reset call, whose hardware is another type.
private struct SlotResets: SlotResetContext {
  let kernel: SlotKernel
  func pinCaller(_ visit: (UInt64, HandleReadView) -> PinResult) -> PinResult {
    kernel.pinCaller(visit)
  }
  func retire(_ header: UnsafePointer<ObjectHeader>) {}
  func withReset(
    _ header: UnsafePointer<ObjectHeader>,
    _ visit: (UInt64, DeviceSlotState, inout DeviceResetController, inout ResetLine)
      -> DeviceControlReply
  ) -> DeviceControlReply { visit(1, kernel.slot, &kernel.reset, &kernel.line) }
}

@Test func aSlotsConfigurationPowerResetAndInterruptCompletionReachTheKernel() throws {
  for isa in everyDeviceISA {
    let kernel = try #require(SlotKernel())
    kernel.config.bytes[0] = 0x86
    kernel.config.bytes[1] = 0x80
    kernel.config.bytes[2] = 0x34
    kernel.config.bytes[3] = 0x12
    let provider = CallProviderRouter(
      first: CallProviderRouter(first: DeviceConfigCalls(kernel), second: DevicePowerCall(kernel)),
      second: CallProviderRouter(
        first: DeviceResetCall(SlotResets(kernel: kernel)), second: InterruptCompleteCall(kernel)))
    var tessera = LibTessera(gate: ProviderGate(isa: isa, provider: provider))

    // Every width reads the same little-endian registers.
    #expect(try tessera.deviceSlotConfigRead(kernel.readOnly, offset: 0, width: .doubleWord)
      == 0x1234_8086)
    #expect(try tessera.deviceSlotConfigRead(kernel.readOnly, offset: 2, width: .word) == 0x1234)
    #expect(try tessera.deviceSlotConfigRead(kernel.readOnly, offset: 1, width: .byte) == 0x80)

    // A write lands where the kernel's filter lets it and nowhere else.
    let open = UInt64(ConfigRegisters.writable)
    try tessera.deviceSlotConfigWrite(kernel.full, offset: open, width: .byte, value: 0x5a)
    #expect(try tessera.deviceSlotConfigRead(kernel.full, offset: open, width: .byte) == 0x5a)
    #expect(throws: TesseraError(.accessDenied, subsystem: .devices)) {
      try tessera.deviceSlotConfigWrite(kernel.full, offset: 4, width: .word, value: 7)
    }
    #expect(throws: TesseraError(.accessDenied, subsystem: .devices)) {
      try tessera.deviceSlotConfigWrite(kernel.readOnly, offset: open, width: .byte, value: 1)
    }
    #expect(kernel.config.bytes[4] == 0 && kernel.config.bytes[Int(open)] == 0x5a)
    // A misaligned access or one past the space is refused without a trap.
    var entries = tessera.gate.entries
    #expect(throws: TesseraError(.invalidArgument)) {
      _ = try tessera.deviceSlotConfigRead(kernel.full, offset: 3, width: .word)
    }
    #expect(throws: TesseraError(.invalidArgument)) {
      _ = try tessera.deviceSlotConfigRead(kernel.full, offset: 1 << 12, width: .byte)
    }
    #expect(tessera.gate.entries == entries)

    try tessera.deviceSlotSetPowerState(kernel.full, .d3hot)
    #expect(kernel.rail.state == .d3hot)
    try tessera.deviceSlotSetPowerState(kernel.full, .d0)
    #expect(kernel.rail.state == .d0)
    // A state the device lacks and a handle without Manage are the kernel's
    // to refuse.
    entries = tessera.gate.entries
    refused { try tessera.deviceSlotSetPowerState(kernel.full, .d2) }
    #expect(throws: TesseraError(.accessDenied, subsystem: .devices)) {
      try tessera.deviceSlotSetPowerState(kernel.readOnly, .d3hot)
    }
    #expect(tessera.gate.entries == entries + 2 && kernel.rail.state == .d0)

    try tessera.deviceSlotReset(kernel.full, .function)
    try tessera.deviceSlotReset(kernel.full, .bus)
    #expect(kernel.line.started == [.function, .bus])
    #expect(throws: TesseraError(.wrongType, subsystem: .devices)) {
      try tessera.deviceSlotReset(kernel.interrupt, .platform)
    }

    #expect(throws: TesseraError(.badState, subsystem: .devices)) {
      try tessera.interruptComplete(kernel.interrupt)
    }
    kernel.delivered = true
    try tessera.interruptComplete(kernel.interrupt)
    #expect(kernel.completions == 1)
    #expect(throws: TesseraError(.wrongType, subsystem: .devices)) {
      try tessera.interruptComplete(kernel.full)
    }
  }
}
