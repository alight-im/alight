import Synchronization
import TarwinArchHostedMachine
import TarwinTrace

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

private func hostedTraceYield() {
  #if canImport(Darwin) || canImport(Glibc)
    sched_yield()
  #endif
}

// The Trace suite's monotonic-clock case (Tarwin.md section 34.1; section
// 28.2) executed on hosted virtual CPUs. Production `KernelTraceRings` are
// written on their owning CPUs while another hosted CPU drains each ring
// through the same canonical shared-memory view the trace service uses. The
// machine's invariant host counter is the Monotonic reading, so publication
// order, cross-processor order and the per-ring clamp are observed against
// machine time rather than a test-local ordering counter.

/// Page-aligned storage and the production per-CPU rings built over it. The
/// class box is deliberate: worker closures running on hosted CPUs need a
/// sendable owner for the noncopyable ring composition and the storage whose
/// lifetime outlives every emission.
private final class HostedTraceRingBox: @unchecked Sendable {
  let storage: UnsafeMutableRawBufferPointer
  let rings: KernelTraceRings

  init?(cpus: UInt64, capacity: UInt64) {
    guard let bytes = KernelTraceRings.storageBytes(cpus: cpus, capacity: capacity),
      bytes <= UInt64(Int.max)
    else { return nil }
    storage = .allocate(byteCount: Int(bytes), alignment: 4096)
    guard let rings = KernelTraceRings(storage: storage, cpus: cpus, capacity: capacity)
    else {
      storage.deallocate()
      return nil
    }
    self.rings = rings
  }

  deinit { storage.deallocate() }

  var ringCapacity: UInt64 { rings.capacity }

  func enable(_ kind: TraceKind) -> Bool { rings.gate.set(kind, enabled: true) }

  func region(_ cpu: UInt64) -> UnsafeMutableRawBufferPointer? { rings.ringRegion(cpu: cpu) }

  func view(_ cpu: UInt64) -> KernelTraceRingView? {
    region(cpu).flatMap { KernelTraceRingView(mapping: $0) }
  }

  func emit(
    _ kind: TraceKind, cpu: UInt64, at: () -> UInt64, event: () -> KernelEvent
  ) -> KernelTraceEmitResult {
    rings.emit(kind, cpu: cpu, at: at, event: event)
  }
}

/// The record at one ring position, read only through the service-side view.
private func hostedTraceRecord(_ view: KernelTraceRingView, at position: UInt64) -> TraceRecord? {
  let slot = position & (view.capacity - 1)
  var missing = false
  let parsed = parseKernelTraceRecord { index in
    guard let byte = view.copyByte(slot, index) else {
      missing = true
      return 0
    }
    return byte
  }
  return missing ? nil : parsed
}

private struct HostedTraceSendTally {
  var full: UInt64 = 0
  var faults: UInt64 = 0
}

private struct HostedTraceReceiveTally {
  var start: UInt64 = 0
  var taken: UInt64 = 0
  var first: UInt64 = 0
  var last: UInt64 = 0
}

/// Tally memory shared with hosted CPU threads. Different elements are
/// written by different single CPUs; the object only states that discipline
/// to Swift's sendability checking.
private struct HostedTallyMemory<Element>: @unchecked Sendable {
  let pointer: UnsafeMutablePointer<Element>
}

/// Synchronization of the short concurrent ring exchange. The workers are
/// dedicated machine CPUs, so the barrier is a bounded atomic wait rather
/// than a host-blocking lock whose owner the hosted machine cannot see.
private final class HostedTraceSynchronization: @unchecked Sendable {
  let ready = Atomic<Int>(0)
  let stop = Atomic<Bool>(false)

  func arriveAndWait(actors: Int) -> Bool {
    _ = ready.wrappingAdd(1, ordering: .sequentiallyConsistent)
    while ready.load(ordering: .acquiring) < actors {
      if stop.load(ordering: .acquiring) { return false }
      hostedTraceYield()
    }
    return !stop.load(ordering: .acquiring)
  }

  func fail() { stop.store(true, ordering: .releasing) }
  var failed: Bool { stop.load(ordering: .acquiring) }
}

