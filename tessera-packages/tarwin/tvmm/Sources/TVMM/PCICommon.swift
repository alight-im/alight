// Virtio 1.3 §4.1.4.3: common configuration BAR of a modern split-ring device.
public struct SplitQueueLayout {
  public var size: UInt16
  public var descriptor: UInt64 = 0
  public var driver: UInt64 = 0
  public var device: UInt64 = 0
  public fileprivate(set) var enabled = false
  public fileprivate(set) var vector: UInt16 = .max

  public init(size: UInt16) { self.size = size }

  public func valid(in ram: GuestAperture, eventIndex: Bool) -> Bool {
    guard size != 0, size <= 32768, size.nonzeroBitCount == 1,
      descriptor % 16 == 0, driver % 2 == 0, device % 4 == 0
    else { return false }
    let n = UInt64(size)
    let event: UInt64 = eventIndex ? 2 : 0
    let spans = [(descriptor, n * 16), (driver, 4 + 2 * n + event), (device, 4 + 8 * n + event)]
    for (i, (base, length)) in spans.enumerated() {
      guard containsSpan(ram, base, length) else { return false }
      for (other, len) in spans.prefix(i) {
        if base >= other ? base - other < len : other - base < length { return false }
      }
    }
    return true
  }
}

/// virtio transport feature bits independent of any one device model.
public enum VirtioPCITransportFeature {
  public static let indirectDescriptors: UInt64 = 1 << 28
  public static let eventIndex: UInt64 = 1 << 29
  public static let version1: UInt64 = 1 << 32
  /// VIRTIO_F_IN_ORDER, feature bit 35. QueuePump services at most one head
  /// at a time and never skips a waiting head, so every PCI queue is in order.
  public static let inOrder: UInt64 = 1 << 35
  /// VIRTIO_F_NOTIFICATION_DATA (virtio 1.3 section 2.9), feature bit 38.
  public static let notificationData: UInt64 = 1 << 38
  /// VIRTIO_F_NOTIF_CONFIG_DATA (virtio 1.3 section 4.1.5.2), feature bit 39.
  public static let notifConfigData: UInt64 = 1 << 39
  /// VIRTIO_F_RING_RESET (virtio 1.3 section 2.6.1), feature bit 40.
  public static let ringReset: UInt64 = 1 << 40
  /// The split-ring transport features every tvmm PCI device implements.
  static let standardRingFeatures: UInt64 =
    indirectDescriptors | eventIndex | inOrder | notificationData | notifConfigData | ringReset
}

public struct PCICommon {
  private let sizes: [UInt16]
  private let vectors: UInt16
  private var devicePage: UInt32 = 0
  private var driverPage: UInt32 = 0
  private var requested: UInt64 = 0
  private var select: UInt16 = 0
  public private(set) var configVector: UInt16 = .max
  public private(set) var generation: UInt8 = 0
  public private(set) var queues: [SplitQueueLayout]
  public private(set) var transport: ModernVirtio

  public init?(features: UInt64, sizes: [UInt16], vectors: UInt16) {
    // Device-specific and explicitly offered ring features plus VERSION_1: no
    // packed queues or access platform.
    // Virtio's original device-specific range is bits 0...23, but
    // virtio-net's UDP segmentation, HASH_REPORT, exact-header-length and RSS
    // bits are architecturally assigned at 54...57, 59 and 60, so the transport
    // admits those device bits explicitly rather than treating the old range as
    // a ceiling.
    let supported: UInt64 = VirtioPCITransportFeature.version1
      | VirtioPCITransportFeature.indirectDescriptors
      | VirtioPCITransportFeature.eventIndex
      | VirtioPCITransportFeature.inOrder
      | VirtioPCITransportFeature.notificationData
      | VirtioPCITransportFeature.notifConfigData
      | VirtioPCITransportFeature.ringReset
      | ((1 << 24) - 1)
      | (1 << 54) | (1 << 55) | (1 << 56) | (1 << 57) | (1 << 59) | (1 << 60)
    guard features & VirtioPCITransportFeature.version1 != 0,
      features & ~supported == 0, vectors <= 2048,
      !sizes.isEmpty, sizes.count <= Int(UInt16.max),
      sizes.allSatisfy({ $0.nonzeroBitCount == 1 && $0 <= 32768 })
    else { return nil }
    self.sizes = sizes
    self.vectors = vectors
    queues = sizes.map(SplitQueueLayout.init)
    transport = ModernVirtio(offered: features)
  }

