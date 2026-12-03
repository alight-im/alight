import TarwinDebugImage

// Models of the two boot devices the polled dump writer drives, written from
// the device specifications and not from the driver: an NVMe controller (NVM
// Express Base 2.0) and a version 1 virtio block device over MMIO or PCI
// (Virtual I/O Device 1.2). Each reaches memory only through `DumpRig.host`,
// which translates a bus address inside the work area and records any other
// address the driver handed the device.

final class DumpRig {
  static let page: UInt64 = 4096
  let workBase: UnsafeMutableRawPointer
  let workBytes: UInt64
  let workBus: UInt64 = 0x4_8000_0000
  let memory: UnsafeMutableRawPointer
  let memoryBytes: UInt64
  var disk: [UInt8]
  /// The device was given an address outside the work area.
  var strayed = false

  init(workPages: UInt64, memoryBytes: UInt64, diskBytes: Int) {
    workBytes = workPages * DumpRig.page
    workBase = UnsafeMutableRawPointer.allocate(
      byteCount: Int(workBytes), alignment: Int(DumpRig.page))
    workBase.initializeMemory(as: UInt8.self, repeating: 0xa5, count: Int(workBytes))
    self.memoryBytes = memoryBytes
    memory = UnsafeMutableRawPointer.allocate(byteCount: Int(memoryBytes), alignment: 16)
    var index: UInt64 = 0
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    while index + 8 <= memoryBytes {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      memory.storeBytes(of: state, toByteOffset: Int(index), as: UInt64.self)
      index += 8
    }
    while index < memoryBytes {
      memory.storeBytes(of: UInt8(truncatingIfNeeded: index), toByteOffset: Int(index), as: UInt8.self)
      index += 1
    }
    disk = [UInt8](repeating: 0x5a, count: diskBytes)
  }

  deinit {
    workBase.deallocate()
    memory.deallocate()
  }

  var work: PolledWorkArea { PolledWorkArea(base: workBase, bus: workBus, bytes: workBytes)! }

  func host(_ bus: UInt64, _ bytes: UInt64) -> UnsafeMutableRawPointer? {
    guard bus >= workBus, bytes <= workBytes, bus - workBus <= workBytes - bytes else {
      strayed = true
      return nil
    }
    return workBase + Int(bus - workBus)
  }

  func map(_ extent: DumpExtent) -> UnsafeRawPointer? {
    guard extent.base <= memoryBytes, extent.bytes <= memoryBytes - extent.base else { return nil }
    return UnsafeRawPointer(memory + Int(extent.base))
  }

  func memoryBytes(of extent: DumpExtent) -> [UInt8] {
    Array(UnsafeRawBufferPointer(start: memory + Int(extent.base), count: Int(extent.bytes)))
  }

  /// Writes the device has acknowledged and not yet put on the medium.
  private var cached: [(offset: Int, bytes: [UInt8])] = []
  /// A device without a volatile cache writes through.
  var caching = true

  /// Take `bytes` for the disk. False when they do not lie on it.
  func store(_ source: UnsafeRawPointer, at offset: UInt64, bytes: UInt64) -> Bool {
    guard offset <= UInt64(disk.count), bytes <= UInt64(disk.count) - offset else { return false }
    cached.append(
      (Int(offset), Array(UnsafeRawBufferPointer(start: source, count: Int(bytes)))))
    if !caching { flush() }
    return true
  }

  func flush() {
    for write in cached {
      disk.replaceSubrange(write.offset..<write.offset + write.bytes.count, with: write.bytes)
    }
    cached.removeAll()
  }

  /// Power is lost. A cache owes nothing about the order in which unflushed
  /// writes reach the medium; the model keeps the worst case for a writer
  /// that commits early: only the newest write made it.
  func powerCut() {
    if let last = cached.last {
      disk.replaceSubrange(last.offset..<last.offset + last.bytes.count, with: last.bytes)
    }
    cached.removeAll()
  }
}

final class NvmeModel: PolledDeviceAccess {
  struct Queue {
    var submission: UInt64 = 0
    var completion: UInt64 = 0
    var entries: UInt32 = 0
    var head: UInt32 = 0
    var tail: UInt32 = 0
    var phase: UInt32 = 1
    var live = false
  }

