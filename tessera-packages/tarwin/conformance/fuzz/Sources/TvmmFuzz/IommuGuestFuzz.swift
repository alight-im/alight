import FuzzCore
import TVMM

/// Malformed-input harness for tvmm's virtio-iommu device (Tarwin sections
/// 24.2, 24.3 and 25.2; tvmm decision VM-022): the requests a guest puts on
/// the request queue decide which memory its passed-through devices reach,
/// and the guest is not trusted. The harness plays the guest of one
/// virtio-iommu function behind the PCI bridge and the host's fault source;
/// the machine under it (`IommuMachine`) is the host IOMMU and judges every
/// set of translations the device asks it to install.
///
/// Input layout: byte 0 and 1 compose the machine (page size, input and
/// domain ranges, a gap in guest memory, the mapping limit, what the
/// fourth endpoint's reserved ranges and device-memory windows are), then
/// a script of operations, one opcode byte each followed by its fields:
/// bringing the device up as a sound driver does with a choice of
/// features, ATTACH, DETACH, MAP, UNMAP and PROBE with given defects and
/// descriptor shapes, a request of raw bytes, an event buffer, a fault
/// from the host, the machine's mood, a device reset, and writes to the
/// command and status registers.
public enum TvmmIommuFuzz: FuzzTarget {
  public static let name = "tvmm-iommu"
  public static let surface = "tvmm-hostile-guest"
  public static let maximumInputBytes = 256
  public static let failureVocabulary = [
    "dma-while-bus-master-off", "dma-before-driver-ok", "ring-access-outside-pinned-rings",
    "wrote-outside-used-ring", "used-ring-differs-from-transfers", "access-outside-guest-memory",
    "request-inside-request", "read-outside-request", "wrote-outside-writable-buffers",
    "pinned-unknown-queue", "pinned-invalid-queue", "pinned-queue-twice", "reset-inside-request",
    "interrupt-while-bus-master-off", "install-outside-request", "snapshot-domain-out-of-range",
    "snapshot-duplicate-domain", "snapshot-empty-domain", "snapshot-unknown-endpoint",
    "snapshot-endpoint-in-two-domains", "snapshot-incompatible-endpoints",
    "snapshot-above-mapping-limit", "snapshot-translation-misaligned",
    "snapshot-translation-outside-input-range", "snapshot-flags-invalid",
    "snapshot-translations-overlap", "snapshot-translation-over-reserved",
    "snapshot-mmio-translation-outside-window", "snapshot-mmio-not-negotiated",
    "snapshot-translation-outside-guest-memory", "snapshot-map-not-negotiated",
    "sound-device-refused", "bar-size-unusable", "accepted-unoffered-feature",
    "ready-without-version-1", "enabled-queue-not-pinned", "enabled-invalid-queue",
    "pinned-queue-not-enabled", "bypass-offered", "configuration-differs-from-device",
    "sound-driver-refused", "translations-differ-from-requests", "sound-request-not-served",
    "used-length-above-room", "wrote-beyond-used-length", "unsound-request-succeeded",
    "sound-request-not-answered", "invalid-request-succeeded", "status-unknown",
    "status-differs-from-contract", "reply-carries-unknown-bytes", "sound-request-refused",
    "probe-differs-from-composition", "refused-probe-carries-properties",
    "event-without-buffer", "event-buffer-out-of-order", "sound-buffer-returned-unused",
    "fault-fabricated", "fault-differs-from-report", "fault-report-malformed",
    "unmanaged-fault-accepted", "pending-fault-not-delivered", "held-fault-not-scheduled",
  ]

  static let ramBase: UInt64 = 0x8000
  static let ramLength: UInt64 = 0x1_0000
  static let endpoints: [UInt32] = [8, 9, 0x10, 0x11]

