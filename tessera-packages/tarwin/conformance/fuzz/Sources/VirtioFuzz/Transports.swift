import FuzzCore
import VirtioGuest

/// A virtio device's registers behind either transport. It answers as an
/// honest device would, except that the script may replace the value of any
/// read by its ordinal, and may make the device ignore reset.
final class TransportDevice {
  struct Access: Equatable {
    let write: Bool
    let register: UInt32
    let width: UInt32
    let value: UInt32
  }
  struct Queue: Equatable {
    var count: UInt32 = 0
    var descriptors: UInt64 = 0
    var available: UInt64 = 0
    var used: UInt64 = 0
    var ready: UInt32 = 0
  }

  var log: [Access] = []
  var lies: [Int: UInt32] = [:]
  var liesTold = 0
  var reads = 0
  var stuck = false
  var deviceId: UInt32 = 0
  var offered: UInt64 = 0
  var queueMaximum: UInt32 = 0
  var queueCount: UInt32 = 0
  var notifyOffset: UInt32 = 0
  var status: UInt32 = 0
  var deviceSelect: UInt32 = 0
  var driverSelect: UInt32 = 0
  var driverFeatures: [UInt32] = [0, 0]
  var featureReads: [UInt32: UInt32] = [:]
  var queueSelect: UInt32 = 0
  var queues = [Queue](repeating: Queue(), count: 4)
  var timeoutBudget = 0
  var timeoutCalls = 0

  func timedOut() -> Bool {
    timeoutCalls += 1
    return timeoutCalls > timeoutBudget
  }

  private func answer(_ register: UInt32, _ width: UInt32, _ honest: UInt32) -> UInt32 {
    var value = honest
    if let lie = lies[reads] {
      value = lie
      liesTold += 1
    }
    reads += 1
    if width < 4 { value &= (UInt32(1) << (8 * width)) - 1 }
    log.append(Access(write: false, register: register, width: width, value: value))
    return value
  }

  private func setStatus(_ value: UInt32) {
    if value == 0 {
      if !stuck {
        status = 0
        queues = [Queue](repeating: Queue(), count: 4)
      }
    } else {
      status = value
    }
  }

  private func half(_ value: UInt64, _ select: UInt32) -> UInt32 {
    select == 0 ? UInt32(truncatingIfNeeded: value) : select == 1 ? UInt32(value >> 32) : 0
  }

  private func setHalf(_ value: inout UInt64, _ high: Bool, _ word: UInt32) {
    value = high ? value & 0xffff_ffff | UInt64(word) << 32 : value & ~0xffff_ffff | UInt64(word)
  }

  private var selected: Queue? { queueSelect < 4 ? queues[Int(queueSelect)] : nil }

  func mmioRead(_ register: UInt32) -> UInt32 {
    let honest: UInt32
    switch register {
    case 0x00: honest = 0x7472_6976
    case 0x04: honest = 2
    case 0x08: honest = deviceId
    case 0x10: honest = half(offered, deviceSelect)
    case 0x34: honest = queueSelect < queueCount ? queueMaximum : 0
    case 0x44: honest = selected?.ready ?? 0
    case 0x70: honest = status
    default: honest = 0
    }
    let value = answer(register, 4, honest)
    if register == 0x10 { featureReads[deviceSelect] = value }
    return value
  }

  func mmioWrite(_ register: UInt32, _ value: UInt32) {
    log.append(Access(write: true, register: register, width: 4, value: value))
    let index = Int(queueSelect)
    switch register {
    case 0x14: deviceSelect = value
    case 0x24: driverSelect = value
    case 0x20: if driverSelect < 2 { driverFeatures[Int(driverSelect)] = value }
    case 0x30: queueSelect = value
    case 0x70: setStatus(value)
    case 0x38 where index < 4: queues[index].count = value
    case 0x44 where index < 4: queues[index].ready = value
    case 0x80 where index < 4: setHalf(&queues[index].descriptors, false, value)
    case 0x84 where index < 4: setHalf(&queues[index].descriptors, true, value)
    case 0x90 where index < 4: setHalf(&queues[index].available, false, value)
    case 0x94 where index < 4: setHalf(&queues[index].available, true, value)
    case 0xa0 where index < 4: setHalf(&queues[index].used, false, value)
    case 0xa4 where index < 4: setHalf(&queues[index].used, true, value)
    default: break
    }
  }

