// Virtio 1.3 §5.2 block device over the modern PCI transport. The backing
// image is VM-scoped and every host operation is atomic at this boundary:
// `.wait` is definite pre-transition backpressure, while `.completed` means
// the whole request batch was accepted. A TRFS image may complete a partial
// hardware-style failure internally, but it must never answer `.wait` after
// consuming any part of the request; the descriptor head is retried as a whole.
public enum BlockIoAnswer: Equatable {
  case completed, wait, failed
}
public enum BlockReadAnswer: Equatable {
  case data([UInt8]), wait, failed
}

public protocol BlockHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>)
  func readBlocks(offset: UInt64, length: UInt64) -> BlockReadAnswer
  func writeBlocks(offset: UInt64, bytes: [UInt8]) -> BlockIoAnswer
  func flushBlocks() -> BlockIoAnswer
  func applyBlockRanges(operation: BlockOperation, ranges: [BlockRange]) -> BlockIoAnswer
  func schedule(queue: Int, waiting: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

extension BlockHost {
  /// Compositions with a word- or page-granular memory object override this
  /// with one bounded copy. The byte loop is only the semantic fallback; the
  /// fast path must never turn a disk sector into hundreds of independent
  /// guest-memory transactions.
  public func writeBytes(_ address: UInt64, _ contents: ArraySlice<UInt8>) {
    for (index, byte) in contents.enumerated() { writeByte(address + UInt64(index), byte) }
  }
}

/// A virtio-blk PCI function. tvmm's profile is 4 KiB-block-aware, multi-
/// queue, flush, discard and write-zeroes when the backing image supports
/// them. Geometry, volatile write-cache switching, lifetime, secure erase and
/// zoned-block mode are optional virtio surfaces and are not offered.
public struct VirtioBlock {
  public let function: VirtioPCIFunction
  public let queueCount: Int
  private let backend: BlockBackend

  /// What the device tells the driver of a request's shape (`seg_max`,
  /// `size_max`): at most this many data segments, each of at most this
  /// many bytes. A request is held to exactly that, so one request's data
  /// is at most `dataLimit` bytes, which is what the device may have to
  /// hold of a read before it publishes any of it.
  public static let segmentLimit = 128
  public static let segmentBytes: UInt64 = 32 << 10
  public static var dataLimit: UInt64 { UInt64(segmentLimit) * segmentBytes }
  public static let queueLimit = 64

  public init?(
    queueSize: UInt16, queues: Int, vectors: UInt16, backing: BlockFeatures,
    host: any BlockHost
  ) {
    guard (1...Self.queueLimit).contains(queues), queueSize >= 4,
      backing.capacity > 0,
      backing.maxRanges <= UInt64(UInt32.max), backing.maxSectors <= UInt64(UInt32.max),
      (!backing.discard && !backing.zero || (backing.maxRanges != 0 && backing.maxSectors != 0))
    else { return nil }
    let backend = BlockBackend(host, backing: backing, queueCount: queues)
    var offered: UInt64 = (1 << 32) | VirtioPCITransportFeature.standardRingFeatures
      | (1 << 1) | (1 << 2) | (1 << 6)
    if backing.readOnly { offered |= 1 << 5 }
    if backing.flush { offered |= 1 << 9 }
    if queues > 1 { offered |= 1 << 12 }
    if backing.discard { offered |= 1 << 13 }
    if backing.zero { offered |= 1 << 14 }
    guard
      let function = VirtioPCIFunction(
        device: 2, classCode: 0x010000, features: offered,
        queues: Array(repeating: queueSize, count: queues), vectors: vectors,
        configLength: 60, backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    queueCount = queues
    backend.function = function
  }

  /// Retry a queue whose head is retained for image backpressure. Called on
  /// the serialized VM device loop; a second guest kick is never required.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue),
      function.common.queues[queue].enabled
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

  static func feature(_ accepted: UInt64, _ bit: Int) -> Bool {
    accepted & (UInt64(1) << bit) != 0
  }

  private static func statusOnly(_ writableCapacity: UInt64, _ status: UInt8) -> [UInt8] {
    blockStatus(writableCapacity, status)
  }

  private static func gather(_ segments: [Segment], _ host: any BlockHost) -> [UInt8]? {
    var total = 0
    for span in segments where !span.writable { total += Int(span.length) }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(total)
    for span in segments where !span.writable {
      let part = host.read(span.address, count: Int(span.length))
      guard part.count == Int(span.length) else { return nil }
      bytes.append(contentsOf: part)
    }
    return bytes
  }

  private static func scatter(
    _ segments: [Segment], _ bytes: [UInt8], _ host: any BlockHost
  ) -> Bool {
    var capacity = 0
    for span in segments where span.writable { capacity += Int(span.length) }
    guard bytes.count <= capacity else { return false }
    var done = 0
    for span in segments where span.writable && done < bytes.count {
      let take = min(Int(span.length), bytes.count - done)
      host.writeBytes(span.address, bytes[done..<(done + take)])
      done += take
    }
    return done == bytes.count
  }

  private static func finish(
    _ segments: [Segment], _ bytes: [UInt8], _ host: any BlockHost
  ) -> QueueTransfer {
    guard scatter(segments, bytes, host) else { return .invalid }
    return .complete(UInt64(bytes.count))
  }

  private static func completeError(
    _ segments: [Segment], _ writableCapacity: UInt64, _ status: UInt8,
    _ host: any BlockHost
  ) -> QueueTransfer {
    finish(segments, statusOnly(writableCapacity, status), host)
  }

  /// Validate and execute one request descriptor chain. All guest input is
  /// copied while pinned and every range is validated before the backing image
  /// is touched. Read data is buffered before publication: a short or failed
  /// image read cannot leak host bytes or publish a partial sector.
  static func transfer(
    segments: [Segment], host: any BlockHost, backing: BlockFeatures,
    acceptedFeatures: UInt64, commandOverride: [UInt8]? = nil,
    snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    // The header and the status byte are segments of their own beside the
    // data's; the limits the driver was told are of the data.
    guard !segments.isEmpty, segments.count <= VirtioBlock.segmentLimit + 2 else {
      return .invalid
    }
    var readableTotal: UInt64 = 0
    var writableTotal: UInt64 = 0
    for span in segments {
      guard span.length <= VirtioBlock.segmentBytes,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address
      else { return .invalid }
      if span.writable {
        writableTotal += span.length
      } else {
        readableTotal += span.length
      }
    }
    guard writableTotal >= 1, writableTotal <= VirtioBlock.dataLimit + 1,
      readableTotal <= VirtioBlock.dataLimit + 16
    else { return .invalid }

    return host.withPinnedPayload(segments) {
      let command: [UInt8]
      if let override = commandOverride {
        guard UInt64(override.count) == readableTotal else { return .invalid }
        command = override
      } else {
        guard let gathered = gather(segments, host) else { return .invalid }
        command = gathered
        snapshot?(gathered)
      }
      func fail(_ status: UInt8) -> QueueTransfer {
        completeError(segments, writableTotal, status, host)
      }
      guard command.count >= 16 else { return fail(1) }
      var header: [UInt8] = []
      header.append(contentsOf: command[..<16])
      let readableData = UInt64(command.count - 16)
      let writableData = writableTotal - 1
      let canFlush = feature(acceptedFeatures, 9)
      let canDiscard = feature(acceptedFeatures, 13)
      let canZero = feature(acceptedFeatures, 14)
      let decoded = blockRequest(
        header, readableData, writableData, backing.capacity, backing.readOnly,
        canFlush, canDiscard, canZero)
      let request: BlockRequest
      switch decoded {
      case .failure(let error): return fail(error == .unsupported ? 2 : 1)
      case .success(let value): request = value
      }

      switch request.operation {
      case .read:
        switch host.readBlocks(offset: request.byteOffset, length: request.byteLength) {
        case .wait: return .waitForHost
        case .failed: return fail(1)
        case .data(var bytes):
          guard UInt64(bytes.count) == request.byteLength else { return fail(1) }
          bytes.append(0)
          return finish(segments, bytes, host)
        }
      case .write:
        var bytes: [UInt8] = []
        if command.count > 16 { bytes.append(contentsOf: command[16...]) }
        switch host.writeBlocks(offset: request.byteOffset, bytes: bytes) {
        case .wait: return .waitForHost
        case .failed: return fail(1)
        case .completed: return finish(segments, statusOnly(writableTotal, 0), host)
        }
      case .flush:
        switch host.flushBlocks() {
        case .wait: return .waitForHost
        case .failed: return fail(1)
        case .completed: return finish(segments, statusOnly(writableTotal, 0), host)
        }
      case .discard, .writeZeroes:
        var payload: [UInt8] = []
        if command.count > 16 { payload.append(contentsOf: command[16...]) }
        let decodedRanges = blockRanges(
          payload, request.operation, backing.maxRanges, backing.maxSectors,
          backing.capacity, backing.unmapZeroes)
        let ranges: [BlockRange]
        switch decodedRanges {
        case .failure(let error): return fail(error == .unsupported ? 2 : 1)
        case .success(let value): ranges = value
        }
        switch host.applyBlockRanges(operation: request.operation, ranges: ranges) {
        case .wait: return .waitForHost
        case .failed: return fail(1)
        case .completed: return finish(segments, statusOnly(writableTotal, 0), host)
        }
      }
    }
  }
}

private final class BlockBackend: VirtioPCIBackend {
  let host: any BlockHost
  let backing: BlockFeatures
  let queueCount: Int
  weak var function: VirtioPCIFunction?
  var pumps: [Int: QueuePump] = [:]
  /// The exact guest input bytes of each queue's retained head. Backend
  /// `.wait` is pre-operation backpressure, so retrying must not reinterpret
  /// memory the still-uncompleted driver could have overwritten.
  var retainedCommands: [Int: [UInt8]] = [:]
  var master = false
  var acceptedFeatures: UInt64 = 0
  var configuration: [UInt8]
  var ram: GuestAperture { host.ram }

  init(_ host: any BlockHost, backing: BlockFeatures, queueCount: Int) {
    self.host = host
    self.backing = backing
    self.queueCount = queueCount
    configuration = BlockBackend.encodeConfiguration(backing: backing, queueCount: queueCount)
  }

  private static func put(_ bytes: inout [UInt8], _ offset: Int, _ value: UInt64, _ width: Int) {
    for index in 0..<width {
      bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
    }
  }

  private static func encodeConfiguration(backing: BlockFeatures, queueCount: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 60)
    put(&bytes, 0, backing.capacity, 8)
    put(&bytes, 8, VirtioBlock.segmentBytes, 4)
    put(&bytes, 12, UInt64(VirtioBlock.segmentLimit), 4)
    put(&bytes, 20, 4096, 4)
    // writeback is zero because VIRTIO_BLK_F_CONFIG_WCE is not offered.
    put(&bytes, 34, UInt64(queueCount), 2)
    put(&bytes, 36, backing.maxSectors, 4)
    put(&bytes, 40, backing.maxRanges, 4)
    put(&bytes, 44, backing.discard ? 8 : 0, 4)
    put(&bytes, 48, backing.maxSectors, 4)
    put(&bytes, 52, backing.maxRanges, 4)
    bytes[56] = backing.unmapZeroes ? 1 : 0
    return bytes
  }

  private func supported(_ queue: Int) -> Bool {
    queue == 0 || acceptedFeatures & (1 << 12) != 0
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue >= 0, queue < queueCount, supported(queue), pumps[queue] == nil,
      host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    // Multiqueue feature support restricts pin. Resetting a valid but never
    // enabled queue is trivially complete because it has no ring state.
    guard queue >= 0, queue < queueCount else { return false }
    pumps[queue] = nil
    // A retained command had not reached the backing image; queue reset is
    // its cancellation point exactly as device reset is.
    retainedCommands[queue] = nil
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pumps.removeAll()
    // Reset is the cancellation point of pre-operation backpressure. No
    // backing-image work was started for these requests, so their snapshots
    // are dropped with the queue pumps rather than replayed into a new device.
    retainedCommands.removeAll()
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
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { segments in
        var gathered: [UInt8]?
        let transfer = VirtioBlock.transfer(
          segments: segments, host: host, backing: backing,
          acceptedFeatures: acceptedFeatures, commandOverride: retainedCommands[queue],
          snapshot: { gathered = $0 })
        if transfer == .waitForHost {
          if retainedCommands[queue] == nil { retainedCommands[queue] = gathered }
        } else {
          retainedCommands[queue] = nil
        }
        return transfer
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
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= configuration.count
    else { return nil }
    var result: UInt64 = 0
    for byte in 0..<width {
      result |= UInt64(configuration[offset + byte]) << (byte * 8)
    }
    return result
  }

  // No runtime-writable virtio-blk configuration field exists in this profile:
  // CONFIG_WCE is not offered, and every other published field is immutable.
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  func stoppedState() -> [UInt8]? {
    guard retainedCommands.isEmpty, stoppedMasterMatches(master, function: function) else { return nil }
    return encodeQueues((0..<queueCount).map { pumps[$0] }, master: master)
  }
  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard let state = decodeQueues(bytes, count: queueCount, layouts: queues),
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
    return setBusMaster(state.master)
  }
}
