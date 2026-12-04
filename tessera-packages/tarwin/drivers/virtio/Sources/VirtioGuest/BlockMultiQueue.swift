/// Multi-queue virtio-blk composition (virtio 1.3 §5.2.4 and §5.2.5).
/// A block device's virtqueue index is the zero-based hardware queue number:
/// unlike virtio-net there is no receive/transmit interleaving and no control
/// queue. The composition chooses how many of the device's exposed queues it
/// builds, records each one's transport establishment, and permits the driver
/// to become live only after every chosen queue exists. A queue outside the
/// plan is never open, whatever the device later reports.
public struct BlockMultiQueue: Sendable {
  /// The most queues this composition tracks. One kernel block ring pair is
  /// registered per hardware queue (Tarwin.md §20.1), and reference machines
  /// expose far fewer queues than processors; 32 is the same composition
  /// ceiling as virtio-net multi-queue, not a device limitation — a device
  /// exposing more validates, the composition simply never chooses above it.
  public static let maximumTrackedQueues: UInt32 = 32
  /// The architected width of virtio-blk's `num_queues` u16.
  public static let maximumExposedQueues: UInt32 = 0xffff

  /// Queues the device exposed in the generation-consistent configuration
  /// snapshot (`num_queues` with VIRTIO_BLK_F_MQ, one without it).
  public let exposed: UInt32
  /// Queues this composition builds and registers with the block layer.
  public let chosen: UInt32
  /// Bits 0...chosen-1 record transport establishment of each chosen queue.
  private var established: UInt64 = 0
  /// Whether the driver has been allowed to become live with this queue set.
  public private(set) var enabled = false
  /// Reinitialization generation: every device reset invalidates the queue
  /// establishment bits. Zero and wrap are never observable generations.
  public private(set) var generation: UInt64 = 1

  /// Validate the composition decision. `chosen` is how many exposed queues
  /// the driver means to use: zero, a count above the device maximum, or a
  /// count above the tracking ceiling refuses the whole plan rather than
  /// registering a partial one. `exposed` is the snapshot's queue count, so
  /// zero and values outside its u16 wire width are malformed evidence.
  public init?(exposed: UInt32, chosen: UInt32) {
    guard exposed >= 1, exposed <= Self.maximumExposedQueues,
      chosen >= 1, chosen <= exposed, chosen <= Self.maximumTrackedQueues
    else { return nil }
    self.exposed = exposed
    self.chosen = chosen
  }

  /// A plan from a validated configuration snapshot. Multi-queue feature
  /// negotiation has already been folded into `configuration.queueCount`.
  public init?(configuration: BlockConfiguration, chosen: UInt32) {
    self.init(exposed: configuration.queueCount, chosen: chosen)
  }

  private var establishmentMask: UInt64 {
    chosen == 64 ? .max : (UInt64(1) << chosen) - 1
  }

  /// Record that zero-based virtqueue `queue` has been configured in the
  /// transport: its size read, its memory published and its interrupt/MSI-X
  /// binding written. False for a queue outside the chosen set or after the
  /// driver became live — configuring a different set then would make the
  /// kernel's registered ring pairs disagree with the device.
  public mutating func established(queue: UInt32) -> Bool {
    guard !enabled, queue < chosen else { return false }
    established |= UInt64(1) << queue
    return true
  }

  /// Every chosen queue is ready for the driver-live transition. The check
  /// is mask equality: its cost does not grow with the queue count.
  public var readyToEnable: Bool { established & establishmentMask == establishmentMask }

  /// Permit requests on the chosen queues. This is the composition boundary
  /// immediately before the transport's driver-live write; false until every
  /// chosen queue has been established, and false a second time.
  public mutating func enable() -> Bool {
    guard !enabled, readyToEnable else { return false }
    enabled = true
    return true
  }

  /// Whether zero-based hardware queue `queue` may carry block requests now.
  public func queueOpen(_ queue: UInt32) -> Bool { enabled && queue < chosen }

  /// The device was reset and its old virtqueues are gone. Establishment
  /// must be proven again before the replacement driver becomes live. The
  /// old queue memory is retired by the per-queue replay owners before this
  /// point; this method only changes the composition evidence.
  public mutating func retireForRestart() {
    established = 0
    enabled = false
    generation = generation == .max ? 1 : generation &+ 1
  }
}
