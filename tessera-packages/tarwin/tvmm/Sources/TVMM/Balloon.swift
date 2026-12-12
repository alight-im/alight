public enum BalloonQueue { case inflate, deflate, report }

// Work only at the level of anonymous guest RAM. Backing providers batch under the VM
// map lock, exclude pinned DMA/queue pages, and restore zero-filled memory before reuse.
// Inflate/deflate PFNs always count 4096-byte units, even on a 16 KiB host.
public func balloonPages(
  _ command: [UInt8], _ ram: GuestAperture,
  _ queue: BalloonQueue, _ apply: (BalloonQueue, [UInt64]) -> Bool
) -> Bool {
  if queue == .report || command.count == 0 || command.count > 16384 || command.count % 4 != 0 {
    return false
  }
  var addresses: [UInt64] = []
  var seen = Set<UInt64>()
  for i in 0..<(command.count / 4) {
    let page = vword(command, i * 4, 4) << 12
    if !containsSpan(ram, page, 4096) || !seen.insert(page).inserted { return false }
    addresses.append(page)
  }
  return apply(queue, addresses)
}

public func reportFreePages(
  _ segments: [Segment], _ ram: GuestAperture,
  _ granule: UInt64, _ discard: ([Segment]) -> Bool
) -> Bool {
  if segments.count == 0 || segments.count > 32768 || granule < 4096
    || (granule & (granule - 1)) != 0
  {
    return false
  }
  for s in segments {
    if !s.writable || s.length == 0 || s.length % granule != 0 || s.address % granule != 0
      || !containsSpan(ram, s.address, s.length)
    {
      return false
    }
  }
  let ordered = segments.sorted { $0.address < $1.address }
  for index in 1..<ordered.count {
    let before = ordered[index - 1]
    if before.length > ordered[index].address - before.address { return false }
  }
  return discard(segments)
}

