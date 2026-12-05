import Synchronization

// The polled network driver for a version 1 virtio-net device (Virtual I/O
// Device specification 1.2, sections 2.7, 3.1, 4.1.4, 4.2.2 and 5.1), over
// either register transport. It exists for the stopped-machine debugger, not
// for the process network stack: receive and transmit queues are fixed split
// rings in the debug work area, interrupts are suppressed, one transmit is in
// flight at a time and every wait is bounded.
//
// Work area pages: 0 the receive descriptor table and, at byte 2048, its
// available ring; 1 the receive used ring; 2 and 3 the same transmit control
// pair; 4 through 6 eight 1,536-byte receive slots; 7 the transmit header
// and frame buffer. Each receive slot begins with the modern twelve-byte
// virtio-net header. No segmentation, checksum offload, multi-queue or
// control queue feature is negotiated: the debug wire performs its own
// checksums and is deliberately one fixed endpoint.

enum VirtioNetFeature {
  static let mtu: UInt64 = 1 << 3
  static let mac: UInt64 = 1 << 5
  static let status: UInt64 = 1 << 16
}

public enum PolledVirtioNetLayout {
  public static let controlPages: UInt64 = 4
  public static let requiredPages: UInt64 = 8
  public static let queueEntries: UInt32 = 8
  public static let availableOffset: UInt64 = 2048
  public static let headerBytes: UInt64 = 12
  public static let rxSlotBytes: UInt64 = 1536
  static let rxFirstPage: UInt64 = 4
  static let txPage: UInt64 = 7
}

public struct PolledVirtioNet<Access: PolledDeviceAccess>: PolledNetworkDevice, ~Copyable {
  let access: Access
  let transport: PolledVirtioTransport
  let work: PolledWorkArea
  let limits: PolledLimits

  /// The device's configured Ethernet address, read as one consistent
  /// configuration snapshot. The debugger endpoint must use this address;
  /// inventing a second local address would make ARP answers inconsistent.
  public private(set) var mac: DebugMacAddress = 0
  /// Link state when the device negotiates VIRTIO_NET_F_STATUS, nil when it
  /// does not report one. Link loss does not fail the driver: frames simply
  /// do not arrive while the medium is down.
  public private(set) var linkUp: Bool?
  public private(set) var maximumFrameBytes: UInt64 = DebugNetworkLayout.maximumFrameBytes
  public private(set) var failed = false
  /// Frames completed by the transmit and receive queues since bring-up.
  /// These counts are diagnostic evidence and wrap only after 2^64 frames.
  public private(set) var transmittedFrames: UInt64 = 0
  public private(set) var receivedFrames: UInt64 = 0

  private var rxNotifyAddress: UInt64 = 0
  private var txNotifyAddress: UInt64 = 0
  private var rxAvailable: UInt16 = 0
  private var rxUsed: UInt16 = 0
  private var txAvailable: UInt16 = 0
  private var txUsed: UInt16 = 0

  /// Take over the network device behind `transport`. Nil when it is not a
  /// version 1 virtio-net device with a usable MAC configuration, does not
  /// come up within the limits, offers queues of fewer than eight entries,
  /// or the work area does not hold the fixed control and packet pages.
  public init?(
    access: Access, transport: PolledVirtioTransport, work: PolledWorkArea,
    limits: PolledLimits = PolledLimits()
  ) {
    self.access = access
    self.transport = transport
    self.work = work
    self.limits = limits
    guard work.pages >= PolledVirtioNetLayout.requiredPages, start() else { return nil }
  }

  // MARK: Transport

  var status: UInt32 {
    switch transport {
    case .mmio(let base): return access.load(base + VirtioMmio.status, width: 4)
    case .pci(let common, _, _, _): return access.load(common + VirtioPci.status, width: 1)
    }
  }

  func setStatus(_ value: UInt32) {
    switch transport {
    case .mmio(let base): access.store(base + VirtioMmio.status, width: 4, value)
    case .pci(let common, _, _, _): access.store(common + VirtioPci.status, width: 1, value)
    }
  }