  static func composition(_ flags: UInt8, _ shape: UInt8) -> IommuComposition {
    func reserve(_ subtype: UInt8, _ start: UInt64, _ end: UInt64) -> VirtioIommuReservedMemory {
      VirtioIommuReservedMemory(subtype: subtype, start: start, end: end)!
    }
    func window(_ start: UInt64, _ end: UInt64) -> VirtioIommuMemoryAperture {
      VirtioIommuMemoryAperture(start: start, end: end)!
    }
    let plain = [reserve(0, 0x2_0000, 0x2_0fff), reserve(1, 0xfee0_0000, 0xfeef_ffff)]
    let fourth: [VirtioIommuReservedMemory]
    switch shape & 3 {
    case 0: fourth = plain.reversed()
    case 1: fourth = [reserve(0, 0x1000, 0x2fff), reserve(0, 0x2000, 0x3fff)]
    case 2: fourth = plain + [reserve(1, 0xfef0_0000, 0xfeff_ffff)]
    default: fourth = (0..<22).map { reserve(0, 0x10_0000 * UInt64($0 + 1), 0x10_0000 * UInt64($0 + 1) + 0xfff) }
    }
    let device = [window(0xd000_0000, 0xd000_3fff)]
    let fourthWindows: [VirtioIommuMemoryAperture] =
      [device, [window(0x8000, 0xbfff)], [window(0xd000_0800, 0xd000_17ff)], []][Int(shape >> 2 & 3)]
    let input: (UInt64, UInt64) =
      [(0, 0xffff_ffff), (0x4000, 0xf_ffff), (0, UInt64.max), (0, 0xffff_ffff)][Int(flags >> 1 & 3)]
    let domains: (UInt32, UInt32) = [(1, 4), (2, 2), (1, 64), (3, 5)][Int(flags >> 5 & 3)]
    let whole = GuestAperture(base: ramBase, length: ramLength)
    let ram =
      flags & 8 != 0
      ? GuestAperture(
        base: ramBase, length: ramLength, gap: GuestAperture(base: 0x1_0000, length: 0x4000))
        ?? whole : whole
    return IommuComposition(
      inputStart: input.0, inputEnd: input.1, domainStart: domains.0, domainEnd: domains.1,
      pageSize: flags & 1 != 0 ? 0x4000 : 0x1000, mappingLimit: flags & 16 != 0 ? 2 : 16, ram: ram,
      probeSize: VirtioIommuMachine.probeSize, endpoints: endpoints,
      reserved: [8: plain, 9: plain.reversed(), 0x11: fourth],
      apertures: [8: device, 9: device, 0x11: fourthWindows])
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    let flags = bytes.u8()
    let shape = bytes.u8()
    let machine = IommuMachine(
      composition: composition(flags, shape), queueSize: flags & 128 != 0 ? 4 : 8)
    guard let session = IommuSession(machine: machine) else {
      var refused = FuzzEvaluation(outcome: "refused")
      refused.fail("sound-device-refused")
      return refused
    }
    var operations = 0
    while bytes.remaining > 0, operations < 48 {
      operations += 1
      session.step(&bytes)
    }
    return machine.evaluation
  }
}

final class IommuSession {
  static let slot = 3
  static let apertureBase: UInt64 = 0xc000_0000
  static let apertureLength: UInt64 = 0x10_0000
  static let requestAt: UInt64 = TvmmIommuFuzz.ramBase + 0x1000
  static let replyAt: UInt64 = TvmmIommuFuzz.ramBase + 0x1800
  static let eventAt: UInt64 = TvmmIommuFuzz.ramBase + 0x2000

  let machine: IommuMachine
  let bridge: VirtioPCIBridge
  let iommu: VirtioIOMMU
  var barBase: UInt64 = 0
  var up = false
  /// A sound driver brought the device up and nothing since was done to
  /// the transport that a sound driver would not do.
  var honest = false
  /// A sound driver brought the device up to the step before DRIVER_OK and
  /// has done nothing since that a sound driver would not.
  var waiting = false
  /// Queues every chain so far was a sound one.
  var sound = [false, false]
  /// The event buffers the device owns are the ones the harness lists.
  var tracked = false
  /// A request was left on the request queue unserved.
  var stale = false
  var available: [UInt16] = [0, 0]
  var sequence = [0, 0]
  var events = 0
  /// What the device published on the request queue since `send`.
  var answers: [(head: UInt32, length: UInt32)] = []

  init?(machine: IommuMachine) {
    self.machine = machine
    let c = machine.composition
    guard
      let bridge = VirtioPCIBridge(
        aperture: GuestAperture(base: Self.apertureBase, length: Self.apertureLength)),
      let iommu = VirtioIOMMU(
        queueSize: UInt16(machine.queueSize), vectors: 2, host: machine,
        inputStart: c.inputStart, inputEnd: c.inputEnd, domainStart: c.domainStart,
        domainEnd: c.domainEnd, pageSize: c.pageSize, maxMappingsPerDomain: c.mappingLimit),
      bridge.install(iommu.function, slot: Self.slot)
    else { return nil }
    self.bridge = bridge
    self.iommu = iommu
    _ = configWrite(0x10, 4, 0xffff_ffff)
    let mask = configRead(0x10, 4) ?? 0
    let barSize = UInt64(~UInt32(truncatingIfNeeded: mask & ~0xf)) + 1
    require(
      barSize >= 8192 && barSize & (barSize - 1) == 0 && barSize <= Self.apertureLength / 2,
      "bar-size-unusable")
    barBase = Self.apertureBase + barSize
    _ = configWrite(0x10, 4, 0)
  }