  public mutating func deviceConfigChanged() { generation &+= 1 }

  public func read(offset: Int, width: Int) -> UInt64? {
    let q = Int(select) < queues.count ? queues[Int(select)] : nil
    switch (offset, width) {
    case (0, 4): return UInt64(devicePage)
    case (4, 4): return devicePage < 2 ? transport.offered >> (devicePage * 32) & 0xffff_ffff : 0
    case (8, 4): return UInt64(driverPage)
    case (12, 4): return driverPage < 2 ? requested >> (driverPage * 32) & 0xffff_ffff : 0
    case (16, 2): return UInt64(configVector)
    case (18, 2): return UInt64(queues.count)
    case (20, 1): return transport.status
    case (21, 1): return UInt64(generation)
    case (22, 2): return UInt64(select)
    case (24, 2): return UInt64(q?.size ?? 0)
    case (26, 2): return UInt64(q?.vector ?? .max)
    case (28, 2): return q?.enabled == true ? 1 : 0
    case (30, 2): return q == nil ? 0 : UInt64(select)
    case (56, 2):
      // tvmm uses the trivial lawful notification-config mapping: each queue's
      // notification data is its queue index. The field exists only after
      // VIRTIO_F_NOTIF_CONFIG_DATA negotiation, so before that it reads zero.
      guard transport.accepted & VirtioPCITransportFeature.notifConfigData != 0, q != nil
      else { return 0 }
      return UInt64(select)
    case (58, 2):
      // Reset is synchronous on tvmm's serialized device lane, so a guest
      // can never observe the in-progress value. Before negotiation the
      // register is inert reserved configuration space and reads as zero;
      // writes still fail until RING_RESET is accepted.
      return 0
    case (60, 2), (62, 2): return 0  // no administration virtqueues are offered
    default:
      guard (32..<56).contains(offset), let q else { return nil }
      let base = (offset - 32) / 8
      let addr = [q.descriptor, q.driver, q.device][base]
      if width == 8 && offset % 8 == 0 { return addr }
      if width == 4 && offset % 4 == 0 { return addr >> ((offset % 8) * 8) & 0xffff_ffff }
      return nil
    }
  }

  // Caller serializes config access. pin must acquire all three ring ranges
  // in this VM atomically; whole-device reset drains I/O and releases all pins
  // before reuse. Individual queue reset drops every device reference to that
  // ring before the driver may release or reuse its backing memory.
  public mutating func write(
    offset: Int, width: Int, value: UInt64, ram: GuestAperture,
    pin: (Int, SplitQueueLayout) -> Bool, reset: () -> Bool,
    validateFeatures: (UInt64) -> Bool,
    resetQueue: (Int) -> Bool = { _ in false }
  ) -> Bool {
    guard [1, 2, 4, 8].contains(width), width == 8 || value >> (width * 8) == 0 else {
      return false
    }
    let idx = Int(select)
    switch (offset, width) {
    case (0, 4): devicePage = UInt32(value)
    case (8, 4): driverPage = UInt32(value)
    case (12, 4):
      guard transport.status == 3 else { return false }
      guard driverPage < 2 else { return value == 0 }
      let shift = Int(driverPage) * 32
      requested = (requested & ~(UInt64(0xffff_ffff) << shift)) | (value << shift)
    case (16, 2): configVector = value < vectors ? UInt16(value) : .max
    case (20, 1):
      if transport.status == 3 && value & 8 != 0
        && (!validateFeatures(requested) || !transport.negotiate(requested))
      { return false }
      guard transport.writeStatus(value, reset) else { return false }
      if value == 0 {
        requested = 0
        select = 0
        configVector = .max
        driverPage = 0
        devicePage = 0
        queues = sizes.map(SplitQueueLayout.init)
      }
    case (22, 2): select = UInt16(value)
    case (58, 2):
      // VIRTIO_F_RING_RESET makes this register exist. Writing one resets
      // only the selected virtqueue. The backend drops its available/used
      // ownership, and the transport returns every per-queue configuration
      // field to the same default as initial discovery: maximum size, no
      // ring addresses, no MSI-X vector and queue_enable zero. Reset
      // completion is synchronous here, so the reset bit never reads as one.
      guard idx < queues.count, transport.status & 8 != 0, transport.status & 128 == 0,
        transport.accepted & VirtioPCITransportFeature.ringReset != 0, value == 1,
        resetQueue(idx)
      else { return false }
      queues[idx] = SplitQueueLayout(size: sizes[idx])
    default:
      guard idx < queues.count, transport.status & 8 != 0, transport.status & 128 == 0 else {
        return false
      }
      if (offset, width) == (26, 2) {
        queues[idx].vector = value < vectors ? UInt16(value) : .max
        return true
      }
      guard !queues[idx].enabled else { return false }
      switch (offset, width) {
      case (24, 2):
        guard value > 0, value.nonzeroBitCount == 1, value <= sizes[idx] else { return false }
        queues[idx].size = UInt16(value)
      case (28, 2):
        let q = queues[idx]
        let eventIndex = requested & VirtioPCITransportFeature.eventIndex != 0
        guard value == 1, q.valid(in: ram, eventIndex: eventIndex), pin(idx, q)
        else { return false }
        queues[idx].enabled = true
      default:
        guard (32..<56).contains(offset) else { return false }
        let base = (offset - 32) / 8
        var addr = [queues[idx].descriptor, queues[idx].driver, queues[idx].device][base]
        if width == 8 && offset % 8 == 0 {
          addr = value
        } else if width == 4 && offset % 4 == 0 {
          let shift = (offset % 8) * 8
          addr = (addr & ~(UInt64(0xffff_ffff) << shift)) | (value << shift)
        } else {
          return false
        }
        switch base {
        case 0: queues[idx].descriptor = addr
        case 1: queues[idx].driver = addr
        default: queues[idx].device = addr
        }
      }
    }
    return true
  }

