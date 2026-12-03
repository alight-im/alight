import Synchronization

// The polled dump writer for a virtio block boot device (Virtual I/O Device
// specification 1.2, sections 2.7, 3.1, 4.1.4, 4.2.2 and 5.2), over either
// transport of a version 1 device: memory-mapped registers or the PCI
// common, notification and device configuration structures the composition
// located at boot.
//
// The device is reset and brought up again with one split queue of four
// descriptors in the debug image's work area, interrupts suppressed. One
// request is in flight at a time and its completion is found by reading the
// used ring's index.
//
// Work area pages: 0 the descriptor table and, at byte 2048, the available
// ring; 1 the used ring; 2 the request header and, at byte 64, its status
// byte; 3 and up the transfer buffer.
public enum PolledVirtioLayout {
  public static let controlPages: UInt64 = 3
  public static let maxTransferPages: UInt64 = 512
  static let queueEntries: UInt32 = 4
  static let availableOffset: UInt64 = 2048
  static let statusOffset: UInt64 = 64
}

/// Where a version 1 virtio device's registers are.
public enum PolledVirtioTransport: Sendable {
  /// Virtio over MMIO, version 2 register layout at `base`.
  case mmio(base: UInt64)
  /// Virtio over PCI: the common configuration, the notification area with
  /// its offset multiplier, and the device configuration.
  case pci(common: UInt64, notify: UInt64, notifyMultiplier: UInt32, device: UInt64)
}

enum VirtioStatus {
  static let acknowledge: UInt32 = 1
  static let driver: UInt32 = 2
  static let driverOk: UInt32 = 4
  static let featuresOk: UInt32 = 8
  static let needsReset: UInt32 = 0x40
  static let failed: UInt32 = 0x80
}

enum VirtioFeature {
  static let readOnly: UInt64 = 1 << 5
  static let blockSize: UInt64 = 1 << 6
  static let flush: UInt64 = 1 << 9
  static let version1: UInt64 = 1 << 32
  static let accessPlatform: UInt64 = 1 << 33
}

enum VirtioMmio {
  static let magic: UInt64 = 0x000
  static let version: UInt64 = 0x004
  static let deviceIdentifier: UInt64 = 0x008
  static let deviceFeatures: UInt64 = 0x010
  static let deviceFeaturesSelect: UInt64 = 0x014
  static let driverFeatures: UInt64 = 0x020
  static let driverFeaturesSelect: UInt64 = 0x024
  static let queueSelect: UInt64 = 0x030
  static let queueSizeMax: UInt64 = 0x034
  static let queueSize: UInt64 = 0x038
  static let queueReady: UInt64 = 0x044
  static let queueNotify: UInt64 = 0x050
  static let status: UInt64 = 0x070
  static let queueDescriptors: UInt64 = 0x080
  static let queueDriver: UInt64 = 0x090
  static let queueDevice: UInt64 = 0x0a0
  static let configurationGeneration: UInt64 = 0x0fc
  static let configuration: UInt64 = 0x100
}

enum VirtioPci {
  static let deviceFeaturesSelect: UInt64 = 0
  static let deviceFeatures: UInt64 = 4
  static let driverFeaturesSelect: UInt64 = 8
  static let driverFeatures: UInt64 = 12
  static let configurationVector: UInt64 = 16
  static let status: UInt64 = 20
  static let configurationGeneration: UInt64 = 21
  static let queueSelect: UInt64 = 22
  static let queueSize: UInt64 = 24
  static let queueVector: UInt64 = 26
  static let queueEnable: UInt64 = 28
  static let queueNotifyOffset: UInt64 = 30
  static let queueDescriptors: UInt64 = 32
  static let queueDriver: UInt64 = 40
  static let queueDevice: UInt64 = 48
  static let noVector: UInt32 = 0xffff
}

public struct PolledVirtioBlock<Access: PolledDeviceAccess>: PolledBlockDevice, ~Copyable {
  let access: Access
  let transport: PolledVirtioTransport
  let work: PolledWorkArea
  let limits: PolledLimits
  let partition: DumpPartition
  var notifyAddress: UInt64 = 0
  var available: UInt16 = 0
  var used: UInt16 = 0
  var canFlush = false
  var failed = false
  var transferBytes: UInt64 = 0

  public private(set) var blockBytes: UInt64 = 0
  /// Status byte of the last request (zero: success), for the panic log.
  public private(set) var lastStatus: UInt8 = 0

  public var blockCount: UInt64 { partition.blockCount }