  func require(_ condition: Bool, _ name: String) { machine.evaluation.require(condition, name) }
  func fail(_ name: String) { machine.evaluation.fail(name) }
  func edge(_ name: String) { machine.evaluation.edge(name) }

  // MARK: The guest's accesses

  private func prepare() {
    let transport = iommu.function.common.transport
    machine.ready = transport.ready()
    machine.accepted = transport.accepted
    machine.published = []
  }

  private func settle() {
    let common = iommu.function.common
    require(common.transport.accepted & ~common.transport.offered == 0, "accepted-unoffered-feature")
    require(
      !common.transport.ready() || common.transport.accepted & (1 << 32) != 0,
      "ready-without-version-1")
    for (index, queue) in common.queues.enumerated() {
      let ring = machine.rings[index]
      if queue.enabled {
        require(
          machine.sound(
            size: queue.size, descriptor: queue.descriptor, driver: queue.driver,
            device: queue.device), "enabled-invalid-queue")
        require(
          ring?.size == Int(queue.size) && ring?.descriptor == queue.descriptor
            && ring?.driver == queue.driver && ring?.device == queue.device,
          "enabled-queue-not-pinned")
      } else {
        require(ring == nil, "pinned-queue-not-enabled")
      }
    }
    for entry in machine.published {
      if entry.queue == 0 {
        answers.append((entry.head, entry.length))
      } else {
        event(head: entry.head, length: entry.length)
      }
    }
    machine.published = []
  }

  /// One event buffer came back (Virtio 1.3 section 5.13.6.9): a fault
  /// report is 24 bytes in one buffer, of a fault the host reported, in
  /// the order reported, once.
  private func event(head: UInt32, length: UInt32) {
    var buffer: IommuMachine.Posted?
    if tracked {
      guard !machine.posted.isEmpty else {
        fail("event-without-buffer")
        return
      }
      buffer = machine.posted.removeFirst()
      require(UInt32(buffer!.head) == head, "event-buffer-out-of-order")
    }
    guard length != 0 else {
      if let buffer { require(buffer.size < 24, "sound-buffer-returned-unused") }
      edge("event:unused")
      return
    }
    guard length == 24, buffer.map({ $0.size >= 24 }) ?? true else {
      fail("fault-report-malformed")
      return
    }
    guard !machine.pending.isEmpty else {
      fail("fault-fabricated")
      return
    }
    let fault = machine.pending.removeFirst()
    edge("event:fault:\(fault.reason):\(fault.flags)")
    guard let buffer else { return }
    var wire = FuzzWriter()
    wire.u32(UInt32(fault.reason))
    wire.u32(fault.flags)
    wire.u32(fault.endpoint)
    wire.u32(0)
    wire.u64(fault.address)
    var got: [UInt8] = []
    for part in buffer.parts { got += machine.bytes(part.address, Int(part.length)) }
    require(Array(got.prefix(24)) == wire.bytes, "fault-differs-from-report")
  }

  func configRead(_ register: UInt64, _ width: Int) -> UInt64? {
    prepare()
    let value = bridge.configRead(offset: UInt64(Self.slot) << 15 | register, width: width)
    settle()
    return value
  }

  func configWrite(_ register: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    prepare()
    let done = bridge.configWrite(
      offset: UInt64(Self.slot) << 15 | register, width: width, value: value)
    settle()
    return done
  }

  func barRead(_ offset: UInt64, _ width: Int) -> PCIMMIOReadResult {
    prepare()
    let result = bridge.readDecoding(address: barBase + offset, width: width)
    settle()
    return result
  }

  func barWrite(_ offset: UInt64, _ width: Int, _ value: UInt64) -> PCIMMIOWriteResult {
    prepare()
    let result = bridge.writeDecoding(address: barBase + offset, width: width, value: value)
    settle()
    return result
  }

  // MARK: The script

