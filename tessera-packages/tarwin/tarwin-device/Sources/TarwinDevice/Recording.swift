// DeviceKit.md section 20.2 recording is developer-mode observability, never
// a production data path. The fixed ring is allocated when the recorder is
// created; per-event recording cannot allocate, block, or change the driver's
// result. Platform composition supplies the register trap/hardware trace,
// monotonic timestamp and exact slot lease.

public enum DeviceRecordingOutcome: UInt8, Equatable, Sendable {
  case completed = 1
  case refused = 2
  case faulted = 3
  case uncertain = 4
}

public enum DeviceRecordingKind: UInt8, Equatable, Sendable {
  case mmio = 1
  case interrupt = 2
  case dma = 3
  case config = 4
}

public struct DeviceRecordingFilter: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let mmio = Self(rawValue: 1)
  public static let interrupts = Self(rawValue: 2)
  public static let dma = Self(rawValue: 4)
  public static let config = Self(rawValue: 8)
  public static let all: Self = [.mmio, .interrupts, .dma, .config]

  func contains(kind: DeviceRecordingKind) -> Bool {
    switch kind {
    case .mmio: contains(.mmio)
    case .interrupt: contains(.interrupts)
    case .dma: contains(.dma)
    case .config: contains(.config)
    }
  }
}

public enum DeviceRecordingPayload: Equatable, Sendable {
  /// The address is the physical device-register address observed by the
  /// platform trap or hardware trace. Width is bytes and value is zero-extended.
  case mmioRead(address: UInt64, width: UInt8, value: UInt64, outcome: DeviceRecordingOutcome)
  case mmioWrite(address: UInt64, width: UInt8, value: UInt64, outcome: DeviceRecordingOutcome)
  /// Object is the retained Interrupt KOID and key the completion-port key of
  /// the notification. A refused outcome includes a creditless or cancelled vector.
  case interrupt(vector: UInt32, object: UInt64, key: UInt64, outcome: DeviceRecordingOutcome)
  /// Memory is the retained Memory KOID. Offset and length are the exact
  /// pinned span, not a driver-inferred contiguous transfer.
  case dmaMap(
    iova: UInt64, memory: UInt64, offset: UInt64, length: UInt64, access: DmaAccess,
    outcome: DeviceRecordingOutcome)
  case dmaUnmap(iova: UInt64, length: UInt64, outcome: DeviceRecordingOutcome)
  /// Offset is in the function's PCIe configuration space. Width is bytes
  /// and value is zero-extended, matching the kernel-mediated config call.
  case configRead(offset: UInt32, width: UInt8, value: UInt32, outcome: DeviceRecordingOutcome)
  case configWrite(offset: UInt32, width: UInt8, value: UInt32, outcome: DeviceRecordingOutcome)

  public var kind: DeviceRecordingKind {
    switch self {
    case .mmioRead, .mmioWrite: .mmio
    case .interrupt: .interrupt
    case .dmaMap, .dmaUnmap: .dma
    case .configRead, .configWrite: .config
    }
  }

  var wellFormed: Bool {
    func mmio(_ address: UInt64, _ width: UInt8, _ value: UInt64) -> Bool {
      guard width == 1 || width == 2 || width == 4 || width == 8 else { return false }
      let bits = UInt64(width) * 8
      return bits == 64 || value >> bits == 0
    }
    switch self {
    case .mmioRead(let address, let width, let value, _),
      .mmioWrite(let address, let width, let value, _):
      return mmio(address, width, value)
    case .interrupt(_, let object, _, _):
      return object != 0
    case .dmaMap(_, let memory, let offset, let length, _, _):
      guard memory != 0, length != 0 else { return false }
      let (end, overflow) = offset.addingReportingOverflow(length)
      return !overflow && end > offset
    case .dmaUnmap(_, let length, _):
      return length != 0
    case .configRead(let offset, let width, let value, _),
      .configWrite(let offset, let width, let value, _):
      guard width == 1 || width == 2 || width == 4, offset < 4096,
        offset % UInt32(width) == 0
      else { return false }
      let bits = UInt64(width) * 8
      return bits == 32 || UInt64(value) >> bits == 0
    }
  }
}

public struct DeviceRecordingEvent: Equatable, Sendable {
  public let sequence: UInt64
  public let timestamp: UInt64
  public let group: UInt64
  public let epoch: UInt64
  public let payload: DeviceRecordingPayload

