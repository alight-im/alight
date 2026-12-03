// DeviceKit.md section 20.2 recording is developer-mode observability, never
// a production data path. The fixed ring is allocated when the recorder is
// created; per-event recording cannot allocate, block, or change the driver's
// result. Platform composition supplies the register trap/hardware trace,
// monotonic timestamp and exact slot lease.

// The set-algebra conformance is hosted only: `OptionSet` brings the
// array-literal initializer, whose witness allocates.
public struct DeviceRecordingFilter: Equatable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let mmio = Self(rawValue: 1)
  public static let interrupts = Self(rawValue: 2)
  public static let dma = Self(rawValue: 4)
  public static let config = Self(rawValue: 8)
  public static let all = Self(rawValue: 15)
  public static let none = Self(rawValue: 0)

  public var isEmpty: Bool { rawValue == 0 }
  public func contains(_ member: Self) -> Bool { rawValue & member.rawValue == member.rawValue }
  public func union(_ other: Self) -> Self { Self(rawValue: rawValue | other.rawValue) }

  func contains(kind: DeviceRecordingKind) -> Bool {
    switch kind {
    case .mmio: contains(.mmio)
    case .interrupt: contains(.interrupts)
    case .dma: contains(.dma)
    case .config: contains(.config)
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
///
/// The ring, the session table and its two indexes live in one region the
/// owner supplies at construction, so neither starting a session nor
/// recording an event allocates. Every traced operation finds its session by
/// one probe on the group, never by walking the sessions.
public struct DeviceRecorder: ~Copyable {
  // Invariant: every region lies in the storage given at construction, which
  // outlives the recorder; `ring` holds `capacity` initialized events and
  // `sessions` holds `sessionLimit`, of which the first `sessionCount` are
  // live and named by exactly one entry in each index.
  private let ring: UnsafeMutablePointer<DeviceRecordingEvent>
  private let sessions: UnsafeMutablePointer<DeviceRecordingSession>
  private let byGroup: IndexTable, byID: IndexTable
  private let capacity: Int
  private var sessionCount = 0
  private var write = 0
  private var count = 0
  private var nextSequence: UInt64 = 1
  private var nextSession: UInt64 = 1
  private let sessionLimit: Int
  private let ownedStorage: UnsafeMutableRawPointer?
  public private(set) var overwritten: UInt64 = 0

  public static func storageBytes(capacity: Int, sessionLimit: Int) -> Int? {
    guard (16...65_536).contains(capacity), (1...256).contains(sessionLimit) else { return nil }
    return StorageCarver.bytes(DeviceRecordingEvent.self, capacity)
      + StorageCarver.bytes(DeviceRecordingSession.self, sessionLimit)
      + StorageCarver.bytes(Int32.self, StorageCarver.tableSlots(sessionLimit)) * 2
  }

  /// `storage` is exclusively the recorder's from here on: at least
  /// `storageBytes(capacity:sessionLimit:)` bytes at a 16-byte aligned
  /// address, kept mapped for as long as the recorder exists.
  public init?(capacity: Int, sessionLimit: Int, storage: UnsafeMutableRawBufferPointer) {
    self.init(capacity: capacity, sessionLimit: sessionLimit, storage: storage, owned: nil)
  }

  init?(
    capacity: Int, sessionLimit: Int, storage: UnsafeMutableRawBufferPointer,
    owned: UnsafeMutableRawPointer?
  ) {
    guard let bytes = Self.storageBytes(capacity: capacity, sessionLimit: sessionLimit),
      let base = storage.baseAddress, storage.count >= bytes, UInt(bitPattern: base) & 15 == 0
    else { return nil }
    let blankLease = GroupLease(node: 0, group: 0, process: 0, epoch: 0)
    var carver = StorageCarver(base: base)
    ring = carver.carve(
      DeviceRecordingEvent.self, capacity,
      DeviceRecordingEvent(
        sequence: 0, timestamp: 0, group: 0, epoch: 0,
        payload: .dmaUnmap(iova: 0, length: 0, outcome: .refused)))
    sessions = carver.carve(
      DeviceRecordingSession.self, sessionLimit,
      DeviceRecordingSession(id: 0, lease: blankLease, filter: .none, startedAt: 0))
    byGroup = carver.table(sessionLimit)
    byID = carver.table(sessionLimit)
    self.capacity = capacity
    self.sessionLimit = sessionLimit
    ownedStorage = owned
  }

  deinit {
    // Invariant: non-nil only for the hosted constructor, which allocated
    // exactly this region and gave it to no one else.
    ownedStorage?.deallocate()
  }

  public var eventCount: Int { count }
  public var activeSessionCount: Int { sessionCount }

  private func sessionIndex(group: UInt64) -> Int32? {
    byGroup.find(mix(group)) { sessions[Int($0)].lease.group == group }
  }

  public func session(for lease: GroupLease) -> DeviceRecordingSession? {
    guard let index = sessionIndex(group: lease.group), sessions[Int(index)].lease == lease
    else { return nil }
    return sessions[Int(index)]
  }

  public func isRecording(_ lease: GroupLease, kind: DeviceRecordingKind) -> Bool {
    guard let session = session(for: lease) else { return false }
    return session.filter.contains(kind: kind)
  }

  private mutating func removeSession(at index: Int) {
    let removed = sessions[index]
    byGroup.remove(mix(removed.lease.group), Int32(index)) {
      mix(sessions[Int($0)].lease.group)
    }
    byID.remove(mix(removed.id), Int32(index)) { mix(sessions[Int($0)].id) }
    let lastIndex = sessionCount - 1
    if index != lastIndex {
      let moved = sessions[lastIndex]
      sessions[index] = moved
      byGroup.rename(mix(moved.lease.group), from: Int32(lastIndex), to: Int32(index))
      byID.rename(mix(moved.id), from: Int32(lastIndex), to: Int32(index))
    }
    sessionCount -= 1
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
    guard sessionIndex(group: lease.group) == nil else {
      return .failure(.groupAlreadyRecorded)
    }
    guard sessionCount < sessionLimit else { return .failure(.sessionLimit) }
    guard nextSession != 0 else { return .failure(.identifierExhausted) }
    guard activate(lease, filter) else { return .failure(.platformRefused) }
    let session = DeviceRecordingSession(
      id: nextSession, lease: lease, filter: filter, startedAt: timestamp)
    nextSession &+= 1
    sessions[sessionCount] = session
    byGroup.insert(mix(lease.group), Int32(sessionCount))
    byID.insert(mix(session.id), Int32(sessionCount))
    sessionCount += 1
    return .success(session)
  }

  /// Stop one session. The platform callback runs while the session is still
  /// active and must finish the synchronous trap/trace drain. Failure keeps
  /// the session active, so a replacement epoch cannot silently inherit an
  /// unrecorded direct MMIO mapping for this group.
  public mutating func stop(
    _ id: UInt64, deactivate: (GroupLease) -> Bool
  ) -> Bool {
    guard let index = byID.find(mix(id), { sessions[Int($0)].id == id }) else { return false }
    let lease = sessions[Int(index)].lease
    guard deactivate(lease) else { return false }
    removeSession(at: Int(index))
    return true
  }

  /// End recording for the exact revoked slot epoch. A newer epoch has no
  /// authority over the old recording session, and an old session never
  /// matches the replacement lease.
  public mutating func endGroup(
    group: UInt64, epoch: UInt64, deactivate: (GroupLease) -> Bool
  ) -> Bool {
    guard let index = sessionIndex(group: group), sessions[Int(index)].lease.epoch == epoch
    else { return false }
    let lease = sessions[Int(index)].lease
    guard deactivate(lease) else { return false }
    removeSession(at: Int(index))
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
    if count == capacity { overwritten &+= 1 } else { count += 1 }
    ring[write] = event
    write = write + 1 == capacity ? 0 : write + 1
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

  /// One surviving event by age: index zero is the oldest. Reading the ring
  /// is a debugger/manager operation and is intentionally not part of the
  /// per-event path; a reader copies exactly the events it has room for.
  public func event(at index: Int) -> DeviceRecordingEvent? {
    guard index >= 0, index < count else { return nil }
    let first = write >= count ? write - count : write + capacity - count
    let position = first + index
    return ring[position >= capacity ? position - capacity : position]
  }
}

#if !hasFeature(Embedded)
  extension DeviceRecorder {
    /// Hosted convenience: a recorder over storage it allocates and frees.
    public init?(capacity: Int, sessionLimit: Int = 64) {
      guard let bytes = Self.storageBytes(capacity: capacity, sessionLimit: sessionLimit) else {
        return nil
      }
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes, alignment: 16)
      self.init(
        capacity: capacity, sessionLimit: sessionLimit, storage: storage,
        owned: storage.baseAddress)
    }

    /// The surviving events in insertion order.
    public func events() -> [DeviceRecordingEvent] {
      (0..<count).compactMap { event(at: $0) }
    }
  }
#endif

#if !hasFeature(Embedded)
  extension DeviceRecordingFilter: OptionSet {}
#endif