  func step(_ bytes: inout FuzzBytes) {
    let resets = machine.resets
    switch bytes.u8() % 12 {
    case 0: bringUp(bytes.u8())
    case 1:
      let request = attach(type: 1, bytes.u8(), bytes.u8(), defect: bytes.u8())
      exchange("attach", request.0, shape: request.1)
    case 2:
      let request = attach(type: 2, bytes.u8(), bytes.u8(), defect: bytes.u8())
      exchange("detach", request.0, shape: request.1)
    case 3:
      let domain = bytes.u8()
      let a = bytes.u8()
      let b = bytes.u8()
      let c = bytes.u8()
      let d = bytes.u8()
      let e = bytes.u8()
      exchange("map", map(type: 3, domain, a, b, c, d, defect: e), shape: e >> 4)
    case 4:
      let domain = bytes.u8()
      let a = bytes.u8()
      let b = bytes.u8()
      let e = bytes.u8()
      exchange("unmap", map(type: 4, domain, a, b, 0, 0, defect: e), shape: e >> 4)
    case 5:
      let endpoint = endpoint(bytes.u8())
      let defect = bytes.u8()
      var writer = FuzzWriter(count: 72)
      writer.put(5, at: 0, width: 1)
      writer.put(UInt64(endpoint), at: 4, width: 4)
      switch defect & 15 {
      case 1: writer.put(1, at: 8, width: 1)
      case 2: writer.bytes.removeLast()
      case 3: writer.u8(0)
      default: break
      }
      exchange("probe", writer.bytes, shape: defect >> 4)
    case 6:
      let shape = bytes.u8()
      exchange("raw", bytes.take(Int(bytes.u8() & 127)), shape: shape)
    case 7: post(size: bytes.u8(), variant: bytes.u8())
    case 8:
      let reason = bytes.u8()
      let flags = bytes.u8()
      let endpoint = endpoint(bytes.u8())
      report(reason: reason, flags: flags, endpoint: endpoint, address: UInt64(bytes.u32()) << 8)
    case 9:
      let mood = bytes.u8()
      machine.mood.refusesInstall = mood & 1 != 0
      machine.mood.refusesReset = mood & 2 != 0
      machine.mood.refusesPin = mood & 4 != 0
      machine.mood.refusesInterrupt = mood & 8 != 0
      if machine.mood.refuses {
        honest = false
        waiting = false
      }
      edge("mood:\(mood & 15)")
    case 10:
      let result = barWrite(20, 1, 0)
      honest = false
      waiting = false
      edge("reset:\(result)")
    default:
      let sub = bytes.u8()
      let value = bytes.u8()
      switch sub % 4 {
      case 0: kick(Int(value & 1))
      case 1:
        guard !stale else { break }
        prepare()
        let resumed = iommu.resume()
        settle()
        edge("resume:\(resumed)")
      case 2:
        honest = honest && value & 7 == 6
        waiting = waiting && value & 7 == 6
        edge("command:\(configWrite(4, 2, UInt64(value & 7)))")
      default:
        // The driver that stopped before DRIVER_OK says it now: from here
        // it is the sound driver it was, and what the device kept for it
        // is owed (VM-059).
        let completes = waiting && !stale && value == 15
        let asked = machine.scheduled
        let result = barWrite(20, 1, UInt64(value))
        honest = completes && result == .completed
        waiting = false
        edge("status:\(result)")
        if honest {
          edge("driver-ok:late:\(machine.pending.isEmpty ? "nothing" : "held")")
          if !machine.pending.isEmpty, sound[1], tracked, let first = machine.posted.first,
            first.size >= 24
          {
            // The device cannot use the buffers inside the driver's write;
            // it asks the host to run it.
            require(machine.scheduled > asked, "held-fault-not-scheduled")
          }
          prepare()
          iommu.resume()
          settle()
          delivered()
        }
      }
    }
    if machine.resets != resets { forget() }
    // Whatever the guest did, the host IOMMU enforces exactly what the
    // requests the device answered with success add up to.
    require(machine.installed == machine.reference, "translations-differ-from-requests")
  }

  private func forget() {
    available = [0, 0]
    sequence = [0, 0]
    tracked = true
    stale = false
    machine.posted = []
  }

  // MARK: A sound driver

  private func rings(_ queue: Int) -> (descriptor: UInt64, driver: UInt64, device: UInt64) {
    let base = TvmmIommuFuzz.ramBase + UInt64(queue) * 0x400
    return (base, base + 0x100, base + 0x200)
  }

