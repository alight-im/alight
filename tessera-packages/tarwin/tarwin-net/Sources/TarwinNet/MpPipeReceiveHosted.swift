/// Fixed receive-plane memory of one multipath pipe (decision NET-125).
///
/// The plane core is `MpReceiveStream`; this hosted owner supplies the
/// out-of-order byte ring and run words once at pipe creation. Nothing in
/// the data plane grows after that: memory the peer cannot use because the
/// endpoint budget is smaller stays uncommitted inside the fixed storage,
/// while a mapping beyond the position-indexed capacity is dropped whole
/// for connection-level retransmission exactly as before. When the pipe
/// itself becomes owner-supplied, this memory moves to the pipe's layout
/// without a protocol change.
final class MpPipeReceiveStore {
  /// Out-of-order runs one plane can describe. This is the same bound the
  /// growing hosted plane used; a fuller run table drops a new mapping
  /// whole rather than growing memory behind the receive budget.
  static var runs: Int { 32 }

  let bytes: UnsafeMutableRawBufferPointer
  let runWords: UnsafeMutableBufferPointer<UInt64>

  init?(byteCapacity: Int) {
    guard byteCapacity >= 1, byteCapacity <= MpReceiveStream.capacityLimit else { return nil }
    bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: byteCapacity, alignment: 8)
    runWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: Self.runs)
    runWords.initialize(repeating: 0)
  }

  deinit {
    runWords.deinitialize()
    runWords.deallocate()
    bytes.deallocate()
  }
}

/// The pipe-facing receive plane over fixed memory. The byte ring's
/// capacity is the creation receive memory; adopting a smaller first-
/// subflow capacity before input narrows the stream's position-indexed
/// window inside that memory without moving or reallocating it.
struct MpPipeReceivePlane {
  private var core: MpReceiveStream
  private let store: MpPipeReceiveStore
  /// Adoption is attachment-time memory policy. Once input has touched
  /// the plane, resizing it would either lose reassembly state or rewrite
  /// positions under data the wire already carried.
  private var inputTouched = false

  init(idsn: UInt64, byteCapacity: Int) {
    // MpPipe validates its receive-memory bound before construction, so
    // the hosted geometry cannot fail here.
    store = MpPipeReceiveStore(byteCapacity: byteCapacity)!
    core = MpReceiveStream(
      idsn: idsn, capacity: byteCapacity, maxRuns: MpPipeReceiveStore.runs)!
  }

  /// Narrow the position-indexed reassembly window to the capacity the
  /// first subflow negotiated. False when the fixed memory cannot honor it
  /// or input already made the plane stateful. The allocated bytes remain
  /// the pipe's creation geometry; only the window they stand for narrows.
  @discardableResult
  mutating func adoptCapacity(_ bytes: Int) -> Bool {
    guard !inputTouched, bytes >= 1, bytes <= store.bytes.count,
      let narrowed = MpReceiveStream(
        idsn: core.tip, capacity: bytes, maxRuns: MpPipeReceiveStore.runs)
    else { return false }
    core = narrowed
    return true
  }

  var tip: UInt64 { core.tip }
  var finReceived: Bool { core.finReceived }
  var dataAck: UInt64 { core.dataAck }
  var heldBytes: Int { core.heldBytes(runs: store.runWords) }

  func coversTip(dsn: UInt64, length: Int) -> Bool {
    core.coversTip(dsn: dsn, length: length)
  }

  func uncoveredPayloadBytes(dsn: UInt64, length: Int) -> Int {
    core.uncoveredPayloadBytes(dsn: dsn, length: length, runs: store.runWords)
  }

  mutating func discardHeld(from position: UInt64) {
    inputTouched = true
    core.discardHeld(from: position, runs: store.runWords)
  }

  /// Ingest one mapping; true when this call completes the DATA_FIN. The
  /// array surface is the pipe's remaining hosted adapter: emitted pieces
  /// are copied synchronously before the stream mutates its run storage,
  /// while out-of-order reassembly itself never leaves the fixed ring.
  @discardableResult
  mutating func receive(
    dsn: UInt64, payload: ArraySlice<UInt8>, dataFin: Bool,
    emit: (ArraySlice<UInt8>) -> Void
  ) -> Bool {
    inputTouched = true
    return payload.withUnsafeBytes { bytes in
      core.receive(
        dsn: dsn, payload: PacketBytes(bytes), dataFin: dataFin,
        ring: store.bytes, runs: store.runWords
      ) { piece in emit(Array(piece.base)[...]) }
    }
  }
}