/// VM-scoped memory service used by the balloon device. Every apply/discard
/// call is atomic: false means definite backpressure before any memory-owner
/// transition, while true means the complete batch has been accepted. The
/// caller retries the same descriptor head after host readiness; a partial
/// answer would make balloon ownership unknowable to the guest.
public protocol BalloonHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func applyBalloon(_ queue: BalloonQueue, pages: [UInt64]) -> Bool
  func discardReported(_ extents: [Segment]) -> Bool
  func schedule(queue: Int, waiting: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

/// Virtio 1.3 traditional memory balloon, device id 5. tvmm offers the
/// baseline inflate/deflate contract plus free-page reporting. Statistics,
/// free-page hinting and page poison are optional virtio features and are not
/// offered by this configuration.
///
/// The reporting queue is the one the driver enables of index four, its
/// position among all five, and index two, its position among the queues
/// this configuration has, which is how Linux numbers them (VM-053). The
/// other of the two, and queue three, refuse enablement.
public struct VirtioBalloon {
  public let function: VirtioPCIFunction
  private let backend: BalloonBackend

  public init?(queueSize: UInt16, vectors: UInt16, host: any BalloonHost) {
    let backend = BalloonBackend(host)
    // MUST_TELL_HOST, DEFLATE_ON_OOM and PAGE_REPORTING with VERSION_1.
    let features: UInt64 = (1 << 32) | VirtioPCITransportFeature.standardRingFeatures
      | (1 << 0) | (1 << 2) | (1 << 5)
    guard
      let function = VirtioPCIFunction(
        device: 5, classCode: 0x058000, features: features,
        queues: [queueSize, queueSize, queueSize, queueSize, queueSize],
        vectors: vectors, configLength: 8, backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    backend.function = function
  }

  /// The size the device asks the balloon to be, and the size the driver
  /// last said it is, both in 4 KiB guest pages.
  public var targetPages: UInt32 { backend.targetPages }
  public var actualPages: UInt32 { backend.actualPages }

  /// Change the device-requested balloon size on the serialized VM device
  /// loop. The target is in 4 KiB guest pages, exactly as num_pages is.
  @discardableResult public func setTargetPages(_ pages: UInt32) -> Bool {
    guard function.common.transport.ready() else {
      backend.targetPages = pages
      return true
    }
    backend.targetPages = pages
    return function.configChanged()
  }

  /// Retry a queue whose head is retained for memory-service backpressure.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue)
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

  /// Validate and execute one inflate/deflate command. The command is an
  /// array of little-endian 32-bit PFNs. Duplicates are protocol violations:
  /// ownership of one anonymous page cannot be transferred or restored twice.
  static func memoryTransfer(
    segments: [Segment], queue: BalloonQueue, host: any BalloonHost,
    commandOverride: [UInt8]? = nil, snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    guard queue == .inflate || queue == .deflate else { return .invalid }
    var inputSize: UInt64 = 0
    for span in segments {
      guard !span.writable, span.length <= DeviceIoLimit.bytes - inputSize,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address
      else { return .invalid }
      inputSize += span.length
    }
    guard inputSize != 0, inputSize <= 16_384, inputSize % 4 == 0 else { return .invalid }
    return host.withPinnedPayload(segments) {
      let command: [UInt8]
      if let override = commandOverride {
        guard UInt64(override.count) == inputSize else { return .invalid }
        command = override
      } else {
        guard let gathered = gatherDeviceRequest(segments, host.readByte),
          UInt64(gathered.count) == inputSize
        else { return .invalid }
        command = gathered
        snapshot?(gathered)
      }
      var pages: [UInt64] = []
      pages.reserveCapacity(command.count / 4)
      var seen = Set<UInt64>()
      for index in 0..<(command.count / 4) {
        let page = vword(command, index * 4, 4) << 12
        guard containsSpan(host.ram, page, 4096), seen.insert(page).inserted else {
          return .invalid
        }
        pages.append(page)
      }
      guard host.applyBalloon(queue, pages: pages) else { return .waitForHost }
      return .complete(0)
    }
  }

  /// Validate one free-page-reporting chain. Writable descriptors directly
  /// name free memory extents; there is no separate byte array. The host may
  /// discard or poison their contents only until it publishes the used entry.
  static func reportingTransfer(
    segments: [Segment], host: any BalloonHost
  ) -> QueueTransfer {
    guard !segments.isEmpty, segments.count <= 32_768 else { return .invalid }
    for span in segments {
      guard span.writable, span.length != 0, span.length % 4096 == 0,
        span.address % 4096 == 0, containsSpan(host.ram, span.address, span.length)
      else { return .invalid }
    }
    let ordered = segments.sorted { $0.address < $1.address }
    for index in 1..<ordered.count {
      let before = ordered[index - 1]
      guard before.length <= ordered[index].address - before.address else { return .invalid }
    }
    return host.withPinnedPayload(segments) {
      guard host.discardReported(segments) else { return .waitForHost }
      return .complete(0)
    }
  }
}

private final class BalloonBackend: VirtioPCIBackend {
  let host: any BalloonHost
  weak var function: VirtioPCIFunction?
  var pumps: [Int: QueuePump] = [:]
  /// The exact guest input bytes of each inflate/deflate queue's retained
  /// head. Memory-service backpressure is pre-ownership backpressure, so a
  /// retry must not reinterpret bytes the still-uncompleted driver could
  /// have overwritten.
  var retainedCommands: [Int: [UInt8]] = [:]
  var master = false
  var targetPages: UInt32 = 0
  var actualPages: UInt32 = 0
  var acceptedFeatures: UInt64 = 0
  var ram: GuestAperture { host.ram }

  init(_ host: any BalloonHost) {
    self.host = host
  }

  /// The queue free-page reports arrive on, once the driver enabled it.
  var reporting: Int?

  private func supported(_ queue: Int) -> Bool {
    if queue == 0 || queue == 1 { return true }
    // reporting_vq exists only when VIRTIO_BALLOON_F_PAGE_REPORTING (5) was
    // negotiated, and once. Queue three belongs to an optional feature
    // this configuration never offers.
    guard queue == 2 || queue == 4, acceptedFeatures & (1 << 5) != 0 else { return false }
    return reporting == nil || reporting == queue
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard supported(queue), pumps[queue] == nil, host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    if queue >= 2 { reporting = queue }
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    // An optional queue that was never enabled has no ring state to drop, so
    // resetting it is trivially complete; feature support restricts pin, not
    // the transport's queue-reset completion.
    guard queue >= 0 && queue < 5 else { return false }
    pumps[queue] = nil
    // A retained command had not changed memory ownership; queue reset is
    // its cancellation point exactly as device reset is.
    retainedCommands[queue] = nil
    if reporting == queue { reporting = nil }
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pumps.removeAll()
    // Reset is the cancellation point of pre-ownership backpressure. No
    // memory-owner transition was started for these commands, so their
    // snapshots are dropped with the queue pumps rather than replayed into
    // a new device.
    retainedCommands.removeAll()
    reporting = nil
    // The target is the host's and outlives the driver; what the driver
    // held it gave back by resetting.
    actualPages = 0
    acceptedFeatures = 0
    return true
  }

  func transportStateDidChange() {
    acceptedFeatures = function?.common.transport.accepted ?? 0
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled {
      for queue in pumps.keys { host.schedule(queue: queue, waiting: false) }
    }
    return true
  }

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard supported(queue), master, let function, var pump = pumps[queue] else { return false }
    var delivered = true
    let balloonQueue: BalloonQueue? = queue == 0 ? .inflate : queue == 1 ? .deflate : nil
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { segments in
        if let balloonQueue {
          var gathered: [UInt8]?
          let transfer = VirtioBalloon.memoryTransfer(
            segments: segments, queue: balloonQueue, host: host,
            commandOverride: retainedCommands[queue], snapshot: { gathered = $0 })
          if transfer == .waitForHost {
            if retainedCommands[queue] == nil { retainedCommands[queue] = gathered }
          } else {
            retainedCommands[queue] = nil
          }
          return transfer
        }
        return VirtioBalloon.reportingTransfer(segments: segments, host: host)
      },
      interrupt: { delivered = function.queueInterrupt(queue) })
    pumps[queue] = pump
    if result == .waiting || result == .reschedule {
      host.schedule(queue: queue, waiting: result == .waiting)
    }
    return result != .broken && delivered
  }

  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }

  func readConfig(offset: Int, width: Int) -> UInt64? {
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= 8 else { return nil }
    var result: UInt64 = 0
    for byte in 0..<width {
      let at = offset + byte
      let source = at < 4 ? UInt64(targetPages) : UInt64(actualPages)
      result |= UInt64(UInt8(truncatingIfNeeded: source >> ((at % 4) * 8))) << (byte * 8)
    }
    return result
  }

  /// actual is the only driver-writable field. Require one atomic little-
  /// endian word write; byte fragments can never represent a committed count.
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool {
    guard offset == 4, width == 4, value <= UInt64(UInt32.max) else { return false }
    actualPages = UInt32(value)
    return true
  }

  // What the device holds between requests: where its queues stand, the
  // size asked of the balloon and the size the driver said it has. The
  // pages in the balloon are the guest's to remember; in the machine's
  // memory they are zero pages like any other.
  func stoppedState() -> [UInt8]? {
    guard retainedCommands.isEmpty, stoppedMasterMatches(master, function: function) else { return nil }
    var out = StateWriter()
    out.put(counted: encodeQueues((0..<5).map { pumps[$0] }, master: master))
    out.put(UInt64(targetPages), 4)
    out.put(UInt64(actualPages), 4)
    return out.bytes
  }
  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    var input = StateReader(bytes)
    let positions = input.counted()
    let target = UInt32(input.take(4))
    let actual = UInt32(input.take(4))
    guard input.finished, pumps.isEmpty,
      let state = decodeQueues(positions, count: 5, layouts: queues),
      stoppedMasterMatches(state.master, function: function)
    else { return false }
    // Which queues exist depends on what the driver negotiated.
    transportStateDidChange()
    for (queue, position) in state.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else {
        _ = reset()
        return false
      }
      pumps[queue]?.nextAvail = position.nextAvail
      pumps[queue]?.nextUsed = position.nextUsed
      pumps[queue]?.broken = position.broken
    }
    targetPages = target
    actualPages = actual
    return setBusMaster(state.master)
  }
}
