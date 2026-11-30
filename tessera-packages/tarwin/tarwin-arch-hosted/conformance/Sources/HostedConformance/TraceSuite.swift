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

/// Every hosted CPU publishes `count` events on its own ring while reading
/// the ring of the next CPU through the mapped canonical region and giving
/// slots back. `event(sequence, cpu)` is the event the writer on `cpu`
/// publishes as its `sequence`-th emission, and exactly what the reader
/// decodes back at that position. A full ring loses the attempted
/// publication; production counts that loss and the writer offers the same
/// event again, exactly as an interrupt-driven kernel reader/writer pair
/// does.
private func hostedTraceExchange(
  box: HostedTraceRingBox, machine: HostedMachine, actors: Int, count: UInt64,
  eventFor: @Sendable @escaping (UInt64, UInt64) -> KernelEvent,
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
            let next = eventFor(sent, me)
            let result = box.emit(
              next.kind, cpu: me, at: { machine.counter() },
              event: { next })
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
              event == eventFor(taken - begin, other),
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
      eventFor: { sequence, cpu in .contextSwitch(previousThread: sequence, nextThread: cpu + 1) },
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

/// The nine kernel event classes of section 28.2, one specimen each with
/// fields that exercise its encoding: packed phase, operation and request
/// words, the faulting page's mask and both power-state halves. Rotation
/// through this list is what the concurrent exchange publishes, so the
/// reader's exact decode check covers every class under contention.
private let hostedTraceSpecimens: [KernelEvent] = [
  .contextSwitch(previousThread: 7, nextThread: 3),
  .wakeUp(thread: 5, wakerThread: 3),
  .interrupt(number: 42, phase: .entry),
  .systemCall(thread: 9, number: 0x1023, phase: .exit, status: 17),
  .pageFault(thread: 4, page: 0x0000_0000_0004_0000, access: .write, user: true),
  .block(device: 2, request: 0xabcd, operation: .atomicWrite, phase: .completion),
  .network(interface: 1, direction: .egress, transportProtocol: 6, byteCount: 1518),
  .fenceSignal(fence: 9, status: 3),
  .powerState(domain: 5, previous: 2, next: 1),
]

/// `trace.per-cpu-events` (Tarwin.md section 34.1; section 28.2): every
/// hosted CPU has its own ring; a class nobody traces costs its emit site no
/// evaluation at all; each of the nine kernel event classes is published and
/// decoded back to the exact event; a wrong-class, unencodable or
/// unknown-processor emission records nothing; an emission interrupting
/// another on the same ring is counted lost and leaves the ring untouched;
/// every processor writing while another reads completes in order with
/// losses counted exactly; and a full ring or an impossible consumer tail
/// loses the new event without overwriting anything. The clock here only
/// orders readings (decision AC-033): the machine's counter is manual and
/// the case advances it itself.
func makePerCPUEventsCase() -> HostedCase {
  HostedCase(
    key: "trace.per-cpu-events", suite: "trace",
    title: "per-CPU kernel trace rings, event classes and loss accounting",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    let actors = 2
    var rows: [String] = []
    var failures: [String] = []

    var capacityProbe = UInt64(64)
    while capacityProbe <= 65_536, !KernelTraceRingLayout.validCapacity(capacityProbe) {
      capacityProbe <<= 1
    }
    guard KernelTraceRingLayout.validCapacity(capacityProbe),
      let box = HostedTraceRingBox(cpus: UInt64(actors), capacity: capacityProbe)
    else { return .notVerified("the kernel trace rings refused their boot-time geometry") }
    let capacity = box.ringCapacity

    func head(_ cpu: UInt64) -> UInt64? { box.view(cpu)?.head() }
    func lost(_ cpu: UInt64) -> UInt64? { box.view(cpu)?.lost }

    // A class nobody is tracing: the emit site must not even evaluate the
    // event or read the clock, and the ring must not move.
    var disabledHolds = true
    for index in 0..<actors {
      let cpu = UInt64(index)
      guard let before = head(cpu), let lostBefore = lost(cpu) else {
        return .notVerified("a ring of the booted geometry has no service view")
      }
      var evaluatedEvent = false
      var evaluatedClock = false
      let result = machine.run(cpu: index, {
        box.emit(
          .contextSwitch, cpu: cpu,
          at: {
            evaluatedClock = true
            return machine.counter()
          },
          event: {
            evaluatedEvent = true
            return .contextSwitch(previousThread: 1, nextThread: 2)
          })
      })
      guard let result, result == .disabled, !evaluatedEvent, !evaluatedClock,
        head(cpu) == before, lost(cpu) == lostBefore
      else {
        disabledHolds = false
        break
      }
    }
    hostedTraceEvidence(
      &rows, &failures, behavior: "disabled-class-evaluates-nothing", passed: disabledHolds)

    let kernelClasses: [TraceKind] = [
      .contextSwitch, .wake, .interrupt, .syscall, .fault, .block, .network, .fence, .power,
    ]
    for kind in kernelClasses {
      guard box.enable(kind) else {
        return .notVerified("the kernel trace gate refused a kernel event class")
      }
    }

    // Every processor's ring is its own: the region headers name their CPUs
    // and a publication on one processor never appears on another's ring.
    var identity = true
    for index in 0..<actors {
      guard let view = box.view(UInt64(index)), view.cpu == UInt64(index),
        view.capacity == capacity
      else {
        identity = false
        break
      }
    }
    if identity {
      for index in 0..<actors {
        let specimen = hostedTraceSpecimens[index]
        let result = machine.run(cpu: index, {
          box.emit(
            specimen.kind, cpu: UInt64(index), at: { machine.counter() },
            event: { specimen })
        })
        let mine = head(UInt64(index))
        let theirs = head(UInt64((index + 1) % actors))
        if result != .stored || mine != 1 || theirs != (index == 0 ? 0 : 1) {
          identity = false
        }
      }
    }
    for index in 0..<actors {
      box.view(UInt64(index))?.releaseTail(head(UInt64(index)) ?? 0)
    }
    hostedTraceEvidence(
      &rows, &failures, behavior: "per-processor-rings", passed: identity)

    // Each of the nine kernel event classes published on its processor's
    // ring decodes back to exactly the event emitted, in emission order.
    var roundTrip: (stored: Int, matched: Bool, decoded: Int) = (0, true, 0)
    if let start = head(0) {
      for specimen in hostedTraceSpecimens {
        machine.advanceCounter(by: 1)
        let result = machine.run(cpu: 0, {
          box.emit(
            specimen.kind, cpu: 0, at: { machine.counter() }, event: { specimen })
        })
        if result == .stored { roundTrip.stored += 1 } else { roundTrip.matched = false }
      }
      if roundTrip.stored == hostedTraceSpecimens.count, let view = box.view(0) {
        for offset in 0..<UInt64(hostedTraceSpecimens.count) {
          guard let record = hostedTraceRecord(view, at: start + offset),
            let event = KernelEvent(record),
            event == hostedTraceSpecimens[Int(offset)]
          else {
            roundTrip.matched = false
            break
          }
          roundTrip.decoded += 1
        }
        view.releaseTail(view.head())
      } else {
        roundTrip.matched = false
      }
    } else {
      roundTrip.matched = false
    }
    rows.append("trace-per-cpu-events\tclasses-published\t\(roundTrip.stored)")
    rows.append("trace-per-cpu-events\tclasses-decoded\t\(roundTrip.decoded)")
    hostedTraceEvidence(
      &rows, &failures, behavior: "nine-classes-published-and-decoded",
      passed: roundTrip.matched && roundTrip.stored == hostedTraceSpecimens.count)

    // An event of another class, an event no emitter can encode and a
    // processor the machine does not have each record nothing: no slot, no
    // loss, no movement of the ring they name.
    var refusals = true
    if let before = head(0), let lostBefore = lost(0) {
      machine.advanceCounter(by: 1)
      let wrongClass = machine.run(cpu: 0, {
        box.emit(
          .wake, cpu: 0, at: { machine.counter() },
          event: { .contextSwitch(previousThread: 1, nextThread: 2) })
      })
      let unencodableWake = machine.run(cpu: 0, {
        box.emit(
          .wake, cpu: 0, at: { machine.counter() },
          event: { .wakeUp(thread: 0, wakerThread: 1) })
      })
      let unencodableCall = machine.run(cpu: 0, {
        box.emit(
          .syscall, cpu: 0, at: { machine.counter() },
          event: { .systemCall(thread: 1, number: 5, phase: .entry, status: 9) })
      })
      let unknownCPU = box.emit(
        .wake, cpu: UInt64(actors), at: { machine.counter() },
        event: { .wakeUp(thread: 1, wakerThread: 0) })
      refusals =
        wrongClass == .invalid && unencodableWake == .invalid
        && unencodableCall == .invalid && unknownCPU == .wrongCPU
        && head(0) == before && lost(0) == lostBefore
    } else {
      refusals = false
    }
    hostedTraceEvidence(
      &rows, &failures, behavior: "wrong-class-unencodable-unknown-cpu-record-nothing",
      passed: refusals)

    // An emission that interrupts another on the same ring is counted lost
    // and the interrupted emission completes untouched: exactly one record
    // reaches the ring, the outer one, and exactly one loss is counted.
    var reentered = false
    if let before = head(0), let lostBefore = lost(0) {
      machine.advanceCounter(by: 1)
      var innerResult: KernelTraceEmitResult?
      var innerHeadInside: UInt64?
      let outer = machine.run(cpu: 0, {
        box.emit(
          .wake, cpu: 0, at: { machine.counter() },
          event: {
            innerResult = box.emit(
              .wake, cpu: 0, at: { machine.counter() },
              event: { .wakeUp(thread: 8, wakerThread: 0) })
            innerHeadInside = head(0)
            return .wakeUp(thread: 7, wakerThread: 0)
          })
      })
      if outer == .stored, innerResult == .reentered, innerHeadInside == before,
        head(0) == before + 1, lost(0) == lostBefore + 1,
        let view = box.view(0), let record = hostedTraceRecord(view, at: before),
        KernelEvent(record) == .wakeUp(thread: 7, wakerThread: 0)
      {
        reentered = true
      }
      box.view(0)?.releaseTail(head(0) ?? 0)
    }
    hostedTraceEvidence(
      &rows, &failures, behavior: "interrupted-emission-counted-lost", passed: reentered)

    // Every processor publishes the rotating nine classes on its own ring
    // while the other processor reads it: the read-back is complete, in
    // order and exactly the events emitted, and the ring's loss count equals
    // the writes the writers saw refused.
    let count = capacity * 4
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
    let specimens = hostedTraceSpecimens
    var lossBaseline: [UInt64] = []
    for index in 0..<actors {
      guard let baseline = lost(UInt64(index)) else {
        return .notVerified("a ring of the booted geometry has no service view")
      }
      lossBaseline.append(baseline)
    }
    let exchanged = hostedTraceExchange(
      box: box, machine: machine, actors: actors, count: count,
      eventFor: { sequence, _ in specimens[Int(sequence % UInt64(specimens.count))] },
      sendTallies: sendStorage, receiveTallies: receiveStorage)
    var concurrent = exchanged
    var lossesExact = true
    for index in 0..<actors {
      let sent = sendStorage.pointer[index]
      let received = receiveStorage.pointer[index]
      if received.taken != received.start + count || sent.faults != 0 { concurrent = false }
      guard let view = box.view(UInt64(index)), view.lost - lossBaseline[index] == sent.full
      else {
        lossesExact = false
        continue
      }
    }
    rows.append("trace-per-cpu-events\tevents-per-ring\t\(count)")
    hostedTraceEvidence(
      &rows, &failures, behavior: "concurrent-publication-complete-ordered-losses-exact",
      passed: concurrent && lossesExact)

    // A full ring loses the new event and overwrites nothing; a consumer
    // tail no service could have reached is equally impossible and equally
    // loses the new event without a write.
    var fullAndTail = false
    if let view = box.view(0) {
      view.releaseTail(view.head())
      let base = view.head()
      var filled: UInt64 = 0
      var fillExact = true
      while filled < capacity {
        machine.advanceCounter(by: 1)
        let result = machine.run(cpu: 0, {
          box.emit(
            .wake, cpu: 0, at: { machine.counter() },
            event: { .wakeUp(thread: 10 + filled, wakerThread: 0) })
        })
        if result != .stored {
          fillExact = false
          break
        }
        filled += 1
      }
      let lostBeforeFull = view.lost
      machine.advanceCounter(by: 1)
      let whenFull = machine.run(cpu: 0, {
        box.emit(
          .wake, cpu: 0, at: { machine.counter() },
          event: { .wakeUp(thread: 999, wakerThread: 0) })
      })
      let headAfterFull = view.head()
      let lostAfterFull = view.lost
      let oldestIntact =
        hostedTraceRecord(view, at: base).flatMap(KernelEvent.init)
        == .wakeUp(thread: 10, wakerThread: 0)
      view.releaseTail(view.head() + 1)
      machine.advanceCounter(by: 1)
      let withImpossibleTail = machine.run(cpu: 0, {
        box.emit(
          .wake, cpu: 0, at: { machine.counter() },
          event: { .wakeUp(thread: 998, wakerThread: 0) })
      })
      fullAndTail =
        fillExact && filled == capacity && whenFull == .full
        && headAfterFull == base + capacity && lostAfterFull == lostBeforeFull + 1
        && oldestIntact && withImpossibleTail == .full
        && view.head() == headAfterFull && view.lost == lostAfterFull + 1
        && hostedTraceRecord(view, at: base).flatMap(KernelEvent.init)
          == .wakeUp(thread: 10, wakerThread: 0)
    }
    rows.append("trace-per-cpu-events\tring-capacity\t\(capacity)")
    hostedTraceEvidence(
      &rows, &failures, behavior: "full-ring-and-impossible-tail-lose-without-overwriting",
      passed: fullAndTail)

    if failures.isEmpty {
      return .passed(
        "per-CPU rings carried all nine kernel event classes exactly, with losses counted",
        rows: rows)
    }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}


// MARK: - User trace rings

/// Pattern bytes are never zero, so a byte left from an older record cannot
/// pass for canonical padding.
private func hostedUserTraceCategoryByte(_ index: UInt64) -> UInt8 {
  UInt8(truncatingIfNeeded: index % 26) &+ 97
}

private func hostedUserTraceNameByte(_ index: UInt64) -> UInt8 {
  UInt8(truncatingIfNeeded: index % 26) &+ 65
}

private func hostedUserTraceArgumentByte(_ index: UInt64) -> UInt8 {
  UInt8(truncatingIfNeeded: index % 127) &+ 128
}

/// Page-aligned canonical user-ring storage. Initialization uses the
/// production memory format once for every ring; the buffers remain owned
/// here for the whole concurrent exchange.
private final class HostedUserTraceRingStorage: @unchecked Sendable {
  private let buffers: [UnsafeMutableRawBufferPointer]
  private let memories: [UserTraceRingMemory]

  init?(count: Int, capacity: UInt64) {
    guard count > 0, let bytes = UserTraceRingLayout.regionBytes(capacity: capacity),
      bytes <= UInt64(Int.max)
    else { return nil }
    var madeBuffers: [UnsafeMutableRawBufferPointer] = []
    var madeMemories: [UserTraceRingMemory] = []
    for _ in 0..<count {
      let buffer = UnsafeMutableRawBufferPointer.allocate(
        byteCount: Int(bytes), alignment: Int(UserTraceRingLayout.pageBytes))
      guard let memory = UserTraceRingMemory(region: buffer, capacity: capacity) else {
        buffer.deallocate()
        for made in madeBuffers { made.deallocate() }
        return nil
      }
      madeBuffers.append(buffer)
      madeMemories.append(memory)
    }
    buffers = madeBuffers
    memories = madeMemories
  }

  deinit {
    for buffer in buffers { buffer.deallocate() }
  }

  func buffer(_ index: Int) -> UnsafeMutableRawBufferPointer? {
    index >= 0 && index < buffers.count ? buffers[index] : nil
  }

  func memory(_ index: Int) -> UserTraceRingMemory? {
    index >= 0 && index < memories.count ? memories[index] : nil
  }
}

/// Write through the production producer and canonical shared-memory ring in
/// exactly the composition `UserTraceThreadRing` makes: shared tail, full
/// fixed-slot write, release publication and one shared dropped count.
private func hostedUserTraceWrite(
  producer: inout UserTraceProducer, memory: UserTraceRingMemory,
  thread: UInt64, at instant: UInt64, _ kind: UserTraceKind,
  value: UInt64 = 0, phase: UInt8 = 0, category: UInt64, name: UInt64,
  arguments: UInt64 = 0
) -> UserTraceWriteResult {
  let result = producer.write(
    enabled: true, currentThread: thread, { instant }, kind, value, phase,
    category, { hostedUserTraceCategoryByte($0) },
    name, { hostedUserTraceNameByte($0) },
    arguments, { hostedUserTraceArgumentByte($0) },
    tail: { memory.consumed() },
    writeByte: { memory.write($0, $1, $2) },
    publish: { memory.publish($0) })
  if result == .full { memory.countDropped() }
  return result
}

/// Whether the stable service-side record copy is exactly the event and
/// pattern bytes emitted for it.
private func hostedUserTraceMatches(
  _ record: UserTraceRecord, kind: UserTraceKind, instant: UInt64, value: UInt64,
  phase: UInt8, categoryBytes: UInt64, nameBytes: UInt64, argsBytes: UInt64
) -> Bool {
  let header = record.header
  guard header.kind == kind, header.monotonicNanos == instant, header.value == value,
    header.phase == phase, header.categoryBytes == categoryBytes,
    header.nameBytes == nameBytes, header.argsBytes == argsBytes
  else { return false }
  var index: UInt64 = 0
  while index < categoryBytes {
    guard record.byte(header.categoryOffset + index) == hostedUserTraceCategoryByte(index)
    else { return false }
    index += 1
  }
  index = 0
  while index < nameBytes {
    guard record.byte(header.nameOffset + index) == hostedUserTraceNameByte(index)
    else { return false }
    index += 1
  }
  index = 0
  while index < argsBytes {
    guard record.byte(header.argsOffset + index) == hostedUserTraceArgumentByte(index)
    else { return false }
    index += 1
  }
  return true
}

/// Parse the record at absolute ring position `position` through the service
/// view, reducing the position to its slot exactly as the ring format does.
private func hostedUserTraceParsed(
  _ view: UserTraceRingView, at position: UInt64
) -> UserTraceRecordHeader? {
  let slot = position & (view.capacity - 1)
  var missing = false
  let parsed = parseUserTraceRecord { index in
    guard let byte = view.copyByte(slot, index) else {
      missing = true
      return 0
    }
    return byte
  }
  return missing ? nil : parsed
}

/// Whether the shared bytes at `position` still hold the exact pattern of the
/// event described by `header`.
private func hostedUserTraceHolds(
  _ view: UserTraceRingView, at position: UInt64, header: UserTraceRecordHeader
) -> Bool {
  let slot = position & (view.capacity - 1)
  var index: UInt64 = 0
  while index < header.categoryBytes {
    guard view.copyByte(slot, header.categoryOffset + index) == hostedUserTraceCategoryByte(index)
    else { return false }
    index += 1
  }
  index = 0
  while index < header.nameBytes {
    guard view.copyByte(slot, header.nameOffset + index) == hostedUserTraceNameByte(index)
    else { return false }
    index += 1
  }
  index = 0
  while index < header.argsBytes {
    guard view.copyByte(slot, header.argsOffset + index) == hostedUserTraceArgumentByte(index)
    else { return false }
    index += 1
  }
  return true
}

/// `trace.user-ring` (Tarwin.md section 34.1; section 28.2): user trace
/// operations publish without a kernel entry into per-thread canonical rings.
/// The case runs the producer side on hosted CPUs and reads only through the
/// service-side view and drain cursor: disabled and foreign-thread writes
/// evaluate nothing, every LibTessera operation shape round-trips exactly,
/// impossible shapes take no slot, a full or impossible-tail ring drops and
/// counts without overwriting unread evidence, a reused slot is canonical
/// zero outside the new record, and producers on different hosted processors
/// fill independent rings completely and in order.
func makeUserRingCase() -> HostedCase {
  HostedCase(
    key: "trace.user-ring", suite: "trace",
    title: "per-thread user trace rings without system calls",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    var rows: [String] = []
    var failures: [String] = []

    var capacityProbe = UInt64(64)
    while capacityProbe <= 65_536, !UserTraceRingLayout.validCapacity(capacityProbe) {
      capacityProbe <<= 1
    }
    guard UserTraceRingLayout.validCapacity(capacityProbe),
      let sequentialStorage = HostedUserTraceRingStorage(count: 1, capacity: capacityProbe),
      let sequentialBuffer = sequentialStorage.buffer(0),
      let sequentialMemory = sequentialStorage.memory(0),
      let sequentialView = UserTraceRingView(mapping: sequentialBuffer)
    else { return .notVerified("the user trace rings refused their boot-time geometry") }
    let capacity = capacityProbe
    let thread: UInt64 = 7

    let sequential = machine.run(cpu: 0, {
      () -> (
        disabled: Bool, operations: Bool, invalid: Bool, full: Bool, reuse: Bool
      ) in
      guard var producer = UserTraceProducer(thread: thread, capacity: capacity),
        var service = UserTraceServiceRing(mapping: sequentialBuffer)
      else { return (false, false, false, false, false) }

      // A disabled category and a foreign thread return before timestamp,
      // content, tail or ring evaluation.
      var evaluated = false
      let disabled = producer.write(
        enabled: false, currentThread: thread,
        {
          evaluated = true
          return 1
        }, .instant, 0, 0,
        4, {
          evaluated = true
          return hostedUserTraceCategoryByte($0)
        },
        4, {
          evaluated = true
          return hostedUserTraceNameByte($0)
        },
        0, { _ in
          evaluated = true
          return 0
        },
        tail: {
          evaluated = true
          return 0
        }, writeByte: { _, _, _ in evaluated = true }, publish: { _ in evaluated = true })
      let foreign = producer.write(
        enabled: true, currentThread: thread + 1,
        {
          evaluated = true
          return 1
        }, .instant, 0, 0,
        4, {
          evaluated = true
          return hostedUserTraceCategoryByte($0)
        },
        4, {
          evaluated = true
          return hostedUserTraceNameByte($0)
        },
        0, { _ in
          evaluated = true
          return 0
        },
        tail: {
          evaluated = true
          return 0
        }, writeByte: { _, _, _ in evaluated = true }, publish: { _ in evaluated = true })
      let accessDiscipline =
        disabled == .disabled && foreign == .wrongThread && !evaluated
        && producer.produced == 0 && sequentialView.head() == 0

      // Every operation shape LibTessera emits, at the geometry extremes the
      // fixed record admits, then drained through the production service end.
      let room =
        UserTraceLayout.recordBytes - UserTraceLayout.payloadBase - UserTraceLayout.maxCategory
        - UserTraceLayout.maxName
      let begin = hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 100, .begin,
        category: UserTraceLayout.maxCategory, name: UserTraceLayout.maxName, arguments: room)
      let counter = hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 101, .counter,
        value: .max, category: 3, name: 5)
      let flow = hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 102, .flow,
        value: 0x77, phase: 2, category: 3, name: 5)
      let instant = hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 103, .instant,
        category: 1, name: 1, arguments: 9)
      let end = hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 104, .end,
        category: 3, name: 0)

      var drained: [UserTraceRecord] = []
      var backpressured = false
      while drained.count < 5 {
        let step = service.step { _, record in
          drained.append(record)
          return true
        }
        if step != .progress {
          backpressured = true
          break
        }
      }
      let empty = service.step { _, _ in false }
      let writesStored =
        begin == .stored && counter == .stored && flow == .stored && instant == .stored
        && end == .stored && producer.produced == 5 && sequentialView.head() == 5
      var operations = writesStored && !backpressured && empty == .empty && drained.count == 5
        && sequentialView.tail() == 5
      if operations {
        operations =
          hostedUserTraceMatches(
            drained[0], kind: .begin, instant: 100, value: 0, phase: 0,
            categoryBytes: UserTraceLayout.maxCategory, nameBytes: UserTraceLayout.maxName,
            argsBytes: room)
          && hostedUserTraceMatches(
            drained[1], kind: .counter, instant: 101, value: .max, phase: 0,
            categoryBytes: 3, nameBytes: 5, argsBytes: 0)
          && hostedUserTraceMatches(
            drained[2], kind: .flow, instant: 102, value: 0x77, phase: 2,
            categoryBytes: 3, nameBytes: 5, argsBytes: 0)
          && hostedUserTraceMatches(
            drained[3], kind: .instant, instant: 103, value: 0, phase: 0,
            categoryBytes: 1, nameBytes: 1, argsBytes: 9)
          && hostedUserTraceMatches(
            drained[4], kind: .end, instant: 104, value: 0, phase: 0,
            categoryBytes: 3, nameBytes: 0, argsBytes: 0)
      }

      // Shapes no LibTessera trace operation produces are refused before a
      // slot is reserved, including payload shapes that cannot fit.
      let producedBeforeInvalid = producer.produced
      var invalid = true
      if hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 105, .end,
        category: 3, name: 1) != .invalid
      { invalid = false }
      if hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 105, .end,
        value: 1, category: 3, name: 0) != .invalid
      { invalid = false }
      if hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 105, .counter,
        category: 3, name: 1, arguments: 1) != .invalid
      { invalid = false }
      if hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 105, .flow,
        phase: 3, category: 3, name: 1) != .invalid
      { invalid = false }
      if hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 105, .begin,
        value: 1, category: 3, name: 1) != .invalid
      { invalid = false }
      if hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 105, .instant,
        category: 0, name: 1) != .invalid
      { invalid = false }
      if hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 105, .instant,
        category: 3, name: 0) != .invalid
      { invalid = false }
      if hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 105, .instant,
        category: UserTraceLayout.maxCategory + 1, name: 1) != .invalid
      { invalid = false }
      if hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 105, .instant,
        category: 1, name: UserTraceLayout.maxName + 1) != .invalid
      { invalid = false }
      if hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 105, .begin,
        category: UserTraceLayout.maxCategory, name: UserTraceLayout.maxName,
        arguments: room + 1) != .invalid
      { invalid = false }
      invalid =
        invalid && producer.produced == producedBeforeInvalid
        && sequentialView.head() == producedBeforeInvalid && producer.dropped == 0

      // Fill every outstanding slot with the largest record, then stop the
      // consumer. The first five events were drained, so the full ring is
      // `tail + capacity` publications rather than merely `capacity`: slots
      // whose evidence the service already took are reused first. The next
      // event is dropped once, unread evidence remains, and a consumer tail
      // ahead of the producer can never invent space.
      var filled = true
      while producer.produced - sequentialView.tail() < capacity {
        if hostedUserTraceWrite(
          producer: &producer, memory: sequentialMemory, thread: thread,
          at: 200 + producer.produced, .begin,
          category: UserTraceLayout.maxCategory, name: UserTraceLayout.maxName,
          arguments: room) != .stored
        {
          filled = false
          break
        }
      }
      let overflow = hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 300, .end,
        category: 1, name: 0)
      let oldest = sequentialView.tail()
      var oldestIntact = false
      if let header = hostedUserTraceParsed(sequentialView, at: oldest) {
        oldestIntact = header.kind == .begin && header.monotonicNanos == 200 + oldest
          && hostedUserTraceHolds(sequentialView, at: oldest, header: header)
      }
      let headAfterFull = sequentialView.head()
      let producerDropsAfterOverflow = producer.dropped
      let sharedDropsAfterOverflow = sequentialView.dropped
      sequentialView.releaseTail(headAfterFull + 1)
      let impossibleTail = hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 300, .end,
        category: 1, name: 0)
      let full =
        filled && overflow == .full && producerDropsAfterOverflow == 1
        && sharedDropsAfterOverflow == 1 && headAfterFull == oldest + capacity && oldestIntact
        && impossibleTail == .full && sequentialView.head() == headAfterFull
        && producer.dropped == 2 && sequentialView.dropped == 2

      // Once the consumer catches up, the slot of the oldest unread record
      // is reused. The short end record is a full fixed-slot write: no byte
      // of the largest begin record that occupied it survives outside the new
      // payload.
      sequentialView.releaseTail(headAfterFull)
      let reused = hostedUserTraceWrite(
        producer: &producer, memory: sequentialMemory, thread: thread, at: 301, .end,
        category: 1, name: 0)
      var reuse = reused == .stored
      if let header = hostedUserTraceParsed(sequentialView, at: headAfterFull) {
        if header.kind != .end || header.monotonicNanos != 301 { reuse = false }
        var index = UserTraceLayout.payloadBase + 1
        while index < UserTraceLayout.recordBytes {
          if sequentialView.copyByte(headAfterFull & (capacity - 1), index) != 0 {
            reuse = false
          }
          index += 1
        }
      } else {
        reuse = false
      }

      return (accessDiscipline, operations, invalid, full, reuse)
    })

    guard let sequential else {
      return .notVerified("hosted CPU zero could not execute the user-ring sequence")
    }
    hostedTraceEvidence(
      &rows, &failures, behavior: "disabled-and-foreign-thread-evaluate-nothing",
      passed: sequential.disabled)
    hostedTraceEvidence(
      &rows, &failures, behavior: "five-operations-published-and-service-decoded",
      passed: sequential.operations)
    hostedTraceEvidence(
      &rows, &failures, behavior: "invalid-operation-shapes-take-no-slot",
      passed: sequential.invalid)
    hostedTraceEvidence(
      &rows, &failures, behavior: "full-and-impossible-tail-drop-without-overwriting",
      passed: sequential.full)
    hostedTraceEvidence(
      &rows, &failures, behavior: "reused-slot-carries-no-previous-record",
      passed: sequential.reuse)

    // One ring per thread, written by that thread on its own hosted CPU. The
    // neighbour thread identity is refused on every attempt, and after the
    // concurrent fill every ring is complete and ordered exactly.
    let actors = 2
    guard let concurrentStorage = HostedUserTraceRingStorage(count: actors, capacity: capacity)
    else { return .notVerified("the concurrent user trace rings could not be built") }
    let synchronization = HostedTraceSynchronization()
    let resultMemory = HostedTallyMemory<Bool>(
      pointer: UnsafeMutablePointer<Bool>.allocate(capacity: actors))
    defer { resultMemory.pointer.deallocate() }

    var threads: [HostedCPUThread] = []
    for actor in 0..<actors {
      guard let memory = concurrentStorage.memory(actor),
        let thread = machine.start(cpu: actor, {
          guard synchronization.arriveAndWait(actors: actors) else { return }
          guard var producer = UserTraceProducer(
            thread: UInt64(actor) + 100, capacity: capacity)
          else {
            synchronization.fail()
            return
          }
          var good = true
          var sequence: UInt64 = 0
          while sequence < capacity {
            if hostedUserTraceWrite(
              producer: &producer, memory: memory, thread: UInt64(actor) + 100,
              at: sequence + 1, .counter, value: sequence,
              category: UInt64(actor) + 1, name: 2) != .stored
            {
              good = false
            }
            if hostedUserTraceWrite(
              producer: &producer, memory: memory, thread: UInt64(actor + actors) + 100,
              at: 0, .counter, value: sequence, category: 1, name: 2) != .wrongThread
            {
              good = false
            }
            sequence += 1
          }
          resultMemory.pointer[actor] = good && producer.produced == capacity
        })
      else {
        synchronization.fail()
        break
      }
      threads.append(thread)
    }
    for started in threads { started.join() }

    var concurrent = threads.count == actors && !synchronization.failed
    if concurrent {
      for actor in 0..<actors {
        guard resultMemory.pointer[actor], let buffer = concurrentStorage.buffer(actor),
          let view = UserTraceRingView(mapping: buffer)
        else {
          concurrent = false
          break
        }
        if view.head() != capacity || view.dropped != 0 { concurrent = false }
        var last: UInt64 = 0
        for position in 0..<capacity {
          guard let header = hostedUserTraceParsed(view, at: position),
            header.kind == .counter, header.value == position,
            header.categoryBytes == UInt64(actor) + 1,
            header.monotonicNanos > last,
            hostedUserTraceHolds(view, at: position, header: header)
          else {
            concurrent = false
            break
          }
          last = header.monotonicNanos
        }
      }
    }
    hostedTraceEvidence(
      &rows, &failures, behavior: "per-processor-thread-rings-complete-in-order",
      passed: concurrent)
    rows.append("trace-user-ring\tring-capacity\t\(capacity)")

    if failures.isEmpty {
      return .passed(
        "user trace rings carried every operation without system calls or cross-thread access",
        rows: rows)
    }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}

