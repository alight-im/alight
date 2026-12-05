import TarwinDebugImage

// A model of a version 1 virtio-net device over MMIO or PCI, written from
// the virtio device contract rather than from `PolledVirtioNet`. The model
// keeps receive descriptors pending until a frame arrives, as a device does;
// consuming them early would make the driver's reposting behavior untestable.

final class VirtioNetModel: PolledDeviceAccess {
  enum Bus { case mmio, pci }

  struct QueueState {
    var size: UInt32 = 0
    var descriptors: UInt64 = 0
    var driver: UInt64 = 0
    var device: UInt64 = 0
    var ready = false
    var seen: UInt16 = 0
    var used: UInt16 = 0
  }

  let rig: DumpRig
  let bus: Bus
  let base: UInt64 = 0xf_c000_0000
  let notifyBase: UInt64 = 0xf_c100_0000
  let deviceBase: UInt64 = 0xf_c200_0000
  let notifyMultiplier: UInt32 = 4
  let notifyOffset: UInt32 = 5

  /// CSUM and GUEST_CSUM are deliberately offered as well: the debug driver
  /// must negotiate only the small feature subset it implements, and the
  /// device must still operate correctly without offloading.
  var offered: UInt64 = 1 | 1 << 1 | 1 << 3 | 1 << 5 | 1 << 16 | 1 << 32 | 1 << 33
  var macBytes: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x15]
  var mtu: UInt16 = 1500
  var link = true
  var queueLimit: UInt32 = 256
  var generation: UInt32 = 0

  var status: UInt32 = 0
  var accepted: UInt64 = 0
  var deviceSelect: UInt32 = 0
  var driverSelect: UInt32 = 0
  var queueSelect: UInt32 = 0
  var queues = [QueueState(), QueueState()]

  var pendingReceive: [UInt16] = []
  var incoming: [[UInt8]] = []
  var transmitted: [[UInt8]] = []
  var invalidChains = 0
  var transmitRequests = 0
  var receiveCompletions = 0
  var stalled: UInt64 = 0

  var silentAtTransmit: Int?
  var resetAtTransmit: Int?
  var corruptReceiveLength: UInt32?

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

  private func half(_ value: UInt64, _ new: UInt32, high: Bool) -> UInt64 {
    high ? value & 0xffff_ffff | UInt64(new) << 32 : value & ~0xffff_ffff | UInt64(new)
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
      queues = [QueueState(), QueueState()]
      pendingReceive = []
      return
    }
    var next = value
    if next & 8 != 0, status & 8 == 0 {
      if accepted & ~offered != 0 || accepted & (1 << 32) == 0 { next &= ~8 }
    }
    status = next | status & 0x40
  }

  private func configurationByte(_ offset: UInt64) -> UInt8 {
    switch offset {
    case 0...5: return macBytes[Int(offset)]
    case 6: return link ? 1 : 0
    case 8: return 1
    case 10: return UInt8(mtu & 0xff)
    case 11: return UInt8(mtu >> 8)
    default: return 0
    }
  }

  private func configuration(_ offset: UInt64, width: UInt8) -> UInt32 {
    var value: UInt32 = 0
    var index: UInt8 = 0
    while index < width {
      value |= UInt32(configurationByte(offset + UInt64(index))) << (8 * UInt32(index))
      index += 1
    }
    return value
  }

  func load(_ address: UInt64, width: UInt8) -> UInt32 {
    switch bus {
    case .mmio:
      guard width == 4 || width == 2 || width == 1, address >= base else { return 0 }
      let offset = address - base
      if offset >= 0x100 { return configuration(offset - 0x100, width: width) }
      guard width == 4 else { return 0 }
      switch offset {
      case 0x000: return 0x7472_6976
      case 0x004: return 2
      case 0x008: return 1
      case 0x010: return features()
      case 0x034: return queueLimit
      case 0x044: return queues[Int(queueSelect)].ready ? 1 : 0
      case 0x070: return status
      case 0x0fc: return generation
      default: return 0
      }
    case .pci:
      if address >= deviceBase { return configuration(address - deviceBase, width: width) }
      guard address >= base, address < notifyBase else { return 0 }
      switch (address - base, width) {
      case (4, 4): return features()
      case (20, 1): return status
      case (21, 1): return generation
      case (24, 2):
        let queue = queues[Int(queueSelect)]
        return queue.size == 0 ? queueLimit : queue.size
      case (28, 2): return queues[Int(queueSelect)].ready ? 1 : 0
      case (30, 2): return notifyOffset
      default: return 0
      }
    }
  }

  private func storeQueueAddress(_ offset: UInt64, _ value: UInt32) {
    var queue = queues[Int(queueSelect)]
    switch offset {
    case 32: queue.descriptors = half(queue.descriptors, value, high: false)
    case 36: queue.descriptors = half(queue.descriptors, value, high: true)
    case 40: queue.driver = half(queue.driver, value, high: false)
    case 44: queue.driver = half(queue.driver, value, high: true)
    case 48: queue.device = half(queue.device, value, high: false)
    case 52: queue.device = half(queue.device, value, high: true)
    default: break
    }
    queues[Int(queueSelect)] = queue
  }

  func store(_ address: UInt64, width: UInt8, _ value: UInt32) {
    switch bus {
    case .mmio:
      guard width == 4, address >= base else { return }
      let offset = address - base
      switch offset {
      case 0x014: deviceSelect = value
      case 0x020: accept(value)
      case 0x024: driverSelect = value
      case 0x030: queueSelect = value < 2 ? value : 0
      case 0x038: queues[Int(queueSelect)].size = value
      case 0x044: queues[Int(queueSelect)].ready = value == 1
      case 0x050: notify(queue: value)
      case 0x070: setStatus(value)
      case 0x080, 0x084, 0x090, 0x094, 0x0a0, 0x0a4:
        var queue = queues[Int(queueSelect)]
        switch offset {
        case 0x080: queue.descriptors = half(queue.descriptors, value, high: false)
        case 0x084: queue.descriptors = half(queue.descriptors, value, high: true)
        case 0x090: queue.driver = half(queue.driver, value, high: false)
        case 0x094: queue.driver = half(queue.driver, value, high: true)
        case 0x0a0: queue.device = half(queue.device, value, high: false)
        default: queue.device = half(queue.device, value, high: true)
        }
        queues[Int(queueSelect)] = queue
      default: break
      }
    case .pci:
      if address == notifyBase + UInt64(notifyOffset) * UInt64(notifyMultiplier) {
        if width == 2 { notify(queue: value) }
        return
      }
      guard address >= base, address < notifyBase else { return }
      switch (address - base, width) {
      case (0, 4): deviceSelect = value
      case (8, 4): driverSelect = value
      case (12, 4): accept(value)
      case (20, 1): setStatus(value)
      case (22, 2): queueSelect = value < 2 ? value : 0
      case (24, 2): queues[Int(queueSelect)].size = value
      case (28, 2): queues[Int(queueSelect)].ready = value == 1
      case (32, 4), (36, 4), (40, 4), (44, 4), (48, 4), (52, 4):
        storeQueueAddress(address - base, value)
      default: break
      }
    }
  }

  /// Give the model one frame from the network. Delivery happens whenever a
  /// posted receive descriptor is available, now or after the driver reposts.
  func ingest(_ frame: [UInt8]) {
    incoming.append(frame)
    deliverReceivedFrames()
  }

  private func live(_ queue: Int) -> Bool {
    status & 0x4c == 0x0c && queues[queue].ready && queues[queue].size != 0
      && queues[queue].size <= queueLimit
  }

  private func notify(queue value: UInt32) {
    guard value < 2, live(Int(value)) else { return }
    if value == 0 {
      harvestReceiveDescriptors()
      deliverReceivedFrames()
    } else {
      serveTransmits()
    }
  }

  private func harvestReceiveDescriptors() {
    var queue = queues[0]
    guard let ring = rig.host(queue.driver, 4 + 2 * UInt64(queue.size)) else { return }
    let published = ring.load(fromByteOffset: 2, as: UInt16.self)
    while queue.seen != published {
      guard published &- queue.seen <= UInt16(queue.size) else { return }
      let position = Int(UInt32(queue.seen) % queue.size)
      let head = ring.load(fromByteOffset: 4 + 2 * position, as: UInt16.self)
      pendingReceive.append(head)
      queue.seen &+= 1
    }
    queues[0] = queue
  }

  private func postUsed(queue index: Int, head: UInt16, written: UInt32) {
    var queue = queues[index]
    guard let usedRing = rig.host(queue.device, 4 + 8 * UInt64(queue.size)) else { return }
    let slot = usedRing + 4 + 8 * Int(UInt32(queue.used) % queue.size)
    slot.storeBytes(of: UInt32(head), as: UInt32.self)
    slot.storeBytes(of: written, toByteOffset: 4, as: UInt32.self)
    queue.used &+= 1
    usedRing.storeBytes(of: queue.used, toByteOffset: 2, as: UInt16.self)
    queues[index] = queue
  }

  private func receiveDescriptor(_ head: UInt16) -> (address: UInt64, bytes: UInt32)? {
    let queue = queues[0]
    guard head < queue.size,
      let entry = rig.host(queue.descriptors + UInt64(head) * 16, 16)
    else { return nil }
    let flags = entry.load(fromByteOffset: 12, as: UInt16.self)
    guard flags & 2 != 0, flags & 1 == 0 else { return nil }
    return (entry.load(as: UInt64.self), entry.load(fromByteOffset: 8, as: UInt32.self))
  }

  private func deliverReceivedFrames() {
    while !incoming.isEmpty, let head = pendingReceive.first {
      let frame = incoming[0]
      guard let descriptor = receiveDescriptor(head),
        descriptor.bytes >= UInt32(12 + frame.count),
        let target = rig.host(descriptor.address, UInt64(descriptor.bytes))
      else {
        invalidChains += 1
        return
      }
      target.initializeMemory(as: UInt8.self, repeating: 0, count: 12)
      frame.withUnsafeBytes { bytes in
        if let source = bytes.baseAddress {
          target.advanced(by: 12).copyMemory(from: source, byteCount: frame.count)
        }
      }
      pendingReceive.removeFirst()
      incoming.removeFirst()
      var written = UInt32(12 + frame.count)
      if let corrupt = corruptReceiveLength {
        written = corrupt
        corruptReceiveLength = nil
      }
      postUsed(queue: 0, head: head, written: written)
      receiveCompletions += 1
    }
  }

  private func serveTransmits() {
    var queue = queues[1]
    guard let ring = rig.host(queue.driver, 4 + 2 * UInt64(queue.size)) else { return }
    let published = ring.load(fromByteOffset: 2, as: UInt16.self)
    while queue.seen != published {
      guard published &- queue.seen <= UInt16(queue.size) else { return }
      let position = Int(UInt32(queue.seen) % queue.size)
      let head = ring.load(fromByteOffset: 4 + 2 * position, as: UInt16.self)
      queue.seen &+= 1
      transmitRequests += 1
      if resetAtTransmit == transmitRequests {
        queues[1] = queue
        status |= 0x40
        return
      }
      if silentAtTransmit == transmitRequests {
        queues[1] = queue
        return
      }
      guard head < queue.size,
        let entry = rig.host(queue.descriptors + UInt64(head) * 16, 16)
      else {
        invalidChains += 1
        queues[1] = queue
        return
      }
      let flags = entry.load(fromByteOffset: 12, as: UInt16.self)
      let length = entry.load(fromByteOffset: 8, as: UInt32.self)
      guard flags & 3 == 0, length >= 12, length <= 4096,
        let source = rig.host(entry.load(as: UInt64.self), UInt64(length))
      else {
        invalidChains += 1
        queues[1] = queue
        return
      }
      // The modern header is exactly twelve bytes. A transmitted frame is
      // the bytes after it; checksum and segmentation offload were not
      // negotiated, so the device takes the frame unchanged.
      for index in 0..<12 where source.load(fromByteOffset: index, as: UInt8.self) != 0 {
        invalidChains += 1
        queues[1] = queue
        return
      }
      transmitted.append(
        Array(UnsafeRawBufferPointer(start: source + 12, count: Int(length) - 12)))
      postUsed(queue: 1, head: head, written: 0)
      queue.used = queues[1].used
    }
    queues[1] = queue
  }
}