  func deviceFeatures() -> UInt64 {
    var features: UInt64 = 0
    var word: UInt32 = 0
    while word < 2 {
      switch transport {
      case .mmio(let base):
        access.store(base + VirtioMmio.deviceFeaturesSelect, width: 4, word)
        features |= UInt64(access.load(base + VirtioMmio.deviceFeatures, width: 4)) << (32 * word)
      case .pci(let common, _, _, _):
        access.store(common + VirtioPci.deviceFeaturesSelect, width: 4, word)
        features |= UInt64(access.load(common + VirtioPci.deviceFeatures, width: 4)) << (32 * word)
      }
      word += 1
    }
    return features
  }

  func setDriverFeatures(_ features: UInt64) {
    var word: UInt32 = 0
    while word < 2 {
      let value = UInt32(truncatingIfNeeded: features >> (32 * UInt64(word)))
      switch transport {
      case .mmio(let base):
        access.store(base + VirtioMmio.driverFeaturesSelect, width: 4, word)
        access.store(base + VirtioMmio.driverFeatures, width: 4, value)
      case .pci(let common, _, _, _):
        access.store(common + VirtioPci.driverFeaturesSelect, width: 4, word)
        access.store(common + VirtioPci.driverFeatures, width: 4, value)
      }
      word += 1
    }
  }

  func configurationGeneration() -> UInt32 {
    switch transport {
    case .mmio(let base): return access.load(base + VirtioMmio.configurationGeneration, width: 4)
    case .pci(let common, _, _, _):
      return access.load(common + VirtioPci.configurationGeneration, width: 1)
    }
  }

  func configuration(_ offset: UInt64, width: UInt8) -> UInt32 {
    switch transport {
    case .mmio(let base): return access.load(base + VirtioMmio.configuration + offset, width: width)
    case .pci(_, _, _, let device): return access.load(device + offset, width: width)
    }
  }

  func store64(_ address: UInt64, _ value: UInt64) {
    access.store(address, width: 4, UInt32(truncatingIfNeeded: value))
    access.store(address + 4, width: 4, UInt32(truncatingIfNeeded: value >> 32))
  }

  /// Give one queue its size and rings and turn it on. The result is the
  /// transport-specific notification address, nil when the device offers
  /// fewer entries or refuses the queue state.
  mutating func enableQueue(
    _ queue: UInt32, descriptors: UInt64, driver: UInt64, device: UInt64
  ) -> UInt64? {
    let entries = PolledVirtioNetLayout.queueEntries
    switch transport {
    case .mmio(let base):
      access.store(base + VirtioMmio.queueSelect, width: 4, queue)
      if access.load(base + VirtioMmio.queueReady, width: 4) != 0 { return nil }
      if access.load(base + VirtioMmio.queueSizeMax, width: 4) < entries { return nil }
      access.store(base + VirtioMmio.queueSize, width: 4, entries)
      store64(base + VirtioMmio.queueDescriptors, descriptors)
      store64(base + VirtioMmio.queueDriver, driver)
      store64(base + VirtioMmio.queueDevice, device)
      access.store(base + VirtioMmio.queueReady, width: 4, 1)
      guard access.load(base + VirtioMmio.queueReady, width: 4) == 1 else { return nil }
      return base + VirtioMmio.queueNotify
    case .pci(let common, let notify, let multiplier, _):
      access.store(common + VirtioPci.configurationVector, width: 2, VirtioPci.noVector)
      access.store(common + VirtioPci.queueSelect, width: 2, queue)
      if access.load(common + VirtioPci.queueSize, width: 2) < entries { return nil }
      access.store(common + VirtioPci.queueSize, width: 2, entries)
      access.store(common + VirtioPci.queueVector, width: 2, VirtioPci.noVector)
      store64(common + VirtioPci.queueDescriptors, descriptors)
      store64(common + VirtioPci.queueDriver, driver)
      store64(common + VirtioPci.queueDevice, device)
      let offset = UInt64(access.load(common + VirtioPci.queueNotifyOffset, width: 2))
      access.store(common + VirtioPci.queueEnable, width: 2, 1)
      guard access.load(common + VirtioPci.queueEnable, width: 2) == 1 else { return nil }
      return notify + offset * UInt64(multiplier)
    }
  }