// MARK: - trace.log-filter-ring

private let hostedLogPage = 4096
private let hostedLogGuardByte: UInt8 = 0xA5
private let hostedLogMessageBytes: UInt64 = 12

/// Byte `index` of the message processor `actor` logs as its `sequence`th.
private func hostedLogByte(_ actor: UInt64, _ sequence: UInt64, _ index: UInt64) -> UInt8 {
  switch index {
  case 0: return UInt8(truncatingIfNeeded: actor)
  case 1, 2, 3, 4: return UInt8(truncatingIfNeeded: sequence >> ((index &- 1) &* 8))
  default: return UInt8(truncatingIfNeeded: index) &+ 0x40
  }
}

/// The production kernel log in page-aligned storage with sentinel guard
/// pages either side of it. The class box is deliberate: worker closures
/// running on hosted CPUs need a sendable owner for the noncopyable log and
/// the storage whose lifetime outlives every write.
private final class HostedLogBox: @unchecked Sendable {
  let block: UnsafeMutableRawBufferPointer
  let body: UnsafeMutableRawBufferPointer
  let log: KernelLog

  init?(capacity: UInt64, filter: KernelLogFilter) {
    guard let bytes = KernelLog.storageBytes(capacity: capacity), bytes <= UInt64(Int.max)
    else { return nil }
    let count = (Int(bytes) &+ hostedLogPage &- 1) & ~(hostedLogPage &- 1)
    block = .allocate(byteCount: count &+ 2 &* hostedLogPage, alignment: hostedLogPage)
    body = UnsafeMutableRawBufferPointer(rebasing: block[hostedLogPage..<(hostedLogPage &+ count)])
    for index in 0..<hostedLogPage {
      block[index] = hostedLogGuardByte
      block[hostedLogPage &+ count &+ index] = hostedLogGuardByte
    }
    guard let log = KernelLog(storage: body, capacity: capacity, filter: filter) else {
      block.deallocate()
      return nil
    }
    self.log = log
  }

