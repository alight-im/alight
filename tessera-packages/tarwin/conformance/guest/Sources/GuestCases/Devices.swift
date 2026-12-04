import GuestPlatform
import GuestSuite
import TarwinABI
import TarwinDevice
import TarwinIPC
import TarwinIoCompletion
import TarwinObject
import TarwinSyscall

// On-target cases for the Devices suite (Tarwin.md sections 19 and 34.1).
//
// `device.dma-isolation` runs the kernel's DMA path against a machine with a
// real translation unit and real bus-mastering devices: QEMU's `edu` test
// device copies between guest memory and a buffer of its own at whatever bus
// address its registers name, so it is a device that tries to reach memory,
// and the machine's IOMMU model decides what it gets. Nothing in the case
// models the unit or the device: the stream tables, context descriptors,
// translation tables, commands and event records are the ones the kernel's
// backend writes and the emulated hardware walks, and each DMA mapping is
// made by `dma_buffer_create` arriving through the system-call dispatcher.
//
// The machine must be started with a translation unit in front of the PCI
// host bridge and two `edu` functions (conformance/check-devices-guest.sh).

#if arch(arm64)

  // MARK: - Machine access

  /// Both register pages of the SMMUv3 unit. A wait is bounded by the
  /// machine's monotonic clock, counted from the write that started it.
  struct UnitRegisters: Smmuv3Registers {
    let base: UInt64
    private var deadline: UInt64 = 0
    init(base: UInt64) { self.base = base }
    private mutating func wrote() { deadline = guestBootNanoseconds() &+ 2_000_000_000 }
    func read32(_ offset: UInt32) -> UInt32 { guestRegisterRead32(base &+ UInt64(offset)) }
    func read64(_ offset: UInt32) -> UInt64 { guestRegisterRead64(base &+ UInt64(offset)) }
    mutating func write32(_ offset: UInt32, _ value: UInt32) {
      guestRegisterWrite32(base &+ UInt64(offset), value)
      wrote()
    }
    mutating func write64(_ offset: UInt32, _ value: UInt64) {
      guestRegisterWrite64(base &+ UInt64(offset), value)
      wrote()
    }
    func expired() -> Bool { guestBootNanoseconds() > deadline }
  }

  /// Structure memory for the unit: one zero-filled, page-aligned arena that
  /// stays the unit's until the machine powers off (a running unit's tables
  /// are never handed back). The image runs with physical addresses, so an
  /// arena address is what the unit dereferences.
  struct StructureMemory: Smmuv3Memory {
    private let base: UInt64, end: UInt64
    private var next: UInt64
    private(set) var storesOutside = 0

    init?(pages: Int) {
      let bytes = pages &* 4096
      let arena = UnsafeMutableRawPointer.allocate(byteCount: bytes, alignment: 4096)
      arena.initializeMemory(as: UInt8.self, repeating: 0, count: bytes)
      base = UInt64(UInt(bitPattern: arena))
      end = base &+ UInt64(bytes)
      next = base
    }
    mutating func allocate(pages: UInt32) -> UInt64? {
      let bytes = UInt64(pages) &* 4096
      guard pages != 0, bytes <= end &- next else { return nil }
      defer { next &+= bytes }
      return next
    }
    private func owned(_ physical: UInt64) -> Bool {
      physical & 7 == 0 && physical >= base && physical < next
    }
    func word(_ physical: UInt64) -> UInt64? {
      owned(physical) ? guestRegisterRead64(physical) : nil
    }
    mutating func publish(_ physical: UInt64, _ value: UInt64) -> Bool {
      guard owned(physical) else {
        storesOutside &+= 1
        return false
      }
      guestRegisterWrite64(physical, value)
      return true
    }
  }

  /// One device's translation state: its domain and its stream's binding.
  final class Isolation {
    var domain: Smmuv3Domain
    var binding: Smmuv3Binding
    init(domain: consuming Smmuv3Domain, binding: consuming Smmuv3Binding) {
      self.domain = domain
      self.binding = binding
    }
  }

  /// The machine's translation unit, driven through the kernel's backend.
  final class Translation {
    var registers: UnitRegisters
    var memory: StructureMemory
    let unit: Smmuv3Unit
    let machine: GuestDeviceMachine

    init?(machine: GuestDeviceMachine, allRequestersBlocked: Bool) {
      guard machine.translationUnitLength <= UInt64(UInt32.max), machine.requesterBase == 0,
        machine.streamBase == 0, machine.requesterCount == 0x1_0000,
        var memory = StructureMemory(pages: 96)
      else { return nil }
      var registers = UnitRegisters(base: machine.translationUnit)
      guard Smmuv3Unit.abortUntranslated(registers: &registers),
        let unit = Smmuv3Unit(
          registerBytes: UInt32(machine.translationUnitLength), streamBits: 16,
          registers: &registers, memory: &memory),
        unit.start(
          allRequestersBlocked: allRequestersBlocked, registers: &registers, memory: &memory)
      else { return nil }
      self.registers = registers
      self.memory = memory
      self.unit = unit
      self.machine = machine
    }

    /// A fresh domain for `stream`, observed by the unit before it returns.
    func isolate(stream: UInt32, asid: UInt16) -> Isolation? {
      guard
        let domain = Smmuv3Domain(asid: asid, substreamBits: 0, unit: unit, memory: &memory),
        var binding = domain.bind(stream: stream, ats: false, unit: unit, memory: &memory),
        binding.activate(unit: unit, memory: &memory, registers: &registers)
      else { return nil }
      return Isolation(domain: domain, binding: binding)
    }

    func map(
      _ isolation: Isolation, iova: UInt64, frame: UInt64, access: DmaAccess, readable: Bool
    ) -> Bool {
      isolation.domain.mapPage(
        iova: iova, frame: frame, access: access, memoryReadable: readable, memory: &memory)
    }
    func detach(_ isolation: Isolation, iova: UInt64, frame: UInt64) -> Bool {
      isolation.domain.detach(iova: iova, frame: frame, memory: &memory)
    }
    func drain(_ isolation: Isolation, iova: UInt64, frame: UInt64) -> Bool {
      isolation.domain.drainDetached(
        iova: iova, frame: frame, unit: unit, memory: &memory, registers: &registers)
    }
    func release(_ isolation: Isolation) -> Bool {
      isolation.binding.retire(
        requesterStoppedAndDrained: true, unit: unit, memory: &memory, registers: &registers)
    }
    func event() -> Smmuv3EventPoll { unit.nextEvent(registers: &registers, memory: &memory) }
  }

  // MARK: - The bus-mastering device

  private let eduIdentity: UInt32 = 0x11e8_1234
  private let eduBuffer: UInt64 = 0x4_0000  // the device's own 4 KiB buffer, in its address space
  private let eduDmaBits: UInt64 = 28  // bus addresses the device can drive
  /// Bytes of a transfer that is expected to be terminated. The unit records
  /// one event for each access the device makes, so a short transfer keeps
  /// every record of an attempt in the event queue.
  private let probe: UInt64 = 64

  fileprivate struct Edu {
    let configuration: UInt64
    let requester: UInt32
    var registers: UInt64 = 0

    private func config(_ offset: UInt64) -> UInt32 { guestRegisterRead32(configuration &+ offset) }
    var busMaster: Bool { config(4) & 4 != 0 }

    /// Sizes and places the first memory BAR at `address` and turns memory
    /// decoding on, bus mastering staying off. Nil when the BAR is not a
    /// 32-bit memory BAR that fits `limit`.
    mutating func place(at address: UInt64, limit: UInt64) -> UInt64? {
      guestRegisterWrite16(configuration &+ 4, 0)
      guestRegisterWrite32(configuration &+ 0x10, .max)
      let probe = config(0x10)
      guard probe & 0x7 == 0, probe & ~0xf != 0 else { return nil }
      let size = UInt64(~(probe & ~0xf) &+ 1)
      let base = (address &+ size &- 1) & ~(size &- 1)
      guard base &+ size <= limit, base >> 32 == 0 else { return nil }
      guestRegisterWrite32(configuration &+ 0x10, UInt32(base))
      guestRegisterWrite16(configuration &+ 4, 2)
      registers = base
      return base &+ size
    }
    func setBusMaster(_ on: Bool) { guestRegisterWrite16(configuration &+ 4, on ? 6 : 2) }

    /// The device answers as an `edu`: its identification register, and the
    /// liveness register that returns the complement of what was written.
    func alive() -> Bool {
      guard guestRegisterRead32(registers) & 0xff == 0xed else { return false }
      guestRegisterWrite32(registers &+ 4, 0x1234_5678)
      return guestRegisterRead32(registers &+ 4) == ~UInt32(0x1234_5678)
    }

    /// One DMA transfer of `bytes` between bus address `address` and the
    /// device's buffer. True once the device reports the transfer finished;
    /// whether it reached memory is for the caller to observe.
    func transfer(toMemory: Bool, address: UInt64, bytes: UInt64) -> Bool {
      guestRegisterWrite64(registers &+ 0x80, toMemory ? eduBuffer : address)
      guestRegisterWrite64(registers &+ 0x88, toMemory ? address : eduBuffer)
      guestRegisterWrite64(registers &+ 0x90, bytes)
      guestRegisterWrite64(registers &+ 0x98, toMemory ? 3 : 1)
      let deadline = guestBootNanoseconds() &+ 10_000_000_000
      while guestRegisterRead64(registers &+ 0x98) & 1 != 0 {
        if guestBootNanoseconds() > deadline { return false }
        guestRelax()
      }
      return true
    }
    var idle: Bool { guestRegisterRead64(registers &+ 0x98) & 1 == 0 }
  }

  // MARK: - Kernel state the DMA call runs against

  private func page(fill: UInt8) -> UInt64 {
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
    pointer.initializeMemory(as: UInt8.self, repeating: fill, count: 4096)
    return UInt64(UInt(bitPattern: pointer))
  }
  private func pages(_ count: Int) -> UInt64 {
    let pointer = UnsafeMutableRawPointer.allocate(byteCount: count &* 4096, alignment: 4096)
    pointer.initializeMemory(as: UInt8.self, repeating: 0, count: count &* 4096)
    return UInt64(UInt(bitPattern: pointer))
  }
  private func bytes(_ address: UInt64) -> UnsafeMutablePointer<UInt8> {
    UnsafeMutablePointer<UInt8>(bitPattern: UInt(address))!
  }
  /// A pattern no fill byte or zero page produces, different for each seed.
  private func pattern(_ address: UInt64, seed: UInt64) {
    var state = seed | 1
    let target = bytes(address)
    for index in 0..<4096 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      target[index] = UInt8(truncatingIfNeeded: state >> 24)
    }
  }
  private func same(_ left: UInt64, _ right: UInt64) -> Bool {
    let a = bytes(left), b = bytes(right)
    for index in 0..<4096 where a[index] != b[index] { return false }
    return true
  }
  private func samePrefix(_ left: UInt64, _ right: UInt64, _ count: UInt64) -> Bool {
    let a = bytes(left), b = bytes(right)
    for index in 0..<Int(count) where a[index] != b[index] { return false }
    return true
  }
  private func filled(_ address: UInt64, with value: UInt8) -> Bool {
    let a = bytes(address)
    for index in 0..<4096 where a[index] != value { return false }
    return true
  }

  private func header(
    _ ids: borrowing KoidSource, job: UInt64, kind: UInt32, rights: UInt64
  ) -> UnsafeMutablePointer<ObjectHeader>? {
    guard let value = ObjectHeader(source: ids, ownerJob: job, kind: kind, maximumRights: rights)
    else { return nil }
    let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    pointer.initialize(to: value)
    return pointer
  }

  /// The kernel services `dma_buffer_create` asks of the VM and the IOMMU:
  /// Memory objects resolved to their pinned frames, and the translation
  /// unit's tables.
  private final class DmaPlatform: DmaCallPlatform {
    struct Backing {
      let memory: UnsafePointer<ObjectHeader>
      let base: UInt64, bytes: UInt64
    }
    struct Installed {
      let domain: UInt64, iova: UInt64, frame: UInt64
    }
    let ids = KoidSource()
    let translation: Translation
    var memories: [Backing] = []
    var pins: [UInt64] = []  // frame of each pin's first page; 0 once released
    var installed: [Installed] = []
    var domains: [(koid: UInt64, isolation: Isolation)] = []
    var entropy: UInt64
    var quarantined = 0, buffersLive = 0

    init(translation: Translation) {
      self.translation = translation
      // The kernel draws IOVAs from its random source; the case needs only
      // that they are not chosen by the driver.
      entropy = guestBootNanoseconds() | 1
    }

    func size(of memory: UnsafePointer<ObjectHeader>) -> UInt64? {
      for backing in memories where backing.memory == memory { return backing.bytes }
      return nil
    }
    func randomWord() -> UInt64? {
      entropy ^= entropy << 13
      entropy ^= entropy >> 7
      entropy ^= entropy << 17
      return entropy
    }
    func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 {
      for backing in memories where backing.memory == memory {
        guard span.offset < backing.bytes, span.bytes <= backing.bytes &- span.offset else {
          return 0
        }
        pins.append(backing.base &+ span.offset)
        return UInt64(pins.count)
      }
      return 0
    }
    private func isolation(_ koid: UInt64) -> Isolation? {
      for domain in domains where domain.koid == koid { return domain.isolation }
      return nil
    }
    func mapPinned(
      domain: UInt64, address: UInt64, pin: UInt64, span: DmaSpan, memoryReadable: Bool
    ) -> Bool {
      guard let isolation = isolation(domain), pin != 0, pin <= UInt64(pins.count),
        pins[Int(pin &- 1)] != 0
      else { return false }
      var offset: UInt64 = 0
      while offset < span.bytes {
        let frame = pins[Int(pin &- 1)] &+ offset
        guard
          translation.map(
            isolation, iova: address &+ offset, frame: frame, access: span.access,
            readable: memoryReadable)
        else { return false }
        installed.append(Installed(domain: domain, iova: address &+ offset, frame: frame))
        offset &+= 4096
      }
      return true
    }
    func allocateBuffer(job: UInt64, domain: UInt64) -> UnsafePointer<ObjectHeader>? {
      guard let buffer = header(ids, job: job, kind: TarwinKind.dmaBuffer, rights: 512) else {
        return nil
      }
      buffersLive &+= 1
      return UnsafePointer(buffer)
    }
    func reclaimUnpublished(_ buffer: UnsafePointer<ObjectHeader>) { free(buffer) }
    func free(_ buffer: UnsafePointer<ObjectHeader>) {
      let pointer = UnsafeMutablePointer(mutating: buffer)
      pointer.deinitialize(count: 1)
      pointer.deallocate()
      buffersLive &-= 1
    }
    func quarantine(domain: UInt64, mapping: UInt64) { quarantined &+= 1 }
    func recordDmaMap(lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64) {}

    // Retirement, one step of `DmaRetirement` each. A step is all pages or
    // false; a false step leaves the mapping quarantined in the domain.
    private func each(
      _ domain: UInt64, _ base: UInt64, _ bytes: UInt64, _ step: (Isolation, UInt64, UInt64) -> Bool
    ) -> Bool {
      guard let isolation = isolation(domain) else { return false }
      var offset: UInt64 = 0
      while offset < bytes {
        var frame: UInt64 = 0
        for entry in installed where entry.domain == domain && entry.iova == base &+ offset {
          frame = entry.frame
        }
        guard frame != 0, step(isolation, base &+ offset, frame) else { return false }
        offset &+= 4096
      }
      return true
    }
    func detach(_ domain: UInt64, _ base: UInt64, _ bytes: UInt64) -> Bool {
      each(domain, base, bytes) { translation.detach($0, iova: $1, frame: $2) }
    }
    func invalidate(_ domain: UInt64, _ base: UInt64, _ bytes: UInt64) -> Bool {
      guard each(domain, base, bytes, { translation.drain($0, iova: $1, frame: $2) }) else {
        return false
      }
      var kept: [Installed] = []
      for entry in installed
      where !(entry.domain == domain && entry.iova >= base && entry.iova &- base < bytes) {
        kept.append(entry)
      }
      installed = kept
      return true
    }
    func releasePin(_ pin: UInt64) -> Bool {
      guard pin != 0, pin <= UInt64(pins.count), pins[Int(pin &- 1)] != 0 else { return false }
      pins[Int(pin &- 1)] = 0
      return true
    }
    var pinsHeld: Int {
      var held = 0
      for pin in pins where pin != 0 { held &+= 1 }
      return held
    }
  }

  private struct Teardown: GroupTeardown {
    func maskInterrupts(group: UInt64) -> Bool { true }
    func revokeMaps(group: UInt64) -> Bool { true }
    func retireDma(group: UInt64) -> Bool { true }
    func reset(group: UInt64) -> Bool { true }
  }

  /// The locked caller of `dma_buffer_create`: one driver process holding
  /// the slots of both devices, the registry, and each slot's domain.
  private final class Caller: DmaCreateContext {
    var process: ProcessExecution
    let tree: JobTree
    var registry: HardwareRegistry
    var first: SlotDomain, second: SlotDomain
    let firstBinding: SlotDomainBinding, secondBinding: SlotDomainBinding
    let firstDomain: UnsafePointer<ObjectHeader>, secondDomain: UnsafePointer<ObjectHeader>
    var platform: DmaPlatform

    init(
      process: consuming ProcessExecution, tree: consuming JobTree,
      registry: consuming HardwareRegistry, first: consuming SlotDomain,
      second: consuming SlotDomain, firstBinding: SlotDomainBinding,
      secondBinding: SlotDomainBinding, firstDomain: UnsafePointer<ObjectHeader>,
      secondDomain: UnsafePointer<ObjectHeader>, platform: DmaPlatform
    ) {
      self.process = process
      self.tree = tree
      self.registry = registry
      self.first = first
      self.second = second
      self.firstBinding = firstBinding
      self.secondBinding = secondBinding
      self.firstDomain = firstDomain
      self.secondDomain = secondDomain
      self.platform = platform
    }

    func withLockedCaller(_ query: DmaCreateQuery) -> CallResult {
      query.issue(to: &process, tree: tree, registry: registry, platform: &platform) {
        header, body in
        if header == firstDomain { return body(firstBinding, &first) }
        if header == secondDomain { return body(secondBinding, &second) }
        return CallResult(status: syscallStatus(70, 5))
      }
    }

    func install(_ object: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
      let result = process.withHandles(tree: tree) { $0.install(object, rights: rights) }
      if case .installed(let name)? = result { return name }
      return 0
    }

    /// Closing the last handle to a DmaBuffer runs its finalizer: the
    /// mapping is detached, invalidated and unpinned before this returns.
    func close(buffer name: UInt64) -> Bool {
      var retired = false
      let closed = process.withHandles(tree: tree) { table in
        table.close(name) { object in
          let platform = self.platform
          func retire(_ domain: inout SlotDomain) -> Bool {
            domain.retireBuffer(
              object.pointee, detach: platform.detach, invalidate: platform.invalidate,
              drainAtcs: { _, _, _ in true }, drainWrites: { _, _, _ in true },
              recordUnmap: { _, _ in }, releasePin: platform.releasePin)
          }
          retired = retire(&self.first) || retire(&self.second)
          if retired { platform.free(object) }
        }
      }
      return closed == true && retired
    }
  }

  /// `dma_buffer_create(domain, memory, offset, length, direction)` through
  /// the dispatcher, from the system library's code range.
  private func createBuffer(
    _ caller: Caller, domain: UInt64, memory: UInt64, offset: UInt64, bytes: UInt64,
    direction: UInt64
  ) -> CallResult {
    var provider = DmaCreateCall(caller)
    let scratch = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
    scratch.initialize(repeating: 0)
    defer { scratch.deallocate() }
    let isa = CallISA.aarch64
    switch dispatchCall(
      isa: isa, savedPC: 0x1000 &+ isa.instructionWidth, libraryCode: 0x1000..<0x2000,
      userRange: 0..<0, number: TarwinCall.dmaBufferCreate,
      registers: CallRegisters(domain, memory, offset, bytes, direction), scratch: scratch,
      provider: &provider)
    {
    case .returned(let result): return result
    default: return CallResult(status: .max)
    }
  }

  /// The test devices behind the machine's host bridge, found with the
  /// kernel's configuration-space walk.
  private struct Discovered {
    var devices: [Edu]
    let functions: Int, mastering: Int
  }
  private func discover(_ context: inout CaseContext, machine: GuestDeviceMachine) -> Discovered? {
    var scratch = PciWalkScratch()
    var found: [Edu] = []
    var others = 0
    var mastering = 0
    let walked = visitEcam(
      machine.firstBus, machine.lastBus, scratch: &scratch,
      read32: { guestRegisterRead32(machine.configuration &+ UInt64($0)) }
    ) { function in
      let offset =
        UInt64(function.bus &- machine.firstBus) << 20 | UInt64(function.device) << 15
        | UInt64(function.functionNumber) << 12
      let requester = function.bus << 8 | function.device << 3 | function.functionNumber
      let edu = Edu(configuration: machine.configuration &+ offset, requester: requester)
      if edu.busMaster { mastering &+= 1 }
      if function.identity == eduIdentity { found.append(edu) } else { others &+= 1 }
      return true
    }
    guard context.expect(walked, "the host bridge enumerated"),
      context.expect(found.count == 2, "two bus-mastering test devices are present")
    else { return nil }
    return Discovered(devices: found, functions: found.count &+ others, mastering: mastering)
  }

  // MARK: - device.dma-isolation

  /// Consumes every pending event record. Returns how many there were and
  /// whether each one was of `kind` on `stream` — and, for a fault inside a
  /// domain, named `address` and the direction.
  private func faults(
    _ translation: Translation, kind: Smmuv3EventKind, stream: UInt32, address: UInt64 = 0,
    write: Bool = false
  ) -> (count: Int, exact: Bool) {
    var count = 0
    var exact = true
    while true {
      switch translation.event() {
      case .empty: return (count, exact)
      case .event(let event, let lost):
        count &+= 1
        if lost || event.kind != kind || event.stream != stream { exact = false }
        if kind == .outsideDomain,
          event.address & ~4095 != address & ~4095 || event.write != write
        {
          exact = false
        }
      default:
        return (count &+ 1, false)
      }
      if count > 1024 { return (count, false) }
    }
  }

  private func dmaIsolation(_ context: inout CaseContext) {
    guard guestLowPowerPrepare() else { return context.fail("the machine has no boot clock") }
    guard let machine = guestDeviceMachine(unit: "arm,smmu-v3") else {
      return context.fail("the machine has no SMMUv3 in front of its PCI host bridge")
    }
    guard let bus = discover(&context, machine: machine) else { return }
    var found = bus.devices
    let mastering = bus.mastering
    guard context.expect(mastering == 0, "no function has bus mastering on before isolation")
    else { return }
    context.capture.row("functions", UInt64(bus.functions))

    // §19.4: the unit aborts untranslated traffic before anything is started.
    guard let translation = Translation(machine: machine, allRequestersBlocked: mastering == 0)
    else { return context.fail("the translation unit did not start") }
    var cursor = machine.windowBase &+ 0x10_0000
    let limit = machine.windowBase &+ machine.windowLength
    for index in 0..<2 {
      guard let next = found[index].place(at: cursor, limit: limit), found[index].alive() else {
        return context.fail("a test device did not answer at its assigned registers")
      }
      cursor = next
    }
    let a = found[0], b = found[1]

    // 1. A requester no domain is bound to reaches nothing: every transfer
    // is terminated and reported against its stream.
    let secret = page(fill: 0)
    pattern(secret, seed: 0x5ec2e7)
    let target = page(fill: 0xa5)
    a.setBusMaster(true)
    // The device drives 28 address bits; aim it at where the secret and the
    // target would be if nothing translated, and at a low address.
    let mask = (UInt64(1) << eduDmaBits) &- 1
    var unboundReported = true
    for address in [secret & mask, target & mask, 0x1_0000] as [UInt64] {
      guard a.transfer(toMemory: false, address: address, bytes: probe),
        a.transfer(toMemory: true, address: address, bytes: probe)
      else { return context.fail("the device did not finish a transfer") }
      let seen = faults(translation, kind: .unassigned, stream: a.requester)
      if seen.count < 2 || !seen.exact { unboundReported = false }
    }
    a.setBusMaster(false)
    context.expect(unboundReported, "an unbound requester's transfers are aborted and reported")
    context.expect(filled(target, with: 0xa5), "an unbound requester wrote nothing")

    // The kernel objects a driver holds: a process, the two slots with their
    // domains, and Memory objects.
    let platform = DmaPlatform(translation: translation)
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
    let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
    let entriesA = UnsafeMutableBufferPointer<DomainEntry>.allocate(capacity: 8)
    let entriesB = UnsafeMutableBufferPointer<DomainEntry>.allocate(capacity: 8)
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    threads.initialize(repeating: ThreadSlot())
    entriesA.initialize(repeating: .vacant)
    entriesB.initialize(repeating: .vacant)
    let limits = JobLimits(
      processes: 1, threadsPerProcess: 1, handlesPerProcess: 16, footprint: 1 << 20, cpuShare: 1,
      maxQos: 5, jetsamBand: 1, ioRank: 1, entitlements: 0, denials: 0, killOnClose: false)
    guard
      let root = ObjectHeader(
        source: platform.ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0x7ff),
      let tree = JobTree(jobs: jobs, members: members, root: root, limits: limits),
      let processHeader = header(
        platform.ids, job: tree.root.id, kind: TarwinKind.process, rights: 0x7ff),
      let process = ProcessExecution(
        header: UnsafePointer(processHeader), job: tree.root, tree: tree, slots: threads,
        cells: cells, salt: 19),
      let slotA = header(platform.ids, job: tree.root.id, kind: TarwinKind.deviceSlot, rights: 0x7ff),
      let slotB = header(platform.ids, job: tree.root.id, kind: TarwinKind.deviceSlot, rights: 0x7ff),
      let domainA = header(
        platform.ids, job: tree.root.id, kind: TarwinKind.iommuDomain, rights: 0x7ff),
      let domainB = header(
        platform.ids, job: tree.root.id, kind: TarwinKind.iommuDomain, rights: 0x7ff),
      let memoryA = header(platform.ids, job: tree.root.id, kind: TarwinKind.memory, rights: 0x7ff),
      let memoryB = header(platform.ids, job: tree.root.id, kind: TarwinKind.memory, rights: 0x7ff),
      let registryBytes = HardwareRegistry.storageBytes(limit: 2)
    else { return context.fail("the kernel objects could not be built") }
    let registryStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: registryBytes, alignment: 16)
    guard var registry = HardwareRegistry(limit: 2, storage: registryStorage) else {
      return context.fail("the hardware registry could not be built")
    }
    let devices = UnsafeMutableBufferPointer<HardwareDevice>.allocate(capacity: 2)
    for (index, edu) in [a, b].enumerated() {
      var apertures = MmioApertureList()
      apertures.append(
        MmioAperture(range: DeviceRange(base: edu.registers, length: 0x10_0000), frameBuffer: false))
      (devices.baseAddress! + index).initialize(
        to: HardwareDevice(
          location: .pci(segment: 0, requester: UInt16(edu.requester)), parent: nil,
          stable: StableDeviceID(high: 0x7465_7373, low: UInt64(edu.requester)),
          identity: UInt64(eduIdentity), deviceClass: 0x00ff00, group: UInt64(index &+ 1),
          mmio: apertures, wiredInterrupts: 0, powerStates: 1, wakeCapable: false))
    }
    var teardown = Teardown()
    guard
      registry.stage(
        UnsafeBufferPointer(devices), replaced: UnsafeBufferPointer(start: nil, count: 0),
        reason: .orderly), registry.commit(&teardown),
      let nodeA = registry.snapshotNode(at: 0), let nodeB = registry.snapshotNode(at: 1)
    else { return context.fail("the registry did not take the devices") }
    let owner = process.member.id

    // device_slot_assign isolates the group before the lease exists: the
    // stream is bound to a fresh domain and the unit has observed it.
    var isolations: [Isolation] = []
    func assign(_ node: RegistryNode, _ edu: Edu, asid: UInt16) -> GroupLease? {
      registry.assign(deviceRoot: true, node: node.id, process: owner) { _, _ in
        guard let isolation = translation.isolate(stream: edu.requester, asid: asid) else {
          return false
        }
        isolations.append(isolation)
        return true
      }
    }
    let first = nodeA.device.location == .pci(segment: 0, requester: UInt16(a.requester))
    guard let leaseA = assign(first ? nodeA : nodeB, a, asid: 1),
      let leaseB = assign(first ? nodeB : nodeA, b, asid: 2), isolations.count == 2
    else { return context.fail("a slot could not be assigned and isolated") }
    platform.domains = [
      (domainA.pointee.koid, isolations[0]), (domainB.pointee.koid, isolations[1]),
    ]
    // The aperture is what the device can drive, less the first pages.
    let aperture = DeviceRange(base: 0x1_0000, length: (UInt64(1) << eduDmaBits) &- 0x1_0000)
    let backingA = SlotDomain(
      group: leaseA.group, koid: domainA.pointee.koid, epoch: leaseA.epoch, aperture: aperture,
      page: 4096, storage: entriesA)
    let backingB = SlotDomain(
      group: leaseB.group, koid: domainB.pointee.koid, epoch: leaseB.epoch, aperture: aperture,
      page: 4096, storage: entriesB)
    guard
      let bindingA = SlotDomainBinding(
        slot: UnsafePointer(slotA), domain: UnsafePointer(domainA), lease: leaseA,
        backing: backingA),
      let bindingB = SlotDomainBinding(
        slot: UnsafePointer(slotB), domain: UnsafePointer(domainB), lease: leaseB,
        backing: backingB)
    else { return context.fail("a slot's domain record could not be built") }
    // Memory A: three pages (shared, echo, read-only). Memory B: one page.
    let baseA = pages(3)
    let baseB = pages(1)
    platform.memories = [
      .init(memory: UnsafePointer(memoryA), base: baseA, bytes: 3 &* 4096),
      .init(memory: UnsafePointer(memoryB), base: baseB, bytes: 4096),
    ]
    let caller = Caller(
      process: process, tree: tree, registry: registry, first: backingA, second: backingB,
      firstBinding: bindingA, secondBinding: bindingB, firstDomain: UnsafePointer(domainA),
      secondDomain: UnsafePointer(domainB), platform: platform)
    let handleA = caller.install(UnsafePointer(domainA), rights: TarwinRights.manage)
    let handleB = caller.install(UnsafePointer(domainB), rights: TarwinRights.manage)
    let both = caller.install(UnsafePointer(memoryA), rights: TarwinRights.read | TarwinRights.write)
    let readOnly = caller.install(UnsafePointer(memoryA), rights: TarwinRights.read)
    let writeOnly = caller.install(UnsafePointer(memoryA), rights: TarwinRights.write)
    let other = caller.install(UnsafePointer(memoryB), rights: TarwinRights.read | TarwinRights.write)
    guard handleA != 0, handleB != 0, both != 0, readOnly != 0, writeOnly != 0, other != 0 else {
      return context.fail("the driver's handles could not be installed")
    }
    a.setBusMaster(true)
    b.setBusMaster(true)

    // 2. What the domain maps is reachable, byte for byte, in both
    // directions, at an address the kernel chose.
    let began = guestBootNanoseconds()
    let shared = createBuffer(
      caller, domain: handleA, memory: both, offset: 0, bytes: 2 &* 4096, direction: 3)
    let mapNanoseconds = guestBootNanoseconds() &- began
    guard context.expect(shared.code == 0, "dma_buffer_create maps two pages for the device")
    else { return }
    let sharedIova = shared.second
    context.expect(
      sharedIova >= aperture.base && sharedIova &+ 2 &* 4096 <= aperture.base &+ aperture.length
        && sharedIova & 4095 == 0, "the kernel chose the bus address inside the device's aperture")
    pattern(baseA, seed: 0xd0a1)
    let echo = baseA &+ 4096
    guard a.transfer(toMemory: false, address: sharedIova, bytes: 4096),
      a.transfer(toMemory: true, address: sharedIova &+ 4096, bytes: 4096)
    else { return context.fail("the device did not finish a transfer") }
    context.expect(same(baseA, echo), "the device read and wrote its mapped pages exactly")
    context.expect(
      faults(translation, kind: .outsideDomain, stream: a.requester).count == 0,
      "mapped transfers raise no fault")

    // 3. Outside the mapping the device reaches nothing: a read returns no
    // memory contents, a write changes nothing, and the fault names the
    // stream, the address and the direction.
    var outside = sharedIova &+ 2 &* 4096
    if outside &+ 4096 > aperture.base &+ aperture.length { outside = sharedIova &- 4096 }
    var blocked = true
    var reported = true
    pattern(baseB, seed: 0x0b5e)
    for address in [outside, secret & mask, baseB & mask, 0x1000] as [UInt64] {
      // Prime the device's buffer with known bytes, try to read, echo out.
      pattern(baseA, seed: 0xbeef ^ address)
      guard a.transfer(toMemory: false, address: sharedIova, bytes: 4096),
        a.transfer(toMemory: false, address: address, bytes: probe)
      else { return context.fail("the device did not finish a transfer") }
      let read = faults(
        translation, kind: .outsideDomain, stream: a.requester, address: address, write: false)
      guard a.transfer(toMemory: true, address: sharedIova &+ 4096, bytes: 4096) else {
        return context.fail("the device did not finish a transfer")
      }
      if samePrefix(echo, secret, probe) || samePrefix(echo, baseB, probe) { blocked = false }
      guard a.transfer(toMemory: true, address: address, bytes: probe) else {
        return context.fail("the device did not finish a transfer")
      }
      let write = faults(
        translation, kind: .outsideDomain, stream: a.requester, address: address, write: true)
      if read.count == 0 || !read.exact || write.count == 0 || !write.exact { reported = false }
    }
    let secretIntact = page(fill: 0)
    pattern(secretIntact, seed: 0x5ec2e7)
    context.expect(blocked, "a read outside the mapping returns no memory contents")
    context.expect(same(secret, secretIntact), "a write outside the mapping changes nothing")
    pattern(secretIntact, seed: 0x0b5e)
    context.expect(same(baseB, secretIntact), "memory of another slot is unchanged")
    context.expect(filled(target, with: 0xa5), "unmapped memory is unchanged")
    context.expect(reported, "each fault names the stream, the address and the direction")

    // 4. The direction is enforced: a device-read mapping refuses device
    // writes, and the call refuses a direction the Memory handle lacks.
    let downward = createBuffer(
      caller, domain: handleA, memory: readOnly, offset: 2 &* 4096, bytes: 4096, direction: 1)
    guard context.expect(downward.code == 0, "a device-read mapping is created") else { return }
    let fixed = baseA &+ 2 &* 4096
    pattern(fixed, seed: 0x70f1)
    pattern(baseA, seed: 0x1111)
    guard a.transfer(toMemory: false, address: sharedIova, bytes: 4096),
      a.transfer(toMemory: true, address: downward.second, bytes: probe)
    else { return context.fail("the device did not finish a transfer") }
    let refusedWrite = faults(
      translation, kind: .outsideDomain, stream: a.requester, address: downward.second,
      write: true)
    let before = page(fill: 0)
    pattern(before, seed: 0x70f1)
    context.expect(same(fixed, before), "a device write through a device-read mapping is refused")
    context.expect(refusedWrite.count > 0 && refusedWrite.exact, "the refused write is reported")
    guard a.transfer(toMemory: false, address: downward.second, bytes: 4096),
      a.transfer(toMemory: true, address: sharedIova &+ 4096, bytes: 4096)
    else { return context.fail("the device did not finish a transfer") }
    context.expect(same(echo, fixed), "the device reads through its device-read mapping")
    let pinsBefore = platform.pinsHeld
    context.expect(
      createBuffer(
        caller, domain: handleA, memory: readOnly, offset: 0, bytes: 4096, direction: 2
      ).code == 4, "a device-write mapping of memory held read-only is denied")
    context.expect(
      createBuffer(
        caller, domain: handleA, memory: writeOnly, offset: 0, bytes: 4096, direction: 1
      ).code == 4, "a device-read mapping of memory held write-only is denied")
    // This unit has no write-only page encoding, so a device-write mapping
    // would let the device read: without read authority it is not made.
    let widened = createBuffer(
      caller, domain: handleA, memory: writeOnly, offset: 0, bytes: 4096, direction: 2)
    context.expect(
      widened.code != 0 && widened.first == 0,
      "a device-write mapping is not widened to device-readable")
    context.expect(platform.quarantined == 1, "the unfinished mapping is quarantined, not reused")
    context.expect(
      platform.pinsHeld == pinsBefore &+ 1, "the denied calls pinned nothing")

    // 5. Domains are separate: the other device reaches its own mapping and
    // nothing of this one's, at the same bus addresses.
    let foreign = createBuffer(
      caller, domain: handleB, memory: other, offset: 0, bytes: 4096, direction: 3)
    guard context.expect(foreign.code == 0, "the second slot maps its own page") else { return }
    pattern(baseB, seed: 0xb0b)
    pattern(baseA, seed: 0xa11ce)
    guard b.transfer(toMemory: false, address: sharedIova, bytes: probe) else {
      return context.fail("the device did not finish a transfer")
    }
    let crossRead = faults(
      translation, kind: .outsideDomain, stream: b.requester, address: sharedIova, write: false)
    guard b.transfer(toMemory: false, address: foreign.second, bytes: 4096),
      b.transfer(toMemory: true, address: sharedIova, bytes: probe)
    else { return context.fail("the device did not finish a transfer") }
    let crossWrite = faults(
      translation, kind: .outsideDomain, stream: b.requester, address: sharedIova, write: true)
    let expectedA = page(fill: 0)
    pattern(expectedA, seed: 0xa11ce)
    context.expect(same(baseA, expectedA), "the second device cannot write the first's mapping")
    context.expect(
      crossRead.count > 0 && crossRead.exact && crossWrite.count > 0 && crossWrite.exact,
      "the second device's attempts are reported against its own stream")
    guard a.transfer(toMemory: false, address: foreign.second, bytes: probe) else {
      return context.fail("the device did not finish a transfer")
    }
    let reverse = faults(
      translation, kind: .outsideDomain, stream: a.requester, address: foreign.second,
      write: false)
    guard a.transfer(toMemory: true, address: sharedIova &+ 4096, bytes: 4096) else {
      return context.fail("the device did not finish a transfer")
    }
    context.expect(
      reverse.count > 0 && reverse.exact && !samePrefix(echo, baseB, probe),
      "the first device cannot read the second's mapping")

    // 6. Unmapping is synchronous: when the last handle closes, the address
    // stops translating before the close returns, cached or not.
    guard a.transfer(toMemory: false, address: sharedIova, bytes: 4096) else {
      return context.fail("the device did not finish a transfer")
    }
    _ = faults(translation, kind: .outsideDomain, stream: a.requester)
    let pinsMapped = platform.pinsHeld
    let closing = guestBootNanoseconds()
    let closed = caller.close(buffer: shared.first)
    let unmapNanoseconds = guestBootNanoseconds() &- closing
    context.expect(closed, "closing the DmaBuffer retires its mapping")
    pattern(baseA, seed: 0xdead)
    let stale = page(fill: 0)
    pattern(stale, seed: 0xdead)
    guard a.transfer(toMemory: true, address: sharedIova, bytes: probe) else {
      return context.fail("the device did not finish a transfer")
    }
    let afterUnmap = faults(
      translation, kind: .outsideDomain, stream: a.requester, address: sharedIova, write: true)
    context.expect(same(baseA, stale), "the unmapped address no longer reaches the page")
    context.expect(afterUnmap.count > 0 && afterUnmap.exact, "the stale access faults")
    context.expect(platform.pinsHeld &+ 1 == pinsMapped, "the unmapped pages are unpinned")

    // 7. Revocation: once the slot's stream is retired the device is back
    // behind the fence, though its remaining mapping is still in the tables.
    a.setBusMaster(false)
    context.expect(a.idle, "the requester is stopped before its stream is retired")
    context.expect(translation.release(isolations[0]), "the stream's binding retires")
    a.setBusMaster(true)
    guard a.transfer(toMemory: false, address: downward.second, bytes: probe) else {
      return context.fail("the device did not finish a transfer")
    }
    let revoked = faults(translation, kind: .unassigned, stream: a.requester)
    a.setBusMaster(false)
    context.expect(revoked.count > 0 && revoked.exact, "a revoked requester is aborted again")
    guard b.transfer(toMemory: false, address: foreign.second, bytes: 4096),
      b.transfer(toMemory: true, address: foreign.second, bytes: 4096)
    else { return context.fail("the device did not finish a transfer") }
    context.expect(
      faults(translation, kind: .outsideDomain, stream: b.requester).count == 0,
      "the other slot's device keeps working")
    b.setBusMaster(false)

    context.expect(translation.memory.storesOutside == 0, "no table store left structure memory")
    context.capture.row("unit", "smmu-v3")
    context.capture.row("requesters", 2)
    context.capture.note("dma-buffer-create-nanoseconds", mapNanoseconds)
    context.capture.note("dma-buffer-close-nanoseconds", unmapNanoseconds)
  context.completeBehavior()
  }

  // MARK: - device.interrupts

  // `device.interrupts` runs §18.2 rule 1 on the machine's interrupt
  // controller: each test device's interrupt pin is a level-sensitive line
  // of the GICv3, the Interrupt objects reach the driver through
  // `DeviceSlot.interrupts`, the kernel's handler is what acknowledges a
  // taken interrupt, masks its line at the controller and posts to the port,
  // and `Interrupt.complete` arriving through the dispatcher is the only
  // thing that unmasks it. The image polls the processor's interrupt
  // interface instead of taking an exception, so what is shown is the
  // mask, post and unmask discipline on real controller state, not latency.

  extension Edu {
    var device: UInt32 { requester >> 3 & 31 }
    var interruptPin: UInt32 { guestRegisterRead32(configuration &+ 0x3c) >> 8 & 0xff }
    func raise() { guestRegisterWrite32(registers &+ 0x60, 1) }
    func lower() { guestRegisterWrite32(registers &+ 0x64, 1) }
    var raised: Bool { guestRegisterRead32(registers &+ 0x24) & 1 != 0 }
  }

  /// One completion port, found by its kernel object identifier.
  private struct OnePort: IoPorts, ~Copyable {
    let koid: UInt64
    var port: CompletionPort
    var references = 0, wakes = 0
    mutating func retainPort(_ name: UInt64) -> Bool {
      guard name == koid else { return false }
      references &+= 1
      return true
    }
    mutating func withLockedPort(_ name: UInt64, _ visit: (inout CompletionPort) -> Void) {
      if name == koid { visit(&port) }
    }
    mutating func wakePort(_ name: UInt64, count: Int) { wakes &+= count }
    mutating func releasePort(_ name: UInt64) { references &-= 1 }
  }

  /// One device's line: the controller input, the Interrupt object and the
  /// kernel's binding of it to the driver's port.
  private struct WiredLine: ~Copyable {
    let input: GuestDeviceLine
    let object: UnsafePointer<ObjectHeader>
    let lease: GroupLease
    var bound: BoundDriverInterrupt
    var masks = 0, unmasks = 0
  }

  /// The driver process and what the kernel keeps for its two slots: the
  /// caller of `DeviceSlot.interrupts` and `Interrupt.complete`, the
  /// interrupt entry, and the registry's teardown.
  private final class InterruptPlane: InterruptsCallContext, InterruptCallContext, GroupTeardown {
    var process: ProcessExecution
    let tree: JobTree
    var registry: HardwareRegistry
    let reader: HandleReadView
    var ports: OnePort
    var first: WiredLine, second: WiredLine
    let inventories: [SlotInterruptInventory]
    let names: UnsafeMutableBufferPointer<UInt64>
    var strays = 0, retired = 0

    init(
      process: consuming ProcessExecution, tree: consuming JobTree,
      registry: consuming HardwareRegistry, reader: HandleReadView, ports: consuming OnePort,
      first: consuming WiredLine, second: consuming WiredLine,
      inventories: [SlotInterruptInventory]
    ) {
      self.process = process
      self.tree = tree
      self.registry = registry
      self.reader = reader
      self.ports = ports
      self.first = first
      self.second = second
      self.inventories = inventories
      names = .allocate(capacity: maximumDeviceInterrupts)
      names.initialize(repeating: 0)
    }

    func withLockedInterrupts(_ query: SlotInterruptsQuery) -> CallResult {
      query.issue(
        to: &process, tree: tree, registry: registry,
        lookup: { header in
          for inventory in self.inventories where inventory.slot == header { return inventory }
          return nil
        }, names: names,
        copyOut: { address, bytes in
          // The image runs with physical addresses: the caller's buffer is
          // where it says it is.
          guard let target = UnsafeMutableRawPointer(bitPattern: UInt(address)) else {
            return false
          }
          target.copyMemory(from: bytes.baseAddress!, byteCount: bytes.count)
          return true
        })
    }
    func withLockedVectorAllocation(_ query: SlotAllocateVectorsQuery) -> CallResult {
      // These devices are driven through their wired pins.
      CallResult(status: syscallStatus(10, 5))
    }

    func pinCaller(_ visit: (UInt64, HandleReadView) -> PinResult) -> PinResult {
      visit(process.member.id, reader)
    }
    func retire(_ header: UnsafePointer<ObjectHeader>) { retired &+= 1 }
    func withLockedLine(_ object: UnsafePointer<ObjectHeader>, rearm: borrowing InterruptRearm)
      -> UInt32
    {
      func complete(_ line: inout WiredLine) -> UInt32 {
        // A slot that is no longer the lease's answers with its last state:
        // the binding itself reports the device as lost.
        guard
          let slot = registry.activeSlot(line.lease, process: line.lease.process, node: line.lease.node)
        else { return 70 }
        let input = line.input
        var unmasked = 0
        let code = rearm.apply(to: &line.bound, slot: slot, ports: &ports) {
          input.enable()
          unmasked &+= 1
        }
        line.unmasks &+= unmasked
        return code
      }
      if object == first.object { return complete(&first) }
      if object == second.object { return complete(&second) }
      return 70
    }

    /// Binds the line to the port and unmasks it at the controller.
    func activate(_ line: inout WiredLine) -> Bool {
      guard
        let slot = registry.activeSlot(line.lease, process: line.lease.process, node: line.lease.node)
      else { return false }
      let input = line.input
      var unmasked = 0
      let armed = line.bound.activate(slot: slot, ports: &ports) {
        input.enable()
        unmasked &+= 1
      }
      line.unmasks &+= unmasked
      return armed
    }

    /// The kernel's interrupt entry: whatever the processor's interface
    /// holds is acknowledged; a bound line is masked at the controller
    /// before the interrupt is ended, and its completion is posted. Returns
    /// how many interrupts were taken before `until` passed with none left.
    func service(for nanoseconds: UInt64) -> Int {
      let until = guestBootNanoseconds() &+ nanoseconds
      var taken = 0
      while true {
        guard let interrupt = guestDeviceInterruptTake() else {
          if guestBootNanoseconds() > until { return taken }
          guestRelax()
          continue
        }
        taken &+= 1
        let now = guestBootNanoseconds()
        func enter(_ line: inout WiredLine) {
          let input = line.input
          var masked = 0
          _ = line.bound.interrupt(at: now, ports: &ports) {
            input.disable()
            masked &+= 1
          }
          line.masks &+= masked
          // The entry never ends an interrupt whose line is still enabled:
          // a level-sensitive line would be taken again at once.
          if input.enabled { input.disable() }
        }
        if interrupt == first.input.interrupt {
          enter(&first)
        } else if interrupt == second.input.interrupt {
          enter(&second)
        } else {
          strays &+= 1
        }
        guestDeviceInterruptEnd(interrupt)
        if taken > 4096 { return taken }
      }
    }

    /// Takes interrupts until one is taken or the wait is over.
    func serviceOne(within nanoseconds: UInt64) -> Bool {
      let until = guestBootNanoseconds() &+ nanoseconds
      while guestBootNanoseconds() <= until {
        if service(for: 0) != 0 { return true }
      }
      return false
    }

    func packet() -> PortPacket? { ports.port.take() }

    // The registry's teardown: masking is this plane's, the rest has
    // nothing to do for a device with no mappings.
    func maskInterrupts(group: UInt64) -> Bool {
      func mask(_ line: inout WiredLine) -> Bool {
        let input = line.input
        return line.bound.revoke(at: guestBootNanoseconds(), ports: &ports) {
          input.disable()
          return !input.enabled
        }
      }
      if group == first.lease.group { return mask(&first) }
      if group == second.lease.group { return mask(&second) }
      return false
    }
    func revokeMaps(group: UInt64) -> Bool { true }
    func retireDma(group: UInt64) -> Bool { true }
    func reset(group: UInt64) -> Bool { true }
  }

  private func slotCall<P: CallProvider>(
    _ provider: inout P, _ number: UInt64, _ registers: CallRegisters
  ) -> CallResult {
    let scratch = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 8)
    scratch.initialize(repeating: 0)
    defer { scratch.deallocate() }
    let isa = CallISA.aarch64
    switch dispatchCall(
      isa: isa, savedPC: 0x1000 &+ isa.instructionWidth, libraryCode: 0x1000..<0x2000,
      userRange: 0..<0, number: number, registers: registers, scratch: scratch,
      provider: &provider)
    {
    case .returned(let result): return result
    default: return CallResult(status: .max)
    }
  }

  private func deviceInterrupts(_ context: inout CaseContext) {
    let quiet: UInt64 = 2_000_000  // long enough for a pending interrupt to be seen
    let wait: UInt64 = 2_000_000_000
    guard guestLowPowerPrepare() else {
      return context.fail("the machine has no boot clock or interrupt interface")
    }
    guard let machine = guestDeviceMachine(unit: "arm,smmu-v3") else {
      return context.fail("the machine has no PCI host bridge the case can read")
    }
    guard let bus = discover(&context, machine: machine) else { return }
    var found = bus.devices
    var cursor = machine.windowBase &+ 0x10_0000
    let limit = machine.windowBase &+ machine.windowLength
    for index in 0..<2 {
      guard let next = found[index].place(at: cursor, limit: limit), found[index].alive() else {
        return context.fail("a test device did not answer at its assigned registers")
      }
      cursor = next
      found[index].lower()
    }
    let a = found[0], b = found[1]
    guard let inputA = guestDeviceLine(device: a.device, pin: a.interruptPin),
      let inputB = guestDeviceLine(device: b.device, pin: b.interruptPin),
      context.expect(
        inputA.interrupt != inputB.interrupt, "the two devices have their own interrupt lines")
    else { return context.fail("the bridge does not route the devices' interrupt pins") }
    inputA.prepare()
    inputB.prepare()

    // The kernel objects: a driver process, two slots with one wired
    // interrupt each, and the port the driver binds them to.
    let ids = KoidSource()
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
    let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
    let packets = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 4)
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    threads.initialize(repeating: ThreadSlot())
    packets.initialize(repeating: PortSlot())
    let limits = JobLimits(
      processes: 1, threadsPerProcess: 1, handlesPerProcess: 16, footprint: 1 << 20, cpuShare: 1,
      maxQos: 5, jetsamBand: 1, ioRank: 1, entitlements: 0, denials: 0, killOnClose: false)
    guard
      let root = ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0x7ff),
      let tree = JobTree(jobs: jobs, members: members, root: root, limits: limits),
      let processHeader = header(ids, job: tree.root.id, kind: TarwinKind.process, rights: 0x7ff),
      var process = ProcessExecution(
        header: UnsafePointer(processHeader), job: tree.root, tree: tree, slots: threads,
        cells: cells, salt: 18),
      let slotA = header(ids, job: tree.root.id, kind: TarwinKind.deviceSlot, rights: 0x7ff),
      let slotB = header(ids, job: tree.root.id, kind: TarwinKind.deviceSlot, rights: 0x7ff),
      let objectA = header(ids, job: tree.root.id, kind: TarwinKind.interrupt, rights: 0x7ff),
      let objectB = header(ids, job: tree.root.id, kind: TarwinKind.interrupt, rights: 0x7ff),
      let portHeader = header(ids, job: tree.root.id, kind: TarwinKind.port, rights: 0x7ff),
      let port = CompletionPort(storage: packets),
      let registryBytes = HardwareRegistry.storageBytes(limit: 2)
    else { return context.fail("the kernel objects could not be built") }
    let registryStorage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: registryBytes, alignment: 16)
    guard var registry = HardwareRegistry(limit: 2, storage: registryStorage) else {
      return context.fail("the hardware registry could not be built")
    }
    let devices = UnsafeMutableBufferPointer<HardwareDevice>.allocate(capacity: 2)
    for (index, edu) in [a, b].enumerated() {
      var apertures = MmioApertureList()
      apertures.append(
        MmioAperture(range: DeviceRange(base: edu.registers, length: 0x10_0000), frameBuffer: false))
      (devices.baseAddress! + index).initialize(
        to: HardwareDevice(
          location: .pci(segment: 0, requester: UInt16(edu.requester)), parent: nil,
          stable: StableDeviceID(high: 0x7465_7373, low: UInt64(edu.requester)),
          identity: UInt64(eduIdentity), deviceClass: 0x00ff00, group: UInt64(index &+ 1),
          mmio: apertures, wiredInterrupts: 1, powerStates: 1, wakeCapable: false))
    }
    var noTeardown = Teardown()
    guard
      registry.stage(
        UnsafeBufferPointer(devices), replaced: UnsafeBufferPointer(start: nil, count: 0),
        reason: .orderly), registry.commit(&noTeardown),
      let nodeA = registry.snapshotNode(at: 0), let nodeB = registry.snapshotNode(at: 1)
    else { return context.fail("the registry did not take the devices") }
    let owner = process.member.id
    let firstIsA = nodeA.device.location == .pci(segment: 0, requester: UInt16(a.requester))
    guard
      let leaseA = registry.assign(
        deviceRoot: true, node: (firstIsA ? nodeA : nodeB).id, process: owner,
        isolate: { _, _ in true }),
      let leaseB = registry.assign(
        deviceRoot: true, node: (firstIsA ? nodeB : nodeA).id, process: owner,
        isolate: { _, _ in true }),
      let stateA = registry.activeSlot(leaseA, process: owner, node: leaseA.node),
      let stateB = registry.activeSlot(leaseB, process: owner, node: leaseB.node)
    else { return context.fail("a slot could not be assigned") }

    let listA = UnsafeMutableBufferPointer<UnsafePointer<ObjectHeader>>.allocate(capacity: 1)
    let listB = UnsafeMutableBufferPointer<UnsafePointer<ObjectHeader>>.allocate(capacity: 1)
    listA.initialize(repeating: UnsafePointer(objectA))
    listB.initialize(repeating: UnsafePointer(objectB))
    let sortScratch = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    sortScratch.initialize(repeating: 0)
    let portKoid = portHeader.pointee.koid
    let keyA: UInt64 = 0xa11c_e001, keyB: UInt64 = 0xb0b0_0002
    guard
      let inventoryA = SlotInterruptInventory(
        slot: UnsafePointer(slotA), lease: leaseA, interrupts: UnsafeBufferPointer(listA),
        scratch: sortScratch),
      let inventoryB = SlotInterruptInventory(
        slot: UnsafePointer(slotB), lease: leaseB, interrupts: UnsafeBufferPointer(listB),
        scratch: sortScratch),
      let boundA = BoundDriverInterrupt(
        object: objectA.pointee.koid, slot: stateA, vector: inputA.interrupt, port: portKoid,
        key: keyA),
      let boundB = BoundDriverInterrupt(
        object: objectB.pointee.koid, slot: stateB, vector: inputB.interrupt, port: portKoid,
        key: keyB)
    else { return context.fail("the interrupt objects could not be bound") }
    func install(_ object: UnsafeMutablePointer<ObjectHeader>, _ rights: UInt64) -> UInt64 {
      let result = process.withHandles(tree: tree) { $0.install(UnsafePointer(object), rights: rights) }
      if case .installed(let name)? = result { return name }
      return 0
    }
    let handleA = install(slotA, 512), handleB = install(slotB, 512)
    guard handleA != 0, handleB != 0, let reader = process.withHandles(tree: tree, { $0.reader })
    else { return context.fail("the slot handles could not be installed") }
    let plane = InterruptPlane(
      process: process, tree: tree, registry: registry, reader: reader,
      ports: OnePort(koid: portKoid, port: port),
      first: WiredLine(input: inputA, object: UnsafePointer(objectA), lease: leaseA, bound: boundA),
      second: WiredLine(input: inputB, object: UnsafePointer(objectB), lease: leaseB, bound: boundB),
      inventories: [inventoryA, inventoryB])
    var slots = InterruptsCalls(plane)
    var completion = InterruptCompleteCall(plane)
    func interrupts(_ slot: UInt64, _ output: UInt64, _ capacity: UInt64) -> CallResult {
      slotCall(&slots, TarwinCall.deviceSlotInterrupts, CallRegisters(slot, output, capacity))
    }
    func complete(_ interrupt: UInt64) -> UInt32 {
      slotCall(&completion, TarwinCall.interruptComplete, CallRegisters(interrupt)).code
    }

    // 1. The driver learns its interrupts from its slot, and only those.
    let out = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 4)
    out.initialize(repeating: 0)
    let outAddress = UInt64(UInt(bitPattern: out.baseAddress!))
    let counted = interrupts(handleA, 0, 0)
    context.expect(
      counted.code == 0 && counted.first == 1 && counted.second == 0,
      "the slot reports one wired interrupt")
    let listedA = interrupts(handleA, outAddress, 4)
    let irqA = out[0]
    out[0] = 0
    let listedB = interrupts(handleB, outAddress, 4)
    let irqB = out[0]
    guard
      context.expect(
        listedA.code == 0 && listedA.second == 1 && listedB.code == 0 && listedB.second == 1
          && irqA != 0 && irqB != 0 && irqA != irqB && out[1] == 0,
        "each slot hands its driver one Interrupt handle")
    else { return }
    context.expect(interrupts(irqA, outAddress, 4).code == 3, "an Interrupt handle is not a slot")

    // 2. Before the driver binds its interrupt the line is masked: a device
    // that asserts it reaches nobody.
    a.raise()
    context.expect(a.raised, "the device asserts its interrupt")
    context.expect(plane.service(for: quiet) == 0, "an unbound line delivers nothing")
    context.expect(plane.packet() == nil, "nothing is posted for an unbound line")
    context.expect(complete(irqA) == 23, "an interrupt that was not delivered cannot be completed")

    // 3. Binding unmasks; the pending interrupt is taken, its line masked
    // and one completion posted to the driver's port under its key.
    context.expect(plane.activate(&plane.first), "the interrupt binds to the driver's port")
    context.expect(plane.activate(&plane.second), "the second interrupt binds to the same port")
    let began = guestBootNanoseconds()
    context.expect(plane.serviceOne(within: wait), "the asserted line is delivered once bound")
    let firstNanoseconds = guestBootNanoseconds() &- began
    context.expect(!inputA.enabled, "the handler masked the line at the controller")
    let delivered = plane.packet()
    context.expect(
      delivered?.key == keyA && delivered?.kind == 11 && delivered?.error == 0
        && delivered?.result0 == UInt64(inputA.interrupt),
      "the completion names the driver's key and the interrupt")
    context.expect(plane.packet() == nil, "one interrupt posts one completion")

    // 4. Until Interrupt.complete the device may keep asserting: nothing
    // more is taken and nothing more is posted.
    context.expect(a.raised, "the device still asserts its interrupt")
    context.expect(plane.service(for: quiet) == 0, "a delivered line stays masked")
    context.expect(plane.packet() == nil, "a masked line posts nothing")
    // Completing without quieting the device: the unmask lets the line
    // interrupt again, once.
    context.expect(complete(irqA) == 0, "Interrupt.complete is accepted from the slot's driver")
    context.expect(complete(irqA) == 23, "a second completion of one delivery is refused")
    context.expect(plane.serviceOne(within: wait), "a device left asserting interrupts again")
    context.expect(plane.packet()?.key == keyA, "the repeat is posted to the same binding")
    a.lower()
    context.expect(complete(irqA) == 0, "the driver completes after quieting the device")
    context.expect(inputA.enabled, "Interrupt.complete unmasked the line")
    context.expect(plane.service(for: quiet) == 0, "a quiet device interrupts nobody")
    context.expect(complete(0) == 2, "a handle that names nothing is refused")
    context.expect(complete(handleA) == 3, "a slot handle is not an Interrupt")

    // 5. Lines are separate: each device's interrupt reaches its own
    // binding, also when both are asserted together.
    b.raise()
    context.expect(plane.serviceOne(within: wait), "the second device interrupts")
    context.expect(plane.packet()?.key == keyB, "it is posted under the second binding's key")
    context.expect(inputA.enabled && !inputB.enabled, "only the delivered line is masked")
    context.expect(complete(irqA) == 23, "the other slot's interrupt has nothing to complete")
    b.lower()
    context.expect(complete(irqB) == 0, "the second driver completes its interrupt")
    a.raise()
    b.raise()
    // One pass of the entry may take both, or one each over two passes.
    var both = 0
    let bothUntil = guestBootNanoseconds() &+ wait
    while both < 2, guestBootNanoseconds() <= bothUntil { both &+= plane.service(for: 0) }
    let one = plane.packet(), two = plane.packet()
    context.expect(
      both == 2 && one != nil && two != nil && one?.key != two?.key
        && (one?.key == keyA || one?.key == keyB) && (two?.key == keyA || two?.key == keyB),
      "two lines asserted together post one completion each")
    a.lower()
    b.lower()
    context.expect(complete(irqA) == 0 && complete(irqB) == 0, "both are completed")

    // 6. Many rounds: every assertion is one mask, one completion and one
    // unmask, never more and never fewer.
    let rounds = 1000
    var exact = 0
    let masksBefore = plane.first.masks, unmasksBefore = plane.first.unmasks
    let loopBegan = guestBootNanoseconds()
    for _ in 0..<rounds {
      a.raise()
      guard plane.serviceOne(within: wait), let packet = plane.packet(), packet.key == keyA,
        plane.packet() == nil
      else { break }
      a.lower()
      guard complete(irqA) == 0 else { break }
      exact &+= 1
    }
    let loopNanoseconds = guestBootNanoseconds() &- loopBegan
    context.expect(exact == rounds, "every round delivers exactly one completion")
    context.expect(
      plane.first.masks &- masksBefore == rounds && plane.first.unmasks &- unmasksBefore == rounds,
      "every round masks once and unmasks once")
    context.expect(plane.service(for: quiet) == 0, "no interrupt is left over")

    // 7. Revocation: the slot's teardown masks the line and ends the
    // binding's outstanding wait; the device can no longer interrupt, and
    // the other slot is untouched.
    var teardown = plane
    context.expect(
      plane.registry.revoke(leaseA, deviceRoot: true, provider: &teardown), "the slot is revoked")
    let ended = plane.packet()
    context.expect(
      ended?.key == keyA && ended?.error == 70, "the binding's wait ends with the device lost")
    context.expect(!inputA.enabled, "revocation masked the line")
    a.raise()
    context.expect(plane.service(for: quiet) == 0, "a revoked line delivers nothing")
    context.expect(plane.packet() == nil, "a revoked line posts nothing")
    context.expect(complete(irqA) == 70, "completing a revoked interrupt reports the device lost")
    context.expect(!inputA.enabled, "a refused completion unmasks nothing")
    a.lower()
    b.raise()
    context.expect(plane.serviceOne(within: wait), "the other slot's device still interrupts")
    context.expect(plane.packet()?.key == keyB, "and reaches its own binding")
    b.lower()
    context.expect(complete(irqB) == 0, "the other slot's driver still completes")
    inputB.disable()

    context.expect(plane.strays == 0, "no interrupt arrived from a line nobody bound")
    context.expect(plane.retired == 0, "no Interrupt object was dropped by a call")
    context.capture.row("controller", "gic-v3")
    context.capture.row("lines", 2)
    context.capture.row("rounds", UInt64(exact))
    context.capture.note("first-delivery-nanoseconds", firstNanoseconds)
    context.capture.note("round-nanoseconds", loopNanoseconds / UInt64(rounds))
  context.completeBehavior()
  }

  func deviceCases() -> [GuestCase] {
    [
      GuestCase("device.dma-isolation") { context in
      measuredCaseBehavior(
        &context, rowKind: "device-behavior", health: "tarwin-device-health",
        behavior: "dma-isolation", dmaIsolation)
    },
      GuestCase("device.interrupts") { context in
      measuredCaseBehavior(
        &context, rowKind: "device-behavior", health: "tarwin-device-health",
        behavior: "interrupt-delivery", deviceInterrupts)
    },
    ]
  }

#else

  func deviceCases() -> [GuestCase] { [] }

#endif