  func notify(_ address: UInt64, queue: UInt32) {
    switch transport {
    case .mmio: access.store(address, width: 4, queue)
    case .pci: access.store(address, width: 2, queue)
    }
  }

  // MARK: Bring-up

  mutating func start() -> Bool {
    if case .mmio(let base) = transport {
      guard access.load(base + VirtioMmio.magic, width: 4) == 0x7472_6976,
        access.load(base + VirtioMmio.version, width: 4) == 2,
        access.load(base + VirtioMmio.deviceIdentifier, width: 4) == 1
      else { return false }
    }

    // Reset first: the network driver process's queues and DMA state are
    // gone. The debug driver never reuses their ring memory.
    setStatus(0)
    var waited: UInt64 = 0
    while status != 0 {
      if waited >= limits.resetMicroseconds { return false }
      access.stall(microseconds: 1000)
      waited += 1000
    }
    setStatus(VirtioStatus.acknowledge)
    setStatus(VirtioStatus.acknowledge | VirtioStatus.driver)

    let offered = deviceFeatures()
    guard offered & VirtioFeature.version1 != 0, offered & VirtioNetFeature.mac != 0
    else { return fail() }
    let accepted =
      VirtioFeature.version1 | VirtioNetFeature.mac
      | (offered & (VirtioFeature.accessPlatform | VirtioNetFeature.status | VirtioNetFeature.mtu))
    setDriverFeatures(accepted)
    let negotiating = VirtioStatus.acknowledge | VirtioStatus.driver | VirtioStatus.featuresOk
    setStatus(negotiating)
    guard status & VirtioStatus.featuresOk != 0 else { return fail() }

    // Read one consistent device-configuration snapshot. The device is not
    // trusted to keep the MAC stable while its generation changes.
    var b0: UInt8 = 0
    var b1: UInt8 = 0
    var b2: UInt8 = 0
    var b3: UInt8 = 0
    var b4: UInt8 = 0
    var b5: UInt8 = 0
    var link = false
    var mtu: UInt16 = 1500
    var attempts = 0
    while true {
      let before = configurationGeneration()
      b0 = UInt8(configuration(0, width: 1))
      b1 = UInt8(configuration(1, width: 1))
      b2 = UInt8(configuration(2, width: 1))
      b3 = UInt8(configuration(3, width: 1))
      b4 = UInt8(configuration(4, width: 1))
      b5 = UInt8(configuration(5, width: 1))
      if accepted & VirtioNetFeature.status != 0 {
        link = configuration(6, width: 1) & 1 != 0
      }
      if accepted & VirtioNetFeature.mtu != 0 {
        mtu = UInt16(configuration(10, width: 2))
      }
      if configurationGeneration() == before { break }
      attempts += 1
      if attempts == 8 { return fail() }
    }
    let nonzero = b0 != 0 || b1 != 0 || b2 != 0 || b3 != 0 || b4 != 0 || b5 != 0
    guard b0 & 1 == 0, nonzero, mtu >= 68 else { return fail() }
    mac =
      UInt64(b0) << 40 | UInt64(b1) << 32 | UInt64(b2) << 24 | UInt64(b3) << 16
      | UInt64(b4) << 8 | UInt64(b5)
    linkUp = accepted & VirtioNetFeature.status == 0 ? nil : link
    if accepted & VirtioNetFeature.mtu != 0 {
      maximumFrameBytes = min(DebugNetworkLayout.maximumFrameBytes, UInt64(mtu) + 14)
    }

    work.zero(page: 0, count: PolledVirtioNetLayout.requiredPages)
    // Suppress interrupts on both available rings. All completion discovery
    // is by polling the used indexes.
    storeWord16(work.pointer(page: 0), PolledVirtioNetLayout.availableOffset, 1)
    storeWord16(work.pointer(page: 2), PolledVirtioNetLayout.availableOffset, 1)
    publishInitialReceiveBuffers()

    let rxDescriptors = work.busAddress(page: 0)
    let rxDriver = rxDescriptors + PolledVirtioNetLayout.availableOffset
    let rxDevice = work.busAddress(page: 1)
    let txDescriptors = work.busAddress(page: 2)
    let txDriver = txDescriptors + PolledVirtioNetLayout.availableOffset
    let txDevice = work.busAddress(page: 3)
    guard let rxNotify = enableQueue(0, descriptors: rxDescriptors, driver: rxDriver, device: rxDevice),
      let txNotify = enableQueue(1, descriptors: txDescriptors, driver: txDriver, device: txDevice)
    else { return fail() }
    rxNotifyAddress = rxNotify
    txNotifyAddress = txNotify
    setStatus(negotiating | VirtioStatus.driverOk)
    // The initial receive buffers are already published in ring memory;
    // this kick lets a device that does not inspect them at DRIVER_OK take
    // them before the first packet arrives.
    notify(rxNotifyAddress, queue: 0)
    return true
  }

