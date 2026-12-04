/// Fixed send-plane memory of one multipath pipe (decision NET-124).
///
/// The scheduler core is `MpSendSchedule`; this hosted owner supplies the
/// byte ring, chunk words, coupled-path storage, per-subflow flight words
/// and early backup-marking index once at pipe creation. Nothing in the
/// data plane grows after that: the send ring is the same endpoint-standard
/// memory a plain stream's output ring has, and a full chunk list is
/// scheduling backpressure exactly as a full TCP flight-record ring is.
/// When the pipe itself becomes owner-supplied, this memory moves to the
/// pipe's layout without a protocol change.
final class MpPipeSchedulerStore {
  /// Subflows the pipe's fixed integrity table can hold. The scheduler
  /// uses the same geometry, so registration cannot diverge between them.
  static var subflows: Int { MpIntegrityStore.subflows }
  /// Unfreed connection-level payload bytes the pipe can hold. This is
  /// deliberately the plain-stream output capacity: endpoint SendBuffer
  /// geometry is the same whether a stream later becomes multipath.
  static var sendBytes: Int { TcpConnection.outputByteCapacity }
  /// Issued chunks held for subflow and data acknowledgments. A full list
  /// stops fresh assignment until acknowledgments free entries; it never
  /// fails or discards data already accepted.
  static var chunks: Int { 1024 }

  let ring: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>
  let paths: UnsafeMutableBufferPointer<LiaPath>
  let flights: UnsafeMutableBufferPointer<UInt64>
  let early: WordMap
  private let earlyWords: UnsafeMutableBufferPointer<UInt64>

  init() {
    ring = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.sendBytes, alignment: 8)
    // The constants above are valid scheduler geometry, so these sizes
    // always exist.
    words = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: MpSendStream.storageWords(maxChunks: Self.chunks)!)
    words.initialize(repeating: 0)
    paths = UnsafeMutableBufferPointer<LiaPath>.allocate(capacity: Self.subflows)
    paths.initialize(repeating: LiaPath())
    flights = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: MpScheduleStorage.flightWords(subflows: Self.subflows))
    flights.initialize(repeating: 0)
    let earlyStorage = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: WordMap.storageWords(capacity: Self.subflows, valueWords: 0)!)
    earlyStorage.initialize(repeating: 0)
    earlyWords = earlyStorage
    early = WordMap(formatting: earlyStorage, capacity: Self.subflows, valueWords: 0)!
  }

  deinit {
    earlyWords.deinitialize()
    earlyWords.deallocate()
    flights.deinitialize()
    flights.deallocate()
    paths.deinitialize()
    paths.deallocate()
    words.deinitialize()
    words.deallocate()
    ring.deallocate()
  }

  var storage: MpScheduleStorage {
    MpScheduleStorage(ring: ring, words: words, paths: paths, flights: flights)
  }
}

/// The pipe-facing scheduler over fixed memory. Assignment payloads are
/// views of the send ring rather than copies: bytes cannot be overwritten
/// until every covering chunk is subflow-acknowledged and the data
/// acknowledgment passes them. A pending first-transmission assignment has
/// no such subflow acknowledgment, so the view remains valid for exactly
/// the time the pipe holds it.
struct MpPipeScheduler {
  static var byteCapacity: Int { MpPipeSchedulerStore.sendBytes }

  private var core: MpSendSchedule
  private let store: MpPipeSchedulerStore

  init(idsn: UInt64) {
    store = MpPipeSchedulerStore()
    // The store's geometry constants are valid by construction.
    core = MpSendSchedule(
      idsn: idsn, capacity: MpPipeSchedulerStore.sendBytes,
      maxChunks: MpPipeSchedulerStore.chunks)!
  }

  /// Register a subflow. False, changing nothing, when the fixed coupled
  /// storage is full. A backup marking made before registration is kept in
  /// the fixed early index and applied here exactly as the hosted growing
  /// scheduler did.
  @discardableResult
  mutating func addSubflow(_ id: UInt64, mss: UInt64) -> Bool {
    let storage = store.storage
    guard core.addSubflow(id, mss: mss, storage) else { return false }
    if store.early.remove(id) { _ = core.setBackup(id, true, storage) }
    return true
  }