  /// Virtio 1.3 sections 3.1.1 and 4.1.4, from a function in any state.
  /// Options: 1 interrupts by message, 2 without MAP_UNMAP, 4 without
  /// PROBE, 8 without MMIO, 16 stopping before DRIVER_OK.
  private func bringUp(_ options: UInt8) {
    let willing = !machine.mood.refuses
    var done = true
    func write(_ offset: UInt64, _ width: Int, _ value: UInt64) {
      done = barWrite(offset, width, value) == .completed && done
    }
    func read(_ offset: UInt64, _ width: Int) -> UInt64? {
      guard case .value(let value) = barRead(offset, width) else {
        done = false
        return nil
      }
      return value
    }
    done = configWrite(0x9a, 2, 0) && done
    done = configWrite(0xa6, 1, 0) && done
    done = configWrite(4, 2, 6) && done
    done = configWrite(0x10, 4, barBase) && done
    up = done
    write(20, 1, 0)
    if read(20, 1) == 0 {
      // The device is reset: the driver starts from empty rings.
      forget()
      machine.memory = [UInt8](repeating: 0, count: machine.memory.count)
    } else {
      // The device kept its rings: what the guest does next is not a
      // driver's bring-up.
      done = false
    }
    write(20, 1, 1)
    write(20, 1, 3)
    write(0, 4, 0)
    let low = read(4, 4) ?? 0
    write(0, 4, 1)
    let offered = (read(4, 4) ?? 0) << 32 | low
    // VM-022: bypass is not offered (BYPASS is bit 3, BYPASS_CONFIG bit
    // 6), so an endpoint in no domain reaches nothing.
    if done { require(offered & 0x48 == 0, "bypass-offered") }
    var wanted = offered
    if options & 2 != 0 { wanted &= ~4 }
    if options & 4 != 0 { wanted &= ~16 }
    if options & 8 != 0 { wanted &= ~32 }
    write(8, 4, 0)
    write(12, 4, wanted & 0xffff_ffff)
    write(8, 4, 1)
    write(12, 4, wanted >> 32)
    write(20, 1, 11)
    done = read(20, 1) == 11 && done
    let byMessage = options & 1 != 0
    if byMessage {
      done = configWrite(0x9a, 2, 0x8000) && done
      let table = (configRead(0x9c, 4) ?? 0) & ~7
      for vector in 0..<2 as Range<UInt64> {
        write(table + 16 * vector, 4, 0xfee0_0000 + vector << 12)
        write(table + 16 * vector + 4, 4, 0)
        write(table + 16 * vector + 8, 4, 0x40 + vector)
        write(table + 16 * vector + 12, 4, 0)
      }
      write(16, 2, 0)
    }
    for queue in 0..<2 {
      let ring = rings(queue)
      write(22, 2, UInt64(queue))
      write(32, 8, ring.descriptor)
      write(40, 8, ring.driver)
      write(48, 8, ring.device)
      if byMessage { write(26, 2, 1) }
      write(28, 2, 1)
    }
    // Option 16: a driver that stops before DRIVER_OK.
    let prepared = done
    if options & 16 == 0 { write(20, 1, 15) } else { done = false }
    if done {
      // Virtio 1.3 section 5.13.4: the page sizes, the input range, the
      // domain range and the size of a probe answer.
      let c = machine.composition
      func wide(_ offset: UInt64) -> UInt64? {
        guard let low = read(256 + offset, 4), let high = read(260 + offset, 4) else { return nil }
        return high << 32 | low
      }
      let pages = wide(0) ?? 0
      require(
        pages != 0 && pages & (c.pageSize - 1) == 0 && pages & c.pageSize != 0
          && wide(8) == c.inputStart && wide(16) == c.inputEnd
          && read(256 + 24, 4) == UInt64(c.domainStart) && read(256 + 28, 4) == UInt64(c.domainEnd)
          && read(256 + 32, 4) == UInt64(c.probeSize), "configuration-differs-from-device")
    }
    if willing, options & 16 == 0 { require(done, "sound-driver-refused") }
    honest = willing && done
    waiting = willing && prepared && options & 16 != 0
    sound = [honest || waiting, honest || waiting]
    edge("bring-up:\(done):\(byMessage):\(options >> 1 & 15)")
  }