  /// Virtio 1.2 section 4.1.4.3: the common configuration structure.
  static let commonWidths: [UInt32: UInt32] = [
    0: 4, 4: 4, 8: 4, 12: 4, 16: 2, 18: 2, 20: 1, 21: 1, 22: 2, 24: 2, 26: 2, 28: 2, 30: 2, 32: 4,
    36: 4, 40: 4, 44: 4, 48: 4, 52: 4,
  ]

  func pciRead(_ offset: UInt32, _ width: UInt32) -> UInt32 {
    let honest: UInt32
    switch offset {
    case 4: honest = half(offered, deviceSelect)
    case 18: honest = queueCount
    case 20: honest = status
    case 22: honest = queueSelect
    case 24: honest = queueSelect < queueCount ? queueMaximum : 0
    case 28: honest = selected?.ready ?? 0
    case 30: honest = notifyOffset
    default: honest = 0
    }
    let value = answer(offset, width, honest)
    if offset == 4 { featureReads[deviceSelect] = value }
    return value
  }

  func pciWrite(_ offset: UInt32, _ width: UInt32, _ value: UInt32) {
    log.append(Access(write: true, register: offset, width: width, value: value))
    let index = Int(queueSelect)
    switch offset {
    case 0: deviceSelect = value
    case 8: driverSelect = value
    case 12: if driverSelect < 2 { driverFeatures[Int(driverSelect)] = value }
    case 20: setStatus(value)
    case 22: queueSelect = value
    case 24 where index < 4: queues[index].count = value
    case 28 where index < 4: queues[index].ready = value
    case 32 where index < 4: setHalf(&queues[index].descriptors, false, value)
    case 36 where index < 4: setHalf(&queues[index].descriptors, true, value)
    case 40 where index < 4: setHalf(&queues[index].available, false, value)
    case 44 where index < 4: setHalf(&queues[index].available, true, value)
    case 48 where index < 4: setHalf(&queues[index].used, false, value)
    case 52 where index < 4: setHalf(&queues[index].used, true, value)
    default: break
    }
  }
}

/// Where the registers negotiation uses sit on a transport.
struct TransportLayout {
  let status: UInt32
  let negotiationReads: Set<UInt32>
  let negotiationWrites: Set<UInt32>
  let queueWrites: Set<UInt32>
  let queueEnable: UInt32
  let queueMaximum: UInt32

  static let mmio = TransportLayout(
    status: 0x70, negotiationReads: [0, 4, 8, 0x10, 0x70], negotiationWrites: [0x14, 0x20, 0x24, 0x70],
    queueWrites: [0x30, 0x38, 0x44, 0x80, 0x84, 0x90, 0x94, 0xa0, 0xa4], queueEnable: 0x44,
    queueMaximum: 0x34)
  static let pci = TransportLayout(
    status: 20, negotiationReads: [4, 20], negotiationWrites: [0, 8, 12, 20],
    queueWrites: [22, 24, 28, 32, 36, 40, 44, 48, 52], queueEnable: 28, queueMaximum: 24)
}

/// Virtio 1.2 section 2.7: a ring's three areas for a queue of `count`.
func queueMemorySound(_ memory: QueueMemory) -> Bool {
  let count = UInt64(memory.count)
  guard count >= 1, count <= 32768, count & (count - 1) == 0 else { return false }
  let d = 16 * count
  let a = 6 + 2 * count
  let u = 6 + 8 * count
  return memory.descriptors % 16 == 0 && memory.available % 2 == 0 && memory.used % 4 == 0
    && fits(memory.descriptors, d) && fits(memory.available, a) && fits(memory.used, u)
    && disjoint(memory.descriptors, d, memory.available, a)
    && disjoint(memory.descriptors, d, memory.used, u)
    && disjoint(memory.available, a, memory.used, u)
}

extension VirtioGuestFuzz {
  static let queueCounts: [UInt32] = [8, 1, 256, 32768, 0, 3, 65536, 16]
  static let areaTable: [UInt64] = [
    0x1_0000, 0x2_0000, 0x3_0000, 0x1_0001, 0x1_0040, 0xffff_ffff_ffff_f000, 0, 0x1_0080,
  ]

  static func device(_ bytes: inout FuzzBytes) -> TransportDevice {
    let device = TransportDevice()
    let flags = bytes.u8()
    device.stuck = flags & 1 != 0
    if device.stuck { device.status = 0x0f }
    device.timeoutBudget = Int(flags >> 4)
    device.deviceId = bytes.u32()
    device.offered = bytes.u64()
    device.queueMaximum = bytes.pick(queueCounts)
    device.queueCount = UInt32(bytes.u8() % 6)
    device.notifyOffset = UInt32(bytes.u16())
    for _ in 0..<Int(bytes.u8() % 7) { device.lies[Int(bytes.u8())] = bytes.u32() }
    return device
  }

