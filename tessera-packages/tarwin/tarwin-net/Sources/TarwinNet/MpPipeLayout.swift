import TarwinNetIPv6
/// The memory layout of one multipath session pipe (decision NET-130).
///
/// `MpPipe` coordinates several fixed-memory mechanisms: ordered endpoint
/// reassembly, the connection-level send stream, coupled subflow state,
/// out-of-order session reassembly, integrity/fact/pending tables, control
/// queues and the session table. Before this layout those mechanisms each
/// had an intermediate hosted owner, so one pipe's memory was a collection
/// of independent allocations rather than a composition fact. This value
/// computes one pipe-sized owner memory image instead: a words buffer, a
/// bytes buffer and typed coupled-path storage. The buffers need not be
/// adjacent, exactly as a TCP connection slab's words and bytes need not
/// be. Their counts are creation geometry; every mechanism inside the
/// pipe formats its slice once and never grows it.
///
/// The default capacities are policy, not protocol constants:
///
/// - `subflows` bounds joins like a table-full condition. Thirty-two is
///   far beyond ordinary multipath use while keeping linear scans small.
/// - `chunks` bounds issued connection-level mappings. A full list is
///   scheduler backpressure until subflow and data acknowledgments free
///   entries; it never discards accepted payload.
/// - `events` and `echoes` bound the wire-order control surface. Input
///   leaves further peer evidence in per-subflow rings when composition
///   does not drain them.
/// - the session table has four records per admissible subflow: the
///   subflow itself plus target, observed and advertised history carried
///   by its peer identifier.
///
/// `receiveBytes` is the memory behind both ordered output and positional
/// out-of-order reassembly. A pipe may adopt a smaller endpoint receive
/// budget inside it, but can never honestly grow past it.
public struct MpPipeLayout: Equatable, Sendable {
  /// Ranges of the words buffer, in order: send-stream words, scheduler
  /// flight words, early-backup index, receive-plane run words, session
  /// records, integrity registry, pending assignments, per-subflow facts,
  /// control events and ADD_ADDR echoes.
  public let schedulerWords: Range<Int>
  public let schedulerFlightWords: Range<Int>
  public let schedulerEarlyWords: Range<Int>
  public let receiveRunWords: Range<Int>
  public let sessionWords: Range<Int>
  public let integrityWords: Range<Int>
  public let pendingWords: Range<Int>
  public let factWords: Range<Int>
  public let controlWords: Range<Int>
  public let echoWords: Range<Int>

  /// Ranges of the bytes buffer, in order: ordered endpoint output,
  /// connection-level send payload and positional out-of-order receive
  /// reassembly.
  public let readableBytesRange: Range<Int>
  public let schedulerRingRange: Range<Int>
  public let receiveBytesRange: Range<Int>

  public let receiveBytes: Int
  public let sendBytes: Int
  public let subflows: Int
  public let chunks: Int
  public let events: Int
  public let echoes: Int
  public let receiveRuns: Int
  public let sessionRecords: Int

  /// Subflows one pipe ordinarily carries. This is memory geometry: a
  /// registration beyond it is refused before session state changes.
  public static var defaultSubflows: Int { 32 }
  /// Issued but unfreed mapping chunks of the default pipe.
  public static var defaultChunks: Int { 1024 }
  /// Wire-order control events the default pipe surfaces before input
  /// backpressures inside subflow event rings.
  public static var defaultEvents: Int { 128 }
  /// ADD_ADDR echoes the default pipe owes before control input
  /// backpressures.
  public static var defaultEchoes: Int { 32 }
  /// Out-of-order runs one receive plane can describe. A fuller table
  /// drops a new mapping whole for retransmission rather than growing.
  public static var defaultReceiveRuns: Int { 32 }
  /// Connection-level send bytes of the default pipe. This deliberately
  /// matches a plain stream's output memory: endpoint SendBuffer geometry
  /// is the same whether the stream later becomes multipath.
  public static var defaultSendBytes: Int { TcpConnection.outputByteCapacity }

