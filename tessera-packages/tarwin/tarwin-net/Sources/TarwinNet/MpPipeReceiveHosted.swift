import TarwinNetIPv6
/// Fixed receive-plane memory of one multipath pipe (decisions NET-125
/// and NET-130).
///
/// The plane core is `MpReceiveStream`. This value bundles the
/// owner-supplied out-of-order byte ring and run words its operations
/// need. Nothing here allocates or releases memory; the pipe layout
/// decides where both slices lie before the pipe exists.
struct MpPipeReceiveMemory {
  let bytes: UnsafeMutableRawBufferPointer
  let runWords: UnsafeMutableBufferPointer<UInt64>
}

/// The pipe-facing receive plane over fixed memory. The byte ring's
/// capacity is the pipe's creation receive memory; adopting a smaller
/// first-subflow capacity before input narrows the stream's
/// position-indexed window inside that memory without moving or
/// reallocating it.
struct MpPipeReceivePlane {
  private var core: MpReceiveStream
  private let memory: MpPipeReceiveMemory
  private let runs: Int
  /// Adoption is attachment-time memory policy. Once input has touched
  /// the plane, resizing it would either lose reassembly state or rewrite
  /// positions under data the wire already carried.
  private var inputTouched = false

  init(idsn: UInt64, byteCapacity: Int, memory: MpPipeReceiveMemory, runs: Int) {
    self.memory = memory
    self.runs = runs
    // MpPipeLayout validates its receive-memory bound before construction,
    // so this geometry cannot fail in a correctly formatted pipe.
    core = MpReceiveStream(idsn: idsn, capacity: byteCapacity, maxRuns: runs)!
  }

  /// Narrow or widen the position-indexed reassembly window to the
  /// capacity the first subflow negotiated, within the fixed memory.
  /// False when the memory cannot honor it or input already made the
  /// plane stateful. The owner bytes remain the pipe's creation geometry;
  /// only the window they stand for changes.
  @discardableResult
  mutating func adoptCapacity(_ bytes: Int) -> Bool {
    guard !inputTouched, bytes >= 1, bytes <= memory.bytes.count,
      let narrowed = MpReceiveStream(idsn: core.tip, capacity: bytes, maxRuns: runs)
    else { return false }
    core = narrowed
    return true
  }

  var tip: UInt64 { core.tip }
  var finReceived: Bool { core.finReceived }
  var dataAck: UInt64 { core.dataAck }
  var heldBytes: Int { core.heldBytes(runs: memory.runWords) }

  func coversTip(dsn: UInt64, length: Int) -> Bool {
    core.coversTip(dsn: dsn, length: length)
  }

  func uncoveredPayloadBytes(dsn: UInt64, length: Int) -> Int {
    core.uncoveredPayloadBytes(dsn: dsn, length: length, runs: memory.runWords)
  }

  mutating func discardHeld(from position: UInt64) {
    inputTouched = true
    core.discardHeld(from: position, runs: memory.runWords)
  }

  /// Ingest one mapping; true when this call completes the DATA_FIN.
  /// Payload and emitted pieces are packet views over memory their caller
  /// owns for the call: contiguous input may be the subflow receive ring
  /// itself, and ordered output is appended synchronously before the
  /// stream mutates its run storage. Out-of-order reassembly never leaves
  /// the fixed ring.
  @discardableResult
  mutating func receive(
    dsn: UInt64, payload: PacketBytes, dataFin: Bool,
    emit: (PacketBytes) -> Void
  ) -> Bool {
    inputTouched = true
    return core.receive(
      dsn: dsn, payload: payload, dataFin: dataFin,
      ring: memory.bytes, runs: memory.runWords, emit: emit)
  }
}