  let rig: DumpRig
  let registers: UInt64 = 0xf_e000_0000
  let blockShift: UInt32
  var doorbellShift: UInt64 = 2
  var minimumPageShift: UInt64 = 0
  var metadataBytes: UInt32 = 0
  var transferShift: UInt8 = 0
  var enabled = false
  var configuration: UInt32 = 0
  var attributes: UInt32 = 0
  var adminSubmission: UInt64 = 0
  var adminCompletion: UInt64 = 0
  var queues = [Queue(), Queue()]
  var completionCreated = false

  // Faults, counted in I/O commands (writes and flushes) the model received.
  var failAtCommand: Int?
  var silentAtCommand: Int?
  var fatalAtCommand: Int?
  var gone = false
  var neverReady = false
  var fatal = false

  var ioCommands = 0
  var writes = 0
  var flushes = 0
  var largestWrite: UInt64 = 0
  var stalled: UInt64 = 0
  var interruptsRequested = false

  init(rig: DumpRig, blockShift: UInt32 = 9) {
    self.rig = rig
    self.blockShift = blockShift
  }

  var blockBytes: UInt64 { 1 << UInt64(blockShift) }
  var stride: UInt64 { 4 << doorbellShift }

  func stall(microseconds: UInt64) { stalled += microseconds }

  func load(_ address: UInt64, width: UInt8) -> UInt32 {
    if gone { return UInt32.max }
    let capabilities: UInt64 =
      1023 | 1 << 16 | 1 << 24 | doorbellShift << 32 | 1 << 37 | minimumPageShift << 48
    switch address - registers {
    case 0x00: return UInt32(truncatingIfNeeded: capabilities)
    case 0x04: return UInt32(truncatingIfNeeded: capabilities >> 32)
    case 0x14: return configuration
    case 0x1c: return (enabled && !neverReady ? 1 : 0) | (fatal ? 2 : 0)
    default: return 0
    }
  }

  func store(_ address: UInt64, width: UInt8, _ value: UInt32) {
    if gone || width != 4 { return }
    let offset = address - registers
    switch offset {
    case 0x14:
      configuration = value
      if value & 1 == 0 {
        enabled = false
        queues = [Queue(), Queue()]
        completionCreated = false
      } else if !enabled {
        enabled = true
        queues[0] = Queue(
          submission: adminSubmission, completion: adminCompletion,
          entries: (attributes & 0xfff) + 1, live: true)
      }
    case 0x24: attributes = value
    case 0x28: adminSubmission = adminSubmission & ~0xffff_ffff | UInt64(value)
    case 0x2c: adminSubmission = adminSubmission & 0xffff_ffff | UInt64(value) << 32
    case 0x30: adminCompletion = adminCompletion & ~0xffff_ffff | UInt64(value)
    case 0x34: adminCompletion = adminCompletion & 0xffff_ffff | UInt64(value) << 32
    default:
      guard offset >= 0x1000, (offset - 0x1000) % stride == 0 else { return }
      let bell = (offset - 0x1000) / stride
      // Odd doorbells are completion queue heads; the model's queues never
      // fill because one command is in flight at a time.
      guard bell % 2 == 0, bell / 2 < 2, enabled, !neverReady else { return }
      run(queue: Int(bell / 2), tail: value)
    }
  }

  private func run(queue index: Int, tail: UInt32) {
    guard queues[index].live, tail < queues[index].entries else { return }
    queues[index].tail = tail
    while queues[index].head != queues[index].tail {
      let queue = queues[index]
      guard let entry = rig.host(queue.submission + UInt64(queue.head) * 64, 64) else { return }
      queues[index].head = (queue.head + 1) % queue.entries
      let command = UnsafeRawPointer(entry)
      guard let status = index == 0 ? admin(command) : io(command) else { return }
      guard let slot = rig.host(queue.completion + UInt64(completionTails[index]) * 16, 16)
      else { return }
      let identifier = command.load(fromByteOffset: 2, as: UInt16.self)
      slot.storeBytes(of: 0, toByteOffset: 0, as: UInt64.self)
      slot.storeBytes(
        of: queues[index].head | UInt32(index) << 16, toByteOffset: 8, as: UInt32.self)
      slot.storeBytes(
        of: UInt32(identifier) | queue.phase << 16 | UInt32(status) << 17, toByteOffset: 12,
        as: UInt32.self)
      completionTails[index] += 1
      if completionTails[index] == queue.entries {
        completionTails[index] = 0
        queues[index].phase ^= 1
      }
    }
  }

  var completionTails: [UInt32] = [0, 0]

