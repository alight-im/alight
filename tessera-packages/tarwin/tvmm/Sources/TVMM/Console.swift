// Virtio 1.3 §5.3. Single port, two queues, size configuration and the
// emergency-write register; multiport control messages are not offered.
// Output ownership is atomic at the host port boundary: a refused transmit
// consumes nothing and the retained head retries the bytes copied before
// that first attempt.
public struct VirtioConsole {
  public let function: VirtioPCIFunction
  private let backend: ConsoleBackend

  /// VIRTIO_CONSOLE_F_SIZE and VIRTIO_CONSOLE_F_EMERG_WRITE. The multiport
  /// bit is deliberately absent: this PCI composition has exactly port zero.
  private static let sizeFeature: UInt64 = 1 << 0
  private static let emergencyWriteFeature: UInt64 = 1 << 2

  public init?(
    queueSize: UInt16, vectors: UInt16, host: any ConsoleHost,
    columns: UInt16 = 80, rows: UInt16 = 25
  ) {
    let backend = ConsoleBackend(host, columns: columns, rows: rows)
    guard
      let function = VirtioPCIFunction(
        device: 3, classCode: 0x078000,
        features: (1 << 32) | VirtioPCITransportFeature.standardRingFeatures
          | Self.sizeFeature | Self.emergencyWriteFeature,
        queues: [queueSize, queueSize],
        vectors: vectors, configLength: 12, backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    backend.function = function
  }

  /// The geometry published in the device configuration.
  public var columns: UInt16 { backend.columns }
  public var rows: UInt16 { backend.rows }

  /// Change port zero's published size on the serialized VM device loop. The
  /// geometry and configuration generation are committed when this returns;
  /// the boolean is the configuration-change interrupt's delivery result,
  /// not whether the resize exists. Reasserting the size the device already
  /// publishes is not a configuration change and raises nothing.
  @discardableResult public func resize(columns: UInt16, rows: UInt16) -> Bool {
    guard backend.columns != columns || backend.rows != rows else { return true }
    backend.columns = columns
    backend.rows = rows
    return function.configChanged()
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
  /// Emit one byte written through the emergency-write register. The write
  /// is outside either virtqueue and is atomic exactly as transmit is. The
  /// default sends it to the same host console port; hosts that have a
  /// separate emergency console override this requirement.
  func emergencyWrite(_ byte: UInt8) -> Bool
  func schedule(queue: Int, waitingForPort: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

extension ConsoleHost {
  public func emergencyWrite(_ byte: UInt8) -> Bool {
    transmit([byte])
  }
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
  var columns: UInt16
  var rows: UInt16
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
  let initialColumns: UInt16
  let initialRows: UInt16
  var columns: UInt16
  var rows: UInt16
  var ram: GuestAperture { host.ram }

  init(_ host: any ConsoleHost, columns: UInt16, rows: UInt16) {
    self.host = host
    initialColumns = columns
    initialRows = rows
    self.columns = columns
    self.rows = rows
  }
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
    // Geometry is host input rather than guest-owned device state: resetting
    // the virtio device must not resurrect a size the host no longer has.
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

  private func configurationByte(_ offset: Int) -> UInt8 {
    switch offset {
    case 0: return UInt8(truncatingIfNeeded: columns)
    case 1: return UInt8(truncatingIfNeeded: columns >> 8)
    case 2: return UInt8(truncatingIfNeeded: rows)
    case 3: return UInt8(truncatingIfNeeded: rows >> 8)
    case 4: return 1  // max_nr_ports: this single-port composition has port zero alone
    default: return 0  // the high max_nr_ports bytes and read-as-zero emerg_wr
    }
  }

  func readConfig(offset: Int, width: Int) -> UInt64? {
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= 12
    else { return nil }
    var result: UInt64 = 0
    for byte in 0..<width {
      result |= UInt64(configurationByte(offset + byte)) << UInt64(byte * 8)
    }
    return result
  }

  /// emerg_wr is the one writable device-configuration field. As in the
  /// virtio device model, any write covering its low byte emits that byte
  /// immediately, including before the driver acknowledges the device. The
  /// upper bytes write nothing and the read-only geometry fields refuse the
  /// access without an emergency byte.
  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool {
    guard [1, 2, 4, 8].contains(width), offset >= 0, offset + width <= 12,
      offset <= 8, offset + width > 8
    else { return false }
    let shift = UInt64((8 - offset) * 8)
    return host.emergencyWrite(UInt8(truncatingIfNeeded: value >> shift))
  }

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

    var positions = StateWriter()
    positions.bytes += encodeQueues(pumps, master: master)
    positions.put(UInt64(columns), 2)
    positions.put(UInt64(rows), 2)

    var out = StateWriter()
    out.put(counted: positions.bytes)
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
      return ConsoleStoppedRecord(
        master: legacy.master, queues: legacy.queues, waiting: [:],
        columns: initialColumns, rows: initialRows)
    }

    var input = StateReader(bytes)
    let positions = input.counted()
    let queueByteCount = 3 + 6 * pumps.count
    let geometryColumns: UInt16
    let geometryRows: UInt16
    let queuePositions: [UInt8]
    if positions.count == queueByteCount {
      // The first extended record antedates resize support. Its device had
      // the construction-time geometry because there was no operation that
      // could change it; that geometry is therefore the only exact value to
      // give the restored configuration.
      queuePositions = positions
      geometryColumns = initialColumns
      geometryRows = initialRows
    } else if positions.count == queueByteCount + 4 {
      queuePositions = Array(positions.prefix(queueByteCount))
      geometryColumns = UInt16(positions[queueByteCount])
        | (UInt16(positions[queueByteCount + 1]) << 8)
      geometryRows = UInt16(positions[queueByteCount + 2])
        | (UInt16(positions[queueByteCount + 3]) << 8)
    } else {
      return nil
    }
    guard let decoded = decodeQueues(queuePositions, count: pumps.count, layouts: layouts),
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
    return ConsoleStoppedRecord(
      master: decoded.master, queues: decoded.queues, waiting: waiting,
      columns: geometryColumns, rows: geometryRows)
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
    // Every destructive or host-resource operation has committed. Only now
    // is externally supplied geometry observable; a record whose installation
    // fails must not alter the refused device's configuration.
    columns = state.columns
    rows = state.rows
    return true
  }
}
