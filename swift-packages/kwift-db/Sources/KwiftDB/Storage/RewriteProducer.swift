/// The entries of a bulk rewrite's new tables, a table at a time, in key
/// order: each gap's visible pairs as they are, and each rewritten range's
/// streams merged and decided by the rewriter.
///
/// Every stream of a range reads the range with its own merge and block
/// cache, since streams stand at different places in it: a stream that
/// moves keys forward answers keys the others reach only later.
struct RewriteProducer {
  /// One stream of the range being rewritten.
  private struct Stream {
    var scan: MergedScan
    var cache = KeptBlocks()
    /// The stream's next answer, nil once the range is done.
    var head: KeyValue?
    /// The stream's last answer's key, to check that answers ascend.
    var last: [UInt8]?

    /// Reads on to the stream's next answer, checking that it stays in
    /// `range` and follows the last.
    mutating func fill<R: StoreRewriter>(number: Int, in range: KeyRange, rewriter: inout R) throws {
      head = nil
      while let pair = try scan.next(cache: &cache) {
        guard let answer = try rewriter.map(pair, inStream: number) else { continue }
        guard !answer.key.lexicographicallyPrecedes(range.start), answer.key.lexicographicallyPrecedes(range.end) else {
          throw KwiftDBError.invalidEncoding("rewrite stream \(number) answered a key outside its range")
        }
        if let last, !last.lexicographicallyPrecedes(answer.key) {
          throw KwiftDBError.invalidEncoding("rewrite stream \(number) answered keys out of order")
        }
        last = answer.key
        head = answer
        return
      }
    }
  }

  private let segments: [RewriteSegment]
  private let tables: [SortedTable]
  /// Memory tables whose writes no table holds yet, newest last.
  private let memories: [MemoryTable]
  private let snapshot: DatabaseUInt
  private let sequence: DatabaseUInt
  private let streamCount: Int
  private var segmentIndex = -1
  private var passThrough: MergedScan?
  private var streams: [Stream] = []

  init(
    segments: [RewriteSegment], tables: [SortedTable], memories: [MemoryTable] = [], snapshot: DatabaseUInt,
    sequence: DatabaseUInt, streamCount: Int
  ) {
    self.segments = segments
    self.tables = tables
    self.memories = memories
    self.snapshot = snapshot
    self.sequence = sequence
    self.streamCount = streamCount
  }

  /// The next table's entries, about ``Tuning/tableBytes`` of them, or nil
  /// when every segment is done.
  mutating func nextTable<R: StoreRewriter>(rewriter: inout R, cache: inout KeptBlocks) throws -> [Entry]? {
    var entries: [Entry] = []
    var bytes = 0
    while bytes < Tuning.tableBytes, let (key, value) = try nextPair(rewriter: &rewriter, cache: &cache) {
      entries.append(Entry(key: key, sequence: sequence, version: .put(value)))
      bytes += key.count + value.count + Tuning.entryOverhead
    }
    return entries.isEmpty ? nil : entries
  }

  private mutating func nextPair<R: StoreRewriter>(rewriter: inout R, cache: inout KeptBlocks) throws -> ([UInt8], [UInt8])? {
    while true {
      if var scan = passThrough {
        let pair = try scan.next(cache: &cache)
        passThrough = scan
        if let pair { return (pair.key, pair.value) }
        passThrough = nil
      } else if !streams.isEmpty {
        if let stored = try nextRewritten(rewriter: &rewriter) { return stored }
        streams = []
      }
      segmentIndex += 1
      guard segmentIndex < segments.count else { return nil }
      try open(segments[segmentIndex], rewriter: &rewriter)
    }
  }

  private mutating func open<R: StoreRewriter>(_ segment: RewriteSegment, rewriter: inout R) throws {
    let range = segment.range
    let memories = memories
    let tables = tables
    let snapshot = snapshot
    func scan() -> MergedScan {
      MergedScan(
        arrays: memories.map { $0.entries(from: range.start, to: range.end, at: snapshot) }, tables: tables,
        from: range.start, to: range.end, snapshot: snapshot)
    }
    guard segment.rewritten else {
      passThrough = scan()
      return
    }
    streams = (0..<streamCount).map { _ in Stream(scan: scan()) }
    for stream in streams.indices { try fill(stream, in: range, rewriter: &rewriter) }
  }

  /// The next key any stream answers, with the value the rewriter stores
  /// for it; keys it stores nothing for are passed over.
  private mutating func nextRewritten<R: StoreRewriter>(rewriter: inout R) throws -> ([UInt8], [UInt8])? {
    let range = segments[segmentIndex].range
    while true {
      var smallest: [UInt8]?
      for stream in streams {
        guard let head = stream.head else { continue }
        if let current = smallest, !head.key.lexicographicallyPrecedes(current) { continue }
        smallest = head.key
      }
      guard let key = smallest else { return nil }
      var candidates: [RewriteCandidate] = []
      for index in streams.indices {
        guard let head = streams[index].head, head.key == key else { continue }
        candidates.append(RewriteCandidate(stream: index, value: head.value))
        try fill(index, in: range, rewriter: &rewriter)
      }
      if let value = try rewriter.store(key, candidates: candidates) { return (key, value) }
    }
  }

  /// Reads stream `index` on to its next answer.
  private mutating func fill<R: StoreRewriter>(_ index: Int, in range: KeyRange, rewriter: inout R) throws {
    try streams[index].fill(number: index, in: range, rewriter: &rewriter)
  }
}
