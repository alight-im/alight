/// Fixed send-plane memory of one multipath pipe (decisions NET-124 and
/// NET-130).
///
/// The scheduler core is `MpSendSchedule`. This value is only the bundle
/// of owner-supplied storage its operations need: the byte ring, chunk
/// words, coupled-path storage, per-subflow flight words and early
/// backup-marking index. Nothing here allocates or releases memory; the
/// pipe layout decides where every slice lies before the pipe exists.
struct MpPipeSchedulerMemory {
  let ring: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let paths: UnsafeMutableBufferPointer<LiaPath>
  let flights: UnsafeMutableBufferPointer<UInt64>
  let earlyWords: UnsafeMutableBufferPointer<UInt64>
  var early: WordMap

  /// Format the early-backup index and attach the rest of the scheduler
  /// memory. Nil when the early index does not match the pipe's subflow
  /// geometry. The other slices are validated by `MpPipeLayout` before a
  /// pipe is constructed; their lengths remain owner invariants.
  init?(
    ring: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>,
    paths: UnsafeMutableBufferPointer<LiaPath>,
    flights: UnsafeMutableBufferPointer<UInt64>,
    earlyWords: UnsafeMutableBufferPointer<UInt64>,
    subflows: Int
  ) {
    guard let early = WordMap(formatting: earlyWords, capacity: subflows, valueWords: 0)
    else { return nil }
    self.ring = ring
    self.words = words
    self.paths = paths
    self.flights = flights
    self.earlyWords = earlyWords
    self.early = early
  }

  var storage: MpScheduleStorage {
    MpScheduleStorage(ring: ring, words: words, paths: paths, flights: flights)
  }
}

/// The pipe-facing scheduler over fixed owner memory. Assignment payloads
/// are views of the send ring rather than copies: bytes cannot be
/// overwritten until every covering chunk is subflow-acknowledged and the
/// data acknowledgment passes them. A pending first-transmission
/// assignment has no such subflow acknowledgment, so the view remains
/// valid for exactly the time the pipe holds it.
struct MpPipeScheduler {
  /// Default connection-level send capacity, retained for the hosted
  /// endpoint-surface contract. A pipe's instance geometry comes from its
  /// layout and may differ in tests or a composition with different owner
  /// memory.
  static var byteCapacity: Int { MpPipeLayout.defaultSendBytes }

  private var core: MpSendSchedule
  private var memory: MpPipeSchedulerMemory
  let byteCapacity: Int

  init(idsn: UInt64, memory: MpPipeSchedulerMemory, sendBytes: Int, chunks: Int) {
    self.memory = memory
    byteCapacity = sendBytes
    // The layout validates this geometry before supplying the memory.
    core = MpSendSchedule(idsn: idsn, capacity: sendBytes, maxChunks: chunks)!
  }

  /// Register a subflow. False, changing nothing, when the fixed coupled
  /// storage is full. A backup marking made before registration is kept in
  /// the fixed early index and applied here exactly as the hosted growing
  /// scheduler did.
  @discardableResult
  mutating func addSubflow(_ id: UInt64, mss: UInt64) -> Bool {
    let storage = memory.storage
    guard core.addSubflow(id, mss: mss, storage) else { return false }
    if memory.early.remove(id) { _ = core.setBackup(id, true, storage) }
    return true
  }

  mutating func removeSubflow(_ id: UInt64) {
    _ = memory.early.remove(id)
    core.removeSubflow(id, memory.storage)
  }

  mutating func setBackup(_ id: UInt64, _ isBackup: Bool) {
    if core.setBackup(id, isBackup, memory.storage) { return }
    // A session has at most the table's subflow count. Marks beyond the
    // fixed index name ids that cannot all become live subflows; keeping
    // what fits is the owner-memory bound, while registered markings are
    // always exact.
    if isBackup { _ = memory.early.insert(id) } else { _ = memory.early.remove(id) }
  }

  func isBackup(_ id: UInt64) -> Bool {
    memory.early.contains(id) || core.isBackup(id, memory.storage)
  }