  public init(
    sequence: UInt64, timestamp: UInt64, group: UInt64, epoch: UInt64,
    payload: DeviceRecordingPayload
  ) {
    self.sequence = sequence
    self.timestamp = timestamp
    self.group = group
    self.epoch = epoch
    self.payload = payload
  }
}

public struct DeviceRecordingSession: Equatable, Sendable {
  public let id: UInt64
  public let lease: GroupLease
  public let filter: DeviceRecordingFilter
  public let startedAt: UInt64

  public init(id: UInt64, lease: GroupLease, filter: DeviceRecordingFilter, startedAt: UInt64) {
    self.id = id
    self.lease = lease
    self.filter = filter
    self.startedAt = startedAt
  }
}

public enum DeviceRecordingStartError: Error, Equatable, Sendable {
  case notDeviceRoot
  case notDeveloperMode
  case invalidLease
  case emptyFilter
  case sessionLimit
  case groupAlreadyRecorded
  case platformRefused
  case identifierExhausted
}

/// One kernel-owned fixed recorder. `activate` must put every MMIO range of
/// the exact live group into the platform's trapping or hardware-register
/// trace mode before the session exists. If it cannot, recording fails closed
/// rather than silently losing register accesses. `deactivate` must not make
/// direct MMIO invisible to the recorder until it has drained the trap/trace
/// mode; a false answer keeps the session active and the group fenced.
///
/// The ring overwrites the oldest event when full. `overwritten` plus the
/// monotonically increasing event sequence makes every gap explicit; recording
/// never backpressures or changes a driver operation.
public struct DeviceRecorder {
  private var storage: ContiguousArray<DeviceRecordingEvent?>
  private var sessions: [DeviceRecordingSession] = []
  private var write = 0
  private var count = 0
  private var nextSequence: UInt64 = 1
  private var nextSession: UInt64 = 1
  private let sessionLimit: Int
  public private(set) var overwritten: UInt64 = 0

  public init?(capacity: Int, sessionLimit: Int = 64) {
    guard (16...65_536).contains(capacity), (1...256).contains(sessionLimit) else { return nil }
    storage = ContiguousArray(repeating: nil, count: capacity)
    self.sessionLimit = sessionLimit
  }

  public var eventCount: Int { count }
  public var activeSessionCount: Int { sessions.count }

  public func session(for lease: GroupLease) -> DeviceRecordingSession? {
    sessions.first { $0.lease == lease }
  }

  public func isRecording(_ lease: GroupLease, kind: DeviceRecordingKind) -> Bool {
    guard let session = session(for: lease) else { return false }
    return session.filter.contains(kind: kind)
  }

  public mutating func start(
    deviceRoot: Bool, developerMode: Bool, lease: GroupLease, filter: DeviceRecordingFilter,
    at timestamp: UInt64, activate: (GroupLease, DeviceRecordingFilter) -> Bool
  ) -> Result<DeviceRecordingSession, DeviceRecordingStartError> {
    guard deviceRoot else { return .failure(.notDeviceRoot) }
    guard developerMode else { return .failure(.notDeveloperMode) }
    guard lease.node != 0, lease.group != 0, lease.process != 0, lease.epoch != 0 else {
      return .failure(.invalidLease)
    }
    guard !filter.isEmpty else { return .failure(.emptyFilter) }
    guard !sessions.contains(where: { $0.lease.group == lease.group }) else {
      return .failure(.groupAlreadyRecorded)
    }
    guard sessions.count < sessionLimit else { return .failure(.sessionLimit) }
    guard nextSession != 0 else { return .failure(.identifierExhausted) }
    guard activate(lease, filter) else { return .failure(.platformRefused) }
    let session = DeviceRecordingSession(
      id: nextSession, lease: lease, filter: filter, startedAt: timestamp)
    nextSession &+= 1
    sessions.append(session)
    return .success(session)
  }

  /// Stop one session. The platform callback runs while the session is still
  /// active and must finish the synchronous trap/trace drain. Failure keeps
  /// the session active, so a replacement epoch cannot silently inherit an
  /// unrecorded direct MMIO mapping for this group.
  public mutating func stop(
    _ id: UInt64, deactivate: (GroupLease) -> Bool
  ) -> Bool {
    guard let index = sessions.firstIndex(where: { $0.id == id }) else { return false }
    let lease = sessions[index].lease
    guard deactivate(lease) else { return false }
    sessions.remove(at: index)
    return true
  }