  public func notify(slot: UInt16, queue: UInt16, service: (Int, SplitQueueLayout) -> Bool) -> Bool
  {
    let idx = Int(queue)
    guard transport.ready(), slot == queue, idx < queues.count, queues[idx].enabled else {
      return false
    }
    return service(idx, queues[idx])
  }

  // MARK: Stopped state (VM-046)

  func encodeState(into out: inout StateWriter) {
    out.put(UInt64(devicePage), 4)
    out.put(UInt64(driverPage), 4)
    out.put(requested, 8)
    out.put(UInt64(select), 2)
    out.put(UInt64(configVector), 2)
    out.put(UInt64(generation), 1)
    out.put(transport.accepted, 8)
    out.put(transport.status, 1)
    out.put(UInt64(queues.count), 2)
    for queue in queues {
      out.put(UInt64(queue.size), 2)
      out.put(UInt64(queue.vector), 2)
      out.put(queue.enabled)
      out.put(queue.descriptor, 8)
      out.put(queue.driver, 8)
      out.put(queue.device, 8)
    }
  }

  /// The transport a record describes, built over this one's construction.
  /// Nil unless a driver could have brought this transport to that state.
  func decodedState(from input: inout StateReader, ram: GuestAperture) -> PCICommon? {
    var next = self
    next.devicePage = UInt32(input.take(4))
    next.driverPage = UInt32(input.take(4))
    next.requested = input.take(8)
    next.select = UInt16(input.take(2))
    next.configVector = UInt16(input.take(2))
    next.generation = UInt8(input.take(1))
    next.transport.accepted = input.take(8)
    next.transport.status = input.take(1)
    guard Int(input.take(2)) == sizes.count, !input.failed else { return nil }
    let status = next.transport.status
    let accepted = next.transport.accepted
    // The status values `writeStatus` can reach, with or without FAILED.
    guard [0, 1, 3, 11, 15].contains(status & 0x7f), status & 0x70 == 0,
      accepted & ~next.transport.offered == 0,
      status & 8 == 0 ? accepted == 0 : accepted == next.requested && accepted & (1 << 32) != 0,
      status & 0x7f != 0 || (next.requested == 0 && status == 0),
      next.configVector == .max || next.configVector < vectors
    else { return nil }
    let eventIndex = accepted & VirtioPCITransportFeature.eventIndex != 0
    for index in sizes.indices {
      var queue = SplitQueueLayout(size: UInt16(input.take(2)))
      queue.vector = UInt16(input.take(2))
      queue.enabled = input.flag()
      queue.descriptor = input.take(8)
      queue.driver = input.take(8)
      queue.device = input.take(8)
      guard !input.failed, queue.size != 0, queue.size.nonzeroBitCount == 1,
        queue.size <= sizes[index], queue.vector == .max || queue.vector < vectors
      else { return nil }
      if queue.enabled {
        guard status & 8 != 0, queue.valid(in: ram, eventIndex: eventIndex) else {
          return nil
        }
      }
      next.queues[index] = queue
    }
    return next
  }
}
