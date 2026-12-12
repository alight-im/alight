// Virtio 1.3 §5.19 persistent-memory device. The directly addressed memory
// itself is composed by the machine layer; this device owns only its exact
// configuration identity and the asynchronous flush queue. The host object is
// scoped to one VM and one exclusive backing range, never a host path or fd.

public enum PmemFlushCompletion: Equatable, Sendable {
  case success
  case failure
}

/// Durable-flush service for one VM-local persistent-memory backing. Calls are
/// serialized on the VM device loop. beginFlush starts at most one operation
/// and returns false only for definite backpressure. finishFlush returns nil
/// while that operation is in progress, then consumes and returns its exact
/// completion once. A completion means every write to the backing completed
/// before the matching flush request persists across reset and power failure.
/// reset must quiesce or consume any outstanding operation before returning
/// true; false leaves the pre-reset ownership state intact.
public protocol PersistentMemoryHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  var persistentMemory: GuestAperture { get }
  func pin(layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  func beginFlush() -> Bool
  func finishFlush() -> PmemFlushCompletion?
  func schedule()
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

public struct VirtioPmem {
  /// The fixed PCI slot of the device in tvmm's x64 machine composition
  /// (VM-068). Its presence in a snapshot shape's required devices is what
  /// names the snapshot's persistent-memory file (VM-069).
  public static let fixedPCISlot = 27

  public let function: VirtioPCIFunction
  public let persistentMemory: GuestAperture
  private let backend: PmemBackend

  /// The non-shared-memory-region form required when feature bit zero is not
  /// offered: start and size are the absolute guest-physical bytes. They are
  /// page aligned because Tarwin composes the backing through memory objects;
  /// the range must not alias the aperture used for ordinary guest RAM.
  public init?(
    queueSize: UInt16, vectors: UInt16, pageSize: UInt64, host: any PersistentMemoryHost
  ) {
    let backing = host.persistentMemory
    guard pageSize == 4096 || pageSize == 16384, backing.length != 0,
      backing.base % pageSize == 0, backing.length % pageSize == 0,
      backing.base <= UInt64.max - (backing.length - 1),
      !Self.overlaps(backing, host.ram)
    else { return nil }
    let backend = PmemBackend(host, backing: backing)
    guard
      let function = VirtioPCIFunction(
        device: 27, classCode: 0x058000,
        features: (1 << 32) | VirtioPCITransportFeature.standardRingFeatures,
        queues: [queueSize],
        vectors: vectors, configLength: 16, backend: backend)
    else { return nil }
    persistentMemory = backing
    self.backend = backend
    self.function = function
    backend.function = function
  }

  private static func overlaps(_ a: GuestAperture, _ b: GuestAperture) -> Bool {
    for a in a.extents {
      for b in b.extents where a.length != 0 && b.length != 0 {
        if a.base <= b.base ? b.base - a.base < a.length : a.base - b.base < b.length {
          return true
        }
      }
    }
    return false
  }

  /// Retry the retained queue head after the host flush service completes or
  /// after bus mastering is re-enabled. A second guest kick is never required.
  @discardableResult public func resume() -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(0)
    else { return false }
    return backend.kick(queue: 0, layout: function.common.queues[0])
  }

  /// Validate and execute one flush-request chain. `commandOverride` is the
  /// exact four-byte request retained behind host backpressure; `snapshot`
  /// receives that validated request on its first execution so a retry never
  /// reinterprets driver-owned memory.
  static func transfer(
    segments: [Segment], host: any PersistentMemoryHost, flushActive: inout Bool,
    commandOverride: [UInt8]? = nil, snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    var inputSize: UInt64 = 0
    var outputSize: UInt64 = 0
    var writableSeen = false
    for span in segments {
      guard span.length <= DeviceIoLimit.bytes,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address,
        !writableSeen || span.writable
      else { return .invalid }
      writableSeen = writableSeen || span.writable
      if span.writable {
        guard span.length <= DeviceIoLimit.bytes - outputSize else { return .invalid }
        outputSize += span.length
      } else {
        guard span.length <= DeviceIoLimit.bytes - inputSize else { return .invalid }
        inputSize += span.length
      }
    }
    guard inputSize == 4, outputSize >= 4 else { return .invalid }

    return host.withPinnedPayload(segments) {
      let command: [UInt8]
      if let commandOverride {
        guard commandOverride.count == 4 else { return .invalid }
        command = commandOverride
      } else {
        guard let gathered = gatherDeviceRequest(segments, host.readByte), gathered.count == 4
        else { return .invalid }
        command = gathered
        snapshot?(gathered)
      }

      // An unknown request type is completed with -1 by the device itself; it
      // neither starts nor consumes a backing flush.
      if vword(command, 0, 4) != 0 {
        guard let response = pmemFlush(command, outputSize, { true }),
          scatterDeviceReply(segments, response, host.writeByte)
        else { return .invalid }
        return .complete(UInt64(response.count))
      }

      if !flushActive {
        guard host.beginFlush() else { return .waitForHost }
        flushActive = true
      }
      guard let completion = host.finishFlush() else { return .waitForHost }
      flushActive = false
      guard let response = pmemFlush(command, outputSize, { completion == .success }),
        scatterDeviceReply(segments, response, host.writeByte)
      else { return .invalid }
      return .complete(UInt64(response.count))
    }
  }
}