  private func admin(_ command: UnsafeRawPointer) -> UInt16? {
    let opcode = command.load(fromByteOffset: 0, as: UInt8.self)
    let first = command.load(fromByteOffset: 24, as: UInt64.self)
    let word10 = command.load(fromByteOffset: 40, as: UInt32.self)
    let word11 = command.load(fromByteOffset: 44, as: UInt32.self)
    switch opcode {
    case 0x06:
      guard let page = rig.host(first, DumpRig.page) else { return 0x04 }
      page.initializeMemory(as: UInt8.self, repeating: 0, count: Int(DumpRig.page))
      switch word10 & 0xff {
      case 1: page.storeBytes(of: transferShift, toByteOffset: 77, as: UInt8.self)
      case 0:
        guard command.load(fromByteOffset: 4, as: UInt32.self) == 1 else { return 0x0b }
        let blocks = UInt64(rig.disk.count) / blockBytes
        page.storeBytes(of: blocks, toByteOffset: 0, as: UInt64.self)
        page.storeBytes(of: blocks, toByteOffset: 8, as: UInt64.self)
        // Two formats; the second, in use, is the one under test.
        page.storeBytes(of: 1, toByteOffset: 25, as: UInt8.self)
        page.storeBytes(of: 1, toByteOffset: 26, as: UInt8.self)
        page.storeBytes(of: UInt32(8) | 12 << 16, toByteOffset: 128, as: UInt32.self)
        page.storeBytes(of: metadataBytes | blockShift << 16, toByteOffset: 132, as: UInt32.self)
      default: return 0x02
      }
      return 0
    case 0x09: return word10 & 0xff == 7 ? 0 : 0x02
    case 0x05:
      guard word10 & 0xffff == 1, word11 & 1 == 1 else { return 0x02 }
      if word11 & 2 != 0 { interruptsRequested = true }
      queues[1].completion = first
      queues[1].entries = (word10 >> 16) + 1
      completionCreated = true
      return 0
    case 0x01:
      guard completionCreated, word10 & 0xffff == 1, word11 >> 16 == 1, word11 & 1 == 1,
        (word10 >> 16) + 1 == queues[1].entries
      else { return 0x02 }
      queues[1].submission = first
      queues[1].live = true
      return 0
    default: return 0x01
    }
  }

  private func io(_ command: UnsafeRawPointer) -> UInt16? {
    ioCommands += 1
    if fatalAtCommand == ioCommands {
      fatal = true
      return nil
    }
    if silentAtCommand == ioCommands {
      rig.powerCut()
      return nil
    }
    if failAtCommand == ioCommands { return 0x280 }
    guard command.load(fromByteOffset: 4, as: UInt32.self) == 1 else { return 0x0b }
    switch command.load(fromByteOffset: 0, as: UInt8.self) {
    case 0x00:
      flushes += 1
      rig.flush()
      return 0
    case 0x01:
      let start =
        UInt64(command.load(fromByteOffset: 40, as: UInt32.self))
        | UInt64(command.load(fromByteOffset: 44, as: UInt32.self)) << 32
      let count = UInt64(command.load(fromByteOffset: 48, as: UInt32.self) & 0xffff) + 1
      let first = command.load(fromByteOffset: 24, as: UInt64.self)
      let second = command.load(fromByteOffset: 32, as: UInt64.self)
      var left = count * blockBytes
      var offset = start * blockBytes
      var page: UInt64 = 0
      let pages = (left + DumpRig.page - 1) / DumpRig.page
      while left != 0 {
        let address: UInt64
        if page == 0 {
          address = first
        } else if pages == 2 {
          address = second
        } else {
          guard let list = rig.host(second + (page - 1) * 8, 8) else { return 0x04 }
          address = list.load(as: UInt64.self)
        }
        let step = min(left, DumpRig.page)
        guard address % DumpRig.page == 0, let source = rig.host(address, step) else { return 0x04 }
        guard rig.store(UnsafeRawPointer(source), at: offset, bytes: step) else { return 0x80 }
        left -= step
        offset += step
        page += 1
      }
      writes += 1
      largestWrite = max(largestWrite, count * blockBytes)
      return 0
    default: return 0x01
    }
  }
}

final class VirtioModel: PolledDeviceAccess {
  enum Bus { case mmio, pci }

  let rig: DumpRig
  let bus: Bus
  let base: UInt64 = 0xf_d000_0000
  let notifyBase: UInt64 = 0xf_d100_0000
  let deviceBase: UInt64 = 0xf_d200_0000
  let notifyMultiplier: UInt32 = 4
  let notifyOffset: UInt32 = 3