  mutating func subflowCongestion(_ id: UInt64) {
    core.subflowCongestion(id, memory.storage)
  }
  mutating func subflowRecoveryEnd(_ id: UInt64) {
    core.subflowRecoveryEnd(id, memory.storage)
  }
  mutating func subflowTimeout(_ id: UInt64) {
    core.subflowTimeout(id, memory.storage)
  }
  mutating func subflowRtt(_ id: UInt64, nanoseconds: UInt64) {
    core.subflowRtt(id, nanoseconds: nanoseconds, memory.storage)
  }
  mutating func subflowAcknowledged(_ id: UInt64, bytes: UInt64) {
    core.subflowAcknowledged(id, bytes: bytes, memory.storage)
  }

  /// Append contiguous connection-level data, all of it or none. This is
  /// the composition primitive: exactly one copy into the fixed send ring,
  /// with no collection adaptation or temporary allocation.
  @discardableResult
  mutating func write(_ data: PacketBytes) -> Bool {
    core.write(data, memory.storage)
  }

  /// Append connection-level data, all of it or none. The endpoint copy
  /// into kernel memory remains hosted here; the fixed ring is the state
  /// that no longer grows behind the admission budget. Already contiguous
  /// input is copied straight into that ring rather than through an array.
  @discardableResult
  mutating func write<C: Collection>(_ data: C) -> Bool where C.Element == UInt8 {
    if let written = data.withContiguousStorageIfAvailable({
      (bytes: UnsafeBufferPointer<UInt8>) -> Bool in
      core.write(PacketBytes(UnsafeRawBufferPointer(bytes)), memory.storage)
    }) {
      return written
    }
    let bytes = Array(data)
    return bytes.withUnsafeBytes { core.write(PacketBytes($0), memory.storage) }
  }

  @discardableResult
  mutating func writeFin() -> Bool { core.writeFin() }

  /// Assign the next chunk. The payload view is stable until the caller
  /// finishes service because the send stream cannot reclaim bytes whose
  /// chunk lacks its subflow acknowledgment.
  mutating func assignment(
    subflow: UInt64, limit: Int, allowFinOnPayload: Bool = true
  ) -> (mapping: MpMapping, payload: PacketBytes)? {
    core.assignment(
      subflow: subflow, limit: limit, allowFinOnPayload: allowFinOnPayload,
      memory.storage)
  }

  /// Reconstruct the ring view of one assignment held by pipe service.
  /// The pending table stores the mapping rather than a pointer; this is
  /// the checked lending point back into the fixed send memory.
  func payloadView(for mapping: MpMapping) -> PacketBytes? {
    core.payloadView(for: mapping, memory.storage)
  }

  func canShortenUnsent(_ mapping: MpMapping, to limit: Int) -> Bool {
    core.canShortenUnsent(mapping, to: limit, memory.storage)
  }

  mutating func shortenUnsent(_ mapping: MpMapping, to limit: Int) -> MpMapping? {
    core.shortenUnsent(mapping, to: limit, memory.storage)
  }

  /// Roll back never-observed tail bytes after returning their assignment
  /// through `subflowFailed`. Used only by initial fast-open adoption.
  @discardableResult
  mutating func discardUnassignedTail(_ length: Int) -> Bool {
    core.discardUnassignedTail(length, memory.storage)
  }

  mutating func chunkAcknowledged(dsn: UInt64, subflow: UInt64) {
    core.chunkAcknowledged(dsn: dsn, subflow: subflow, memory.storage)
  }

  @discardableResult
  mutating func dataAck(_ value: UInt64) -> Bool {
    core.dataAck(value, memory.storage)
  }

  mutating func subflowFailed(_ subflow: UInt64) {
    core.subflowFailed(subflow, memory.storage)
  }

  var bufferedBytes: Int { core.bufferedBytes }
  var nextDataSequence: UInt64 { core.nextDataSequence }

  mutating func beginInfiniteFallback() {
    core.beginInfiniteFallback(memory.storage)
  }

  func coupledCwnd(_ id: UInt64) -> UInt64? {
    core.coupledCwnd(id, memory.storage)
  }
}
