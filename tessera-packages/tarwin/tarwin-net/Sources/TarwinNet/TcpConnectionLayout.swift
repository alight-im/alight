/// The memory layout of one stream's owner-supplied slab (decision program
/// in WORKER.md, "Kernel-profile conversion program"). A converted
/// `TcpConnection` allocates nothing: its receive ring, output ring, flight
/// ring, reference holds and emission scratch all live in two buffers the
/// connection's owner formats once and supplies on every call. This value
/// computes where each of those lies, so the layout arithmetic exists in
/// exactly one place and the capacities are creation-time facts.
///
/// Capacities and their derivation:
///
/// - `receiveBytes` is the receive ring, already fixed at creation today.
/// - `sendBudget` sizes the output ring's and the flight ring's byte
///   storage EACH. Write admission bounds output owned bytes plus flight
///   owned bytes by the budget together, but either ring can independently
///   approach it (nothing written yet, or everything written and
///   unacknowledged), so each needs the full budget in the worst case.
/// - `references` caps the output ring's pinned-source records; a write
///   that cannot record its range takes the copy path, which pinned sends
///   already do when pinning fails.
/// - `flights` caps flight records. Small writes make arbitrarily small
///   flights, so no byte budget bounds their count; a full record ring is
///   backpressure — the connection emits nothing further until
///   acknowledgments free records, which they must because records exist
///   only for unacknowledged flights.
/// - `scratchBytes` is one maximum-size emission: link MTU plus headers
///   plus the largest TCP option space.
/// - `mappings` caps the multipath bound-mapping ring: one record per
///   first-transmission flight record at most, so the flight cap bounds
///   it, and a session scheduler that cannot assign a chunk holds it —
///   backpressure, never failure.
/// - the subflow event queues cap each kind at what several undrained
///   input passes can produce; composition drains them after every pass,
///   so a full queue means the session has stopped reading a subflow it
///   must treat as failed.
///
/// The slab is two buffers, words and bytes, because the ring forms take
/// their storage that way; nothing here requires them to be adjacent.
public struct TcpConnectionLayout: Equatable, Sendable {
  /// Ranges of the words buffer, in order: output ring words, flight ring
  /// words, reference-hold words, receive run words, multipath mapping
  /// ring words, subflow event queue words, connection-plane run words.
  public let outputWords: Range<Int>
  public let flightWords: Range<Int>
  public let holdWords: Range<Int>
  public let runWords: Range<Int>
  public let mappingWords: Range<Int>
  public let eventWords: Range<Int>
  public let planeWords: Range<Int>
  /// Ranges of the bytes buffer, in order: receive ring, output ring,
  /// flight ring, emission scratch.
  public let receiveBytesRange: Range<Int>
  public let outputBytesRange: Range<Int>
  public let flightBytesRange: Range<Int>
  public let scratchRange: Range<Int>

  public let receiveBytes: Int
  public let sendBudget: Int
  public let references: Int
  public let flights: Int
  public let holds: Int
  public let receiveGaps: Int

  /// Pinned-source records one connection's output ring carries. Beyond
  /// this a zero-copy write falls back to copying, as it already does when
  /// pinning itself fails.
  public static var referenceRecords: Int { 32 }
  /// Flight records one connection carries. At MSS granularity this is
  /// over 180 KB in flight — past the useful window of any send budget the
  /// reassembly capacity limit implies — while tiny writes simply
  /// backpressure against it.
  public static var flightRecords: Int { 128 }
  /// Reference holds one connection carries: one per pinned source the
  /// output ring can name plus the flights' outstanding retransmission
  /// holds. Sources are released as their bytes are acknowledged, so this
  /// is bounded the same way flights are.
  public static var holdRecords: Int { 128 }
  /// Out-of-order run words of one receive ring (TcpReassembly.gapLimit
  /// admits at most 32; 16 is the hosted form's long-standing size).
  public static var gapWords: Int { 16 }
  /// Multipath bound-mapping records one subflow carries. First
  /// transmissions bind at most one mapping per flight record and
  /// acknowledgments free mappings with the flights they rode, so the
  /// flight cap bounds live mappings; a session scheduler assigning ahead
  /// of emission simply holds the chunks that do not fit.
  public static var mappingRecords: Int { 128 }
  /// Subflow event records one connection carries, per kind. One input
  /// pass appends at most one reset, one acknowledgment fact, one Data
  /// ACK, the handful of mappings one segment's payload chunks into and
  /// the control options one segment's option space can carry; these
  /// capacities hold several undrained passes, and composition drains
  /// after every pass.
  public static var mpEventCapacity: MpSubflowEventCapacity {
    MpSubflowEventCapacity(
      inbound: 16, control: 16, resets: 4, acknowledgments: 16, dataAcks: 16,
      checksumFailures: 8)
  }
  /// Run words of the connection-level multipath receive plane. On the
  /// first subflow the connection ingests only bytes exactly at the
  /// data-sequence tip, so the plane's ring capacity is zero and these
  /// words are never read nor written; they exist because the stream
  /// form takes its run storage on every call. 32 matches the capacity
  /// the array-owning plane reserved, keeping the door open to a
  /// nonzero ring without a layout change.
  public static var planeRunWords: Int { 32 }