  func fail() -> Bool {
    setStatus(status | VirtioStatus.failed)
    return false
  }

  // MARK: Ring memory

  func rxBufferPointer(_ slot: UInt64) -> UnsafeMutableRawPointer {
    work.pointer(page: PolledVirtioNetLayout.rxFirstPage) + Int(slot * PolledVirtioNetLayout.rxSlotBytes)
  }

  func rxBufferBus(_ slot: UInt64) -> UInt64 {
    work.busAddress(page: PolledVirtioNetLayout.rxFirstPage) + slot * PolledVirtioNetLayout.rxSlotBytes
  }

  func writeReceiveDescriptor(_ slot: UInt64) {
    let table = work.pointer(page: 0)
    let descriptor = UInt64(slot) * 16
    storeWord64(table, descriptor, rxBufferBus(slot))
    storeWord32(table, descriptor + 8, UInt32(PolledVirtioNetLayout.rxSlotBytes))
    storeWord16(table, descriptor + 12, 2)
    storeWord16(table, descriptor + 14, 0)
  }

  mutating func publishInitialReceiveBuffers() {
    let entries = UInt64(PolledVirtioNetLayout.queueEntries)
    let ring = work.pointer(page: 0) + Int(PolledVirtioNetLayout.availableOffset)
    var slot: UInt64 = 0
    while slot < entries {
      writeReceiveDescriptor(slot)
      storeWord16(ring, 4 + 2 * slot, UInt16(slot))
      slot += 1
    }
    rxAvailable = UInt16(entries)
    (ring + 2).assumingMemoryBound(to: Atomic<UInt16>.self).pointee.store(
      rxAvailable.littleEndian, ordering: .sequentiallyConsistent)
  }

  mutating func repostReceiveBuffer(_ slot: UInt64) {
    let entries = UInt64(PolledVirtioNetLayout.queueEntries)
    writeReceiveDescriptor(slot)
    let ring = work.pointer(page: 0) + Int(PolledVirtioNetLayout.availableOffset)
    storeWord16(ring, 4 + 2 * (UInt64(rxAvailable) % entries), UInt16(slot))
    rxAvailable &+= 1
    (ring + 2).assumingMemoryBound(to: Atomic<UInt16>.self).pointee.store(
      rxAvailable.littleEndian, ordering: .sequentiallyConsistent)
    notify(rxNotifyAddress, queue: 0)
  }

  /// Wait for a used index to pass `seen`, bounded exactly like a polled
  /// storage request. A device that disappears, asks for reset, reports the
  /// driver failure bit or stops answering is never driven again.
  mutating func waitForUsed(_ usedRing: UnsafeMutableRawPointer, seen: UInt16) -> Bool {
    var spins: UInt64 = 0
    var waited: UInt64 = 0
    while deviceWord16(usedRing, 2) == seen {
      if spins < limits.spins {
        spins += 1
        continue
      }
      let state = status
      if state == 0 || state & VirtioStatus.needsReset != 0
        || state & VirtioStatus.failed != 0 || waited >= limits.commandMicroseconds
      {
        failed = true
        return false
      }
      access.stall(microseconds: limits.pollMicroseconds)
      waited += limits.pollMicroseconds
    }
    return true
  }