  var offered: UInt64 = 1 << 32 | 1 << 33 | 1 << 9 | 1 << 6
  var blockSize: UInt32 = 512
  var version: UInt32 = 2
  var queueLimit: UInt32 = 256

  var status: UInt32 = 0
  var accepted: UInt64 = 0
  var deviceSelect: UInt32 = 0
  var driverSelect: UInt32 = 0
  var queueSize: UInt32 = 0
  var descriptors: UInt64 = 0
  var driver: UInt64 = 0
  var device: UInt64 = 0
  var ready = false
  var vector: UInt32 = 0
  var seen: UInt16 = 0
  var usedIndex: UInt16 = 0

  var failAtRequest: Int?
  var silentAtRequest: Int?
  var resetAtRequest: Int?

  var requests = 0
  var writes = 0
  var flushes = 0
  var largestWrite: UInt64 = 0
  var stalled: UInt64 = 0

  init(rig: DumpRig, bus: Bus) {
    self.rig = rig
    self.bus = bus
  }

  var transport: PolledVirtioTransport {
    switch bus {
    case .mmio: return .mmio(base: base)
    case .pci:
      return .pci(
        common: base, notify: notifyBase, notifyMultiplier: notifyMultiplier, device: deviceBase)
    }
  }

  func stall(microseconds: UInt64) { stalled += microseconds }

  private func configuration(_ offset: UInt64) -> UInt32 {
    let sectors = UInt64(rig.disk.count) / 512
    switch offset {
    case 0: return UInt32(truncatingIfNeeded: sectors)
    case 4: return UInt32(truncatingIfNeeded: sectors >> 32)
    case 20: return blockSize
    default: return 0
    }
  }

  private func features() -> UInt32 {
    deviceSelect < 2 ? UInt32(truncatingIfNeeded: offered >> (32 * UInt64(deviceSelect))) : 0
  }

  private func accept(_ value: UInt32) {
    guard driverSelect < 2 else { return }
    let shift = 32 * UInt64(driverSelect)
    accepted = accepted & ~(0xffff_ffff << shift) | UInt64(value) << shift
  }

  private func setStatus(_ value: UInt32) {
    if value == 0 {
      status = 0
      accepted = 0
      ready = false
      queueSize = 0
      seen = 0
      usedIndex = 0
      return
    }
    var next = value
    if next & 8 != 0, status & 8 == 0 {
      // FEATURES_OK stays set only for a subset of the offer with VERSION_1.
      if accepted & ~offered != 0 || accepted & (1 << 32) == 0 { next &= ~8 }
    }
    status = next | status & 0x40
  }

  private func half(_ value: UInt64, _ new: UInt32, high: Bool) -> UInt64 {
    high ? value & 0xffff_ffff | UInt64(new) << 32 : value & ~0xffff_ffff | UInt64(new)
  }

  func load(_ address: UInt64, width: UInt8) -> UInt32 {
    switch bus {
    case .mmio:
      guard width == 4, address >= base else { return 0 }
      let offset = address - base
      if offset >= 0x100 { return configuration(offset - 0x100) }
      switch offset {
      case 0x000: return 0x7472_6976
      case 0x004: return version
      case 0x008: return 2
      case 0x010: return features()
      case 0x034: return queueLimit
      case 0x044: return ready ? 1 : 0
      case 0x070: return status
      case 0x0fc: return 0
      default: return 0
      }
    case .pci:
      if address >= deviceBase { return width == 4 ? configuration(address - deviceBase) : 0 }
      guard address >= base, address < notifyBase else { return 0 }
      switch (address - base, width) {
      case (4, 4): return features()
      case (20, 1): return status
      case (21, 1): return 0
      case (24, 2): return queueSize == 0 ? queueLimit : queueSize
      case (28, 2): return ready ? 1 : 0
      case (30, 2): return notifyOffset
      default: return 0
      }
    }
  }

