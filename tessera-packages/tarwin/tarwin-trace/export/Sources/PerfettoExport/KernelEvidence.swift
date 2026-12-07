import TarwinTrace

// The trace service's one composition of the kernel evidence a boot image
// publishes: the single kernel log ring and every per-CPU kernel trace ring.
// The service owns the Memory object mappings; this value binds their cursors
// and track declarations but owns no mapping itself. It is noncopyable so a
// second consumer cannot replay or split the same shared tails.

private final class PerfettoKernelEvidenceTraceRing {
  var ring: PerfettoKernelTraceRing

  init?(mapping: UnsafeMutableRawBufferPointer, allocator: inout PerfettoTrackAllocator) {
    // Parse the self-describing header once for the CPU identity, then let
    // the ring boundary perform the complete canonical validation again.
    // Track labels name the machine CPU, never the position a caller happened
    // to put the mapping in.
    guard let view = KernelTraceRingView(mapping: mapping),
      let ring = PerfettoKernelTraceRing(
        mapping: mapping, allocator: &allocator, label: "kernel cpu \(view.cpu)")
    else { return nil }
    self.ring = ring
  }

  var cpu: UInt64 { ring.cpu }
  var consumed: UInt64 { ring.consumed }
  var lost: UInt64 { ring.lost }
  var track: UInt64 { ring.declaration.uuid }

  func announceWaiting() { ring.announceWaiting() }
  func step(sink: ([UInt8]) -> Bool) -> DrainResult { ring.step(sink: sink) }
}

/// One bounded, fair export pump over the kernel log ring and every per-CPU
/// kernel trace ring of a boot image.
///
/// A step takes at most one record. Source zero is the kernel log and the
/// following sources are the CPU rings; the next successful step resumes at
/// the following source, so a continually busy CPU cannot starve the boot log
/// or another CPU. Empty sources are skipped within the step. Output
/// backpressure and invalid evidence stop the step immediately: accepting
/// output is the only thing that may move a shared tail, and malformed shared
/// evidence is never skipped to reach later evidence.
public struct PerfettoKernelEvidence: ~Copyable {
  private var log: PerfettoKernelLogRing
  private var traces: [PerfettoKernelEvidenceTraceRing]
  private var nextSource = 0

  /// Bind the kernel log mapping and every per-CPU trace mapping with one
  /// fresh track allocator, so no two evidence tracks can share a UUID. Nil
  /// when a mapping is not canonical, when two trace rings are for the same
  /// CPU, or when there is no trace ring. The caller keeps every mapping
  /// alive for exactly the lifetime of this value.
  public init?(
    logMapping: UnsafeMutableRawBufferPointer,
    traceMappings: [UnsafeMutableRawBufferPointer],
    firstTrack: UInt64 = 1
  ) {
    guard var allocator = PerfettoTrackAllocator(firstTrack: firstTrack, counterCapacity: 0)
    else { return nil }
    self.init(logMapping: logMapping, traceMappings: traceMappings, allocator: &allocator)
  }

  /// Bind the same kernel evidence with tracks allocated from `allocator`.
  /// The composition borrows the allocator only during construction; kernel
  /// events have no user counters to intern while being exported. Sharing the
  /// allocator is what lets one service place these tracks and user-thread
  /// or counter tracks in one collision-free namespace.
  public init?(
    logMapping: UnsafeMutableRawBufferPointer,
    traceMappings: [UnsafeMutableRawBufferPointer],
    allocator: inout PerfettoTrackAllocator
  ) {
    guard !traceMappings.isEmpty,
      let log = PerfettoKernelLogRing(
        mapping: logMapping, allocator: &allocator, label: "kernel log")
    else { return nil }
    var traces: [PerfettoKernelEvidenceTraceRing] = []
    var cpus = Set<UInt64>()
    traces.reserveCapacity(traceMappings.count)
    cpus.reserveCapacity(traceMappings.count)
    for mapping in traceMappings {
      guard let ring = PerfettoKernelEvidenceTraceRing(mapping: mapping, allocator: &allocator),
        cpus.insert(ring.cpu).inserted
      else { return nil }
      traces.append(ring)
    }
    self.log = log
    self.traces = traces
  }

  /// The Perfetto track of the kernel log.
  public var logTrack: UInt64 { log.declaration.uuid }

  /// The CPUs this export serves, in the order their mappings were supplied.
  public var cpus: [UInt64] { traces.map(\.cpu) }

  /// The Perfetto track of one CPU's kernel trace ring, or nil when that CPU
  /// is not part of the composition.
  public func track(cpu: UInt64) -> UInt64? {
    traces.first(where: { $0.cpu == cpu })?.track
  }

  /// Records accepted from the kernel log.
  public var logConsumed: UInt64 { log.consumed }
  /// Records accepted from every CPU trace ring together.
  public var traceConsumed: UInt64 { traces.reduce(0) { $0 + $1.consumed } }
  /// Records the kernel log ring counted lost before the service took them.
  public var logLost: UInt64 { log.lost }
  /// Records every CPU trace ring counted lost before the service took them.
  public var traceLost: UInt64 { traces.reduce(0) { $0 + $1.lost } }

  /// Publish the sleeping indication of the kernel log and every CPU trace
  /// ring. Call this only after a drain reached `.empty`; the caller must then
  /// perform one final drain before sleeping. Writable per-thread user rings
  /// cannot participate because their producers make no kernel call, while
  /// kernel-produced rings use this shared indication to avoid polling.
  public func announceWaiting() {
    log.announceWaiting()
    for trace in traces { trace.announceWaiting() }
  }

  /// Export at most one record from the next fair source. `.progress` means
  /// one ring accepted one complete event packet; `.empty` means every ring
  /// was empty; `.backpressure` and `.invalid` are the first source's exact
  /// outcome and leave the fair cursor at that source.
  public mutating func step(sink: ([UInt8]) -> Bool) -> DrainResult {
    let sources = traces.count + 1
    var source = nextSource
    var empty = 0
    while empty < sources {
      let result: DrainResult
      if source == 0 {
        result = log.step(sink: sink)
      } else {
        result = traces[source - 1].step(sink: sink)
      }
      switch result {
      case .empty:
        empty += 1
        source = (source + 1) % sources
      case .progress:
        nextSource = (source + 1) % sources
        return .progress
      case .backpressure:
        return .backpressure
      case .invalid:
        return .invalid
      }
    }
    return .empty
  }
}
