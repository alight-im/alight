import TarwinTrace

// §28.3 performance-sample export. A sample record is already canonical,
// but its PCs are unsymbolized machine addresses: the kernel taking the
// sample cannot know which image, if any, owned them, and inventing a function
// or mapping would make the evidence false. The exporter therefore preserves
// the chain losslessly as hexadecimal program counters in debug annotations
// while using the standard Perfetto timestamp, track and event envelope.

private func samplePC(_ byte: (UInt64) -> UInt8, _ at: UInt64) -> UInt64 {
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < 8 {
    value |= UInt64(byte(at + index)) << (index * 8)
    index += 1
  }
  return value
}

private func hexWordList(count: UInt64, word: (UInt64) -> UInt64) -> String {
  var bytes: [UInt8] = []
  bytes.reserveCapacity(Int(count) * 19)
  var index: UInt64 = 0
  while index < count {
    if index != 0 { bytes.append(32) }
    bytes.append(48)
    bytes.append(120)
    let value = word(index)
    var started = false
    var digitIndex = 0
    while digitIndex < 16 {
      let digit = UInt8((value >> UInt64((15 - digitIndex) * 4)) & 15)
      if digit != 0 || started || digitIndex == 15 {
        bytes.append(digit < 10 ? 48 + digit : 87 + digit)
        started = true
      }
      digitIndex += 1
    }
    index += 1
  }
  return String(decoding: bytes, as: UTF8.self)
}

/// Build the packet of one already validated canonical sample record.
///
/// `length` and `byte` must name exactly one record snapshot. The function
/// validates the whole snapshot before constructing output. Frame PCs remain
/// in capture order: the sampled instruction first when the sampler supplied
/// it, then callers. Shadow-stack PCs keep their architectural index order.
/// Nil means malformed evidence; no partial packet is produced.
public func perfettoPerformanceSamplePacket(
  track: UInt64,
  length: UInt64,
  byte: (UInt64) -> UInt8
) -> (header: PerformanceSampleHeader, packet: [UInt8])? {
  guard track != 0, let header = parsePerformanceSample(length, byte) else { return nil }
  let frameText = hexWordList(count: header.frameCount) {
    samplePC(byte, header.frameOffset + $0 * 8)
  }
  let shadowText = hexWordList(count: header.shadowCount) {
    samplePC(byte, header.shadowOffset + $0 * 8)
  }
  var textAnnotations: [(String, String)] = []
  if header.frameCount != 0 { textAnnotations.append(("frame pcs", frameText)) }
  if header.shadowCount != 0 { textAnnotations.append(("shadow pcs", shadowText)) }
  let packet = perfettoEvent(
    track, header.monotonicNanos, .instant,
    "tessera.kernel.performance", "performance sample", 0,
    annotations: [
      ("target", header.target),
      ("backend", UInt64(header.backend.rawValue)),
      ("frame count", header.frameCount),
      ("shadow count", header.shadowCount),
    ],
    textAnnotations: textAnnotations)
  return (header, packet)
}

/// One service-owned export series for samples of one performance session.
///
/// The caller owns the transport that obtains a stable sample-record snapshot
/// (a session ring, a buffer copied out of kernel memory, or an archive). This
/// value owns the export invariants: one track declaration precedes the first
/// accepted sample exactly once, timestamps on the track never move backwards,
/// malformed input produces no partial output, and output backpressure causes
/// the caller to retry the same input rather than treating it as consumed.
public struct PerfettoPerformanceSampleSeries: ~Copyable {
  public let declaration: PerfettoTrackDeclaration
  public private(set) var declared = false
  /// Newest timestamp accepted on this track. Zero accepts the first sample.
  public private(set) var lastTime: UInt64 = 0

  public var track: UInt64 { declaration.uuid }

  /// Allocate the series' track from the export stream's one track allocator.
  public init?(allocator: inout PerfettoTrackAllocator, label: String) {
    guard let declaration = allocator.declareTrack(label) else { return nil }
    self.declaration = declaration
  }

