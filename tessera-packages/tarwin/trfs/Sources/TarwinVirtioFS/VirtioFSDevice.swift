import VirtioGuest

/// QEMU-compatible virtio-fs device boundary.
///
/// Virtio device ID 26 carries FUSE frames. Queue zero is the high-priority
/// queue for FORGET, INTERRUPT and BATCH_FORGET. In the original device shape
/// queues one through the configured request-queue count are ordinary request
/// queues; when VIRTIO_FS_F_NOTIFICATION is negotiated queue one instead owns
/// device-originated cache notifications and ordinary queues begin at two.
/// Device configuration begins with bytes zero through 35 as the UTF-8
/// mount tag, NUL-padded when shorter than the field and unterminated when
/// exactly full, and bytes 36 through 39 as the little-endian request
/// queue count; the notification feature appends little-endian
/// `notify_buf_size` at bytes 40 through 43. DAX is not a device feature bit:
/// the machine publishes
/// shared-memory region zero and the FUSE session negotiates MAP_ALIGNMENT.
public enum VirtioFSDevice {
  /// The reserved virtio device ID of a virtio-fs device.
  public static let deviceID: UInt32 = 26
  /// The architected hiprio queue.
  public static let hiprioQueueIndex: UInt32 = 0
  /// The first ordinary request queue when no notification queue exists.
  /// Request queues are equivalent, so a synchronous client may use exactly
  /// this queue while a concurrent driver distributes transactions by policy.
  public static let firstRequestQueueIndex: UInt32 = 1
  /// The notification queue. It exists only when the device offers and the
  /// composition negotiates VIRTIO_FS_F_NOTIFICATION.
  public static let notificationQueueIndex: UInt32 = 1
  /// The first ordinary request queue when the notification queue exists.
  public static let firstRequestQueueIndexWithNotifications: UInt32 = 2
  /// Shared-memory region ID zero is the DAX window when one is published.
  public static let daxSharedMemoryID: UInt8 = 0
  /// Exact device-specific configuration byte count without notification.
  public static let configBytes: UInt64 = 40
  /// Exact device-specific configuration byte count once the notification
  /// feature exists: `notify_buf_size` occupies bytes 40 through 43.
  public static let configBytesWithNotifications: UInt64 = 44

  /// Device feature bit zero, VIRTIO_FS_F_NOTIFICATION.
  public static let notificationBit: UInt64 = 1

  /// Device feature bits defined for virtio-fs through specification 1.3.
  /// The DAX window is discovered as a shared-memory region rather than by
  /// acknowledging a feature bit. The notification bit is optional
  /// composition policy because accepting it obligates the driver to install
  /// and continuously replenish queue one.
  public static func deviceBits(notification: Bool = false) -> UInt64 {
    notification ? notificationBit : 0
  }

  /// First ordinary request virtqueue for the negotiated queue shape. The
  /// notification feature inserts queue one between hiprio zero and the
  /// ordinary request queues; without it queue one is itself ordinary.
  public static func firstRequestQueue(notification: Bool) -> UInt32 {
    notification ? firstRequestQueueIndexWithNotifications : firstRequestQueueIndex
  }

  /// Negotiate a modern MMIO virtio-fs device. QEMU's production composition
  /// normally uses PCI, but the register sequence is the same wherever a
  /// machine supplies virtio-mmio.
  public static func negotiateMmio(
    notification: Bool = false,
    read: (UInt32) -> UInt32,
    write: (UInt32, UInt32) -> Void,
    resetTimedOut: () -> Bool
  ) -> MmioFeatures {
    VirtioGuest.negotiateMmio(deviceID, deviceBits(notification: notification), read, write, { resetTimedOut() })
  }

  /// Install one already translated, pinned split queue. Queue zero is
  /// hiprio; whether queue one is ordinary or notification authority is the
  /// negotiated shape chosen by the composition. The IOVAs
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
  /// transport windows themselves. Composition intending to negotiate the
  /// notification feature must require the 44-byte shape here; otherwise the
  /// architected always-present 40-byte prefix is sufficient and absence of
  /// the notification field is simply the unnegotiated legacy shape.
  public static func discoverPci(
    configBytes bytes: [UInt8], bars: [UInt64], notification: Bool = false
  ) -> PciDiscovery {
    guard case .found(let windows) = VirtioGuest.discoverVirtioPci(
      bytes, bars, UInt16(deviceID)),
      windows.config.length >= (notification ? configBytesWithNotifications : configBytes)
    else { return .invalid }
    return .found(windows)
  }

  /// Negotiate a modern PCI virtio-fs device through ordered accessors
  /// relative to the common-configuration window.
  public static func negotiatePci(
    notification: Bool = false,
    read: (UInt32, UInt32) -> UInt32,
    write: (UInt32, UInt32, UInt32) -> Void,
    resetTimedOut: () -> Bool
  ) -> MmioFeatures {
    VirtioGuest.negotiatePci(deviceBits(notification: notification), read, write, { resetTimedOut() })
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
    /// Minimum writable bytes of each notification receptacle when the
    /// notification shape was requested, otherwise nil.
    public var notifyBufferBytes: UInt32?
  }

  /// Read the fixed virtio-fs configuration without trusting a torn device
  /// update. The tag is the nonzero prefix of the 36-byte fixed field. It
  /// must be nonempty, valid UTF-8 and free of interior NULs; a device that
  /// emits arbitrary bytes there is not a picker-granted folder identity.
  /// The request count must name at least one ordinary queue and remain in
  /// the synchronous implementation's bounded queue policy.
  public static func configuration(
    maximumRequestQueues: UInt32 = 64,
    notification: Bool = false,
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
      var notifyBytes: UInt32?
      if notification {
        var value: UInt32 = 0
        for index in 0..<4 { value |= UInt32(read(40 + index)) << (UInt32(index) * 8) }
        notifyBytes = value
      }
      guard generation() == before else { continue }
      // The fixed field is NUL-padded only when the tag is shorter than
      // 36 bytes. A tag exactly filling the field has no terminator at all;
      // requiring one would reject the architected spelling of a long name.
      let end = rawTag.firstIndex(of: 0) ?? rawTag.count
      guard end != 0,
        rawTag[end...].allSatisfy({ $0 == 0 }),
        String(validating: Array(rawTag[..<end]), as: UTF8.self) != nil,
        requestQueues >= 1, requestQueues <= maximumRequestQueues,
        !notification || (notifyBytes ?? 0) >= 16
      else { return nil }
      return Configuration(
        tag: Array(rawTag[..<end]), requestQueues: requestQueues,
        notifyBufferBytes: notifyBytes)
    }
    return nil
  }
}