  /// Compute the slab layout for one connection, or nil when a parameter
  /// is outside what the ring forms admit. `scratchBytes` is the
  /// composition's maximum emission and is not judged here beyond being
  /// positive.
  public init?(
    sendBudget: Int, receiveBytes: Int, scratchBytes: Int,
    references: Int = TcpConnectionLayout.referenceRecords,
    flights: Int = TcpConnectionLayout.flightRecords,
    holds: Int = TcpConnectionLayout.holdRecords,
    receiveGaps: Int = TcpConnectionLayout.gapWords
  ) {
    guard sendBudget >= 1, sendBudget <= TcpOutputRing.byteBound,
      sendBudget <= TcpFlightRing.byteBound,
      receiveBytes >= 1, receiveBytes <= TcpReassembly.capacityLimit,
      scratchBytes >= 1,
      receiveGaps >= 1, receiveGaps <= TcpReassembly.gapLimit,
      let outputWordCount = TcpOutputRing.storageWords(references: references),
      let flightWordCount = TcpFlightRing.storageWords(flights: flights),
      let holdWordCount = TcpReferenceHolds.storageWords(holds: holds),
      let mappingWordCount = MpMappingRing.storageWords(mappings: TcpConnectionLayout.mappingRecords),
      let eventWordCount = MpSubflowEvents.storageWords(TcpConnectionLayout.mpEventCapacity)
    else { return nil }
    self.receiveBytes = receiveBytes
    self.sendBudget = sendBudget
    self.references = references
    self.flights = flights
    self.holds = holds
    self.receiveGaps = receiveGaps

    var wordAt = 0
    outputWords = wordAt..<(wordAt + outputWordCount)
    wordAt += outputWordCount
    flightWords = wordAt..<(wordAt + flightWordCount)
    wordAt += flightWordCount
    holdWords = wordAt..<(wordAt + holdWordCount)
    wordAt += holdWordCount
    runWords = wordAt..<(wordAt + receiveGaps)
    wordAt += receiveGaps
    mappingWords = wordAt..<(wordAt + mappingWordCount)
    wordAt += mappingWordCount
    eventWords = wordAt..<(wordAt + eventWordCount)
    wordAt += eventWordCount
    planeWords = wordAt..<(wordAt + TcpConnectionLayout.planeRunWords)
    wordAt += TcpConnectionLayout.planeRunWords

    var byteAt = 0
    receiveBytesRange = byteAt..<(byteAt + receiveBytes)
    byteAt += receiveBytes
    outputBytesRange = byteAt..<(byteAt + sendBudget)
    byteAt += sendBudget
    flightBytesRange = byteAt..<(byteAt + sendBudget)
    byteAt += sendBudget
    scratchRange = byteAt..<(byteAt + scratchBytes)
  }

  /// Words the slab's words buffer must hold.
  public var wordCount: Int { planeWords.upperBound }
  /// Bytes the slab's bytes buffer must hold.
  public var byteCount: Int { scratchRange.upperBound }
  /// The slab's memory footprint, for owner accounting.
  public var storageBytes: Int { wordCount * 8 + byteCount }

  /// Slice the words buffer for one component. The buffer must be exactly
  /// the slab's; a shorter one is the owner's corruption, not input.
  public static func slice(
    _ words: UnsafeMutableBufferPointer<UInt64>, _ range: Range<Int>
  ) -> UnsafeMutableBufferPointer<UInt64> {
    precondition(range.upperBound <= words.count, "slab words shorter than the layout")
    return UnsafeMutableBufferPointer(rebasing: words[range])
  }

  /// Slice the bytes buffer for one component.
  public static func slice(
    _ bytes: UnsafeMutableRawBufferPointer, _ range: Range<Int>
  ) -> UnsafeMutableRawBufferPointer {
    precondition(range.upperBound <= bytes.count, "slab bytes shorter than the layout")
    return UnsafeMutableRawBufferPointer(rebasing: bytes[range])
  }
}