  public var transfer: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: work.pointer(page: PolledVirtioLayout.controlPages), count: Int(transferBytes))
  }

  /// Take over the block device behind `transport` and prepare to write
  /// `partition`. Nil when the device is not a writable version 1 block
  /// device, does not come up within the limits, offers a queue of fewer
  /// than four descriptors, the partition is not inside it, or the work
  /// area holds no transfer block.
  public init?(
    access: Access, transport: PolledVirtioTransport, work: PolledWorkArea,
    partition: DumpPartition, limits: PolledLimits = PolledLimits()
  ) {
    self.access = access
    self.transport = transport
    self.work = work
    self.limits = limits
    self.partition = partition
    guard work.pages > PolledVirtioLayout.controlPages, start() else { return nil }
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

  func configuration(_ offset: UInt64) -> UInt32 {
    switch transport {
    case .mmio(let base): return access.load(base + VirtioMmio.configuration + offset, width: 4)
    case .pci(_, _, _, let device): return access.load(device + offset, width: 4)
    }
  }

  func store64(_ address: UInt64, _ value: UInt64) {
    access.store(address, width: 4, UInt32(truncatingIfNeeded: value))
    access.store(address + 4, width: 4, UInt32(truncatingIfNeeded: value >> 32))
  }

  /// Give queue 0 its size and rings and turn it on. False when the device
  /// offers fewer descriptors than a request needs.
  mutating func enableQueue() -> Bool {
    let entries = PolledVirtioLayout.queueEntries
    let descriptors = work.busAddress(page: 0)
    let driver = descriptors + PolledVirtioLayout.availableOffset
    let device = work.busAddress(page: 1)
    switch transport {
    case .mmio(let base):
      access.store(base + VirtioMmio.queueSelect, width: 4, 0)
      if access.load(base + VirtioMmio.queueReady, width: 4) != 0 { return false }
      if access.load(base + VirtioMmio.queueSizeMax, width: 4) < entries { return false }
      access.store(base + VirtioMmio.queueSize, width: 4, entries)
      store64(base + VirtioMmio.queueDescriptors, descriptors)
      store64(base + VirtioMmio.queueDriver, driver)
      store64(base + VirtioMmio.queueDevice, device)
      access.store(base + VirtioMmio.queueReady, width: 4, 1)
      notifyAddress = base + VirtioMmio.queueNotify
    case .pci(let common, let notify, let multiplier, _):
      access.store(common + VirtioPci.configurationVector, width: 2, VirtioPci.noVector)
      access.store(common + VirtioPci.queueSelect, width: 2, 0)
      if access.load(common + VirtioPci.queueSize, width: 2) < entries { return false }
      access.store(common + VirtioPci.queueSize, width: 2, entries)
      access.store(common + VirtioPci.queueVector, width: 2, VirtioPci.noVector)
      store64(common + VirtioPci.queueDescriptors, descriptors)
      store64(common + VirtioPci.queueDriver, driver)
      store64(common + VirtioPci.queueDevice, device)
      let offset = UInt64(access.load(common + VirtioPci.queueNotifyOffset, width: 2))
      notifyAddress = notify + offset * UInt64(multiplier)
      access.store(common + VirtioPci.queueEnable, width: 2, 1)
    }
    return true
  }

  func notify() {
    switch transport {
    case .mmio: access.store(notifyAddress, width: 4, 0)
    case .pci: access.store(notifyAddress, width: 2, 0)
    }
  }

  // MARK: Bring-up

  mutating func start() -> Bool {
    if case .mmio(let base) = transport {
      guard access.load(base + VirtioMmio.magic, width: 4) == 0x7472_6976,
        access.load(base + VirtioMmio.version, width: 4) == 2,
        access.load(base + VirtioMmio.deviceIdentifier, width: 4) == 2
      else { return false }
    }
    // Reset: the queues the storage driver process ran are gone.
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
    guard offered & VirtioFeature.version1 != 0, offered & VirtioFeature.readOnly == 0
    else { return fail() }
    // Addresses given to the device are bus addresses either way; a device
    // behind translation insists the driver say so.
    let accepted =
      VirtioFeature.version1
      | offered & (VirtioFeature.accessPlatform | VirtioFeature.blockSize | VirtioFeature.flush)
    setDriverFeatures(accepted)
    let negotiating = VirtioStatus.acknowledge | VirtioStatus.driver | VirtioStatus.featuresOk
    setStatus(negotiating)
    guard status & VirtioStatus.featuresOk != 0 else { return fail() }
    canFlush = accepted & VirtioFeature.flush != 0

    // Capacity in 512-byte sectors and the block size, read as one
    // consistent configuration.
    var sectors: UInt64 = 0
    var stated: UInt64 = 512
    var attempts = 0
    while true {
      let before = configurationGeneration()
      sectors = UInt64(configuration(0)) | UInt64(configuration(4)) << 32
      if accepted & VirtioFeature.blockSize != 0 { stated = UInt64(configuration(20)) }
      if configurationGeneration() == before { break }
      attempts += 1
      if attempts == 8 { return fail() }
    }
    guard validBlockBytes(stated), sectors <= UInt64.max / 512,
      partition.fits(deviceBlocks: sectors * 512 / stated)
    else { return fail() }
    blockBytes = stated
    let pages = min(
      work.pages - PolledVirtioLayout.controlPages, PolledVirtioLayout.maxTransferPages)
    transferBytes = pages * PolledWorkArea.pageBytes / blockBytes * blockBytes
    if transferBytes == 0 { return fail() }

    work.zero(page: 0, count: PolledVirtioLayout.controlPages)
    // Available ring flags: no interrupt on a used buffer.
    storeWord16(work.pointer(page: 0), PolledVirtioLayout.availableOffset, 1)
    guard enableQueue() else { return fail() }
    setStatus(negotiating | VirtioStatus.driverOk)
    return true
  }

  /// Tell the device the driver gave up on it.
  func fail() -> Bool {
    setStatus(status | VirtioStatus.failed)
    return false
  }

  // MARK: Requests

  /// Run one request to completion: the header, `bytes` of the transfer
  /// buffer when there are any, and the status byte the device writes.
  mutating func request(type: UInt32, sector: UInt64, bytes: UInt64) -> Bool {
    if failed { return false }
    let entries = UInt64(PolledVirtioLayout.queueEntries)
    let table = work.pointer(page: 0)
    let header = work.pointer(page: 2)
    let statusByte = header + Int(PolledVirtioLayout.statusOffset)
    storeWord32(header, 0, type)
    storeWord32(header, 4, 0)
    storeWord64(header, 8, sector)
    statusByte.storeBytes(of: 0xff, as: UInt8.self)

    // Descriptor 0: the header, device-readable, then the data or the status.
    storeWord64(table, 0, work.busAddress(page: 2))
    storeWord32(table, 8, 16)
    storeWord16(table, 12, 1)
    storeWord16(table, 14, bytes == 0 ? 2 : 1)
    // Descriptor 1: the data, device-readable.
    storeWord64(table, 16, work.busAddress(page: PolledVirtioLayout.controlPages))
    storeWord32(table, 24, UInt32(bytes))
    storeWord16(table, 28, 1)
    storeWord16(table, 30, 2)
    // Descriptor 2: the status byte, device-writable.
    storeWord64(table, 32, work.busAddress(page: 2) + PolledVirtioLayout.statusOffset)
    storeWord32(table, 40, 1)
    storeWord16(table, 44, 2)
    storeWord16(table, 46, 0)

    let ring = table + Int(PolledVirtioLayout.availableOffset)
    storeWord16(ring, 4 + 2 * (UInt64(available) % entries), 0)
    available &+= 1
    // The index is what publishes the chain: it is stored after everything
    // it names, with a full barrier before the device is told to look.
    (ring + 2).assumingMemoryBound(to: Atomic<UInt16>.self).pointee.store(
      available.littleEndian, ordering: .sequentiallyConsistent)
    notify()

    let usedRing = work.pointer(page: 1)
    var spins: UInt64 = 0
    var waited: UInt64 = 0
    while deviceWord16(usedRing, 2) == used {
      if spins < limits.spins {
        spins += 1
        continue
      }
      let state = status
      if state & VirtioStatus.needsReset != 0 || state == 0
        || waited >= limits.commandMicroseconds
      {
        failed = true
        return false
      }
      access.stall(microseconds: limits.pollMicroseconds)
      waited += limits.pollMicroseconds
    }
    // The used element names the head of the chain the device finished.
    let finished = deviceWord32(usedRing, 4 + 8 * (UInt64(used) % entries))
    used &+= 1
    if finished != 0 {
      failed = true
      return false
    }
    lastStatus = statusByte.assumingMemoryBound(to: Atomic<UInt8>.self).pointee.load(
      ordering: .acquiring)
    return lastStatus == 0
  }

  public mutating func write(block: UInt64, blocks: UInt64) -> Bool {
    guard blocks != 0, blocks <= transferBytes / blockBytes, block <= partition.blockCount,
      blocks <= partition.blockCount - block
    else { return false }
    return request(
      type: 1, sector: (partition.firstBlock + block) * (blockBytes / 512),
      bytes: blocks * blockBytes)
  }

  /// A device that offers no flush request holds no volatile cache this
  /// driver could ask it to empty (section 5.2.6.2).
  public mutating func flush() -> Bool {
    canFlush ? request(type: 4, sector: 0, bytes: 0) : true
  }
}
