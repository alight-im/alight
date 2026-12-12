// Virtio 1.3 §5.3. Single port, two queues, no multiport control messages,
// size configuration or emergency-write register. Output ownership is atomic
// at the host port boundary: a refused transmit consumes nothing and the
// retained head retries the bytes copied before that first attempt.
public struct VirtioConsole {
  public let function: VirtioPCIFunction
  private let backend: ConsoleBackend

  public init?(queueSize: UInt16, vectors: UInt16, host: any ConsoleHost) {
    let backend = ConsoleBackend(host)
    guard
      let function = VirtioPCIFunction(
        device: 3, classCode: 0x078000,
        features: (1 << 32) | VirtioPCITransportFeature.standardRingFeatures,
        queues: [queueSize, queueSize],
        vectors: vectors, configLength: 0, backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    backend.function = function
  }

  // Called on the serialized VM device loop after a readiness or continuation event.
  @discardableResult public func resume(queue: Int) -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(queue)
    else { return false }
    return backend.kick(queue: queue, layout: function.common.queues[queue])
  }

  static func transfer(
    queue: Int, segments: [Segment], host: any ConsoleHost,
    outputOverride: [UInt8]? = nil, snapshot: (([UInt8]) -> Void)? = nil
  ) -> QueueTransfer {
    guard queue == 0 || queue == 1 else { return .invalid }
    var size: UInt64 = 0
    for span in segments {
      guard span.writable == (queue == 0), span.length <= DeviceIoLimit.bytes - size,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address
      else { return .invalid }
      size += span.length
    }
    guard size != 0 else { return .complete(0) }
    return host.withPinnedPayload(segments) {
      if queue == 0 {
        let bytes = host.receive(Int(size))
        guard !bytes.isEmpty else { return .waitForHost }
        guard scatterDeviceReply(segments, bytes, host.writeByte) else { return .invalid }
        return .complete(UInt64(bytes.count))
      }
      let bytes: [UInt8]
      if let outputOverride {
        guard UInt64(outputOverride.count) == size else { return .invalid }
        bytes = outputOverride
      } else {
        guard let gathered = gatherDeviceRequest(segments, host.readByte) else { return .invalid }
        bytes = gathered
        snapshot?(gathered)
      }
      return host.transmit(bytes) ? .complete(0) : .waitForHost
    }
  }
}