private final class PmemBackend: VirtioPCIBackend {
  let host: any PersistentMemoryHost
  let backing: GuestAperture
  weak var function: VirtioPCIFunction?
  var pump: QueuePump?
  var master = false
  var flushActive = false
  /// The exact flush-request bytes retained behind host backpressure.
  var retainedCommand: [UInt8]?
  var ram: GuestAperture { host.ram }

  init(_ host: any PersistentMemoryHost, backing: GuestAperture) {
    self.host = host
    self.backing = backing
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue == 0, pump == nil, host.pin(layout: layout) else { return false }
    pump = QueuePump(slots: Int(layout.size))
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    guard queue == 0 else { return false }
    // This device has only the request queue, so its host-wide drain/drop
    // operation is also the exact queue-reset boundary. In particular a
    // backing flush generation that had already begun cannot be forgotten
    // while the host still owns it.
    guard host.reset() else { return false }
    pump = nil
    flushActive = false
    retainedCommand = nil
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pump = nil
    flushActive = false
    retainedCommand = nil
    return true
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled && pump != nil { host.schedule() }
    return true
  }

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard queue == 0, master, let function, var pump else { return false }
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
        let transfer = VirtioPmem.transfer(
          segments: segments, host: host, flushActive: &flushActive,
          commandOverride: retainedCommand, snapshot: { gathered = $0 })
        if transfer == .waitForHost {
          if retainedCommand == nil { retainedCommand = gathered }
        } else {
          retainedCommand = nil
        }
        return transfer
      },
      interrupt: { delivered = function.queueInterrupt(0) })
    self.pump = pump
    if result == .waiting || result == .reschedule { host.schedule() }
    return result != .broken && delivered
  }

  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }

  func readConfig(offset: Int, width: Int) -> UInt64? {
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= 16 else { return nil }
    var result: UInt64 = 0
    for byte in 0..<width {
      let at = offset + byte
      let source = at < 8 ? backing.base : backing.length
      let shift = (at % 8) * 8
      result |= UInt64(UInt8(truncatingIfNeeded: source >> shift)) << (byte * 8)
    }
    return result
  }

  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  // A stopped machine can carry the queue's position only when no backing
  // flush is in flight and no request is retained for host backpressure. The
  // completion of one belongs to the host operation generation that started
  // it; carrying the device-visible bit without that generation would complete
  // or drop the wrong flush after restore (VM-066). Retained-chain stopped
  // state remains a separate migration-format boundary.
  func stoppedState() -> [UInt8]? {
    guard !flushActive, retainedCommand == nil, stoppedMasterMatches(master, function: function)
    else { return nil }
    return encodeQueues([pump], master: master)
  }

  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard !flushActive, pump == nil,
      let decoded = decodeQueues(bytes, count: 1, layouts: queues),
      stoppedMasterMatches(decoded.master, function: function)
    else { return false }
    transportStateDidChange()
    if let position = decoded.queues[0] {
      guard pin(queue: 0, layout: queues[0]) else {
        _ = reset()
        return false
      }
      pump?.nextAvail = position.nextAvail
      pump?.nextUsed = position.nextUsed
      pump?.broken = position.broken
    }
    return setBusMaster(decoded.master)
  }
}