  /// Compute the owner memory image of one pipe. Nil when a capacity is
  /// outside what its fixed-memory mechanism can format.
  public init?(
    receiveBytes: Int,
    sendBytes: Int = MpPipeLayout.defaultSendBytes,
    subflows: Int = MpPipeLayout.defaultSubflows,
    chunks: Int = MpPipeLayout.defaultChunks,
    events: Int = MpPipeLayout.defaultEvents,
    echoes: Int = MpPipeLayout.defaultEchoes,
    receiveRuns: Int = MpPipeLayout.defaultReceiveRuns
  ) {
    guard receiveBytes >= 1, receiveBytes <= MpReadableRing.byteBound,
      receiveBytes <= MpReceiveStream.capacityLimit,
      sendBytes >= 1, sendBytes <= MpSendStream.capacityLimit,
      subflows >= 1, subflows <= MpIntegrityTable.capacityLimit,
      chunks >= 1, chunks <= MpSendStream.chunkLimit,
      receiveRuns >= 1, receiveRuns <= MpReceiveStream.runLimit,
      let schedulerWordCount = MpSendStream.storageWords(maxChunks: chunks),
      let earlyWordCount = WordMap.storageWords(capacity: subflows, valueWords: 0),
      let integrityWordCount = MpIntegrityTable.storageWords(capacity: subflows),
      let pendingWordCount = MpPendingTable.storageWords(capacity: subflows),
      let factWordCount = MpSubflowFacts.storageWords(capacity: subflows),
      let controlWordCount = MpControlQueue.storageWords(capacity: events),
      let echoWordCount = MpAddressEchoQueue.storageWords(capacity: echoes)
    else { return nil }

    self.receiveBytes = receiveBytes
    self.sendBytes = sendBytes
    self.subflows = subflows
    self.chunks = chunks
    self.events = events
    self.echoes = echoes
    self.receiveRuns = receiveRuns
    sessionRecords = 4 * subflows

    var wordAt = 0
    schedulerWords = wordAt..<(wordAt + schedulerWordCount)
    wordAt += schedulerWordCount
    let flightWordCount = MpScheduleStorage.flightWords(subflows: subflows)
    schedulerFlightWords = wordAt..<(wordAt + flightWordCount)
    wordAt += flightWordCount
    schedulerEarlyWords = wordAt..<(wordAt + earlyWordCount)
    wordAt += earlyWordCount
    receiveRunWords = wordAt..<(wordAt + receiveRuns)
    wordAt += receiveRuns
    let sessionWordCount = MpSessionTable.storageWords(records: sessionRecords)
    sessionWords = wordAt..<(wordAt + sessionWordCount)
    wordAt += sessionWordCount
    integrityWords = wordAt..<(wordAt + integrityWordCount)
    wordAt += integrityWordCount
    pendingWords = wordAt..<(wordAt + pendingWordCount)
    wordAt += pendingWordCount
    factWords = wordAt..<(wordAt + factWordCount)
    wordAt += factWordCount
    controlWords = wordAt..<(wordAt + controlWordCount)
    wordAt += controlWordCount
    echoWords = wordAt..<(wordAt + echoWordCount)
    wordAt += echoWordCount

    var byteAt = 0
    readableBytesRange = byteAt..<(byteAt + receiveBytes)
    byteAt += receiveBytes
    schedulerRingRange = byteAt..<(byteAt + sendBytes)
    byteAt += sendBytes
    receiveBytesRange = byteAt..<(byteAt + receiveBytes)
    byteAt += receiveBytes
  }

  /// Words the pipe's words buffer must hold.
  public var wordCount: Int { echoWords.upperBound }
  /// Bytes the pipe's bytes buffer must hold.
  public var byteCount: Int { receiveBytesRange.upperBound }
  /// Typed coupled-path entries the pipe's path buffer must hold.
  public var pathCount: Int { subflows }
  /// Total footprint for owner accounting, including typed path storage.
  public var storageBytes: Int {
    wordCount * 8 + byteCount + pathCount * MemoryLayout<LiaPath>.stride
  }

  /// Slice the words buffer for one component. A short buffer is owner
  /// corruption rather than pipe input.
  public static func slice(
    _ words: UnsafeMutableBufferPointer<UInt64>, _ range: Range<Int>
  ) -> UnsafeMutableBufferPointer<UInt64> {
    precondition(range.upperBound <= words.count)
    return UnsafeMutableBufferPointer(rebasing: words[range])
  }

  /// Slice the bytes buffer for one component.
  public static func slice(
    _ bytes: UnsafeMutableRawBufferPointer, _ range: Range<Int>
  ) -> UnsafeMutableRawBufferPointer {
    precondition(range.upperBound <= bytes.count)
    return UnsafeMutableRawBufferPointer(rebasing: bytes[range])
  }

  /// Zero one words component. Tables with explicit formatting state do
  /// this themselves; run, scheduler and index storage has no such
  /// self-describing header and is zeroed here at pipe creation.
  static func clear(_ words: UnsafeMutableBufferPointer<UInt64>) {
    var index = 0
    while index < words.count {
      words[index] = 0
      index += 1
    }
  }
}