  static func queueMemory(_ bytes: inout FuzzBytes) -> QueueMemory {
    func area(_ bytes: inout FuzzBytes) -> UInt64 {
      let selector = bytes.u8()
      return selector & 0x80 != 0 ? bytes.u64() : areaTable[Int(selector & 7)]
    }
    return QueueMemory(
      count: bytes.pick(queueCounts), descriptors: area(&bytes), available: area(&bytes),
      used: area(&bytes))
  }

  /// Section 3.1.1 as far as FEATURES_OK, judged from the device's side.
  static func judgeNegotiation(
    _ result: MmioFeatures, _ device: TransportDevice, _ layout: TransportLayout,
    supported: UInt64, _ e: inout FuzzEvaluation
  ) {
    let log = device.log
    e.require(device.reads <= device.timeoutBudget + 40, "unbounded-register-polling")
    e.require(
      log.allSatisfy {
        ($0.write ? layout.negotiationWrites : layout.negotiationReads).contains($0.register)
      }, "accessed-unknown-register")
    let statusWrites = log.filter { $0.write && $0.register == layout.status }.map(\.value)
    e.require(statusWrites.allSatisfy { $0 & 4 == 0 || $0 & 0x80 != 0 }, "driver-ok-before-queues")
    let seen = UInt64(device.featureReads[0] ?? 0) | UInt64(device.featureReads[1] ?? 0) << 32
    let isolation: UInt64 = 0x3_0000_0000
    guard case .negotiated(let features) = result else {
      e.edge("negotiate:unavailable:\(statusWrites.last ?? 0xffff)")
      return
    }
    e.edge("negotiate:negotiated")
    e.require(features & isolation == isolation, "negotiated-without-isolation")
    e.require(
      features & ~seen == 0
        && features & ~((supported & (0xff_ffff | (UInt64.max << 50))) | isolation) == 0,
      "negotiated-unoffered-feature")
    e.require(
      UInt64(device.driverFeatures[0]) | UInt64(device.driverFeatures[1]) << 32 == features,
      "driver-features-differ-from-result")
    var acknowledged = false
    if let at = log.lastIndex(where: { $0.write && $0.register == layout.status }),
      log[at].value == 11,
      let read = log[at...].first(where: { !$0.write && $0.register == layout.status })
    {
      acknowledged = read.value == 11
    }
    e.require(acknowledged, "negotiated-without-features-ok")
  }

  /// A queue the driver reports as installed, judged from the device's side.
  static func judgeQueue(
    installed: Bool, index: UInt32, _ memory: QueueMemory, _ device: TransportDevice,
    _ layout: TransportLayout, from start: Int, lies: Int, _ e: inout FuzzEvaluation
  ) {
    let log = Array(device.log[start...])
    let writes = log.filter(\.write)
    let sound = queueMemorySound(memory)
    e.require(
      writes.allSatisfy { layout.queueWrites.contains($0.register) }, "accessed-unknown-register")
    if !sound { e.require(writes.isEmpty, "wrote-registers-for-invalid-queue") }
    let honest = device.liesTold == lies
    if installed {
      e.require(sound, "installed-invalid-queue-memory")
      let maximum = log.last { !$0.write && $0.register == layout.queueMaximum }?.value
      e.require(maximum.map { memory.count <= $0 } ?? false, "queue-larger-than-device-maximum")
      let before = log.first { $0.register == layout.queueEnable }
      e.require(before.map { !$0.write && $0.value == 0 } ?? false, "installed-over-ready-queue")
      let enable = log.lastIndex { $0.write }
      e.require(
        enable.map { log[$0].register == layout.queueEnable && log[$0].value == 1 } ?? false,
        "queue-enabled-before-addresses")
      if index < 4, honest {
        e.require(
          device.queues[Int(index)]
            == TransportDevice.Queue(
              count: memory.count, descriptors: memory.descriptors, available: memory.available,
              used: memory.used, ready: 1), "queue-registers-differ-from-memory")
      }
    } else if sound, honest, device.status == 11, index < min(device.queueCount, 4),
      memory.count <= device.queueMaximum
    {
      e.fail("sound-queue-refused")
    }
    e.edge("queue:\(installed):\(sound)")
  }

