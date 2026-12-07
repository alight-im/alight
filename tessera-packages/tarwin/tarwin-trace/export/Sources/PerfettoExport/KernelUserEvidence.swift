import TarwinTrace

// Kernel-produced fallback user rings differ from writable per-thread rings
// in one decisive way: process and thread attribution is written by the
// kernel in the slot, so the exporter can label evidence without trusting
// user memory. One fallback ring still interleaves many threads. Exporting
// begin/end slices on the ring's CPU track would let unrelated threads close
// one another's slices, so the service interns one Perfetto track by thread
// koid. The same intern table is shared by every fallback ring of one export:
// a thread may migrate between CPUs, and migration must not split its slice
// hierarchy.

/// Service-wide fallback-thread interning state. The table is bounded because
/// evidence input must never turn export metadata into unbounded history
/// growth; track UUIDs that have been allocated are never reused, and a track
/// declaration remains pending until the output accepts it.
public final class PerfettoKernelUserTraceThreads: @unchecked Sendable {
  private struct ThreadState {
    let uuid: UInt64
    var declaration: PerfettoTrackDeclaration?
  }

  public let capacity: Int
  private var states: [UInt64: ThreadState] = [:]

  /// Nil when `capacity` is negative. Zero is a valid restrictive service
  /// configuration: no fallback thread evidence can be exported faithfully.
  public init?(capacity: Int) {
    guard capacity >= 0 else { return nil }
    self.capacity = capacity
  }

  /// The track for one nonzero kernel-stamped thread koid, allocating its
  /// declaration once. Nil when the bounded table is full or the output
  /// stream's allocator is exhausted.
  func track(thread: UInt64, allocator: inout PerfettoTrackAllocator)
    -> (uuid: UInt64, declaration: PerfettoTrackDeclaration?)?
  {
    guard thread != 0 else { return nil }
    if let state = states[thread] { return (state.uuid, state.declaration) }
    guard states.count < capacity,
      let declaration = allocator.declareTrack("fallback thread \(thread)")
    else { return nil }
    states[thread] = ThreadState(uuid: declaration.uuid, declaration: declaration)
    return (declaration.uuid, declaration)
  }

  /// Record output acceptance of a pending declaration. False means the
  /// caller violated the declaration-before-use state machine.
  @discardableResult
  func acceptDeclaration(thread: UInt64) -> Bool {
    guard var state = states[thread], state.declaration != nil else { return false }
    state.declaration = nil
    states[thread] = state
    return true
  }
}

/// One kernel-produced attributed fallback user ring as Perfetto evidence.
///
/// The ring memory is kernel-owned transport evidence, so malformed bytes are
/// fail-closed input corruption rather than user-producer misbehavior. The
/// shared tail is nevertheless published only after validation and complete
/// output acceptance. A fallback event carries `process` and `thread` debug
/// annotations in addition to its LibTessera payload; the thread koid chooses
/// the slice/counter track. Output backpressure never drops a pending thread
/// or counter declaration, never republishes an accepted one, and never moves
/// the ring tail.
public struct PerfettoKernelUserTraceRing: ~Copyable {
  private var ring: KernelUserTraceServiceRing
  private let threads: PerfettoKernelUserTraceThreads
  private var loss = PerfettoLossExportState()
  private var lastTime: UInt64 = 0

  public var consumed: UInt64 { ring.drain.consumed }
  public var lost: UInt64 { ring.view.lost(ring: ring.drain.ring) ?? 0 }
  /// Whether the fallback directory's service sleeping indication remains published.
  public var waiting: Bool { ring.view.waiting }

  /// Publish the fallback directory's service sleeping indication before the
  /// service's final empty scan across every source. Rings of one directory
  /// share the word, so repeated announcement is intentionally idempotent.
  public func announceWaiting() { ring.view.announceWaiting() }

  /// Take ring `ring` of the fallback directory `mapping`. Nil when the
  /// directory or ring header is not canonical. `threads` must be the
  /// service-wide intern table shared by all fallback rings of the export.
  public init?(
    mapping: UnsafeMutableRawBufferPointer,
    ring: UInt64,
    threads: PerfettoKernelUserTraceThreads
  ) {
    guard let serviceRing = KernelUserTraceServiceRing(mapping: mapping, ring: ring) else { return nil }
    self.ring = serviceRing
    self.threads = threads
  }

  /// Export at most one fallback record or one pending sequence-level loss
  /// marker. Validation precedes every output write. Output acceptance of the
  /// complete event packet is the only operation that retires declarations or
  /// advances the shared tail.
  public mutating func step(
    allocator: inout PerfettoTrackAllocator, sink: ([UInt8]) -> Bool
  ) -> DrainResult {
    let lossResult = loss.step(current: ring.view.lost(ring: ring.drain.ring) ?? 0, sink: sink)
    if lossResult != .empty { return lossResult }
    var malformed = false
    var acceptedTime: UInt64?
    let previousTime = lastTime
    let ringResult = ring.step { _, slot in
      // Ring order is CPU-serial kernel evidence and must not regress. A
      // thread's exported track can still receive older timestamps after a
      // cross-CPU migration because fair fan-in is streaming; Perfetto orders
      // those timestamped events, while this ring-local check rejects actual
      // transport corruption without inventing a buffering oracle.
      guard slot.record.header.monotonicNanos >= previousTime,
        let interned = threads.track(thread: slot.thread, allocator: &allocator)
      else {
        malformed = true
        return false
      }
      guard let event = PerfettoUserTraceRing.packet(
        slot.record, threadTrack: interned.uuid, allocator: &allocator,
        annotations: [("process", slot.process), ("thread", slot.thread)])
      else {
        malformed = true
        return false
      }
      if let declaration = interned.declaration {
        guard sink(declaration.packet) else { return false }
        guard threads.acceptDeclaration(thread: slot.thread) else {
          malformed = true
          return false
        }
      }
      if let counterDeclaration = event.counterDeclaration, let counterKey = event.counterKey {
        guard sink(counterDeclaration.packet) else { return false }
        guard allocator.acceptCounterDeclaration(
          category: counterKey.category, name: counterKey.name)
        else {
          malformed = true
          return false
        }
      }
      guard sink(event.packet) else { return false }
      acceptedTime = slot.record.header.monotonicNanos
      return true
    }
    if malformed { return .invalid }
    if let acceptedTime { lastTime = acceptedTime }
    switch ringResult {
    case .empty: return .empty
    case .progress: return .progress
    case .backpressure: return .backpressure
    case .invalid: return .invalid
    }
  }
}