  mutating func removeSubflow(_ id: UInt64) {
    _ = store.early.remove(id)
    core.removeSubflow(id, store.storage)
  }

  mutating func setBackup(_ id: UInt64, _ isBackup: Bool) {
    if core.setBackup(id, isBackup, store.storage) { return }
    // A session has at most the table's subflow count. Marks beyond the
    // fixed index name ids that cannot all become live subflows; keeping
    // what fits is the owner-memory bound, while registered markings are
    // always exact.
    if isBackup { _ = store.early.insert(id) } else { _ = store.early.remove(id) }
  }

  func isBackup(_ id: UInt64) -> Bool {
    store.early.contains(id) || core.isBackup(id, store.storage)
  }

  mutating func subflowCongestion(_ id: UInt64) {
    core.subflowCongestion(id, store.storage)
  }
  mutating func subflowRecoveryEnd(_ id: UInt64) {
    core.subflowRecoveryEnd(id, store.storage)
  }
  mutating func subflowTimeout(_ id: UInt64) {
    core.subflowTimeout(id, store.storage)
  }
  mutating func subflowRtt(_ id: UInt64, nanoseconds: UInt64) {
    core.subflowRtt(id, nanoseconds: nanoseconds, store.storage)
  }
  mutating func subflowAcknowledged(_ id: UInt64, bytes: UInt64) {
    core.subflowAcknowledged(id, bytes: bytes, store.storage)
  }

  /// Append connection-level data, all of it or none. The endpoint copy
  /// into kernel memory remains hosted here; the fixed ring is the state
  /// that no longer grows behind the admission budget. Already contiguous
  /// input is copied straight into that ring rather than through an array.
  @discardableResult
  mutating func write<C: Collection>(_ data: C) -> Bool where C.Element == UInt8 {
    if let written = data.withContiguousStorageIfAvailable({
      (bytes: UnsafeBufferPointer<UInt8>) -> Bool in
      core.write(PacketBytes(UnsafeRawBufferPointer(bytes)), store.storage)
    }) {
      return written
    }
    let bytes = Array(data)
    return bytes.withUnsafeBytes { core.write(PacketBytes($0), store.storage) }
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
      store.storage)
  }

  /// Reconstruct the ring view of one assignment held by pipe service.
  /// The pending table stores the mapping rather than a pointer; this is
  /// the checked lending point back into the fixed send memory.
  func payloadView(for mapping: MpMapping) -> PacketBytes? {
    core.payloadView(for: mapping, store.storage)
  }

  func canShortenUnsent(_ mapping: MpMapping, to limit: Int) -> Bool {
    core.canShortenUnsent(mapping, to: limit, store.storage)
  }

  mutating func shortenUnsent(_ mapping: MpMapping, to limit: Int) -> MpMapping? {
    core.shortenUnsent(mapping, to: limit, store.storage)
  }

  /// Roll back never-observed tail bytes after returning their assignment
  /// through `subflowFailed`. Used only by initial fast-open adoption.
  @discardableResult
  mutating func discardUnassignedTail(_ length: Int) -> Bool {
    core.discardUnassignedTail(length, store.storage)
  }

  mutating func chunkAcknowledged(dsn: UInt64, subflow: UInt64) {
    core.chunkAcknowledged(dsn: dsn, subflow: subflow, store.storage)
  }

  @discardableResult
  mutating func dataAck(_ value: UInt64) -> Bool {
    core.dataAck(value, store.storage)
  }

  mutating func subflowFailed(_ subflow: UInt64) {
    core.subflowFailed(subflow, store.storage)
  }

  var bufferedBytes: Int { core.bufferedBytes }
  var nextDataSequence: UInt64 { core.nextDataSequence }

  mutating func beginInfiniteFallback() {
    core.beginInfiniteFallback(store.storage)
  }

  func coupledCwnd(_ id: UInt64) -> UInt64? {
    core.coupledCwnd(id, store.storage)
  }
}