  static func mmio(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var e = FuzzEvaluation(outcome: "mmio")
    let device = device(&bytes)
    let wanted = bytes.u32()
    let supported = bytes.u64()
    let index = UInt32(bytes.u8() % 6)
    let memory = queueMemory(&bytes)
    let result = negotiateMmio(
      wanted, UInt64(supported), { device.mmioRead($0) }, { device.mmioWrite($0, $1) },
      { device.timedOut() })
    let identity = [UInt32(0), 4, 8].map { register in
      device.log.first { !$0.write && $0.register == register }?.value
    }
    let recognized =
      wanted != 0 && identity[0] == 0x7472_6976 && identity[1] == 2 && identity[2] == wanted
    if !recognized {
      e.require(
        result == .unavailable && !device.log.contains { $0.write }, "wrote-to-foreign-device")
      e.edge("mmio:foreign")
    }
    judgeNegotiation(result, device, .mmio, supported: supported, &e)
    if recognized, !device.stuck, device.liesTold == 0,
      device.offered & 0x3_0000_0000 == 0x3_0000_0000
    {
      e.require(result != .unavailable, "sound-device-refused")
    }
    guard case .negotiated = result else { return e }
    let start = device.log.count
    let lies = device.liesTold
    let installed = installSplitQueue(
      index, memory, { device.mmioRead($0) }, { device.mmioWrite($0, $1) })
    judgeQueue(
      installed: installed, index: index, memory, device, .mmio, from: start, lies: lies, &e)
    let mark = device.log.count
    let ready = driverReady({ device.mmioRead($0) }, { device.mmioWrite($0, $1) })
    let tail = Array(device.log[mark...])
    if ready {
      e.require(
        tail.last == TransportDevice.Access(write: false, register: 0x70, width: 4, value: 15)
          && tail.filter(\.write)
            == [TransportDevice.Access(write: true, register: 0x70, width: 4, value: 15)],
        "ready-without-device-acknowledgement")
    }
    e.edge("ready:\(ready)")
    return e
  }

  /// Virtio 1.2 section 4.1.4 read by the harness: what a function's
  /// capability list obliges a driver to conclude.
  enum PciVerdict {
    case refuse
    case either
    case accept(TransportWindows)
  }

  struct PciCapability: Equatable {
    let kind: UInt8
    let window: PciWindow
    let multiplier: UInt32
  }

  enum PciWalk { case broken, doubtful, clean }

  static func pciCapabilities(_ config: [UInt8]) -> (list: [PciCapability], walk: PciWalk) {
    func le32(_ at: Int) -> UInt32 {
      (0..<4).reduce(0) { $0 | UInt32(config[at + $1]) << UInt32(8 * $1) }
    }
    var list: [PciCapability] = []
    var doubt = false
    var visited = Set<Int>()
    var at = Int(config[0x34])
    while at != 0 {
      // A pointer into the header, or one already followed, is no list.
      if at < 0x40 || !visited.insert(at).inserted { return (list, .broken) }
      // PCI reserves the low two bits; a driver may mask or refuse them.
      if at % 4 != 0 || at > 252 { return (list, .doubtful) }
      if config[at] == 9 {
        let length = Int(config[at + 2])
        let kind = config[at + 3]
        if length < 16 || length > 256 - at || (kind == 2 && length < 20) {
          // Too short to hold a structure: a driver may skip it or stop.
          doubt = true
        } else if kind >= 1, kind <= 4 {
          list.append(
            PciCapability(
              kind: kind,
              window: PciWindow(
                bar: config[at + 4], offset: UInt64(le32(at + 8)), length: UInt64(le32(at + 12))),
              multiplier: kind == 2 ? le32(at + 16) : 0))
        }
      }
      at = Int(config[at + 1])
    }
    return (list, doubt ? .doubtful : .clean)
  }

  static func windowSound(_ capability: PciCapability, _ bars: [UInt64]) -> Bool {
    let window = capability.window
    guard window.bar < 6 else { return false }
    let bar = bars[Int(window.bar)]
    let minimum: UInt64 = capability.kind == 1 ? 56 : capability.kind == 2 ? 2 : 1
    guard window.length >= minimum, window.offset < bar, window.length <= bar - window.offset
    else { return false }
    if capability.kind == 1, window.offset % 4 != 0 { return false }
    if capability.kind == 2 {
      let m = capability.multiplier
      if window.offset % 2 != 0 || (m != 0 && (m < 2 || m & (m - 1) != 0)) { return false }
    }
    return true
  }