  /// Export at most one stable canonical sample snapshot. `.progress` means
  /// the complete event was accepted; `.backpressure` means no input may be
  /// retired and the same snapshot must be offered again; `.invalid` means the
  /// input itself is not canonical current evidence or its timestamp regresses
  /// on this session's track. A declaration accepted before an event stall is
  /// not repeated on the retry.
  public mutating func step(
    length: UInt64,
    byte: (UInt64) -> UInt8,
    sink: ([UInt8]) -> Bool
  ) -> DrainResult {
    guard let sample = perfettoPerformanceSamplePacket(
      track: track, length: length, byte: byte),
      sample.header.monotonicNanos >= lastTime
    else { return .invalid }
    var emittedDeclaration = declared
    if !emittedDeclaration {
      guard sink(declaration.packet) else { return .backpressure }
      emittedDeclaration = true
    }
    guard sink(sample.packet) else {
      declared = emittedDeclaration
      return .backpressure
    }
    declared = emittedDeclaration
    lastTime = sample.header.monotonicNanos
    return .progress
  }
}

/// One canonical per-session performance-sample ring exported as one Perfetto
/// sample track.
///
/// This is the transport/export join: `PerformanceSampleServiceRing` copies
/// the variable-length record into stable private memory and freezes shared
/// tail movement behind delivery, while `PerfettoPerformanceSampleSeries`
/// owns validation, declaration ordering and timestamp monotonicity. Output
/// backpressure therefore leaves the sample in the ring for an identical
/// retry, and malformed evidence is neither exported nor skipped.
public struct PerfettoPerformanceSampleRing: ~Copyable {
  private var ring: PerformanceSampleServiceRing
  private var series: PerfettoPerformanceSampleSeries
  private var loss = PerfettoLossExportState()

  public var track: UInt64 { series.track }
  public var consumed: UInt64 { ring.drain.consumed }
  public var lost: UInt64 { ring.view.lost }
  /// Whether the sample ring's reader sleeping indication remains published.
  public var waiting: Bool { ring.view.waiting }

  /// Publish the sample ring's reader sleeping indication before the
  /// service's final empty scan across every source.
  public func announceWaiting() { ring.view.announceWaiting() }

  /// Take `mapping` as one canonical sample ring and allocate its export
  /// track from the service's one allocator. Nil when either the transport
  /// or the export-series declaration cannot be established.
  public init?(
    mapping: UnsafeMutableRawBufferPointer,
    allocator: inout PerfettoTrackAllocator,
    label: String
  ) {
    guard let ring = PerformanceSampleServiceRing(mapping: mapping),
      let series = PerfettoPerformanceSampleSeries(allocator: &allocator, label: label)
    else { return nil }
    self.ring = ring
    self.series = series
  }

  /// Export at most one sample record, or one sequence-level marker for a
  /// sample the producer counted as lost and the output stream has not yet
  /// reported. The ring's shared byte tail moves only after the declaration
  /// (when needed) and complete sample packet are both accepted by `sink`.
  /// Loss-marker acceptance moves only the exporter's loss high-water mark,
  /// never the record tail; a regression of the ring's monotonic loss count
  /// is invalid shared evidence.
  public mutating func step(sink: ([UInt8]) -> Bool) -> DrainResult {
    let lossResult = loss.step(current: ring.view.lost, sink: sink)
    if lossResult != .empty { return lossResult }
    var malformed = false
    let result = ring.step { length, byte in
      switch series.step(length: length, byte: byte, sink: sink) {
      case .progress:
        return true
      case .invalid:
        malformed = true
        return false
      case .backpressure, .empty:
        return false
      }
    }
    if malformed { return .invalid }
    switch result {
    case .empty: return .empty
    case .progress: return .progress
    case .backpressure: return .backpressure
    case .invalid: return .invalid
    }
  }
}