// One VM's pinned RAM and grant-scoped port. reset drains I/O and drops ring
// pins and watchers. schedule enqueues (never reenters); when waiting, arm a
// level-triggered host readiness event so an already-ready port isn't missed.
public protocol ConsoleHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  // Both calls are nonblocking. receive returns at most capacity bytes;
  // transmit accepts all bytes, or none and returns false.
  func receive(_ capacity: Int) -> [UInt8]
  func transmit(_ bytes: [UInt8]) -> Bool
  func schedule(queue: Int, waitingForPort: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

/// The decoded chain and immutable output bytes of one queue head retained
/// behind pre-transfer port backpressure. TX bytes travel in the record
/// because the uncompleted driver can still overwrite their memory; a maximal
/// waiting TX message can therefore make the logical record too large for one
/// revision-1 migration state frame, which migration refuses closed. An RX
/// record has no bytes: its waiting buffer remains exactly-once device state
/// because the device has not yet filled or completed it.
private struct ConsoleWaitingStoppedState {
  var head: UInt64
  var segments: [Segment]
  var output: [UInt8]?
}

private struct ConsoleStoppedRecord {
  var master: Bool
  var queues: [QueueState?]
  var waiting: [Int: ConsoleWaitingStoppedState]
}

private final class ConsoleBackend: VirtioPCIBackend {
  let host: any ConsoleHost
  weak var function: VirtioPCIFunction?
  var pumps: [QueuePump?] = [nil, nil]
  /// The exact output bytes of a transmit head retained behind port
  /// backpressure. The driver still owns the uncompleted buffer and may
  /// overwrite it, so the retry must not reinterpret guest memory.
  var retainedOutput: [Int: [UInt8]] = [:]
  var master = false
  var ram: GuestAperture { host.ram }

  init(_ host: any ConsoleHost) { self.host = host }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard pumps.indices.contains(queue), pumps[queue] == nil, host.pin(queue: queue, layout: layout)
    else { return false }
    pumps[queue] = QueuePump(slots: Int(layout.size))
    return true
  }
  func resetQueue(queue: Int) -> Bool {
    guard pumps.indices.contains(queue) else { return false }
    pumps[queue] = nil
    // Unaccepted output remained the driver's; resetting this queue cancels
    // the device-owned retry without consuming or completing it.
    retainedOutput[queue] = nil
    return true
  }

  func reset() -> Bool {
    guard host.reset() else { return false }
    pumps = [nil, nil]
    // Reset is the cancellation point of pre-transfer backpressure: the port
    // never accepted these bytes, so their snapshots are dropped with the
    // queue pumps rather than replayed into a new device epoch.
    retainedOutput.removeAll()
    return true
  }
  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled {
      for q in pumps.indices where pumps[q] != nil {
        host.schedule(queue: q, waitingForPort: false)
      }
    }
    return true
  }
  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard master, let function, pumps.indices.contains(queue), var pump = pumps[queue]
    else { return false }
    var delivered = true
    let r = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { segments in
        var produced: [UInt8]?
        let transfer = VirtioConsole.transfer(
          queue: queue, segments: segments, host: host,
          outputOverride: retainedOutput[queue], snapshot: { produced = $0 })
        if transfer == .waitForHost {
          if retainedOutput[queue] == nil { retainedOutput[queue] = produced }
        } else {
          retainedOutput[queue] = nil
        }
        return transfer
      },
      interrupt: { delivered = function.queueInterrupt(queue) })
    pumps[queue] = pump
    if r == .waiting || r == .reschedule {
      host.schedule(queue: queue, waitingForPort: r == .waiting)
    }
    return r != .broken && delivered
  }
  func inject(message: UInt64, data: UInt32) -> Bool { host.inject(message: message, data: data) }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }
  func readConfig(offset: Int, width: Int) -> UInt64? { nil }
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }

  /// Total payload bytes when every span has the direction of this queue.
  /// Empty chains complete immediately rather than waiting, so they are not
  /// representable as retained stopped state.
  private func waitingShape(queue: Int, segments: [Segment], layout: SplitQueueLayout)
    -> UInt64?
  {
    guard pumps.indices.contains(queue), !segments.isEmpty,
      segments.count <= Int(layout.size),
      segments.allSatisfy({ $0.writable == (queue == 0) && containsSpan(ram, $0.address, $0.length) })
    else { return nil }
    var size: UInt64 = 0
    for segment in segments {
      guard segment.length <= DeviceIoLimit.bytes - size else { return nil }
      size += segment.length
    }
    return size == 0 ? nil : size
  }

  private func encodeStoppedState() -> [UInt8]? {
    guard stoppedMasterMatches(master, function: function) else { return nil }
    var waiting: [Int: ConsoleWaitingStoppedState] = [:]
    for queue in pumps.indices {
      guard let pump = pumps[queue] else { continue }
      let head = pump.stoppedWaitingHead
      let segments = pump.stoppedWaitingSegments
      guard (head == nil) == (segments == nil) else { return nil }
      guard let head, let segments else { continue }
      guard let function, function.common.queues.indices.contains(queue),
        let size = waitingShape(
          queue: queue, segments: segments, layout: function.common.queues[queue])
      else { return nil }
      if queue == 0 {
        guard retainedOutput[queue] == nil else { return nil }
        waiting[queue] = ConsoleWaitingStoppedState(head: head, segments: segments, output: nil)
      } else {
        guard let output = retainedOutput[queue], UInt64(output.count) == size
        else { return nil }
        waiting[queue] = ConsoleWaitingStoppedState(head: head, segments: segments, output: output)
      }
    }
    guard retainedOutput.keys.allSatisfy({ waiting[$0] != nil }) else { return nil }

    var out = StateWriter()
    out.put(counted: encodeQueues(pumps, master: master))
    var mask: UInt64 = 0
    for queue in waiting.keys { mask |= UInt64(1) << UInt64(queue) }
    out.put(mask, 1)
    for queue in pumps.indices {
      guard let record = waiting[queue] else { continue }
      out.put(record.head, 2)
      out.put(UInt64(record.segments.count), 2)
      for segment in record.segments {
        out.put(segment.address, 8)
        out.put(segment.length, 8)
        out.put(segment.writable)
      }
      out.put(record.output != nil)
      if let output = record.output { out.put(counted: output) }
    }
    return out.bytes
  }

  private func decodeStoppedState(_ bytes: [UInt8], layouts: [SplitQueueLayout])
    -> ConsoleStoppedRecord?
  {
    // The first console stopped-state format was exactly the fixed queue
    // record and existed only without retained pre-transfer waits. Keep
    // accepting that whole record; the extended format carries the queue
    // record as a counted field because variable-length retention follows it.
    if bytes.count == 3 + 6 * pumps.count, layouts.count >= pumps.count,
      let legacy = decodeQueues(bytes, count: pumps.count, layouts: layouts)
    {
      return ConsoleStoppedRecord(master: legacy.master, queues: legacy.queues, waiting: [:])
    }

    var input = StateReader(bytes)
    let positions = input.counted()
    guard let decoded = decodeQueues(positions, count: pumps.count, layouts: layouts),
      layouts.count >= pumps.count
    else { return nil }
    let mask = input.take(1)
    guard mask & ~UInt64(0x3) == 0 else { return nil }
    var waiting: [Int: ConsoleWaitingStoppedState] = [:]
    for queue in pumps.indices where mask & (UInt64(1) << UInt64(queue)) != 0 {
      let head = input.take(2)
      let count = Int(input.take(2))
      guard count != 0, let position = decoded.queues[queue], !position.broken,
        head < UInt64(layouts[queue].size)
      else { return nil }
      var segments: [Segment] = []
      for _ in 0..<count {
        segments.append(
          Segment(address: input.take(8), length: input.take(8), writable: input.flag()))
      }
      let hasOutput = input.flag()
      let output = hasOutput ? input.counted() : nil
      guard input.failed == false,
        let size = waitingShape(queue: queue, segments: segments, layout: layouts[queue])
      else { return nil }
      if queue == 0 {
        guard output == nil else { return nil }
      } else {
        guard let output, UInt64(output.count) == size else { return nil }
      }
      waiting[queue] = ConsoleWaitingStoppedState(head: head, segments: segments, output: output)
    }
    guard input.finished else { return nil }
    return ConsoleStoppedRecord(master: decoded.master, queues: decoded.queues, waiting: waiting)
  }

  func stoppedState() -> [UInt8]? {
    encodeStoppedState()
  }
  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard pumps.allSatisfy({ $0 == nil }), retainedOutput.isEmpty,
      let state = decodeStoppedState(bytes, layouts: queues),
      stoppedMasterMatches(state.master, function: function)
    else { return false }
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
    for (queue, waiting) in state.waiting {
      guard pumps[queue] != nil,
        pumps[queue]?.restoreStoppedWaiting(head: waiting.head, segments: waiting.segments) == true
      else {
        _ = reset()
        return false
      }
      if let output = waiting.output { retainedOutput[queue] = output }
    }
    // What the guest queued before the state was taken is served now.
    guard setBusMaster(state.master) else {
      _ = reset()
      return false
    }
    return true
  }
}