  private func kick(_ queue: Int) {
    guard up, queue == 1 || !stale else { return }
    let result = barWrite(4096 + 4 * UInt64(queue), 2, UInt64(queue))
    edge("kick:\(queue):\(result)")
  }

  /// Puts one chain on a queue and tells the device. `corrupt` 1 makes the
  /// last descriptor lead to itself.
  @discardableResult
  private func send(_ queue: Int, _ parts: [(UInt64, UInt64, Bool)], corrupt: Int = 0) -> UInt16 {
    let ring = rings(queue)
    let slots = UInt64(machine.queueSize)
    let head = UInt64(sequence[queue]) % slots
    sequence[queue] += queue == 1 ? parts.count : 1
    for (index, part) in parts.enumerated() {
      let slot = (head + UInt64(index)) % slots
      let at = ring.descriptor + slot * 16
      let last = index == parts.count - 1
      let loops = last && corrupt == 1
      machine.poke(at, 8, part.0)
      machine.poke(at + 8, 4, part.1)
      machine.poke(at + 12, 2, (part.2 ? 2 : 0) | (last && !loops ? 0 : 1))
      machine.poke(at + 14, 2, loops ? slot : last ? 0 : (head + UInt64(index) + 1) % slots)
    }
    machine.poke(ring.driver + 4 + 2 * (UInt64(available[queue]) % slots), 2, head)
    available[queue] &+= 1
    machine.poke(ring.driver + 2, 2, UInt64(available[queue]))
    kick(queue)
    return UInt16(head)
  }

  // MARK: Requests

  private func domain(_ selector: UInt8) -> UInt32 {
    let c = machine.composition
    if selector & 0x80 != 0 { return c.domainEnd &+ 1 }
    if selector & 0x40 != 0 { return 0 }
    return c.domainStart + UInt32(selector & 3)
  }

  private func endpoint(_ selector: UInt8) -> UInt32 {
    [8, 9, 0x10, 0x11, 0x12, 0xffff_ffff][Int(selector % 6)]
  }

  /// ATTACH or DETACH. Defects: 1 a flag, 2 a reserved byte, 3 one byte
  /// short, 4 one byte long.
  private func attach(type: UInt8, _ domain: UInt8, _ endpoint: UInt8, defect: UInt8)
    -> ([UInt8], UInt8)
  {
    var writer = FuzzWriter(count: 20)
    writer.put(UInt64(type), at: 0, width: 1)
    writer.put(UInt64(self.domain(domain)), at: 4, width: 4)
    writer.put(UInt64(self.endpoint(endpoint)), at: 8, width: 4)
    switch defect & 15 {
    case 1: writer.put(1, at: 12, width: 4)
    case 2: writer.put(1, at: 17, width: 1)
    case 3: writer.bytes.removeLast()
    case 4: writer.u8(0)
    default: break
    }
    return (writer.bytes, defect >> 4)
  }

  /// MAP or UNMAP. `a` chooses where the range starts, `b` its pages, `c`
  /// what it leads to and `d` the flags. Defects: 1 the start and 2 the
  /// end off a page boundary, 3 an end below the start, 4 the physical
  /// address off a page boundary, 5 every address, 6 one byte short, 7 one
  /// byte long, 8 the whole input range, 9 a start half a page in.
  private func map(
    type: UInt8, _ domain: UInt8, _ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8, defect: UInt8
  ) -> [UInt8] {
    let composition = machine.composition
    let page = composition.pageSize
    let bases: [UInt64] = [
      0, 0x1_c000, 0xfedf_c000, 0xffff_c000, 0xffff_ffff_ffff_0000, 0x10_0000, 0x8000, 0xd000_0000,
    ]
    var start = bases[Int(a >> 5)] &+ UInt64(a & 31) &* page
    var end = start &+ (1 + UInt64(b & 7)) &* page &- 1
    var physical: UInt64
    switch c >> 6 {
    case 0: physical = composition.ram.base + UInt64(c & 15) * page
    case 1: physical = 0xd000_0000 + UInt64(c & 7) * page
    case 2:
      physical = [0x4000, composition.ram.base + composition.ram.length, 0x1_0000, 0xd001_0000][Int(c & 3)]
    default: physical = start
    }
    let flags = UInt64(d & 15) | (d & 16 != 0 ? 1 << 31 : 0)
    switch defect & 15 {
    case 1: start &+= 1
    case 2: end &+= 1
    case 3: end = start &- 1
    case 4: physical &+= 0x800
    case 5: (start, end) = (0, UInt64.max)
    case 8: (start, end) = (composition.inputStart, composition.inputEnd)
    case 9: start &+= page / 2
    default: break
    }
    var writer = FuzzWriter(count: type == 3 ? 36 : 28)
    writer.put(UInt64(type), at: 0, width: 1)
    writer.put(UInt64(self.domain(domain)), at: 4, width: 4)
    writer.put(start, at: 8, width: 8)
    writer.put(end, at: 16, width: 8)
    if type == 3 {
      writer.put(physical, at: 24, width: 8)
      writer.put(flags, at: 32, width: 4)
    }
    if defect & 15 == 6 { writer.bytes.removeLast() }
    if defect & 15 == 7 { writer.u8(0) }
    return writer.bytes
  }