  static func pciVerdict(_ config: [UInt8], _ bars: [UInt64], _ type: UInt16)
    -> (list: [PciCapability], verdict: PciVerdict)
  {
    let vendor = UInt16(config[0]) | UInt16(config[1]) << 8
    let function = UInt16(config[2]) | UInt16(config[3]) << 8
    guard type >= 1, type <= 63, vendor == 0x1af4, function == 0x1040 + type, config[6] & 16 != 0,
      config[14] & 127 == 0
    else { return ([], .refuse) }
    let (list, walk) = pciCapabilities(config)
    switch walk {
    case .broken: return (list, .refuse)
    case .doubtful: return (list, .either)
    case .clean: break
    }
    var first: [PciCapability?] = [nil, nil, nil, nil]
    for capability in list where first[Int(capability.kind) - 1] == nil {
      first[Int(capability.kind) - 1] = capability
    }
    guard let common = first[0], let notify = first[1], let isr = first[2] else {
      return (list, .refuse)
    }
    // A structure outside its BAR may be skipped for a later one or end the
    // probe; only a list with no such structure has one reading.
    guard list.allSatisfy({ windowSound($0, bars) }) else { return (list, .either) }
    return (
      list,
      .accept(
        TransportWindows(
          common: common.window, notify: notify.window, isr: isr.window,
          config: first[3]?.window ?? PciWindow(bar: 0, offset: 0, length: 0),
          multiplier: notify.multiplier))
    )
  }

  static func pci(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var e = FuzzEvaluation(outcome: "pci")
    let device = device(&bytes)
    let type = bytes.u16()
    let supported = bytes.u64()
    let index = UInt16(bytes.u8() % 6)
    let memory = queueMemory(&bytes)
    var bars: [UInt64] = []
    for _ in 0..<6 { bars.append(UInt64(bytes.pick([0x1000, 0, 0x4000, 56, 0x10_0000, 2, 1, 0x100]))) }
    var config = bytes.take(256)
    config += [UInt8](repeating: 0, count: 256 - config.count)

    let discovery = discoverVirtioPci(config, bars, type)
    let (list, verdict) = pciVerdict(config, bars, type)
    guard case .found(let windows) = discovery else {
      if case .accept = verdict { e.fail("sound-transport-refused") }
      e.edge("pci:invalid")
      return e
    }
    e.edge("pci:found:\(windows.config.length != 0):\(windows.multiplier != 0)")
    switch verdict {
    case .refuse: e.fail("accepted-broken-capability-list")
    case .accept(let expected): e.require(windows == expected, "window-not-first-capability")
    case .either: break
    }
    let found: [(UInt8, PciWindow, UInt32)] = [
      (1, windows.common, 0), (2, windows.notify, windows.multiplier), (3, windows.isr, 0),
      (4, windows.config, 0),
    ]
    for (kind, window, multiplier) in found where kind < 4 || window.length != 0 {
      let capability = PciCapability(kind: kind, window: window, multiplier: multiplier)
      e.require(windowSound(capability, bars), "window-outside-bar")
      e.require(list.contains(capability), "window-not-in-capability-list")
    }

    let result = negotiatePci(
      UInt64(supported), { device.pciRead($0, $1) }, { device.pciWrite($0, $1, $2) }, { device.timedOut() })
    judgeNegotiation(result, device, .pci, supported: supported, &e)
    if !device.stuck, device.liesTold == 0, device.offered & 0x3_0000_0000 == 0x3_0000_0000 {
      e.require(result != .unavailable, "sound-device-refused")
    }
    guard case .negotiated = result else { return e }
    let start = device.log.count
    let lies = device.liesTold
    let setup = setupPciQueue(
      index, memory, windows, { device.pciRead($0, $1) }, { device.pciWrite($0, $1, $2) })
    var installed = false
    if case .offset(let doorbell) = setup {
      installed = true
      let notify = windows.notify
      e.require(
        notify.length >= 2 && doorbell >= notify.offset
          && doorbell - notify.offset <= notify.length - 2,
        "doorbell-outside-notify-window")
      let count = device.log[start...].first { !$0.write && $0.register == 18 }?.value
      e.require(count.map { UInt32(index) < $0 } ?? false, "queue-beyond-device-count")
    }
    // A doorbell outside the window is the device's fault, not the queue's.
    let reachable =
      UInt64(device.notifyOffset) * UInt64(windows.multiplier) + 2 <= windows.notify.length
    if installed || reachable {
      judgeQueue(
        installed: installed, index: UInt32(index), memory, device, .pci, from: start, lies: lies,
        &e)
    }
    e.require(
      device.log.allSatisfy { TransportDevice.commonWidths[$0.register] == $0.width },
      "access-differs-from-common-layout")
    return e
  }
}
