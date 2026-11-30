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