  /// Sends one request and judges its answer. Shapes: 1 the request in two
  /// descriptors, 2 three bytes of room, 3 the room before the request,
  /// 4 the room in two descriptors, 5 more room than the answer takes,
  /// 6 a request outside guest memory, 7 a descriptor leading to itself.
  private func exchange(_ kind: String, _ request: [UInt8], shape: UInt8) {
    guard !stale else {
      edge("\(kind):stale")
      return
    }
    let c = machine.composition
    let shape = shape & 7
    let probe = request.first == 5
    let wanted = probe ? c.probeSize + 4 : 4
    let room = shape == 2 ? 3 : shape == 5 ? wanted + 4 : wanted
    var readable: [(UInt64, UInt64, Bool)] = [(Self.requestAt, UInt64(request.count), false)]
    if shape == 1, request.count >= 2 {
      readable = [
        (Self.requestAt, 1, false), (Self.requestAt + 1, UInt64(request.count - 1), false),
      ]
    }
    if shape == 6 { readable = [(c.ram.gapLength != 0 ? c.ram.gapBase : 0x4000, UInt64(request.count), false)] }
    var writable: [(UInt64, UInt64, Bool)] = [(Self.replyAt, UInt64(room), true)]
    if shape == 4 { writable = [(Self.replyAt, 2, true), (Self.replyAt + 2, UInt64(room - 2), true)] }
    let chainSound = !request.isEmpty && shape != 3 && shape != 6 && shape != 7
    machine.poke(Self.requestAt, request)
    machine.poke(Self.replyAt, [UInt8](repeating: 0xa5, count: room + 8))
    let transport = iommu.function.common.transport
    let mapUnmap = transport.accepted & 4 != 0
    let probes = transport.accepted & 16 != 0
    let mmio = transport.accepted & 32 != 0
    var outcome = IommuOutcome.unsound
    if chainSound, room >= wanted, !probe {
      outcome = c.judge(request, state: machine.reference, mapUnmap: mapUnmap, mmio: mmio)
    }
    let wasSound = honest && sound[0]
    answers = []
    machine.installs = 0
    let head = send(
      0, shape == 3 ? writable + readable : readable + writable, corrupt: shape == 7 ? 1 : 0)
    if !chainSound || room < wanted { sound[0] = false }
    require(answers.count <= 1, "used-ring-differs-from-transfers")
    guard let answer = answers.first(where: { $0.head == UInt32(head) }) else {
      if wasSound, chainSound, room >= wanted { fail("sound-request-not-served") }
      // The request stays on the queue: served later, it would be judged
      // against a state it was not written for. Nothing more goes on this
      // queue until a reset empties it.
      stale = true
      edge("\(kind):unserved")
      return
    }
    let used = Int(answer.length)
    let reply = machine.bytes(Self.replyAt, room + 8)
    guard used <= room else {
      fail("used-length-above-room")
      return
    }
    require(reply[used...].allSatisfy { $0 == 0xa5 }, "wrote-beyond-used-length")
    if probe, chainSound, room >= wanted, probes, request.count == 72 {
      // Section 5.13.6.7: the properties fill probe_size bytes, then the tail.
      guard used == wanted else {
        fail("sound-request-not-answered")
        return
      }
      let status = reply[c.probeSize]
      let properties = Array(reply[..<c.probeSize])
      var number: UInt32 = 0
      for index in 0..<4 { number |= UInt32(request[4 + index]) << UInt32(8 * index) }
      let clean = request[8...].allSatisfy { $0 == 0 }
      require(status <= 8, "status-unknown")
      require(reply[(c.probeSize + 1)..<wanted].allSatisfy { $0 == 0 }, "reply-carries-unknown-bytes")
      if let owed = c.probeAnswer(number) {
        if status == 0 {
          require(properties == owed, "probe-differs-from-composition")
        } else {
          require(!clean, "sound-request-refused")
        }
      } else {
        require(status != 0, "invalid-request-succeeded")
      }
      if status != 0 {
        require(properties.allSatisfy { $0 == 0 }, "refused-probe-carries-properties")
      }
      edge("probe:\(status)")
      return
    }
    switch outcome {
    case .unsound:
      // No status may call it done; where the tail is, if anywhere, is
      // the end of what was written.
      require(used == 0 || (used >= 4 && reply[used - 4] != 0), "unsound-request-succeeded")
      edge("\(kind):unsound:\(used)")
    case .fail(let fixed):
      guard used == 4 else {
        fail("sound-request-not-answered")
        return
      }
      require(reply[0] != 0, "invalid-request-succeeded")
      require(reply[0] <= 8, "status-unknown")
      require(reply[1] == 0 && reply[2] == 0 && reply[3] == 0, "reply-carries-unknown-bytes")
      if let fixed { require(reply[0] == fixed, "status-differs-from-contract") }
      edge("\(kind):refused:\(reply[0])")
    case .succeed(let next), .either(let next):
      guard used == 4 else {
        fail("sound-request-not-answered")
        return
      }
      require(reply[0] <= 8, "status-unknown")
      require(reply[1] == 0 && reply[2] == 0 && reply[3] == 0, "reply-carries-unknown-bytes")
      if reply[0] == 0 {
        edge("\(kind):done:\(next == machine.reference ? "same" : "changed")")
        machine.reference = next
      } else {
        if case .succeed = outcome {
          // Only a host that would not install it excuses a refusal.
          require(machine.mood.refusesInstall && machine.installs > 0, "sound-request-refused")
        }
        edge("\(kind):refused-by-choice:\(reply[0])")
      }
    }
  }