  func store(_ address: UInt64, width: UInt8, _ value: UInt32) {
    switch bus {
    case .mmio:
      guard width == 4, address >= base else { return }
      switch address - base {
      case 0x014: deviceSelect = value
      case 0x020: accept(value)
      case 0x024: driverSelect = value
      case 0x038: queueSize = value
      case 0x044: ready = value == 1
      case 0x050: if value == 0 { run() }
      case 0x070: setStatus(value)
      case 0x080: descriptors = half(descriptors, value, high: false)
      case 0x084: descriptors = half(descriptors, value, high: true)
      case 0x090: driver = half(driver, value, high: false)
      case 0x094: driver = half(driver, value, high: true)
      case 0x0a0: device = half(device, value, high: false)
      case 0x0a4: device = half(device, value, high: true)
      default: break
      }
    case .pci:
      if address == notifyBase + UInt64(notifyOffset) * UInt64(notifyMultiplier) {
        if width == 2, value == 0 { run() }
        return
      }
      guard address >= base, address < notifyBase else { return }
      switch (address - base, width) {
      case (0, 4): deviceSelect = value
      case (8, 4): driverSelect = value
      case (12, 4): accept(value)
      case (20, 1): setStatus(value)
      case (24, 2): queueSize = value
      case (26, 2): vector = value
      case (28, 2): ready = value == 1
      case (32, 4): descriptors = half(descriptors, value, high: false)
      case (36, 4): descriptors = half(descriptors, value, high: true)
      case (40, 4): driver = half(driver, value, high: false)
      case (44, 4): driver = half(driver, value, high: true)
      case (48, 4): device = half(device, value, high: false)
      case (52, 4): device = half(device, value, high: true)
      default: break
      }
    }
  }

  private func run() {
    // DRIVER_OK with the features accepted, a live queue, and not broken.
    guard status & 0x4c == 0x0c, ready, queueSize != 0, queueSize <= queueLimit,
      let ring = rig.host(driver, 4 + 2 * UInt64(queueSize)),
      let usedRing = rig.host(device, 4 + 8 * UInt64(queueSize))
    else { return }
    let published = ring.load(fromByteOffset: 2, as: UInt16.self)
    while seen != published {
      let head = ring.load(
        fromByteOffset: 4 + 2 * Int(UInt32(seen) % queueSize), as: UInt16.self)
      requests += 1
      if resetAtRequest == requests {
        status |= 0x40
        return
      }
      if silentAtRequest == requests {
        rig.powerCut()
        return
      }
      seen &+= 1
      guard let written = serve(head) else { return }
      let slot = usedRing + 4 + 8 * Int(UInt32(usedIndex) % queueSize)
      slot.storeBytes(of: UInt32(head), as: UInt32.self)
      slot.storeBytes(of: written, toByteOffset: 4, as: UInt32.self)
      usedIndex &+= 1
      usedRing.storeBytes(of: usedIndex, toByteOffset: 2, as: UInt16.self)
    }
  }

  /// Serve the chain at `head`; the bytes the device wrote, nil for a chain
  /// it cannot parse.
  private func serve(_ head: UInt16) -> UInt32? {
    var parts: [(address: UInt64, bytes: UInt32, writable: Bool)] = []
    var index = UInt32(head)
    while true {
      guard index < queueSize, parts.count < Int(queueSize),
        let entry = rig.host(descriptors + UInt64(index) * 16, 16)
      else { return nil }
      let flags = entry.load(fromByteOffset: 12, as: UInt16.self)
      parts.append(
        (
          entry.load(as: UInt64.self), entry.load(fromByteOffset: 8, as: UInt32.self),
          flags & 2 != 0
        ))
      if flags & 1 == 0 { break }
      index = UInt32(entry.load(fromByteOffset: 14, as: UInt16.self))
    }
    guard parts.count >= 2, let first = parts.first, !first.writable, first.bytes == 16,
      let last = parts.last, last.writable, last.bytes == 1,
      let header = rig.host(first.address, 16), let answer = rig.host(last.address, 1)
    else { return nil }
    let type = header.load(as: UInt32.self)
    let sector = header.load(fromByteOffset: 8, as: UInt64.self)
    var result: UInt8 = 0
    rig.caching = accepted & (1 << 9) != 0
    if failAtRequest == requests {
      result = 1
    } else if type == 1 {
      var offset = sector * 512
      var total: UInt64 = 0
      for part in parts.dropFirst().dropLast() {
        guard !part.writable, let source = rig.host(part.address, UInt64(part.bytes)),
          rig.store(UnsafeRawPointer(source), at: offset, bytes: UInt64(part.bytes))
        else {
          result = 1
          break
        }
        offset += UInt64(part.bytes)
        total += UInt64(part.bytes)
      }
      if total == 0 || total % UInt64(blockSize) != 0 { result = 1 }
      if result == 0 {
        writes += 1
        largestWrite = max(largestWrite, total)
      }
    } else if type == 4, accepted & (1 << 9) != 0 {
      flushes += 1
      rig.flush()
    } else {
      result = 2
    }
    answer.storeBytes(of: result, as: UInt8.self)
    return 1
  }
}