  deinit { block.deallocate() }

  var guardsIntact: Bool {
    let count = body.count
    for index in 0..<hostedLogPage {
      if block[index] != hostedLogGuardByte
        || block[hostedLogPage &+ count &+ index] != hostedLogGuardByte
      {
        return false
      }
    }
    return true
  }
}

private struct HostedLogTally {
  var stored: UInt64 = 0
  var lost: UInt64 = 0
  var read: UInt64 = 0
  var faults: UInt64 = 0
}

/// A drain cursor shared with the one hosted CPU acting as the logger. Only
/// that CPU touches it; the object only states that discipline to Swift's
/// sendability checking.
private struct HostedLogDrainMemory: @unchecked Sendable {
  let pointer: UnsafeMutablePointer<KernelLogDrain>
}

/// `trace.log-filter-ring` (Tarwin.md section 34.1; section 28.1): the one
/// kernel log every kernel path logs through. Filter decisions cost a
/// disabled entry nothing — no clock read, no message evaluation, no slot;
/// the boot threshold, an ordered exact list, sampling and replacement each
/// decide what reaches the logger; long messages are cut and marked; the
/// logger's cursor keeps an entry it cannot deliver and stops at a head or
/// record the kernel could not have published; a full ring loses and counts;
/// and every hosted processor logging at once while one drains delivers each
/// processor's entries whole and in order with exactly the refused writes
/// counted lost. Kernel-side writes and list installations run on the
/// machine's virtual CPUs; the drain is the logger service's end of the
/// shared ring.
func makeLogFilterRingCase() -> HostedCase {
  HostedCase(
    key: "trace.log-filter-ring", suite: "trace",
    title: "kernel log filtering, ring publication and drain discipline",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    let actors = 2
    var rows: [String] = []
    var failures: [String] = []

    var capacityProbe = UInt64(1)
    var smallest: UInt64? = nil
    while capacityProbe <= 1 << 20 {
      if KernelLogRingLayout.validCapacity(capacityProbe) {
        smallest = capacityProbe
        break
      }
      capacityProbe <<= 1
    }
    guard let capacity = smallest,
      let box = HostedLogBox(capacity: capacity, filter: KernelLogFilter(defaultLevel: .notice)),
      let view = KernelLogRingView(mapping: box.log.ringRegion),
      var drain = KernelLogDrain(capacity: capacity)
    else {
      return .notVerified(
        "the kernel builds its log ring in storage reserved at boot and the logger maps it")
    }
    rows.append("trace-log-filter-ring\tring-capacity\t\(capacity)")

    var now: UInt64 = 5_000

    // The boot log list: a level threshold for every category. An entry it
    // disables reads no clock, evaluates no message and takes no slot.
    var evaluated = false
    let quiet = machine.run(cpu: 0, {
      box.log.log(
        .sched, .info, cpu: 0,
        at: {
          evaluated = true
          return now
        }, length: hostedLogMessageBytes,
        byte: {
          evaluated = true
          return hostedLogByte(0, 0, $0)
        })
    })
    let disabledHolds =
      quiet == .filtered && !evaluated && view.head() == 0 && view.lost == 0
      && !box.log.records(.sched, .info)
    hostedTraceEvidence(
      &rows, &failures, behavior: "disabled-entry-evaluates-nothing", passed: disabledHolds)

    // An entry at the list's level reaches the logger through the ring with
    // its category, level, instant and message.
    let loud = machine.run(cpu: 0, {
      box.log.log(
        .sched, .notice, cpu: 0,
        at: {
          now &+= 1
          return now
        }, length: hostedLogMessageBytes, byte: { hostedLogByte(0, 1, $0) })
    })
    var delivered = false
    let taken = drain.step(
      head: view.head(), copyByte: { view.copyByte($0, $1) },
      sink: { (entry: borrowing KernelLogEntry) -> Bool in
        var same = true
        if entry.category != .sched { same = false }
        if entry.level != .notice { same = false }
        if entry.truncated { same = false }
        if UInt64(entry.length) != hostedLogMessageBytes { same = false }
        if entry.monotonicNanos != now { same = false }
        var index: UInt64 = 0
        while index < hostedLogMessageBytes {
          if entry.bytes[Int(index)] != hostedLogByte(0, 1, index) { same = false }
          index &+= 1
        }
        delivered = same
        return true
      }, releaseTail: { view.releaseTail($0) })
    let nothing = drain.step(
      head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: { _ in false },
      releaseTail: { view.releaseTail($0) })
    hostedTraceEvidence(
      &rows, &failures, behavior: "admitted-entry-reaches-logger",
      passed: loud == .stored && taken == .progress && delivered && nothing == .empty)

    // An ordered exact log list: the first entry naming a category and level
    // decides it; a list for another subsystem, or one with an unreadable
    // entry, is refused whole.
    func rule(_ index: UInt64) -> KernelLogListEntry? {
      switch index {
      case 0: return KernelLogListEntry(category: .vm, level: .info, action: .enable)
      case 1: return KernelLogListEntry(category: .vm, level: .info, action: .disable)
      case 2: return KernelLogListEntry(category: .vm, level: .fault, action: .disable)
      case 3: return KernelLogListEntry(category: .vm, level: .fault, action: .enable)
      case 4: return KernelLogListEntry(category: .net, level: .debug, action: .sample)
      case 5: return KernelLogListEntry(category: .ipc, level: .error, action: .enable)
      default: return nil
      }
    }
    let misnamed = KernelLogFilter(
      subsystemByteCount: KernelLogSubsystem.byteCount,
      subsystemByte: { $0 == 0 ? 0x54 : KernelLogSubsystem.byte($0) }, entryCount: 6, entry: rule)
    let unreadable = KernelLogFilter(
      subsystemByteCount: KernelLogSubsystem.byteCount, subsystemByte: KernelLogSubsystem.byte,
      entryCount: 7, entry: rule)
    guard
      let list = KernelLogFilter(
        subsystemByteCount: KernelLogSubsystem.byteCount, subsystemByte: KernelLogSubsystem.byte,
        entryCount: 6, entry: rule)
    else {
      return .notVerified("the kernel refuses a log list written for its own subsystem")
    }
    hostedTraceEvidence(
      &rows, &failures, behavior: "foreign-or-unreadable-list-refused",
      passed: misnamed == nil && unreadable == nil)
    let installed = machine.run(cpu: 0, { box.log.install(list, cpu: 0) }) == true

    func plain(
      _ category: KernelCategory, _ level: KernelLogLevel
    ) -> KernelLogWriteResult? {
      machine.run(cpu: 0, {
        box.log.log(
          category, level, cpu: 0,
          at: {
            now &+= 1
            return now
          }, length: hostedLogMessageBytes, byte: { hostedLogByte(0, 2, $0) })
      })
    }
    /// Takes every published entry; true when there were `count`, all of
    /// `category`.
    func take(_ drain: inout KernelLogDrain, _ count: UInt64, _ category: KernelCategory) -> Bool {
      var seen: UInt64 = 0
      var matching = true
      while drain.step(
        head: view.head(), copyByte: { view.copyByte($0, $1) },
        sink: { (entry: borrowing KernelLogEntry) -> Bool in
          if entry.category != category { matching = false }
          seen &+= 1
          return true
        }, releaseTail: { view.releaseTail($0) }) == .progress
      {}
      return matching && seen == count
    }
    let firstWins =
      plain(.vm, .info) == .stored && plain(.vm, .fault) == .filtered && take(&drain, 1, .vm)
    hostedTraceEvidence(
      &rows, &failures, behavior: "ordered-list-first-match-decides",
      passed: installed && firstWins)
    let unlisted =
      plain(.sched, .notice) == .filtered && plain(.vm, .notice) == .filtered
      && plain(.ipc, .fault) == .filtered && plain(.ipc, .error) == .stored
      && take(&drain, 1, .ipc)
    hostedTraceEvidence(
      &rows, &failures, behavior: "unlisted-category-level-not-recorded", passed: unlisted)

    // A sampled entry is recorded once per sampling interval, starting with
    // its first occurrence.
    var sampled: UInt64 = 0
    var firstSampled = false
    var occurrence: UInt64 = 0
    let occurrences = KernelLogSampling.interval &* 3
    while occurrence < occurrences {
      let result = plain(.net, .debug)
      if result == .stored {
        sampled &+= 1
        if occurrence == 0 { firstSampled = true }
      }
      occurrence &+= 1
    }
    hostedTraceEvidence(
      &rows, &failures, behavior: "sampled-entry-interval",
      passed: firstSampled && sampled == occurrences / KernelLogSampling.interval
        && take(&drain, sampled, .net))

    // A replaced list decides every later entry, category by category.
    var thresholds = KernelLogFilter(defaultLevel: .notice)
    thresholds.set(.vm, minimum: nil)
    thresholds.set(.gpu, minimum: .trace)
    let replaced = machine.run(cpu: 0, { box.log.install(thresholds, cpu: 0) }) == true
    let silenced =
      plain(.vm, .fault) == .filtered && plain(.gpu, .trace) == .stored && take(&drain, 1, .gpu)
      && plain(.sched, .info) == .filtered && plain(.sched, .fault) == .stored
      && take(&drain, 1, .sched)
    hostedTraceEvidence(
      &rows, &failures, behavior: "replaced-list-decides-later-entries",
      passed: replaced && silenced)

    // A message longer than a record is cut to the record and marked as cut.
    let long = machine.run(cpu: 0, {
      box.log.log(
        .panic, .fault, cpu: 0, at: { now }, length: KernelLogWireLayout.payloadBytes &+ 40,
        byte: { UInt8(truncatingIfNeeded: $0 % 200) &+ 1 })
    })
    var cut = false
    let longTaken = drain.step(
      head: view.head(), copyByte: { view.copyByte($0, $1) },
      sink: { (entry: borrowing KernelLogEntry) -> Bool in
        var same = entry.truncated
        if UInt64(entry.length) != KernelLogWireLayout.payloadBytes { same = false }
        var index: UInt64 = 0
        while index < KernelLogWireLayout.payloadBytes {
          if entry.bytes[Int(index)] != UInt8(truncatingIfNeeded: index % 200) &+ 1 { same = false }
          index &+= 1
        }
        cut = same
        return true
      }, releaseTail: { view.releaseTail($0) })
    hostedTraceEvidence(
      &rows, &failures, behavior: "long-message-cut-and-marked",
      passed: long == .stored && longTaken == .progress && cut)

    // An entry the logger could not deliver stays in the ring; the cursor
    // stops at a head or record the kernel could not have published and
    // skips nothing.
    let held = plain(.sched, .error)
    let before = drain.consumed
    let pressed = drain.step(
      head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: { _ in false },
      releaseTail: { view.releaseTail($0) })
    let afterPressure = drain.consumed
    let impossible = drain.step(
      head: view.head() &+ capacity &+ 1, copyByte: { view.copyByte($0, $1) }, sink: { _ in true },
      releaseTail: { view.releaseTail($0) })
    let backwards = drain.step(
      head: before &- 1, copyByte: { view.copyByte($0, $1) }, sink: { _ in true },
      releaseTail: { view.releaseTail($0) })
    let slot = Int(
      KernelLogRingLayout.recordsOffset &+ (before & (capacity &- 1))
        &* KernelLogWireLayout.recordBytes)
    let region = box.log.ringRegion
    region[slot] ^= 0xff
    let corrupt = drain.step(
      head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: { _ in true },
      releaseTail: { view.releaseTail($0) })
    region[slot] ^= 0xff
    let retried = drain.step(
      head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: { _ in true },
      releaseTail: { view.releaseTail($0) })
    hostedTraceEvidence(
      &rows, &failures, behavior: "undelivered-entry-kept",
      passed: held == .stored && pressed == .backpressure && afterPressure == before)
    hostedTraceEvidence(
      &rows, &failures, behavior: "impossible-head-or-record-not-skipped",
      passed: impossible == .invalid && backwards == .invalid && corrupt == .invalid
        && retried == .progress && drain.consumed == before &+ 1)
    region[0] ^= 0xff
    let unmapped = KernelLogRingView(mapping: region) == nil
    region[0] ^= 0xff
    hostedTraceEvidence(
      &rows, &failures, behavior: "foreign-header-refused",
      passed: unmapped && KernelLogRingView(mapping: region) != nil)

    // A ring the logger stopped reading: a full ring, or a tail beyond what
    // was published, loses the new entry and counts it; every entry of the
    // full ring is still there for the logger.
    let lostBeforeFill = view.lost
    let position = view.head()
    var filled = true
    var written: UInt64 = 0
    while written < capacity {
      if plain(.sched, .error) != .stored { filled = false }
      written &+= 1
    }
    let dropped = plain(.sched, .error)
    view.releaseTail(position &+ capacity &+ 1)
    let ahead = plain(.sched, .error)
    view.releaseTail(position)
    hostedTraceEvidence(
      &rows, &failures, behavior: "full-ring-loses-and-counts",
      passed: filled && dropped == .full && ahead == .full && view.head() == position &+ capacity
        && view.lost == lostBeforeFill &+ 2)
    hostedTraceEvidence(
      &rows, &failures, behavior: "full-ring-entries-complete",
      passed: take(&drain, capacity, .sched))

    // Every hosted processor logs at once while the logger drains: each
    // processor's entries arrive whole and in order, and the lost count
    // equals the writes that were refused.
    let tallies = UnsafeMutablePointer<HostedLogTally>.allocate(capacity: actors)
    tallies.initialize(repeating: HostedLogTally(), count: actors)
    defer {
      tallies.deinitialize(count: actors)
      tallies.deallocate()
    }
    let tallyMemory = HostedTallyMemory<HostedLogTally>(pointer: tallies)
    let each = capacity &* 2
    let lostBefore = view.lost
    let headBefore = view.head()
    let reader = UnsafeMutablePointer<KernelLogDrain>.allocate(capacity: 1)
    reader.initialize(to: drain)
    let readerMemory = HostedLogDrainMemory(pointer: reader)
    let synchronization = HostedTraceSynchronization()
    var threads: [HostedCPUThread] = []
    for actor in 0..<actors {
      guard
        let thread = machine.start(cpu: actor, {
          guard synchronization.arriveAndWait(actors: actors) else { return }
          let me = UInt64(actor)
          var stored: UInt64 = 0
          var lostHere: UInt64 = 0
          var read: UInt64 = 0
          var faults: UInt64 = 0
          let goal = each &* UInt64(actors)
          while (stored < each || (actor == 0 && read < goal)) && faults == 0
            && !synchronization.failed
          {
            var moved = false
            if stored < each {
              let sequence = stored
              let result = box.log.log(
                .sched, .error, cpu: me, at: { sequence &+ 1 }, length: hostedLogMessageBytes,
                byte: { hostedLogByte(me, sequence, $0) })
              switch result {
              case .stored:
                stored &+= 1
                moved = true
              case .full, .busy: lostHere &+= 1
              case .filtered: faults &+= 1
              }
            }
            if actor == 0 {
              // The logger: the one reader of the ring.
              var more = true
              while more {
                let step = readerMemory.pointer.pointee.step(
                  head: view.head(), copyByte: { view.copyByte($0, $1) },
                  sink: { (entry: borrowing KernelLogEntry) -> Bool in
                    let from = Int(entry.bytes[0])
                    guard from < actors, UInt64(entry.length) == hostedLogMessageBytes else {
                      faults &+= 1
                      return true
                    }
                    let expected = tallyMemory.pointer[from].read
                    var index: UInt64 = 0
                    while index < hostedLogMessageBytes {
                      if entry.bytes[Int(index)] != hostedLogByte(UInt64(from), expected, index) {
                        faults &+= 1
                        break
                      }
                      index &+= 1
                    }
                    tallyMemory.pointer[from].read = expected &+ 1
                    return true
                  }, releaseTail: { view.releaseTail($0) })
                switch step {
                case .progress:
                  read &+= 1
                  moved = true
                case .empty: more = false
                case .backpressure, .invalid:
                  faults &+= 1
                  more = false
                }
              }
            }
            if !moved { hostedTraceYield() }
          }
          if faults != 0 || stored != each { synchronization.fail() }
          tallyMemory.pointer[actor].stored = stored
          tallyMemory.pointer[actor].lost = lostHere
          tallyMemory.pointer[actor].faults = faults
        })
      else {
        synchronization.fail()
        break
      }
      threads.append(thread)
    }
    for thread in threads { thread.join() }
    drain = reader.move()
    reader.deallocate()

    var complete = threads.count == actors && !synchronization.failed
    var losses: UInt64 = 0
    var readTotal: UInt64 = 0
    for index in 0..<actors {
      let tally = tallies[index]
      if tally.faults != 0 || tally.stored != each || tally.read != each { complete = false }
      losses &+= tally.lost
      readTotal &+= tally.read
    }
    rows.append("trace-log-filter-ring\tconcurrent-entries-per-processor\t\(each)")
    rows.append("trace-log-filter-ring\tconcurrent-losses\t\(losses)")
    hostedTraceEvidence(
      &rows, &failures, behavior: "concurrent-processors-complete-in-order",
      passed: complete && readTotal == each &* UInt64(actors)
        && view.head() == headBefore &+ each &* UInt64(actors) && drain.consumed == view.head())
    hostedTraceEvidence(
      &rows, &failures, behavior: "lost-count-exactly-the-refused-writes",
      passed: view.lost == lostBefore &+ losses)
    hostedTraceEvidence(
      &rows, &failures, behavior: "nothing-written-outside-log-storage",
      passed: box.guardsIntact)

    if failures.isEmpty {
      return .passed(
        "the kernel log filters before all work, keeps undelivered evidence and counts losses",
        rows: rows)
    }
    return .failed(failures.joined(separator: ","), rows: rows)
  }
}
