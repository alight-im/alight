import VirtioGuest

/// QEMU-compatible virtio-fs device boundary.
///
/// Virtio device ID 26 carries FUSE frames. Queue zero is the high-priority
/// queue for FORGET, INTERRUPT and BATCH_FORGET; queues one through the
/// configured request-queue count are equivalent ordinary request queues.
/// Device configuration is fixed: bytes zero through 35 are a zero-padded
/// UTF-8 mount tag and bytes 36 through 39 are the little-endian request
/// queue count. DAX is not a device feature bit: the machine publishes
/// shared-memory region zero and the FUSE session negotiates MAP_ALIGNMENT.
public enum VirtioFSDevice {
  /// The reserved virtio device ID of a virtio-fs device.
  public static let deviceID: UInt32 = 26
  /// The architected hiprio queue.
  public static let hiprioQueueIndex: UInt32 = 0
  /// The first ordinary request queue. Request queues are equivalent, so a
  /// synchronous client may use exactly this queue while a concurrent driver
  /// distributes transactions by policy.
  public static let firstRequestQueueIndex: UInt32 = 1
  /// Shared-memory region ID zero is the DAX window when one is published.
  public static let daxSharedMemoryID: UInt8 = 0
  /// Exact device-specific configuration byte count.
  public static let configBytes: UInt64 = 40

  /// Device feature bits defined for virtio-fs through specification 1.3.
  /// The DAX window is discovered as a shared-memory region rather than by
  /// acknowledging a feature bit, so there are no device bits to accept.
  public static var deviceBits: UInt64 { 0 }

  /// Negotiate a modern MMIO virtio-fs device. QEMU's production composition
  /// normally uses PCI, but the register sequence is the same wherever a
  /// machine supplies virtio-mmio.
  public static func negotiateMmio(
    read: (UInt32) -> UInt32,
    write: (UInt32, UInt32) -> Void,
    resetTimedOut: () -> Bool
  ) -> MmioFeatures {
    VirtioGuest.negotiateMmio(deviceID, deviceBits, read, write, { resetTimedOut() })
  }

  /// Install one already translated, pinned split queue. Queue zero is
  /// hiprio and queue one or higher is an ordinary request queue. The IOVAs
  /// belong to this device's DMA domain and stay pinned until reset and
  /// terminal DMA retirement of every completion.
  public static func installQueue(
    queue: UInt32,
    memory: QueueMemory,
    read: (UInt32) -> UInt32,
    write: (UInt32, UInt32) -> Void
  ) -> Bool {
    installSplitQueue(queue, memory, read, write)
  }

  public static func driverReady(
    read: (UInt32) -> UInt32,
    write: (UInt32, UInt32) -> Void
  ) -> Bool {
    VirtioGuest.driverReady(read, write)
  }

  /// Discover the modern virtio PCI transport windows of a virtio-fs device.
  /// The shared-memory capability for the DAX window is separate PCI evidence
  /// owned by DeviceKit composition; this discovery validates the virtio
  /// transport windows themselves.
  public static func discoverPci(configBytes bytes: [UInt8], bars: [UInt64]) -> PciDiscovery {
    guard case .found(let windows) = VirtioGuest.discoverVirtioPci(
      bytes, bars, UInt16(deviceID)),
      windows.config.length >= configBytes
    else { return .invalid }
    return .found(windows)
  }

  /// Negotiate a modern PCI virtio-fs device through ordered accessors
  /// relative to the common-configuration window.
  public static func negotiatePci(
    read: (UInt32, UInt32) -> UInt32,
    write: (UInt32, UInt32, UInt32) -> Void,
    resetTimedOut: () -> Bool
  ) -> MmioFeatures {
    VirtioGuest.negotiatePci(deviceBits, read, write, { resetTimedOut() })
  }

  /// Install one PCI queue and return its notify-window byte offset. The
  /// caller separately owns BAR mapping, MSI-X table programming and the
  /// device-shared-memory BAR used for DAX.
  public static func installPciQueue(
    queue: UInt32,
    memory: QueueMemory,
    transport: TransportWindows,
    read: (UInt32, UInt32) -> UInt32,
    write: (UInt32, UInt32, UInt32) -> Void,
    vector: UInt16? = nil
  ) -> QueueNotify {
    VirtioGuest.setupPciQueue(UInt16(queue), memory, transport, read, write, vector: vector)
  }

  /// Mount tag and request-queue count decoded from a generation-consistent
  /// device-configuration snapshot.
  public struct Configuration: Equatable, Sendable {
    public var tag: [UInt8]
    public var requestQueues: UInt32
  }

  /// Read the fixed virtio-fs configuration without trusting a torn device
  /// update. The tag is the nonzero prefix of the 36-byte fixed field. It
  /// must be nonempty, valid UTF-8 and free of interior NULs; a device that
  /// emits arbitrary bytes there is not a picker-granted folder identity.
  /// The request count must name at least one ordinary queue and remain in
  /// the synchronous implementation's bounded queue policy.
  public static func configuration(
    maximumRequestQueues: UInt32 = 64,
    generation: () -> UInt32,
    read: (Int) -> UInt8
  ) -> Configuration? {
    guard maximumRequestQueues != 0 else { return nil }
    for _ in 0..<8 {
      let before = generation()
      var rawTag: [UInt8] = []
      rawTag.reserveCapacity(36)
      for index in 0..<36 { rawTag.append(read(index)) }
      var requestQueues: UInt32 = 0
      for index in 0..<4 {
        requestQueues |= UInt32(read(36 + index)) << (UInt32(index) * 8)
      }
      guard generation() == before else { continue }
      guard let end = rawTag.firstIndex(of: 0), end != 0,
        rawTag[end...].allSatisfy({ $0 == 0 }),
        String(validating: Array(rawTag[..<end]), as: UTF8.self) != nil,
        requestQueues >= 1, requestQueues <= maximumRequestQueues
      else { return nil }
      return Configuration(tag: Array(rawTag[..<end]), requestQueues: requestQueues)
    }
    return nil
  }
}