/// Every hosted CPU publishes `count` context switches on its own ring while
/// reading the ring of the next CPU through the mapped canonical region and
/// giving slots back. A full ring loses the attempted publication; production
/// counts that loss and the writer offers the same event again, exactly as an
/// interrupt-driven kernel reader/writer pair does.
private func hostedTraceExchange(
  box: HostedTraceRingBox, machine: HostedMachine, actors: Int, count: UInt64,
  sendTallies: HostedTallyMemory<HostedTraceSendTally>,
  receiveTallies: HostedTallyMemory<HostedTraceReceiveTally>
) -> Bool {
  for index in 0..<actors {
    guard let view = box.view(UInt64(index)) else { return false }
    let start = view.head()
    receiveTallies.pointer[index].start = start
    receiveTallies.pointer[index].taken = start
    view.releaseTail(start)
  }

  let synchronization = HostedTraceSynchronization()
  var threads: [HostedCPUThread] = []
  for actor in 0..<actors {
    guard
      let thread = machine.start(cpu: actor, {
        guard synchronization.arriveAndWait(actors: actors) else { return }
        let me = UInt64(actor)
        let other = UInt64((actor + 1) % actors)
        guard let from = box.view(other) else {
          synchronization.fail()
          return
        }
        let begin = receiveTallies.pointer[Int(other)].start
        var sent: UInt64 = 0
        var full: UInt64 = 0
        var taken = begin
        var first: UInt64 = 0
        var last: UInt64 = 0
        var faults: UInt64 = 0
        while (sent < count || taken < begin + count) && faults == 0
          && !synchronization.failed
        {
          var moved = false
          if sent < count {
            let result = box.emit(
              .contextSwitch, cpu: me, at: { machine.counter() },
              event: { .contextSwitch(previousThread: sent, nextThread: me + 1) })
            switch result {
            case .stored:
              sent += 1
              moved = true
            case .full:
              full += 1
            default:
              faults += 1
            }
          }

          let head = from.head()
          if head < taken || head - taken > box.ringCapacity { faults += 1 }
          while faults == 0 && taken < head {
            guard let record = hostedTraceRecord(from, at: taken),
              let event = KernelEvent(record),
              event == .contextSwitch(previousThread: taken - begin, nextThread: other + 1),
              record.monotonicNanos >= last
            else {
              faults += 1
              break
            }
            if taken == begin { first = record.monotonicNanos }
            last = record.monotonicNanos
            taken += 1
            moved = true
          }
          from.releaseTail(taken)
          if !moved { hostedTraceYield() }
        }
        if faults != 0 || sent != count || taken != begin + count {
          synchronization.fail()
        }
        sendTallies.pointer[actor].full = full
        sendTallies.pointer[actor].faults = faults
        receiveTallies.pointer[Int(other)].taken = taken
        receiveTallies.pointer[Int(other)].first = first
        receiveTallies.pointer[Int(other)].last = last
      })
    else {
      synchronization.fail()
      break
    }
    threads.append(thread)
  }
  for thread in threads { thread.join() }
  return threads.count == actors && !synchronization.failed
}