  // MARK: Packets

  public mutating func transmitFrame(length: UInt64, byte: (UInt64) -> UInt8) -> Bool {
    guard !failed, length >= DebugNetworkLayout.ethernetHeaderBytes,
      length <= maximumFrameBytes, length <= UInt64(UInt32.max) - PolledVirtioNetLayout.headerBytes
    else { return false }
    let entries = UInt64(PolledVirtioNetLayout.queueEntries)
    let table = work.pointer(page: 2)
    let buffer = work.pointer(page: PolledVirtioNetLayout.txPage)
    var index: UInt64 = 0
    while index < PolledVirtioNetLayout.headerBytes {
      buffer.storeBytes(of: 0, toByteOffset: Int(index), as: UInt8.self)
      index += 1
    }
    index = 0
    while index < length {
      buffer.storeBytes(
        of: byte(index), toByteOffset: Int(PolledVirtioNetLayout.headerBytes + index),
        as: UInt8.self)
      index += 1
    }

    // One device-readable descriptor holds the modern virtio-net header
    // followed by the complete Ethernet frame.
    storeWord64(table, 0, work.busAddress(page: PolledVirtioNetLayout.txPage))
    storeWord32(table, 8, UInt32(PolledVirtioNetLayout.headerBytes + length))
    storeWord16(table, 12, 0)
    storeWord16(table, 14, 0)

    let ring = table + Int(PolledVirtioNetLayout.availableOffset)
    storeWord16(ring, 4 + 2 * (UInt64(txAvailable) % entries), 0)
    txAvailable &+= 1
    (ring + 2).assumingMemoryBound(to: Atomic<UInt16>.self).pointee.store(
      txAvailable.littleEndian, ordering: .sequentiallyConsistent)
    notify(txNotifyAddress, queue: 1)

    let usedRing = work.pointer(page: 3)
    guard waitForUsed(usedRing, seen: txUsed) else { return false }
    let before = txUsed
    let delta = deviceWord16(usedRing, 2) &- before
    guard delta == 1 else {
      failed = true
      return false
    }
    let position = UInt64(before) % entries
    let finished = deviceWord32(usedRing, 4 + 8 * position)
    txUsed &+= 1
    guard finished == 0 else {
      failed = true
      return false
    }
    transmittedFrames &+= 1
    return true
  }

  public mutating func receiveFrame(
    into buffer: UnsafeMutableRawBufferPointer
  ) -> PolledNetworkReceive {
    guard !failed, UInt64(buffer.count) >= maximumFrameBytes else {
      failed = true
      return .failed
    }
    let entries = UInt64(PolledVirtioNetLayout.queueEntries)
    let usedRing = work.pointer(page: 1)
    let index = deviceWord16(usedRing, 2)
    let delta = index &- rxUsed
    guard delta != 0 else { return .empty }
    guard UInt64(delta) <= entries else {
      failed = true
      return .failed
    }

    let position = UInt64(rxUsed) % entries
    let identifier = deviceWord32(usedRing, 4 + 8 * position)
    let written = deviceWord32(usedRing, 4 + 8 * position + 4)
    guard identifier < PolledVirtioNetLayout.queueEntries,
      UInt64(written) > PolledVirtioNetLayout.headerBytes,
      UInt64(written) <= PolledVirtioNetLayout.rxSlotBytes
    else {
      failed = true
      return .failed
    }
    let slot = UInt64(identifier)
    let frameBytes = UInt64(written) - PolledVirtioNetLayout.headerBytes
    guard frameBytes <= maximumFrameBytes else {
      failed = true
      return .failed
    }

    if let destination = buffer.baseAddress {
      destination.copyMemory(
        from: UnsafeRawPointer(rxBufferPointer(slot) + Int(PolledVirtioNetLayout.headerBytes)),
        byteCount: Int(frameBytes))
    }
    rxUsed &+= 1
    repostReceiveBuffer(slot)
    receivedFrames &+= 1
    return .frame(bytes: frameBytes)
  }
}