  // MARK: Faults

  /// Posts one event buffer. Sizes by selector; variant 1 splits it in
  /// two descriptors, 2 makes it readable, 3 puts it outside guest memory.
  private func post(size selector: UInt8, variant: UInt8) {
    let size: UInt64 = [24, 32, 8, 23, 64, 0, 24, 48][Int(selector & 7)]
    let variant = variant & 3
    let at = Self.eventAt + 0x80 * UInt64(events % 16)
    var parts: [(UInt64, UInt64, Bool)] = [(at, size, variant != 2)]
    if variant == 1, size >= 2 { parts = [(at, 1, true), (at + 0x40, size - 1, true)] }
    if variant == 3 { parts = [(0x4000, size, true)] }
    let owned = machine.posted.reduce(0) { $0 + $1.parts.count }
    guard owned + parts.count <= machine.queueSize else {
      kick(1)
      return
    }
    events += 1
    machine.poke(at, [UInt8](repeating: 0xa5, count: 0x80))
    let head = UInt16(UInt64(sequence[1]) % UInt64(machine.queueSize))
    if variant >= 2 {
      // The device may take it for the next buffer or stop the queue.
      tracked = false
      sound[1] = false
    } else if tracked {
      machine.posted.append(
        IommuMachine.Posted(head: head, parts: parts.map { (address: $0.0, length: $0.1) }))
    }
    send(1, parts)
    edge("post:\(size):\(variant)")
    delivered()
  }

  /// The host's fault source reports one fault.
  private func report(reason: UInt8, flags: UInt8, endpoint: UInt32, address: UInt64) {
    let bits: UInt32 = [0x101, 0x102, 0x103, 0x1, 0x0, 0x100, 0x4, 0x2][Int(flags & 7)]
    guard
      let fault = VirtioIommuFault(
        reason: reason & 3, flags: bits, endpoint: endpoint, address: address)
    else {
      edge("fault:malformed")
      return
    }
    prepare()
    let taken = iommu.reportFault(fault)
    if taken {
      require(machine.composition.exists(endpoint), "unmanaged-fault-accepted")
      machine.pending.append(fault)
    }
    settle()
    edge("fault:\(taken)")
    delivered()
  }

  /// A fault the device holds goes into the first buffer that can take it.
  private func delivered() {
    guard honest, sound[1], tracked, let first = machine.posted.first, first.size >= 24 else { return }
    require(machine.pending.isEmpty, "pending-fault-not-delivered")
  }
}