private func hostedTraceEvidence(
  _ rows: inout [String], _ failures: inout [String], behavior: String, passed: Bool
) {
  rows.append("trace-behavior\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
  if !passed { failures.append(behavior) }
}

/// `trace.monotonic`: per-CPU ring publication order never goes backwards,
/// timestamps are bounded by machine-clock readings around emission, stale
/// site readings clamp to a ring's newest publication, ordered emissions on
/// different CPUs stay ordered, and a bare producer refuses a record older
/// than its newest exactly as section 28.2 requires.
func makeTraceMonotonicCase() -> HostedCase {
  HostedCase(
    key: "trace.monotonic", suite: "trace",
    title: "monotonic ordering of per-CPU kernel trace rings",
    cpuCount: 2, counter: .host
  ) { context in
    let machine = context.machine
    let actors = 2
    var capacityProbe = UInt64(64)
    while capacityProbe <= 65_536, !KernelTraceRingLayout.validCapacity(capacityProbe) {
      capacityProbe <<= 1
    }
    guard KernelTraceRingLayout.validCapacity(capacityProbe),
      let box = HostedTraceRingBox(cpus: UInt64(actors), capacity: capacityProbe),
      box.enable(.contextSwitch), box.enable(.wake)
    else { return .notVerified("the kernel trace rings refused their boot-time geometry") }

    var rows: [String] = []
    var failures: [String] = []
    let count = capacityProbe * 4
    let sendStorage = HostedTallyMemory(
      pointer: UnsafeMutablePointer<HostedTraceSendTally>.allocate(capacity: actors))
    let receiveStorage = HostedTallyMemory(
      pointer: UnsafeMutablePointer<HostedTraceReceiveTally>.allocate(capacity: actors))
    sendStorage.pointer.initialize(repeating: HostedTraceSendTally(), count: actors)
    receiveStorage.pointer.initialize(repeating: HostedTraceReceiveTally(), count: actors)
    defer {
      sendStorage.pointer.deinitialize(count: actors)
      sendStorage.pointer.deallocate()
      receiveStorage.pointer.deinitialize(count: actors)
      receiveStorage.pointer.deallocate()
    }

    let before = machine.counter()
    let exchanged = hostedTraceExchange(
      box: box, machine: machine, actors: actors, count: count,
      sendTallies: sendStorage, receiveTallies: receiveStorage)
    let after = machine.counter()

    var ordered = exchanged && after >= before
    var lossesExact = true
    for index in 0..<actors {
      let sent = sendStorage.pointer[index]
      let received = receiveStorage.pointer[index]
      if received.taken != received.start + count || received.first < before
        || received.first > after || received.last < received.first || received.last > after
        || sent.faults != 0
      {
        ordered = false
      }
      if let view = box.view(UInt64(index)), view.lost != sent.full {
        lossesExact = false
      } else if box.view(UInt64(index)) == nil {
        lossesExact = false
      }
    }
    rows.append("trace-monotonic\tevents-per-ring\t\(count)")
    rows.append("trace-monotonic\tclock-before-ns\t\(before)")
    rows.append("trace-monotonic\tclock-after-ns\t\(after)")
    hostedTraceEvidence(
      &rows, &failures, behavior: "per-cpu-publication-order",
      passed: ordered && lossesExact)

    // A site's own clock reading can predate the ring's newest publication
    // when an interrupt published after the reading. The production ring
    // records such an event at the newest instant instead of letting time
    // run backwards in publication order.
    let cpu = UInt64(actors - 1)
    var clamped = false
    if let view = box.view(cpu) {
      let newest = machine.counter()
      let emissions = machine.run(cpu: Int(cpu), {
        let wake = KernelEvent.wakeUp(thread: 3, wakerThread: 0)
        return (
          box.emit(.wake, cpu: cpu, at: { newest }, event: { wake }),
          box.emit(.wake, cpu: cpu, at: { newest - 1 }, event: { wake }),
          box.emit(.wake, cpu: cpu, at: { 0 }, event: { wake })
        )
      })
      if let emissions, emissions.0 == .stored, emissions.1 == .stored, emissions.2 == .stored {
        let position = view.head() - 3
        var allAtNewest = view.head() >= 3
        for offset in 0..<3 as Range<UInt64> {
          guard let record = hostedTraceRecord(view, at: position + offset),
            record.monotonicNanos == newest
          else {
            allAtNewest = false
            break
          }
        }
        view.releaseTail(view.head())
        clamped = allAtNewest
      }
    }
    hostedTraceEvidence(
      &rows, &failures, behavior: "stale-reading-clamped-to-ring-newest", passed: clamped)

    // Events emitted strictly one after another on different virtual CPUs
    // carry instants in that order. Each emission runs on the CPU whose ring
    // it writes; joining the CPU thread is what makes the order strict.
    var sequential = true
    var previous = machine.counter()
    for round in 0..<(actors * 4) {
      let turn = round % actors
      let wake = KernelEvent.wakeUp(thread: UInt64(turn + 1), wakerThread: 0)
      let result = machine.run(cpu: turn, {
        box.emit(.wake, cpu: UInt64(turn), at: { machine.counter() }, event: { wake })
      })
      guard result == .stored, let ring = box.view(UInt64(turn)), ring.head() != 0,
        let record = hostedTraceRecord(ring, at: ring.head() - 1)
      else {
        sequential = false
        break
      }
      if record.monotonicNanos < previous { sequential = false }
      previous = record.monotonicNanos
      ring.releaseTail(ring.head())
    }
    sequential = sequential && previous <= machine.counter()
    hostedTraceEvidence(
      &rows, &failures, behavior: "cross-cpu-emission-order", passed: sequential)

    // Without the ring composition's clamp, a single producer itself refuses
    // an older record and writes nothing for it; equal and newer instants are
    // admitted and advance its newest timestamp exactly.
    var producerBehavior = false
    if var producer = KernelTraceProducer(cpu: 0, capacity: capacityProbe) {
      var writes: UInt64 = 0
      func record(_ producer: inout KernelTraceProducer, _ at: UInt64) -> KernelTraceWriteResult {
        producer.record(
          currentCpu: 0, TraceRecord(monotonicNanos: at, kind: .wake, subject: 1, value: 0),
          consumed: 0, store: { _, _ in writes += 1 }, releaseHead: { _ in })
      }
      let instant = machine.counter()
      let first = record(&producer, instant)
      let earlier = record(&producer, instant - 1)
      let refusedWrites = writes
      let refusedNewest = producer.newestMonotonicNanos
      let same = record(&producer, instant)
      let later = record(&producer, instant + 1)
      producerBehavior =
        first == .stored && earlier == .nonMonotonic && refusedWrites == 1
        && refusedNewest == instant && same == .stored && later == .stored
        && producer.produced == 3 && producer.newestMonotonicNanos == instant + 1
    }
    hostedTraceEvidence(
      &rows, &failures, behavior: "producer-refuses-older-record", passed: producerBehavior)

    if failures.isEmpty {
      return .passed(
        "trace rings preserved monotonic publication order across hosted CPUs and producers",
        rows: rows)
    }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}