  /// End recording for the exact revoked slot epoch. A newer epoch has no
  /// authority over the old recording session, and an old session never
  /// matches the replacement lease.
  public mutating func endGroup(
    group: UInt64, epoch: UInt64, deactivate: (GroupLease) -> Bool
  ) -> Bool {
    guard let index = sessions.firstIndex(where: {
      $0.lease.group == group && $0.lease.epoch == epoch
    }) else { return false }
    let lease = sessions[index].lease
    guard deactivate(lease) else { return false }
    sessions.remove(at: index)
    return true
  }

  /// Append one already observed event. The caller supplies the exact lease
  /// it independently validated for the operation; a driver never supplies or
  /// suppresses a session identifier. Filtered, stale and malformed events are
  /// not recorded.
  public mutating func record(
    lease: GroupLease, payload: DeviceRecordingPayload, timestamp: UInt64
  ) -> Bool {
    guard payload.wellFormed, nextSequence != 0,
      let session = session(for: lease), session.filter.contains(kind: payload.kind)
    else { return false }
    let event = DeviceRecordingEvent(
      sequence: nextSequence, timestamp: timestamp, group: lease.group, epoch: lease.epoch,
      payload: payload)
    nextSequence &+= 1
    if count == storage.count { overwritten &+= 1 } else { count += 1 }
    storage[write] = event
    write = (write + 1) % storage.count
    return true
  }

  public mutating func recordMmioRead(
    lease: GroupLease, address: UInt64, width: UInt8, value: UInt64,
    outcome: DeviceRecordingOutcome, timestamp: UInt64
  ) -> Bool {
    record(
      lease: lease,
      payload: .mmioRead(address: address, width: width, value: value, outcome: outcome),
      timestamp: timestamp)
  }

  public mutating func recordMmioWrite(
    lease: GroupLease, address: UInt64, width: UInt8, value: UInt64,
    outcome: DeviceRecordingOutcome, timestamp: UInt64
  ) -> Bool {
    record(
      lease: lease,
      payload: .mmioWrite(address: address, width: width, value: value, outcome: outcome),
      timestamp: timestamp)
  }

  public mutating func recordInterrupt(
    lease: GroupLease, vector: UInt32, object: UInt64, key: UInt64,
    outcome: DeviceRecordingOutcome, timestamp: UInt64
  ) -> Bool {
    record(
      lease: lease,
      payload: .interrupt(vector: vector, object: object, key: key, outcome: outcome),
      timestamp: timestamp)
  }

  public mutating func recordDmaMap(
    lease: GroupLease, iova: UInt64, memory: UInt64, span: DmaSpan,
    outcome: DeviceRecordingOutcome, timestamp: UInt64
  ) -> Bool {
    record(
      lease: lease,
      payload: .dmaMap(
        iova: iova, memory: memory, offset: span.offset, length: span.bytes,
        access: span.access, outcome: outcome),
      timestamp: timestamp)
  }

  public mutating func recordConfigRead(
    lease: GroupLease, offset: UInt32, width: UInt8, value: UInt32,
    outcome: DeviceRecordingOutcome, timestamp: UInt64
  ) -> Bool {
    record(
      lease: lease,
      payload: .configRead(offset: offset, width: width, value: value, outcome: outcome),
      timestamp: timestamp)
  }

  public mutating func recordConfigWrite(
    lease: GroupLease, offset: UInt32, width: UInt8, value: UInt32,
    outcome: DeviceRecordingOutcome, timestamp: UInt64
  ) -> Bool {
    record(
      lease: lease,
      payload: .configWrite(offset: offset, width: width, value: value, outcome: outcome),
      timestamp: timestamp)
  }

  public mutating func recordDmaUnmap(
    lease: GroupLease, iova: UInt64, length: UInt64,
    outcome: DeviceRecordingOutcome, timestamp: UInt64
  ) -> Bool {
    record(
      lease: lease,
      payload: .dmaUnmap(iova: iova, length: length, outcome: outcome), timestamp: timestamp)
  }

  /// Copy the surviving events in insertion order. This snapshot
  /// is a debugger/manager operation and is intentionally not part of the
  /// per-event path.
  public func events() -> [DeviceRecordingEvent] {
    guard count != 0 else { return [] }
    let first = (write + storage.count - count) % storage.count
    var result: [DeviceRecordingEvent] = []
    result.reserveCapacity(count)
    for i in 0..<count {
      if let event = storage[(first + i) % storage.count] { result.append(event) }
    }
    return result
  }
}
