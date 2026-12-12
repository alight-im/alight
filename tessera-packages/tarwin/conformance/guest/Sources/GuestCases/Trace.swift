import GuestPlatform
import GuestSuite
import Synchronization
import TarwinTrace

// On-target cases of the §34.1 Trace suite (§28): the kernel's log ring, its
// per-CPU trace rings, the per-thread user trace ring, performance-counter
// sessions and call-chain samples run on the machine, written by every
// processor QEMU gives it and read back the way the logger and trace services
// read them: through the mapped ring region, never through the producer.
//
// The cases take ring geometry, record sizes, the sampling interval and the
// chain bound from the kernel's own declarations. What they assert is
// behavior: what is recorded, what is refused, what a disabled site
// evaluates, and that nothing is written outside a ring.

private let page = 4096
private let guardByte: UInt8 = 0xA5

/// Page-aligned storage between two guard pages the kernel is never told
/// about. A write outside the storage shows in a guard.
private struct Pages {
  private let block: UnsafeMutableRawBufferPointer
  let body: UnsafeMutableRawBufferPointer

  init(_ bytes: UInt64) {
    let count = (Int(bytes) &+ page &- 1) & ~(page &- 1)
    block = UnsafeMutableRawBufferPointer.allocate(
      byteCount: count &+ 2 &* page, alignment: page)
    body = UnsafeMutableRawBufferPointer(rebasing: block[page..<(page &+ count)])
    var index = 0
    while index < page {
      block[index] = guardByte
      block[page &+ count &+ index] = guardByte
      index &+= 1
    }
  }

  var guardsIntact: Bool {
    var index = 0
    while index < page {
      if block[index] != guardByte || block[block.count &- page &+ index] != guardByte {
        return false
      }
      index &+= 1
    }
    return true
  }

  func free() { block.deallocate() }
}

/// The smallest ring the kernel accepts, found by asking it.
private func smallestRing(_ valid: (UInt64) -> Bool) -> UInt64? {
  var capacity: UInt64 = 1
  while capacity <= 1 << 20 {
    if valid(capacity) { return capacity }
    capacity <<= 1
  }
  return nil
}

private func traceView(_ rings: borrowing KernelTraceRings, _ cpu: UInt64) -> KernelTraceRingView? {
  guard let region = rings.ringRegion(cpu: cpu) else { return nil }
  return KernelTraceRingView(mapping: region)
}

/// The record at ring position `position`, read as the trace service reads
/// it.
private func traceRecord(_ view: KernelTraceRingView, at position: UInt64) -> TraceRecord? {
  let slot = position & (view.capacity &- 1)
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

private let eventClasses = 9

private func eventKind(_ index: Int) -> TraceKind {
  switch index {
  case 0: return .contextSwitch
  case 1: return .wake
  case 2: return .interrupt
  case 3: return .syscall
  case 4: return .fault
  case 5: return .block
  case 6: return .network
  case 7: return .fence
  default: return .power
  }
}

/// One event of each class §28.2 names, with every field of the class in use.
private func eventSample(_ index: Int) -> KernelEvent {
  switch index {
  case 0: return .contextSwitch(previousThread: 0x1_0000_0041, nextThread: 0x1_0000_0042)
  case 1: return .wakeUp(thread: 0x1_0000_0043, wakerThread: 0x1_0000_0041)
  case 2: return .interrupt(number: 33, phase: .exit)
  case 3: return .systemCall(thread: 0x1_0000_0044, number: 0x1_0007, phase: .exit, status: 5)
  case 4:
    return .pageFault(thread: 0x1_0000_0045, address: 0x7fff_1234_5678, access: .write, user: true)
  case 5: return .block(device: 3, request: 0x1234_5678_9abc, operation: .forcedWrite, phase: .completion)
  case 6: return .network(interface: 2, direction: .egress, transportProtocol: 17, byteCount: 1500)
  case 7: return .fenceSignal(fence: 0x1_0000_0046, status: 0xffff_ffff_0000_0001)
  default: return .powerState(domain: 4, previous: 1, next: 3)
  }
}

/// What one processor saw while it wrote its own ring and read its
/// neighbour's.
private struct RingTally {
  var start: UInt64 = 0
  var lostBefore: UInt64 = 0
  var full: UInt64 = 0
  var taken: UInt64 = 0
  var first: UInt64 = 0
  var last: UInt64 = 0
  var faults: UInt64 = 0
}

/// Every processor publishes `count` context switches on its own ring while
/// reading the ring of the next processor through the mapped region and
/// giving its slots back, so each ring has its one writer and one reader on
/// different processors. A full ring loses the event; the writer counts the
/// loss and offers the event again. `clock` is the Monotonic reading of an
/// event.
private func exchange(
  _ rings: borrowing KernelTraceRings, actors: Int, count: UInt64,
  tallies: UnsafeMutablePointer<RingTally>, clock: () -> UInt64
) {
  var index = 0
  while index < actors {
    var tally = RingTally()
    if let view = traceView(rings, UInt64(index)) {
      tally.start = view.head()
      tally.lostBefore = view.lost
      view.releaseTail(tally.start)
    } else {
      tally.faults = 1
    }
    tallies[index] = tally
    index &+= 1
  }
  let stop = UnsafeMutablePointer<Atomic<Bool>>.allocate(capacity: 1)
  stop.initialize(to: Atomic<Bool>(false))
  let capacity = rings.capacity
  guestConcurrently(actors: actors) { actor in
    let me = UInt64(actor)
    let other = (actor &+ 1) % actors
    guard let from = traceView(rings, UInt64(other)) else {
      stop.pointee.store(true, ordering: .releasing)
      return
    }
    let begin = tallies[other].start
    var sent: UInt64 = 0
    var full: UInt64 = 0
    var taken = begin
    var first: UInt64 = 0
    var last: UInt64 = 0
    var faults: UInt64 = 0
    while (sent < count || taken < begin &+ count) && faults == 0
      && !stop.pointee.load(ordering: .acquiring)
    {
      var moved = false
      if sent < count {
        let result = rings.emit(
          .contextSwitch, cpu: me, at: clock,
          event: { .contextSwitch(previousThread: sent, nextThread: me &+ 1) })
        if result == .stored {
          sent &+= 1
          moved = true
        } else if result == .full {
          full &+= 1
        } else {
          faults &+= 1
        }
      }
      let head = from.head()
      if head < taken || head &- taken > capacity { faults &+= 1 }
      while faults == 0 && taken < head {
        if let record = traceRecord(from, at: taken), let event = KernelEvent(record),
          event == .contextSwitch(previousThread: taken &- begin, nextThread: UInt64(other) &+ 1),
          record.monotonicNanos >= last
        {
          if taken == begin { first = record.monotonicNanos }
          last = record.monotonicNanos
          taken &+= 1
          moved = true
        } else {
          faults &+= 1
        }
      }
      from.releaseTail(taken)
      if !moved { guestRelax() }
    }
    if faults != 0 { stop.pointee.store(true, ordering: .releasing) }
    // Each field below has this processor as its only writer.
    tallies[actor].full = full
    tallies[actor].faults &+= faults &+ (sent == count ? 0 : 1)
    tallies[other].taken = taken
    tallies[other].first = first
    tallies[other].last = last
  }
  stop.deinitialize(count: 1)
  stop.deallocate()
}

// MARK: - trace.per-cpu-events

private func perProcessorEvents(_ checks: inout Observations, actors: Int) {
  let processors = UInt64(actors)
  guard let capacity = smallestRing(KernelTraceRingLayout.validCapacity),
    let bytes = KernelTraceRings.storageBytes(cpus: processors, capacity: capacity)
  else {
    checks.fail("the kernel sizes a trace ring for each processor of the machine")
    return
  }
  let pages = Pages(bytes)
  defer { pages.free() }
  let cpu = processors &- 1
  guard let rings = KernelTraceRings(storage: pages.body, cpus: processors, capacity: capacity),
    let view = traceView(rings, cpu), let region = rings.ringRegion(cpu: cpu)
  else {
    checks.fail("the kernel builds a trace ring for each processor in storage reserved at boot")
    return
  }

  var mapped = true
  var index = 0
  while index < actors {
    if let other = traceView(rings, UInt64(index)) {
      if other.cpu != UInt64(index) || other.capacity != capacity || other.head() != 0 {
        mapped = false
      }
    } else {
      mapped = false
    }
    index &+= 1
  }
  checks.expect(
    mapped && rings.ringRegion(cpu: processors) == nil,
    "each processor has its own ring, which the trace service maps and finds empty")
  region[0] ^= 0xff
  let refused = KernelTraceRingView(mapping: region) == nil
  region[0] ^= 0xff
  checks.expect(
    refused && KernelTraceRingView(mapping: region) != nil,
    "the trace service refuses a mapping that does not start with a ring header")

  // A class nobody traces.
  var evaluated = false
  let untraced = rings.emit(
    .contextSwitch, cpu: cpu,
    at: {
      evaluated = true
      return 1
    },
    event: {
      evaluated = true
      return eventSample(0)
    })
  checks.expect(
    untraced == .disabled && !evaluated && view.head() == 0 && view.lost == 0,
    "an event class nobody traces reads no clock, builds no event and touches no ring")

  var gated = !rings.gate.set(.userBegin, enabled: true) && !rings.gate.enabled(.userBegin)
  index = 0
  while index < eventClasses {
    if !rings.gate.set(eventKind(index), enabled: true) || !rings.gate.enabled(eventKind(index)) {
      gated = false
    }
    index &+= 1
  }
  checks.expect(gated, "the gate turns on each kernel event class and refuses a user event kind")

  // One event of each class, read back from the mapped region.
  var now: UInt64 = 1_000
  var stored = true
  var decoded = true
  index = 0
  while index < eventClasses {
    let result = rings.emit(
      eventKind(index), cpu: cpu,
      at: {
        now &+= 7
        return now
      }, event: { eventSample(index) })
    if result != .stored || view.head() != UInt64(index) &+ 1 { stored = false }
    if let record = traceRecord(view, at: UInt64(index)), let event = KernelEvent(record),
      record.kind == eventKind(index), record.monotonicNanos == now, event == eventSample(index)
    {
    } else {
      decoded = false
    }
    index &+= 1
  }
  checks.expect(stored, "each of the nine kernel event classes is published on the processor's ring")
  checks.expect(
    decoded, "the trace service decodes each class back to the event and instant that were emitted")
  var position = UInt64(eventClasses)
  view.releaseTail(position)

  // A switched-off class among traced ones.
  evaluated = false
  let off = rings.gate.set(.fault, enabled: false)
  let skipped = rings.emit(
    .fault, cpu: cpu,
    at: {
      evaluated = true
      return now
    },
    event: {
      evaluated = true
      return eventSample(4)
    })
  checks.expect(
    off && skipped == .disabled && !evaluated && view.head() == position
      && rings.gate.set(.fault, enabled: true),
    "turning one class off stops its events while the other classes stay traced")

  // Events that are not events of the site's class, and a processor the
  // machine does not have.
  let mismatched = rings.emit(.wake, cpu: cpu, at: { now }, event: { eventSample(0) })
  let unrepresentable = rings.emit(
    .wake, cpu: cpu, at: { now }, event: { .wakeUp(thread: 0, wakerThread: 1) })
  let nowhere = rings.emit(.wake, cpu: processors, at: { now }, event: { eventSample(1) })
  checks.expect(
    mismatched == .invalid && unrepresentable == .invalid && nowhere == .wrongCPU
      && view.head() == position && view.lost == 0,
    "an event of another class, an event with no encoding and an unknown processor record nothing")

  // An interrupt taken inside an emission on the same processor.
  var inner = KernelTraceEmitResult.stored
  let outer = rings.emit(
    .interrupt, cpu: cpu,
    at: {
      now &+= 1
      return now
    },
    event: {
      inner = rings.emit(
        .interrupt, cpu: cpu, at: { now }, event: { .interrupt(number: 9, phase: .entry) })
      return .interrupt(number: 8, phase: .entry)
    })
  var interrupted = false
  if let record = traceRecord(view, at: position), let event = KernelEvent(record) {
    interrupted = event == .interrupt(number: 8, phase: .entry)
  }
  position &+= 1
  checks.expect(
    outer == .stored && inner == .reentered && interrupted && view.head() == position
      && view.lost == 1,
    "an emission that interrupts another on the same ring is counted lost and leaves the ring whole")

  // Every processor writes its ring while another processor reads it.
  let tallies = UnsafeMutablePointer<RingTally>.allocate(capacity: actors)
  defer { tallies.deallocate() }
  let count = capacity &* 8
  let ticks = Ticks(after: now)
  defer { ticks.free() }
  exchange(rings, actors: actors, count: count, tallies: tallies) { ticks.next() }
  var whole = true
  var counted = true
  index = 0
  while index < actors {
    let tally = tallies[index]
    if tally.faults != 0 || tally.taken != tally.start &+ count { whole = false }
    if let other = traceView(rings, UInt64(index)) {
      if other.head() != tally.start &+ count { whole = false }
      if other.lost != tally.lostBefore &+ tally.full { counted = false }
    } else {
      whole = false
    }
    index &+= 1
  }
  checks.expect(
    whole,
    "every processor's events reach a reader on another processor complete, in order and on its own ring")
  checks.expect(counted, "each ring counts exactly the events its processor could not record")

  // A ring the service stopped reading.
  position = view.head()
  let lost = view.lost
  var filled = true
  var written: UInt64 = 0
  while written < capacity {
    let result = rings.emit(
      .fence, cpu: cpu, at: { ticks.next() },
      event: { .fenceSignal(fence: written &+ 1, status: 0) })
    if result != .stored { filled = false }
    written &+= 1
  }
  let dropped = rings.emit(
    .fence, cpu: cpu, at: { ticks.next() },
    event: { .fenceSignal(fence: capacity &+ 1, status: 0) })
  var oldest = false
  if let record = traceRecord(view, at: position), let event = KernelEvent(record) {
    oldest = event == .fenceSignal(fence: 1, status: 0)
  }
  checks.expect(
    filled && dropped == .full && view.head() == position &+ capacity && view.lost == lost &+ 1
      && oldest,
    "a full ring drops the new event, counts it and overwrites nothing the service has not read")
  view.releaseTail(position &+ 1)
  let resumed = rings.emit(
    .fence, cpu: cpu, at: { ticks.next() },
    event: { .fenceSignal(fence: capacity &+ 2, status: 0) })
  checks.expect(
    resumed == .stored && view.head() == position &+ capacity &+ 1,
    "the ring records again once the service gives a slot back")

  // A tail no reader could have reached.
  position = view.head()
  view.releaseTail(position &+ 1)
  let ahead = rings.emit(.fence, cpu: cpu, at: { ticks.next() }, event: { eventSample(7) })
  view.releaseTail(.max)
  let wild = rings.emit(.fence, cpu: cpu, at: { ticks.next() }, event: { eventSample(7) })
  view.releaseTail(position)
  let sane = rings.emit(.fence, cpu: cpu, at: { ticks.next() }, event: { eventSample(7) })
  checks.expect(
    ahead == .full && wild == .full && sane == .stored && view.head() == position &+ 1,
    "a tail beyond what was published makes the ring full instead of moving the writer")

  var isolated = true
  index = 0
  while index < actors &- 1 {
    if let other = traceView(rings, UInt64(index)) {
      if other.head() != tallies[index].start &+ count { isolated = false }
    } else {
      isolated = false
    }
    index &+= 1
  }
  checks.expect(isolated, "what one processor's ring went through changed no other ring")
  checks.expect(pages.guardsIntact, "nothing was written outside the storage of the rings")

  checks.completeSegment(0)
}

/// A clock for cases that are not about the clock: each reading, on any
/// processor, is later than every reading before it.
private struct Ticks {
  private let word: UnsafeMutablePointer<Atomic<UInt64>>

  init(after instant: UInt64) {
    word = .allocate(capacity: 1)
    word.initialize(to: Atomic<UInt64>(instant))
  }

  func next() -> UInt64 { word.pointee.wrappingAdd(1, ordering: .sequentiallyConsistent).newValue }

  func free() {
    word.deinitialize(count: 1)
    word.deallocate()
  }
}

// MARK: - trace.monotonic

private func monotonicTimes(_ checks: inout Observations, actors: Int) {
  guard guestLowPowerPrepare() else {
    checks.fail("the machine has a Monotonic clock the trace can read")
    return
  }
  let processors = UInt64(actors)
  guard let capacity = smallestRing(KernelTraceRingLayout.validCapacity),
    let bytes = KernelTraceRings.storageBytes(cpus: processors, capacity: capacity)
  else {
    checks.fail("the kernel sizes a trace ring for each processor of the machine")
    return
  }
  let pages = Pages(bytes)
  defer { pages.free() }
  guard let rings = KernelTraceRings(storage: pages.body, cpus: processors, capacity: capacity),
    rings.gate.set(.contextSwitch, enabled: true), rings.gate.set(.wake, enabled: true)
  else {
    checks.fail("the kernel builds a trace ring for each processor in storage reserved at boot")
    return
  }

  // Every processor stamps its events from the machine's clock.
  let tallies = UnsafeMutablePointer<RingTally>.allocate(capacity: actors)
  defer { tallies.deallocate() }
  let count = capacity &* 4
  let before = guestBootNanoseconds()
  exchange(rings, actors: actors, count: count, tallies: tallies) { guestBootNanoseconds() }
  let after = guestBootNanoseconds()
  var ordered = true
  var bounded = true
  var index = 0
  while index < actors {
    let tally = tallies[index]
    if tally.faults != 0 || tally.taken != tally.start &+ count { ordered = false }
    if tally.first < before || tally.last > after || tally.last < tally.first { bounded = false }
    index &+= 1
  }
  checks.expect(
    ordered, "on every processor's ring the instants of successive events never go backwards")
  checks.expect(
    bounded && after > before,
    "every event carries a Monotonic instant between the clock readings around its emission")

  // A reading older than the ring's newest record.
  let cpu = processors &- 1
  guard let view = traceView(rings, cpu) else {
    checks.fail("the trace service maps the ring")
    return
  }
  var position = view.head()
  view.releaseTail(position)
  let newest = guestBootNanoseconds()
  let fresh = rings.emit(.wake, cpu: cpu, at: { newest }, event: { eventSample(1) })
  let stale = rings.emit(.wake, cpu: cpu, at: { newest &- 1 }, event: { eventSample(1) })
  let ancient = rings.emit(.wake, cpu: cpu, at: { 0 }, event: { eventSample(1) })
  var clamped = fresh == .stored && stale == .stored && ancient == .stored
  var offset: UInt64 = 0
  while offset < 3 {
    if let record = traceRecord(view, at: position &+ offset) {
      if record.monotonicNanos != newest { clamped = false }
    } else {
      clamped = false
    }
    offset &+= 1
  }
  checks.expect(
    clamped,
    "an event whose clock reading is older than the ring's newest record is recorded at that record's instant")
  position &+= 3
  view.releaseTail(position)

  // One event at a time, on one processor after another.
  var sequential = true
  var previous = newest
  var round = 0
  while round < actors &* 4 {
    let turn = round % actors
    guestConcurrently(actors: actors) { actor in
      if actor == turn {
        _ = rings.emit(
          .wake, cpu: UInt64(actor), at: { guestBootNanoseconds() }, event: { eventSample(1) })
      }
    }
    if let ring = traceView(rings, UInt64(turn)), ring.head() != 0,
      let record = traceRecord(ring, at: ring.head() &- 1)
    {
      if record.monotonicNanos < previous { sequential = false }
      previous = record.monotonicNanos
      ring.releaseTail(ring.head())
    } else {
      sequential = false
    }
    round &+= 1
  }
  checks.expect(
    sequential && previous <= guestBootNanoseconds(),
    "events emitted one after another on different processors carry instants in that order")

  // The producer of one ring, without the ring's clamp.
  guard var producer = KernelTraceProducer(cpu: 0, capacity: capacity) else {
    checks.fail("the kernel builds a ring producer")
    return
  }
  var writes: UInt64 = 0
  let instant = guestBootNanoseconds()
  func record(_ producer: inout KernelTraceProducer, _ at: UInt64) -> KernelTraceWriteResult {
    producer.record(
      currentCpu: 0, TraceRecord(monotonicNanos: at, kind: .wake, subject: 1, value: 0),
      consumed: 0, store: { _, _ in writes &+= 1 }, releaseHead: { _ in })
  }
  let first = record(&producer, instant)
  let earlier = record(&producer, instant &- 1)
  let refusedWrites = writes
  let refusedNewest = producer.newestMonotonicNanos
  let same = record(&producer, instant)
  let later = record(&producer, instant &+ 1)
  checks.expect(
    first == .stored && earlier == .nonMonotonic && refusedWrites == 1 && refusedNewest == instant
      && same == .stored && later == .stored && producer.produced == 3
      && producer.newestMonotonicNanos == instant &+ 1,
    "a ring producer refuses a record older than its newest and stores nothing for it")
  checks.expect(pages.guardsIntact, "nothing was written outside the storage of the rings")

  checks.completeSegment(0)
}

// MARK: - trace.user-ring

/// One thread's user trace ring as LibTessera holds it: the producer, the
/// ring's memory and the two shared cursors.
private struct UserRing: ~Copyable {
  var producer: UserTraceProducer
  let memory: UnsafeMutableRawBufferPointer
  let capacity: UInt64
  var head: UInt64 = 0
  var tail: UInt64 = 0

  init?(thread: UInt64, capacity: UInt64) {
    guard let producer = UserTraceProducer(thread: thread, capacity: capacity) else { return nil }
    self.producer = producer
    self.capacity = capacity
    memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(capacity &* UserTraceLayout.recordBytes), alignment: 64)
    memory.initializeMemory(as: UInt8.self, repeating: 0)
  }

  func free() { memory.deallocate() }

  func byte(_ position: UInt64, _ index: UInt64) -> UInt8 {
    memory[Int((position & (capacity &- 1)) &* UserTraceLayout.recordBytes &+ index)]
  }

  func parsed(_ position: UInt64) -> UserTraceRecordHeader? {
    parseUserTraceRecord { byte(position, $0) }
  }

  /// A write by `thread` whose category, name and arguments are `category`
  /// bytes, `name` bytes and `arguments` bytes of a pattern.
  mutating func write(
    enabled: Bool = true, thread: UInt64, at instant: UInt64, _ kind: UserTraceKind,
    value: UInt64 = 0, phase: UInt8 = 0, category: UInt64, name: UInt64, arguments: UInt64 = 0
  ) -> UserTraceWriteResult {
    let memory = memory
    let tail = tail
    var published = head
    let result = producer.write(
      enabled: enabled, currentThread: thread, { instant }, kind, value, phase,
      category, { categoryByte($0) }, name, { nameByte($0) }, arguments, { argumentByte($0) },
      tail: { tail },
      writeByte: { slot, index, byte in
        memory[Int(slot &* UserTraceLayout.recordBytes &+ index)] = byte
      },
      publish: { published = $0 })
    head = published
    return result
  }

  /// Whether the record at `position` holds exactly the pattern bytes of a
  /// write with these lengths.
  func holds(_ position: UInt64, _ header: UserTraceRecordHeader) -> Bool {
    var index: UInt64 = 0
    while index < header.categoryBytes {
      if byte(position, header.categoryOffset &+ index) != categoryByte(index) { return false }
      index &+= 1
    }
    index = 0
    while index < header.nameBytes {
      if byte(position, header.nameOffset &+ index) != nameByte(index) { return false }
      index &+= 1
    }
    index = 0
    while index < header.argsBytes {
      if byte(position, header.argsOffset &+ index) != argumentByte(index) { return false }
      index &+= 1
    }
    return true
  }
}

// Pattern bytes are never zero, so a byte left from an older record cannot
// pass for padding.
private func categoryByte(_ index: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: index % 26) &+ 97 }
private func nameByte(_ index: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: index % 26) &+ 65 }
private func argumentByte(_ index: UInt64) -> UInt8 { UInt8(truncatingIfNeeded: index % 127) &+ 128 }

private func userRing(_ checks: inout Observations, actors: Int) {
  guard let capacity = smallestRing(KernelTraceRingLayout.validCapacity),
    var ring = UserRing(thread: 7, capacity: capacity)
  else {
    checks.fail("a thread has a user trace ring")
    return
  }
  defer { ring.free() }

  // A disabled category, and a write from a thread that is not the ring's.
  var evaluated = false
  let disabled = ring.producer.write(
    enabled: false, currentThread: 7,
    {
      evaluated = true
      return 1
    }, .instant, 0, 0,
    4, {
      evaluated = true
      return categoryByte($0)
    },
    4, {
      evaluated = true
      return nameByte($0)
    },
    0, { _ in 0 },
    tail: {
      evaluated = true
      return 0
    }, writeByte: { _, _, _ in evaluated = true }, publish: { _ in evaluated = true })
  checks.expect(
    disabled == .disabled && !evaluated && ring.producer.produced == 0,
    "a disabled category reads no clock, evaluates no content and touches no ring")
  let foreign = ring.producer.write(
    enabled: true, currentThread: 8,
    {
      evaluated = true
      return 1
    }, .instant, 0, 0,
    4, {
      evaluated = true
      return categoryByte($0)
    },
    4, {
      evaluated = true
      return nameByte($0)
    },
    0, { _ in 0 },
    tail: {
      evaluated = true
      return 0
    }, writeByte: { _, _, _ in evaluated = true }, publish: { _ in evaluated = true })
  checks.expect(
    foreign == .wrongThread && !evaluated && ring.producer.produced == 0,
    "a thread cannot write another thread's ring")

  // Each LibTessera trace operation, read back as the trace service reads it.
  let room =
    UserTraceLayout.recordBytes &- UserTraceLayout.payloadBase &- UserTraceLayout.maxCategory
    &- UserTraceLayout.maxName
  let begin = ring.write(
    thread: 7, at: 100, .begin, category: UserTraceLayout.maxCategory,
    name: UserTraceLayout.maxName, arguments: room)
  let counter = ring.write(thread: 7, at: 101, .counter, value: .max, category: 3, name: 5)
  let flow = ring.write(thread: 7, at: 102, .flow, value: 0x77, phase: 2, category: 3, name: 5)
  let instant = ring.write(thread: 7, at: 103, .instant, category: 1, name: 1, arguments: 9)
  let end = ring.write(thread: 7, at: 104, .end, category: 3, name: 0)
  checks.expect(
    begin == .stored && counter == .stored && flow == .stored && instant == .stored
      && end == .stored && ring.head == 5 && ring.producer.produced == 5,
    "begin, counter, flow, instant and end events are each published on the thread's ring")
  var readBack = true
  if let header = ring.parsed(0) {
    if header.kind != .begin || header.monotonicNanos != 100 || header.value != 0
      || header.categoryBytes != UserTraceLayout.maxCategory
      || header.nameBytes != UserTraceLayout.maxName || header.argsBytes != room
      || !ring.holds(0, header)
    {
      readBack = false
    }
  } else {
    readBack = false
  }
  if let header = ring.parsed(1) {
    if header.kind != .counter || header.monotonicNanos != 101 || header.value != .max
      || header.argsBytes != 0 || !ring.holds(1, header)
    {
      readBack = false
    }
  } else {
    readBack = false
  }
  if let header = ring.parsed(2) {
    if header.kind != .flow || header.value != 0x77 || header.phase != 2 || !ring.holds(2, header) {
      readBack = false
    }
  } else {
    readBack = false
  }
  if let header = ring.parsed(3) {
    if header.kind != .instant || header.argsBytes != 9 || !ring.holds(3, header) {
      readBack = false
    }
  } else {
    readBack = false
  }
  if let header = ring.parsed(4) {
    if header.kind != .end || header.nameBytes != 0 || header.monotonicNanos != 104
      || !ring.holds(4, header)
    {
      readBack = false
    }
  } else {
    readBack = false
  }
  checks.expect(
    readBack,
    "the trace service reads back each event's kind, instant, value, category, name and arguments")

  // Shapes no trace operation produces.
  let produced = ring.producer.produced
  var shaped = true
  if ring.write(thread: 7, at: 105, .end, category: 3, name: 1) != .invalid { shaped = false }
  if ring.write(thread: 7, at: 105, .end, value: 1, category: 3, name: 0) != .invalid {
    shaped = false
  }
  if ring.write(thread: 7, at: 105, .counter, category: 3, name: 1, arguments: 1) != .invalid {
    shaped = false
  }
  if ring.write(thread: 7, at: 105, .flow, phase: 3, category: 3, name: 1) != .invalid {
    shaped = false
  }
  if ring.write(thread: 7, at: 105, .begin, value: 1, category: 3, name: 1) != .invalid {
    shaped = false
  }
  if ring.write(thread: 7, at: 105, .instant, category: 0, name: 1) != .invalid { shaped = false }
  if ring.write(thread: 7, at: 105, .instant, category: 3, name: 0) != .invalid { shaped = false }
  if ring.write(
    thread: 7, at: 105, .instant, category: UserTraceLayout.maxCategory &+ 1, name: 1) != .invalid
  {
    shaped = false
  }
  if ring.write(
    thread: 7, at: 105, .instant, category: 1, name: UserTraceLayout.maxName &+ 1) != .invalid
  {
    shaped = false
  }
  if ring.write(
    thread: 7, at: 105, .begin, category: UserTraceLayout.maxCategory,
    name: UserTraceLayout.maxName, arguments: room &+ 1) != .invalid
  {
    shaped = false
  }
  checks.expect(
    shaped && ring.producer.produced == produced && ring.head == produced
      && ring.producer.dropped == 0,
    "an event that is not the shape of a trace operation is refused and takes no slot")

  // Fill the ring with the largest record, then stop reading.
  var filled = true
  while ring.head < capacity {
    if ring.write(
      thread: 7, at: 200 &+ ring.head, .begin, category: UserTraceLayout.maxCategory,
      name: UserTraceLayout.maxName, arguments: room) != .stored
    {
      filled = false
      break
    }
  }
  let overflow = ring.write(thread: 7, at: 300, .end, category: 1, name: 0)
  var kept = false
  if let header = ring.parsed(0) { kept = header.kind == .begin && header.monotonicNanos == 100 }
  checks.expect(
    filled && overflow == .full && ring.producer.dropped == 1 && ring.head == capacity && kept,
    "a full ring drops the new event, counts it and keeps the oldest unread record")
  let fullProduced = ring.producer.produced
  let disabledFull = ring.write(enabled: false, thread: 7, at: 300, .end, category: 1, name: 0)
  let invalidFull = ring.write(thread: 7, at: 300, .end, category: 1, name: 1)
  checks.expect(
    disabledFull == .disabled && invalidFull == .invalid && ring.producer.produced == fullProduced
      && ring.head == capacity && ring.producer.dropped == 1,
    "a full ring still counts neither a disabled event nor malformed input as loss")
  ring.tail = capacity &+ 1
  let ahead = ring.write(thread: 7, at: 300, .end, category: 1, name: 0)
  checks.expect(
    ahead == .full && ring.head == capacity,
    "a tail beyond what was published makes the ring full instead of moving the writer")

  // A short record in a slot that held the largest one.
  ring.tail = capacity
  let reused = ring.write(thread: 7, at: 301, .end, category: 1, name: 0)
  var clean = reused == .stored
  if let header = ring.parsed(capacity) {
    if header.kind != .end || header.monotonicNanos != 301 { clean = false }
    var index = UserTraceLayout.payloadBase &+ 1
    while index < UserTraceLayout.recordBytes {
      if ring.byte(capacity, index) != 0 { clean = false }
      index &+= 1
    }
  } else {
    clean = false
  }
  checks.expect(clean, "a reused slot carries nothing of the record it held before")

  // One ring per thread, each written by its thread on its own processor.
  let threads = UnsafeMutablePointer<UserRing>.allocate(capacity: actors)
  var made = 0
  while made < actors {
    guard let thread = UserRing(thread: UInt64(made) &+ 100, capacity: capacity) else { break }
    (threads + made).initialize(to: thread)
    made &+= 1
  }
  if made == actors {
    let results = UnsafeMutablePointer<Bool>.allocate(capacity: actors)
    guestConcurrently(actors: actors) { actor in
      var good = true
      var sequence: UInt64 = 0
      while sequence < capacity {
        if threads[actor].write(
          thread: UInt64(actor) &+ 100, at: sequence &+ 1, .counter, value: sequence,
          category: UInt64(actor) &+ 1, name: 2) != .stored
        {
          good = false
        }
        // The neighbour's thread cannot reach this ring.
        if threads[actor].write(
          thread: UInt64(actor &+ actors) &+ 100, at: 0, .counter, value: sequence,
          category: 1, name: 2) != .wrongThread
        {
          good = false
        }
        sequence &+= 1
      }
      results[actor] = good
    }
    var separate = true
    var index = 0
    while index < actors {
      if !results[index] || threads[index].head != capacity { separate = false }
      var position: UInt64 = 0
      var last: UInt64 = 0
      while position < capacity {
        if let header = threads[index].parsed(position), header.kind == .counter,
          header.value == position, header.categoryBytes == UInt64(index) &+ 1,
          header.monotonicNanos > last
        {
          last = header.monotonicNanos
        } else {
          separate = false
        }
        position &+= 1
      }
      index &+= 1
    }
    results.deallocate()
    checks.expect(
      separate,
      "threads on different processors each fill their own ring, complete and in order")
  } else {
    checks.fail("every thread has a user trace ring")
  }
  while made > 0 {
    made &-= 1
    threads[made].free()
    (threads + made).deinitialize(count: 1)
  }
  threads.deallocate()

  checks.completeSegment(0)
}

// MARK: - trace.log-filter-ring

private let logMessageBytes: UInt64 = 12

/// Byte `index` of the message processor `actor` logs as its `sequence`th.
private func logByte(_ actor: UInt64, _ sequence: UInt64, _ index: UInt64) -> UInt8 {
  switch index {
  case 0: return UInt8(truncatingIfNeeded: actor)
  case 1, 2, 3, 4: return UInt8(truncatingIfNeeded: sequence >> ((index &- 1) &* 8))
  default: return UInt8(truncatingIfNeeded: index) &+ 0x40
  }
}

private struct LogTally {
  var stored: UInt64 = 0
  var lost: UInt64 = 0
  var read: UInt64 = 0
  var faults: UInt64 = 0
}

private func logFilterAndRing(_ checks: inout Observations, actors: Int) {
  guard let capacity = smallestRing(KernelLogRingLayout.validCapacity),
    let bytes = KernelLog.storageBytes(capacity: capacity)
  else {
    checks.fail("the kernel sizes its log ring")
    return
  }
  let pages = Pages(bytes)
  defer { pages.free() }
  guard
    let log = KernelLog(
      storage: pages.body, capacity: capacity, filter: KernelLogFilter(defaultLevel: .notice)),
    let view = KernelLogRingView(mapping: log.ringRegion),
    var drain = KernelLogDrain(capacity: capacity)
  else {
    checks.fail("the kernel builds its log ring in storage reserved at boot and the logger maps it")
    return
  }
  var now: UInt64 = 5_000

  // The boot log list: a level threshold for every category.
  var evaluated = false
  let quiet = log.log(
    .sched, .info, cpu: 0,
    at: {
      evaluated = true
      return now
    }, length: logMessageBytes,
    byte: {
      evaluated = true
      return logByte(0, 0, $0)
    })
  checks.expect(
    quiet == .filtered && !evaluated && view.head() == 0 && view.lost == 0
      && !log.records(.sched, .info),
    "an entry the log list disables reads no clock, evaluates no message and takes no slot")
  let loud = log.log(
    .sched, .notice, cpu: 0,
    at: {
      now &+= 1
      return now
    }, length: logMessageBytes, byte: { logByte(0, 1, $0) })
  var delivered = false
  let taken = drain.step(
    head: view.head(), copyByte: { view.copyByte($0, $1) },
    sink: { (entry: borrowing KernelLogEntry) -> Bool in
      let category = entry.category
      let level = entry.level
      let truncated = entry.truncated
      let length = UInt64(entry.length)
      let instant = entry.monotonicNanos
      var same = category == .sched && level == .notice && !truncated
        && length == logMessageBytes && instant == now
      var index: UInt64 = 0
      while index < logMessageBytes {
        if entry.bytes[Int(index)] != logByte(0, 1, index) { same = false }
        index &+= 1
      }
      delivered = same
      return true
    }, releaseTail: { view.releaseTail($0) })
  let nothing = drain.step(
    head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: { _ in false },
    releaseTail: { view.releaseTail($0) })
  checks.expect(
    loud == .stored && taken == .progress && delivered && nothing == .empty,
    "an entry at the list's level reaches the logger through the ring with its category, level, instant and message")

  // An ordered log list: the first entry naming a category and level decides.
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
    checks.fail("the kernel accepts a log list for its subsystem")
    return
  }
  checks.expect(
    misnamed == nil && unreadable == nil,
    "a log list for another subsystem, or one with an unreadable entry, is refused whole")
  let installed = log.install(list, cpu: 0)
  func plain(_ category: KernelCategory, _ level: KernelLogLevel) -> KernelLogWriteResult {
    log.log(
      category, level, cpu: 0,
      at: {
        now &+= 1
        return now
      }, length: logMessageBytes, byte: { logByte(0, 2, $0) })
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
  let unlisted =
    plain(.sched, .notice) == .filtered && plain(.vm, .notice) == .filtered
    && plain(.ipc, .fault) == .filtered && plain(.ipc, .error) == .stored
    && take(&drain, 1, .ipc)
  checks.expect(
    installed && firstWins,
    "the first entry of a log list naming a category and level decides it, whatever follows")
  checks.expect(
    unlisted,
    "a category and level the list does not name is not recorded")

  // A sampled entry.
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
  checks.expect(
    firstSampled && sampled == occurrences / KernelLogSampling.interval
      && take(&drain, sampled, .net),
    "a sampled entry is recorded once per sampling interval, starting with its first occurrence")

  // A threshold set for one category.
  var thresholds = KernelLogFilter(defaultLevel: .notice)
  thresholds.set(.vm, minimum: nil)
  thresholds.set(.gpu, minimum: .trace)
  let replaced = log.install(thresholds, cpu: 0)
  let silenced =
    plain(.vm, .fault) == .filtered && plain(.gpu, .trace) == .stored && take(&drain, 1, .gpu)
    && plain(.sched, .info) == .filtered && plain(.sched, .fault) == .stored
    && take(&drain, 1, .sched)
  checks.expect(
    replaced && silenced,
    "a newly installed list decides every later entry, category by category")

  // A message longer than a record.
  let long = log.log(
    .panic, .fault, cpu: 0, at: { now }, length: KernelLogWireLayout.payloadBytes &+ 40,
    byte: { UInt8(truncatingIfNeeded: $0 % 200) &+ 1 })
  var cut = false
  let longTaken = drain.step(
    head: view.head(), copyByte: { view.copyByte($0, $1) },
    sink: { (entry: borrowing KernelLogEntry) -> Bool in
      let truncated = entry.truncated
      let length = UInt64(entry.length)
      var same = truncated && length == KernelLogWireLayout.payloadBytes
      var index: UInt64 = 0
      while index < KernelLogWireLayout.payloadBytes {
        if entry.bytes[Int(index)] != UInt8(truncatingIfNeeded: index % 200) &+ 1 { same = false }
        index &+= 1
      }
      cut = same
      return true
    }, releaseTail: { view.releaseTail($0) })
  checks.expect(
    long == .stored && longTaken == .progress && cut,
    "a message longer than a record is cut to the record and marked as cut")

  // A logger that cannot take an entry, and a ring that is not a log ring.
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
  let region = log.ringRegion
  region[slot] ^= 0xff
  let corrupt = drain.step(
    head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: { _ in true },
    releaseTail: { view.releaseTail($0) })
  region[slot] ^= 0xff
  let retried = drain.step(
    head: view.head(), copyByte: { view.copyByte($0, $1) }, sink: { _ in true },
    releaseTail: { view.releaseTail($0) })
  checks.expect(
    held == .stored && pressed == .backpressure && afterPressure == before,
    "an entry the logger could not deliver stays in the ring")
  checks.expect(
    impossible == .invalid && backwards == .invalid && corrupt == .invalid
      && retried == .progress && drain.consumed == before &+ 1,
    "the logger skips nothing when the head or a record is not what the kernel publishes")
  region[0] ^= 0xff
  let unmapped = KernelLogRingView(mapping: region) == nil
  region[0] ^= 0xff
  checks.expect(
    unmapped && KernelLogRingView(mapping: region) != nil,
    "the logger refuses a mapping that does not start with a log ring header")

  // A ring the logger stopped reading.
  let lost = view.lost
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
  checks.expect(
    filled && dropped == .full && ahead == .full && view.head() == position &+ capacity
      && view.lost == lost &+ 2,
    "a full ring, or a tail beyond what was published, loses the new entry and counts it")
  checks.expect(
    take(&drain, capacity, .sched), "every entry of the full ring is still there for the logger")

  // Every processor logs at once while the logger drains.
  let tallies = UnsafeMutablePointer<LogTally>.allocate(capacity: actors)
  defer { tallies.deallocate() }
  var index = 0
  while index < actors {
    tallies[index] = LogTally()
    index &+= 1
  }
  let stop = UnsafeMutablePointer<Atomic<Bool>>.allocate(capacity: 1)
  stop.initialize(to: Atomic<Bool>(false))
  let each = capacity &* 2
  let lostBefore = view.lost
  let headBefore = view.head()
  let reader = UnsafeMutablePointer<KernelLogDrain>.allocate(capacity: 1)
  reader.initialize(to: drain)
  guestConcurrently(actors: actors) { actor in
    let me = UInt64(actor)
    var stored: UInt64 = 0
    var lostHere: UInt64 = 0
    var read: UInt64 = 0
    var faults: UInt64 = 0
    let goal = each &* UInt64(actors)
    while (stored < each || (actor == 0 && read < goal)) && faults == 0
      && !stop.pointee.load(ordering: .acquiring)
    {
      var moved = false
      if stored < each {
        let sequence = stored
        let result = log.log(
          .sched, .error, cpu: me, at: { sequence &+ 1 }, length: logMessageBytes,
          byte: { logByte(me, sequence, $0) })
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
          let step = reader.pointee.step(
            head: view.head(), copyByte: { view.copyByte($0, $1) },
            sink: { (entry: borrowing KernelLogEntry) -> Bool in
              let from = Int(entry.bytes[0])
              guard from < actors, UInt64(entry.length) == logMessageBytes else {
                faults &+= 1
                return true
              }
              let expected = tallies[from].read
              var index: UInt64 = 0
              while index < logMessageBytes {
                if entry.bytes[Int(index)] != logByte(UInt64(from), expected, index) {
                  faults &+= 1
                  break
                }
                index &+= 1
              }
              tallies[from].read = expected &+ 1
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
      if !moved { guestRelax() }
    }
    if faults != 0 { stop.pointee.store(true, ordering: .releasing) }
    tallies[actor].stored = stored
    tallies[actor].lost = lostHere
    tallies[actor].faults = faults
  }
  drain = reader.move()
  reader.deallocate()
  stop.deinitialize(count: 1)
  stop.deallocate()
  var complete = true
  var losses: UInt64 = 0
  index = 0
  while index < actors {
    let tally = tallies[index]
    if tally.faults != 0 || tally.stored != each || tally.read != each { complete = false }
    losses &+= tally.lost
    index &+= 1
  }
  checks.expect(
    complete && view.head() == headBefore &+ each &* UInt64(actors)
      && drain.consumed == view.head(),
    "entries logged by every processor at once reach the logger whole, each processor's in order")
  checks.expect(
    view.lost == lostBefore &+ losses,
    "the ring counts exactly the entries a processor could not write")
  checks.expect(pages.guardsIntact, "nothing was written outside the storage of the log")

  checks.completeSegment(0)
}

// MARK: - trace.counters-ownership

/// A counter unit as a session programs it: which target it counts and what
/// it has counted.
private struct CounterUnit {
  var target: UInt64 = 0
  var count: UInt64 = 0
  var programs = 0
  var reads = 0
  var releases = 0
}

private func countersOwnership(_ checks: inout Observations) {
  let owner: UInt64 = 0x51
  let stranger: UInt64 = 0x52
  let thread: UInt64 = 0x1_0000_0061

  // Who may count what.
  checks.expect(
    counterAccess(.thread, owner, owner, false) && counterAccess(.process, owner, owner, false),
    "a thread's or process's counters are open to its owner")
  checks.expect(
    !counterAccess(.thread, owner, stranger, false) && !counterAccess(.process, owner, stranger, false)
      && !counterAccess(.thread, owner, stranger, true)
      && !counterAccess(.process, owner, stranger, true)
      && !counterAccess(.thread, 0, 0, true),
    "nobody else reaches them, with the Debug resource or without")
  checks.expect(
    counterAccess(.system, owner, stranger, true) && !counterAccess(.system, owner, owner, false),
    "system-wide counters take the Debug resource and nothing else")

  checks.expect(
    PerformanceSession(target: 0, scope: .thread, owner: owner) == nil
      && PerformanceSession(target: 0, scope: .process, owner: owner) == nil
      && PerformanceSession(target: thread, scope: .thread, owner: 0) == nil,
    "a session names its target and its owner or is not created")

  guard var session = PerformanceSession(target: thread, scope: .thread, owner: owner),
    var system = PerformanceSession(target: 0, scope: .system, owner: owner)
  else {
    checks.fail("an owner creates a thread session and a system-wide session")
    return
  }
  var unit = CounterUnit()

  // A handle that reached someone else.
  let stolenStart = session.start(caller: stranger) { target in
    unit.programs &+= 1
    return target
  }
  checks.expect(
    !stolenStart && unit.programs == 0 && session.hardware == 0 && !session.usable(by: stranger),
    "a session started by anyone but its owner programs no counter")

  let started = session.start(caller: owner) { target in
    unit.programs &+= 1
    unit.target = target
    return 0x900
  }
  let again = session.start(caller: owner) { _ in
    unit.programs &+= 1
    return 0x901
  }
  checks.expect(
    started && !again && unit.programs == 1 && unit.target == thread && session.hardware == 0x900,
    "the owner's start programs one counter for the session's target, once")

  unit.count = 1_000
  let stolenRead = session.read(caller: stranger) { _ in
    unit.reads &+= 1
    return unit.count
  }
  let read = session.read(caller: owner) { hardware in
    unit.reads &+= 1
    return hardware == 0x900 ? unit.count : 0
  }
  checks.expect(
    stolenRead == nil && unit.reads == 1 && read == 1_000,
    "only the owner reads the count, and the counter is not touched for anyone else")

  let stolenStop = session.stop(caller: stranger) { _ in
    unit.releases &+= 1
    return unit.count
  }
  let stopped = session.stop(caller: owner) { hardware in
    unit.releases &+= 1
    return hardware == 0x900 ? unit.count : 0
  }
  let stoppedAgain = session.stop(caller: owner) { _ in
    unit.releases &+= 1
    return unit.count
  }
  let settled = session.read(caller: owner) { _ in
    unit.reads &+= 1
    return 77
  }
  checks.expect(
    !stolenStop && stopped && !stoppedAgain && unit.releases == 1 && session.hardware == 0
      && session.total == 1_000 && settled == 1_000 && unit.reads == 1,
    "the owner's stop releases the counter once and keeps what it counted")

  // A second run adds to the first, and a count never wraps.
  let resumed = session.start(caller: owner) { _ in 0x902 }
  let running = session.read(caller: owner) { _ in 24 }
  let finished = session.stop(caller: owner) { _ in 24 }
  let restarted = session.start(caller: owner) { _ in 0x903 }
  let brimming = session.read(caller: owner) { _ in .max }
  let overflowed = session.stop(caller: owner) { _ in .max }
  checks.expect(
    resumed && running == 1_024 && finished && session.total == .max && restarted
      && brimming == .max && overflowed,
    "successive runs accumulate, and a count that would overflow stays at the largest value")

  // The object goes away while counting.
  let live = session.start(caller: owner) { _ in 0x904 }
  unit.releases = 0
  let closed = session.closeForObjectDestruction { hardware in
    unit.releases &+= 1
    return hardware == 0x904 ? 0 : 1
  }
  let closedAgain = session.closeForObjectDestruction { _ in
    unit.releases &+= 1
    return 0
  }
  let afterClose = session.start(caller: owner) { _ in
    unit.programs &+= 1
    return 0x905
  }
  let readClosed = session.read(caller: owner) { _ in 1 }
  checks.expect(
    live && closed && !closedAgain && unit.releases == 1 && session.closed
      && session.hardware == 0 && !afterClose && readClosed == nil && !session.usable(by: owner),
    "destroying a session releases its counter exactly once and ends every use of it")

  // The system-wide session is its creator's too.
  let systemStolen = system.start(caller: stranger) { _ in 0x910 }
  let systemStarted = system.start(caller: owner) { target in target == 0 ? 0x910 : 0 }
  let systemStopped = system.stop(caller: owner) { _ in 3 }
  let idle = system.closeForObjectDestruction { _ in
    unit.releases &+= 1
    return 0
  }
  checks.expect(
    !systemStolen && systemStarted && systemStopped && system.total == 3 && idle
      && unit.releases == 1,
    "a system-wide session obeys its creator alone, and closing an idle session releases nothing")
  var unavailable = false
  if var third = PerformanceSession(target: thread, scope: .process, owner: owner) {
    let programmed = third.start(caller: owner) { _ in 0 }
    unavailable = !programmed && third.hardware == 0
  }
  checks.expect(unavailable, "a start the processor has no counter for leaves the session stopped")

  checks.completeSegment(0)
}

// MARK: - trace.counter-callchains

private func counterCallChains(_ checks: inout Observations) {
  // A stopped thread's stack: frames of two words, the caller's frame then
  // the return address, at rising addresses.
  let frames = Int(PerformanceSampleLayout.callersPerChain) &+ 40
  let words = frames &* 2 &+ 16
  let stack = UnsafeMutablePointer<UInt64>.allocate(capacity: words)
  defer { stack.deallocate() }
  stack.initialize(repeating: 0, count: words)
  let low = UInt64(UInt(bitPattern: stack))
  let high = low &+ UInt64(words &* 8)
  let text: UInt64 = 0x40_0000
  let textEnd: UInt64 = 0x50_0000
  func frame(_ index: Int) -> UInt64 { low &+ UInt64(index &* 16) }
  func pc(_ index: Int) -> UInt64 { text &+ UInt64(index &* 4) &+ 4 }
  func build() {
    var index = 0
    while index < frames {
      stack[index &* 2] = index &+ 1 < frames ? frame(index &+ 1) : 0
      stack[index &* 2 &+ 1] = pc(index)
      index &+= 1
    }
  }
  func read(_ address: UInt64) -> UInt64 {
    guard address >= low, address <= high &- 8, address & 7 == 0 else { return 0 }
    return stack[Int((address &- low) / 8)]
  }
  func executable(_ address: UInt64) -> Bool { address >= text && address < textEnd }
  let bounds = StackBounds(low: low, high: high)
  let layout = FrameLayout(previous: 0, link: 8)
  /// Walks the chain; true when it yielded exactly the first `expected`
  /// return addresses in order.
  func walks(
    _ expected: Int, limit: UInt64, bounds: StackBounds, layout: FrameLayout,
    first: UInt64, shadow: (UInt64) -> UInt64
  ) -> Bool {
    var seen = 0
    var inOrder = true
    let depth = sampleChain(
      first, bounds, layout, limit, read, executable, shadow,
      { if $0 != pc(seen) { inOrder = false }; seen &+= 1 })
    return inOrder && seen == expected && depth == UInt64(expected)
  }
  build()
  func agreeing(_ depth: UInt64) -> UInt64 { pc(Int(depth)) }
  checks.expect(
    walks(40, limit: 40, bounds: bounds, layout: layout, first: frame(0), shadow: agreeing)
      && walks(1, limit: 1, bounds: bounds, layout: layout, first: frame(0), shadow: agreeing)
      && walks(0, limit: 0, bounds: bounds, layout: layout, first: frame(0), shadow: agreeing),
    "a frame-pointer chain the shadow stack agrees with is sampled caller by caller, up to the limit asked for")
  stack[2 &* 5 &+ 1] = textEnd &+ 8
  let data = walks(5, limit: 40, bounds: bounds, layout: layout, first: frame(0), shadow: agreeing)
  stack[2 &* 5 &+ 1] = 0
  let ended = walks(5, limit: 40, bounds: bounds, layout: layout, first: frame(0), shadow: agreeing)
  build()
  checks.expect(
    data && ended, "the chain ends at a return address that is not code, and at a missing one")
  checks.expect(
    walks(
      7, limit: 40, bounds: bounds, layout: layout, first: frame(0),
      shadow: { $0 == 7 ? pc(8) : pc(Int($0)) }),
    "a return address the shadow stack does not hold ends the chain there")
  stack[2 &* 9] = frame(3)
  let looped = walks(10, limit: 40, bounds: bounds, layout: layout, first: frame(0), shadow: agreeing)
  stack[2 &* 9] = frame(9)
  let stuck = walks(10, limit: 40, bounds: bounds, layout: layout, first: frame(0), shadow: agreeing)
  stack[2 &* 9] = high &+ 16
  let escaped = walks(10, limit: 40, bounds: bounds, layout: layout, first: frame(0), shadow: agreeing)
  stack[2 &* 9] = frame(10) &+ 4
  let unaligned = walks(10, limit: 40, bounds: bounds, layout: layout, first: frame(0), shadow: agreeing)
  build()
  checks.expect(
    looped && stuck && escaped && unaligned,
    "a frame that points backwards, at itself, off the stack or at no frame ends the chain there")
  checks.expect(
    walks(0, limit: 40, bounds: bounds, layout: layout, first: high, shadow: agreeing)
      && walks(0, limit: 40, bounds: bounds, layout: layout, first: low &- 16, shadow: agreeing)
      && walks(
        0, limit: 40, bounds: StackBounds(low: high, high: low), layout: layout, first: frame(0),
        shadow: agreeing)
      && walks(
        0, limit: 40, bounds: bounds, layout: FrameLayout(previous: 8, link: 8), first: frame(0),
        shadow: agreeing)
      && walks(
        0, limit: 40, bounds: bounds, layout: FrameLayout(previous: 0, link: 4), first: frame(0),
        shadow: agreeing),
    "a first frame outside the stack, an empty stack or an impossible frame layout samples nothing")

  // Sample records written through a session.
  let owner: UInt64 = 0x51
  let thread: UInt64 = 0x1_0000_0061
  let capacity = PerformanceSampleLayout.recordBytes
  let record = UnsafeMutablePointer<UInt8>.allocate(capacity: Int(capacity))
  defer { record.deallocate() }
  record.initialize(repeating: 0xEE, count: Int(capacity))
  guard var session = PerformanceSession(target: thread, scope: .thread, owner: owner) else {
    checks.fail("an owner creates a thread session")
    return
  }
  var stepped = 0
  /// One sample of the stack above through `session`: its length, or nil.
  func sample(
    _ session: borrowing PerformanceSession, caller: UInt64, target: UInt64,
    backend: PerformanceSampleBackend, capabilities: PerformanceSamplingCapabilities,
    shadows: UInt64, room: UInt64
  ) -> UInt64? {
    writePerformanceSessionSample(
      session, caller: caller, monotonicNanos: 0x1122_3344_5566, target: target,
      targetInScope: { scope, sessionTarget, sampled in
        scope == .thread && sessionTarget == sampled
      },
      backend: backend, capabilities: capabilities, firstFrame: frame(0),
      frameStep: { at in
        stepped &+= 1
        let next = read(at)
        let address = read(at &+ 8)
        return address == 0 ? nil : (next: next, pc: address)
      },
      shadowPC: { index in
        stepped &+= 1
        return index < shadows ? pc(Int(index)) : nil
      },
      capacity: room,
      write: { index, byte in
        guard index < capacity else { return false }
        record[Int(index)] = byte
        return true
      })
  }
  let frameOnly = PerformanceSamplingCapabilities(framePointer: true, shadowStack: true)
  let idle = sample(
    session, caller: owner, target: thread, backend: .framePointer, capabilities: frameOnly,
    shadows: 3, room: capacity)
  checks.expect(
    idle == nil && stepped == 0,
    "a session that is not counting takes no sample and walks no stack")
  _ = session.start(caller: owner) { _ in 0x900 }
  let stranger = sample(
    session, caller: 0x52, target: thread, backend: .framePointer, capabilities: frameOnly,
    shadows: 3, room: capacity)
  let elsewhere = sample(
    session, caller: owner, target: thread &+ 1, backend: .framePointer, capabilities: frameOnly,
    shadows: 3, room: capacity)
  checks.expect(
    stranger == nil && elsewhere == nil && stepped == 0,
    "nobody but the owner samples, and no thread outside the session is sampled or walked")
  let statistical = PerformanceSamplingCapabilities(framePointer: true, armSPE: true)
  let bypassed = sample(
    session, caller: owner, target: thread, backend: .framePointer, capabilities: statistical,
    shadows: 3, room: capacity)
  let conflicting = preferredPerformanceSampleBackend(
    PerformanceSamplingCapabilities(framePointer: true, intelPEBS: true, amdIBS: true))
  checks.expect(
    bypassed == nil && stepped == 0
      && preferredPerformanceSampleBackend(statistical) == .armSPE
      && preferredPerformanceSampleBackend(PerformanceSamplingCapabilities(intelPEBS: true))
        == .intelPEBS
      && preferredPerformanceSampleBackend(PerformanceSamplingCapabilities(amdIBS: true)) == .amdIBS
      && preferredPerformanceSampleBackend(frameOnly) == .framePointer
      && preferredPerformanceSampleBackend(PerformanceSamplingCapabilities(shadowStack: true))
        == .shadowStack
      && conflicting == nil
      && preferredPerformanceSampleBackend(PerformanceSamplingCapabilities()) == nil,
    "a statistical profiling extension is the sampling source where the processor has one")
  let small = sample(
    session, caller: owner, target: thread, backend: .framePointer, capabilities: frameOnly,
    shadows: 3, room: capacity &- 1)
  checks.expect(small == nil, "a sample is not written into room smaller than a full record")

  // Truncate the chain so it is shorter than the record's bound.
  stack[2 &* 6] = 0
  stepped = 0
  let short = sample(
    session, caller: owner, target: thread, backend: .framePointer, capabilities: frameOnly,
    shadows: 3, room: capacity)
  var faithful = false
  if let length = short, let header = parsePerformanceSample(length, { record[Int($0)] }) {
    faithful = header.backend == .framePointer && header.target == thread
      && header.monotonicNanos == 0x1122_3344_5566 && header.frameCount == 7
      && header.shadowCount == 3 && header.recordBytes == length
    var index: UInt64 = 0
    while index < header.frameCount {
      if word(record, header.frameOffset &+ index &* 8) != pc(Int(index)) { faithful = false }
      index &+= 1
    }
    index = 0
    while index < header.shadowCount {
      if word(record, header.shadowOffset &+ index &* 8) != pc(Int(index)) { faithful = false }
      index &+= 1
    }
    // Nothing follows the record's last return address.
    if length < capacity && record[Int(length)] != 0xEE { faithful = false }
    // A record cut short or padded is not a sample.
    if parsePerformanceSample(length &- 8, { record[Int($0)] }) != nil
      || parsePerformanceSample(length &+ 8, { record[Int($0)] }) != nil
    {
      faithful = false
    }
  }
  checks.expect(
    faithful,
    "a sample holds the frame-pointer chain and the shadow stack of its thread, return address by return address, and nothing else")

  // A chain longer than a record holds.
  build()
  let deep = sample(
    session, caller: owner, target: thread, backend: .framePointer, capabilities: frameOnly,
    shadows: UInt64(frames), room: capacity)
  var capped = false
  if let length = deep, let header = parsePerformanceSample(length, { record[Int($0)] }) {
    capped = header.frameCount == PerformanceSampleLayout.callersPerChain
      && header.shadowCount == PerformanceSampleLayout.callersPerChain && length == capacity
      && word(record, header.frameOffset &+ (header.frameCount &- 1) &* 8)
        == pc(Int(header.frameCount) &- 1)
  }
  checks.expect(capped, "a chain deeper than a record holds is cut at the record's bound")
  _ = session.closeForObjectDestruction { _ in 0 }
  let closed = sample(
    session, caller: owner, target: thread, backend: .framePointer, capabilities: frameOnly,
    shadows: 3, room: capacity)
  checks.expect(closed == nil, "a destroyed session takes no sample")

  checks.completeSegment(0)
}

private func word(_ bytes: UnsafeMutablePointer<UInt8>, _ offset: UInt64) -> UInt64 {
  var value: UInt64 = 0
  var index: UInt64 = 0
  while index < 8 {
    value |= UInt64(bytes[Int(offset &+ index)]) << (index &* 8)
    index &+= 1
  }
  return value
}


// MARK: - trace.crash-report

/// One deterministic exception snapshot. The byte patterns derive from the
/// thread identity so ordering mistakes are visible in every payload section
/// without the case storing copies of the reports it is meant to read back.
private struct CrashSnapshotFixture: CrashSnapshot {
  var process: UInt64
  var thread: UInt64
  var runtimeCode: UInt32
  var crashCause: CrashReportCause
  var faultAddress: UInt64
  var retiredMemoryPage: UInt64
  var signingSource: UInt8
  var developerMode: UInt8
  var applicationIdentifierBytes: UInt16
  var developerTeamBytes: UInt16
  var registerBytes: UInt32
  var frameCount: UInt16

  func applicationIdentifierByte(_ offset: UInt16) -> UInt8 {
    UInt8(truncatingIfNeeded: 0x41 &+ UInt64(offset) &+ (thread & 0xf))
  }

  func developerTeamByte(_ offset: UInt16) -> UInt8 {
    UInt8(truncatingIfNeeded: 0x61 &+ UInt64(offset) &+ (thread & 0x7))
  }

  func registerByte(_ offset: UInt32) -> UInt8 {
    UInt8(truncatingIfNeeded: 5 &+ UInt64(offset) &* 3 &+ (thread & 0xff))
  }

  func frame(_ index: UInt16) -> UInt64 {
    0x6000_0000 &+ UInt64(index) &* 0x210 &+ (thread & 0xff)
  }
}

private func crashSnapshotFixture(
  process: UInt64, thread: UInt64, runtimeCode: UInt32, cause: CrashReportCause,
  faultAddress: UInt64, retiredMemoryPage: UInt64, signingSource: UInt8, developerMode: UInt8,
  applicationBytes: UInt16, teamBytes: UInt16, registerBytes: UInt32, frameCount: UInt16
) -> CrashSnapshotFixture {
  CrashSnapshotFixture(
    process: process, thread: thread, runtimeCode: runtimeCode, crashCause: cause,
    faultAddress: faultAddress, retiredMemoryPage: retiredMemoryPage,
    signingSource: signingSource, developerMode: developerMode,
    applicationIdentifierBytes: applicationBytes, developerTeamBytes: teamBytes,
    registerBytes: registerBytes, frameCount: frameCount)
}

private func ordinaryCrashSnapshot(thread: UInt64) -> CrashSnapshotFixture {
  crashSnapshotFixture(
    process: 0x1_0000_0000 &+ thread, thread: thread, runtimeCode: 0x8800_0001,
    cause: .exception, faultAddress: 0x7fff_0000_1000 &+ thread, retiredMemoryPage: 0,
    signingSource: 3, developerMode: 1, applicationBytes: 11, teamBytes: 7,
    registerBytes: 64, frameCount: 5)
}

private func largeCrashSnapshot(thread: UInt64) -> CrashSnapshotFixture {
  crashSnapshotFixture(
    process: 0x2_0000_0000 &+ thread, thread: thread, runtimeCode: 0x8800_0002,
    cause: .exception, faultAddress: 0x7fff_2000_1000 &+ thread, retiredMemoryPage: 0,
    signingSource: 2, developerMode: 0, applicationBytes: 128, teamBytes: 128,
    registerBytes: 4096, frameCount: 256)
}

/// Whether the structured validation the crash handler received describes
/// exactly the snapshot the exception path supplied, payload byte by payload
/// byte. The comparison deliberately uses the format owner's bounded
/// accessors rather than reimplementing container offsets in the case.
private func crashValidationMatches(
  _ validation: CrashReportValidation, _ get: (UInt64) -> UInt8,
  _ snapshot: CrashSnapshotFixture
) -> Bool {
  guard validation.length == untruncatedCrashReportBytes(snapshot),
    validation.process == snapshot.process, validation.thread == snapshot.thread,
    validation.runtimeCode == snapshot.runtimeCode, validation.cause == snapshot.crashCause,
    validation.faultAddress == snapshot.faultAddress,
    validation.retiredMemoryPage == snapshot.retiredMemoryPage,
    validation.signingSource == snapshot.signingSource,
    validation.developerMode == (snapshot.developerMode == 1), !validation.truncated,
    validation.applicationBytes == UInt64(snapshot.applicationIdentifierBytes),
    validation.teamBytes == UInt64(snapshot.developerTeamBytes),
    validation.registerBytes == UInt64(snapshot.registerBytes),
    validation.frameCount == UInt64(snapshot.frameCount),
    validation.storedFrameCount == UInt64(snapshot.frameCount)
  else { return false }

  var index: UInt64 = 0
  while index < validation.applicationBytes {
    guard crashReportApplicationByte(validation, index, get)
      == snapshot.applicationIdentifierByte(UInt16(index))
    else { return false }
    index &+= 1
  }
  index = 0
  while index < validation.teamBytes {
    guard crashReportTeamByte(validation, index, get)
      == snapshot.developerTeamByte(UInt16(index))
    else { return false }
    index &+= 1
  }
  index = 0
  while index < validation.registerBytes {
    guard crashReportRegisterByte(validation, index, get)
      == snapshot.registerByte(UInt32(index))
    else { return false }
    index &+= 1
  }
  index = 0
  while index < validation.storedFrameCount {
    guard crashReportFrame(validation, index, get) == snapshot.frame(UInt16(index))
    else { return false }
    index &+= 1
  }
  return crashReportApplicationByte(validation, validation.applicationBytes, get) == nil
    && crashReportTeamByte(validation, validation.teamBytes, get) == nil
    && crashReportRegisterByte(validation, validation.registerBytes, get) == nil
    && crashReportFrame(validation, validation.storedFrameCount, get) == nil
}

/// The machine-wide crash-report transport on the machine: exception-path
/// publication, reader wake publication, validation-before-tail consumption,
/// loss before evidence, full-ring recovery, corruption refusal and a
/// replacement handler continuing at the shared tail.
private func crashReportTransport(_ checks: inout Observations) {
  let capacity = CrashReportLayout.maxBytes
  guard let ringBytes = CrashReportRingLayout.regionBytes(capacity: capacity) else {
    checks.fail("the kernel sizes the machine-wide crash-report ring")
    return
  }
  let ringPages = Pages(ringBytes)
  let scratchPages = Pages(CrashReportLayout.maxBytes)
  let replacementScratchPages = Pages(CrashReportLayout.maxBytes)
  defer {
    replacementScratchPages.free()
    scratchPages.free()
    ringPages.free()
  }
  guard let memory = CrashReportRingMemory(region: ringPages.body, capacity: capacity),
    let view = CrashReportRingView(mapping: ringPages.body)
  else {
    checks.fail("the kernel initializes crash-report transport in boot-reserved pages")
    return
  }
  var producer = CrashReportRingProducer(memory: memory)
  guard var handler = CrashReportHandlerRing(
    mapping: ringPages.body, scratch: scratchPages.body)
  else {
    checks.fail("the crash handler binds the ring and its fixed report scratch")
    return
  }

  var lossCalls = 0
  var reportCalls = 0
  let initial = handler.step(
    loss: { _ in
      lossCalls &+= 1
      return true
    },
    report: { _, _ in
      reportCalls &+= 1
      return true
    })
  checks.expect(
    initial == .empty && lossCalls == 0 && reportCalls == 0 && view.head() == 0
      && view.tail() == 0 && view.lost == 0,
    "a new crash-report ring is empty, unconsumed and without transport loss")

  var invalid = ordinaryCrashSnapshot(thread: 0x21)
  invalid.process = 0
  let invalidWrite = producer.publishDetailed(snapshot: invalid, cpu: 0)
  checks.expect(
    invalidWrite == CrashReportRingWrite(.invalid) && view.head() == 0 && view.lost == 0,
    "a snapshot that cannot form a canonical report is invalid input, not transport loss")

  let ordinary = ordinaryCrashSnapshot(thread: 0x22)
  guard let ordinaryBytes = untruncatedCrashReportBytes(ordinary) else {
    checks.fail("the ordinary crash snapshot has an untruncated canonical size")
    return
  }
  handler.announceWaiting()
  let waitingBefore = handler.waiting
  let ordinaryWrite = producer.publishDetailed(snapshot: ordinary, cpu: 1)
  checks.expect(
    waitingBefore && !handler.waiting
      && ordinaryWrite == CrashReportRingWrite(.stored, wakeReader: true),
    "publishing a report consumes the crash handler's sleeping indication exactly once")

  var backpressureValid = false
  reportCalls = 0
  let backpressured = handler.step(
    loss: { _ in false },
    report: { validation, get in
      reportCalls &+= 1
      backpressureValid = crashValidationMatches(validation, get, ordinary)
      return false
    })
  checks.expect(
    backpressured == .backpressure && reportCalls == 1 && backpressureValid
      && handler.consumed == 0 && view.tail() == 0,
    "crash-handler backpressure validates the report but leaves it unconsumed for an identical retry")

  var deliveredValid = false
  let delivered = handler.step(
    loss: { _ in false },
    report: { validation, get in
      deliveredValid = crashValidationMatches(validation, get, ordinary)
      return true
    })
  checks.expect(
    delivered == .report && deliveredValid && handler.consumed == ordinaryBytes
      && view.tail() == ordinaryBytes,
    "the crash handler receives the complete report, field for field, before the ring tail moves")

  lossCalls = 0
  reportCalls = 0
  let afterDelivery = handler.step(
    loss: { _ in
      lossCalls &+= 1
      return true
    },
    report: { _, _ in
      reportCalls &+= 1
      return true
    })
  checks.expect(
    afterDelivery == .empty && lossCalls == 0 && reportCalls == 0,
    "a consumed crash report is never replayed")

  let memoryError = crashSnapshotFixture(
    process: 0x1_0000_0100, thread: 0x23, runtimeCode: 0x8800_00ee,
    cause: .memoryError, faultAddress: 0x7fff_3000_2000,
    retiredMemoryPage: 0x0000_0002_0000_0000, signingSource: 1, developerMode: 0,
    applicationBytes: 13, teamBytes: 0, registerBytes: 96, frameCount: 3)
  guard let memoryErrorBytes = untruncatedCrashReportBytes(memoryError) else {
    checks.fail("the memory-error crash snapshot has an untruncated canonical size")
    return
  }
  let memoryErrorWrite = producer.publishDetailed(snapshot: memoryError, cpu: 2)
  var memoryErrorValid = false
  let memoryErrorDelivery = handler.step(
    loss: { _ in false },
    report: { validation, get in
      memoryErrorValid = crashValidationMatches(validation, get, memoryError)
      return true
    })
  checks.expect(
    memoryErrorWrite == CrashReportRingWrite(.stored, wakeReader: false)
      && memoryErrorDelivery == .report && memoryErrorValid
      && handler.consumed == ordinaryBytes &+ memoryErrorBytes,
    "an uncorrectable user memory error carries its cause and retired physical page through the same ring")
  let consumedBeforeLarge = handler.consumed

  guard let largeBytes = untruncatedCrashReportBytes(largeCrashSnapshot(thread: 0x5000)),
    largeBytes <= capacity
  else {
    checks.fail("the largest fixture report fits the machine-wide ring")
    return
  }
  let fit = capacity / largeBytes
  var stored: UInt64 = 0
  var largeWriteFailed = false
  while stored < fit {
    let write = producer.publishDetailed(
      snapshot: largeCrashSnapshot(thread: 0x5000 &+ stored), cpu: UInt64(stored % 3))
    if write != CrashReportRingWrite(.stored, wakeReader: false) {
      largeWriteFailed = true
      break
    }
    stored &+= 1
  }
  // Large reports do not divide the ring exactly. Fill the remainder with
  // ordinary reports; because the circular write position is the small
  // reports' consumed end rather than zero, this fill crosses byte zero of
  // the ring before the next large report is refused for space.
  let fillerBytes = ordinaryBytes
  let fillerCount = (capacity - fit * largeBytes) / fillerBytes
  var filler: UInt64 = 0
  var fillerWriteFailed = false
  while filler < fillerCount {
    var fillerSnapshot = ordinaryCrashSnapshot(thread: 0x6000 &+ filler)
    fillerSnapshot.process = 0x3_0000_0000 &+ filler
    let write = producer.publishDetailed(snapshot: fillerSnapshot, cpu: UInt64(filler % 3))
    if write != CrashReportRingWrite(.stored, wakeReader: false) {
      fillerWriteFailed = true
      break
    }
    filler &+= 1
  }
  let circularWriteStart = consumedBeforeLarge & (capacity - 1)
  let occupied = fit * largeBytes + fillerCount * fillerBytes
  checks.expect(
    stored == fit && !largeWriteFailed && filler == fillerCount && !fillerWriteFailed
      && circularWriteStart + occupied > capacity,
    "the exception path fills the ring with tightly packed complete reports across the circular boundary")

  let fullWrite = producer.publishDetailed(snapshot: largeCrashSnapshot(thread: 0x5fff), cpu: 3)
  let invalidAfterFull = producer.publishDetailed(snapshot: invalid, cpu: 4)
  checks.expect(
    fullWrite == CrashReportRingWrite(.full) && view.lost == 1
      && invalidAfterFull == CrashReportRingWrite(.invalid) && view.lost == 1,
    "a full ring loses the newest complete report without truncating it, and invalid input is not transport loss")

  var lossValue: UInt64 = 0
  lossCalls = 0
  let lossBackpressured = handler.step(
    loss: { value in
      lossCalls &+= 1
      lossValue = value
      return false
    },
    report: { _, _ in true })
  checks.expect(
    lossBackpressured == .backpressure && lossCalls == 1 && lossValue == 1
      && handler.consumed == consumedBeforeLarge && view.tail() == consumedBeforeLarge,
    "crash-handler backpressure leaves cumulative transport loss unacknowledged")

  lossValue = 0
  let lossDelivered = handler.step(
    loss: { value in
      lossValue = value
      return true
    },
    report: { _, _ in true })
  checks.expect(
    lossDelivered == .loss && lossValue == 1 && handler.exportedLoss == 1
      && handler.consumed == consumedBeforeLarge,
    "the crash handler receives the ring's cumulative loss count before later report bytes")

  var firstLargeValid = false
  let firstLarge = handler.step(
    loss: { _ in false },
    report: { validation, get in
      firstLargeValid = crashValidationMatches(
        validation, get, largeCrashSnapshot(thread: 0x5000))
      return true
    })
  checks.expect(
    firstLarge == .report && firstLargeValid
      && handler.consumed == consumedBeforeLarge &+ largeBytes,
    "after loss the handler drains the oldest tightly packed report first")

  let corruptedPosition = handler.consumed
  let corruptedByte = Int(CrashReportRingLayout.reportsOffset + (corruptedPosition & (capacity - 1)))
  ringPages.body[corruptedByte] ^= 1
  var corruptionReported = false
  let corrupted = handler.step(
    loss: { _ in false },
    report: { _, _ in
      corruptionReported = true
      return true
    })
  ringPages.body[corruptedByte] ^= 1
  checks.expect(
    corrupted == .invalid && !corruptionReported && handler.consumed == corruptedPosition
      && view.tail() == corruptedPosition,
    "damaged shared report bytes are refused before validation, delivery or tail movement")

  guard var replacement = CrashReportHandlerRing(
    mapping: ringPages.body, scratch: replacementScratchPages.body)
  else {
    checks.fail("a replacement crash handler binds the same ring")
    return
  }
  var replacementLoss: UInt64 = 0
  let replacementLossStep = replacement.step(
    loss: { value in
      replacementLoss = value
      return true
    },
    report: { _, _ in true })
  var secondLargeValid = false
  let secondLarge = replacement.step(
    loss: { _ in false },
    report: { validation, get in
      secondLargeValid = crashValidationMatches(
        validation, get, largeCrashSnapshot(thread: 0x5001))
      return true
    })
  checks.expect(
    replacementLossStep == .loss && replacementLoss == 1 && secondLarge == .report
      && secondLargeValid && replacement.consumed == consumedBeforeLarge &+ 2 &* largeBytes,
    "a replacement crash handler reports current loss once and resumes at the shared tail instead of replaying consumed reports")

  var largeIndex: UInt64 = 2
  var largeOrderValid = true
  while largeIndex < fit {
    var largeValid = false
    let result = replacement.step(
      loss: { _ in false },
      report: { validation, get in
        largeValid = crashValidationMatches(
          validation, get, largeCrashSnapshot(thread: 0x5000 &+ largeIndex))
        return true
      })
    if result != .report || !largeValid { largeOrderValid = false }
    largeIndex &+= 1
  }
  checks.expect(
    largeOrderValid && replacement.consumed == consumedBeforeLarge &+ fit &* largeBytes,
    "every tightly packed large report reaches the handler in publication order")

  var fillerIndex: UInt64 = 0
  var fillerOrderValid = true
  var wrappedReports: UInt64 = 0
  while fillerIndex < fillerCount {
    let reportPosition = replacement.consumed
    let wrapsRingEnd = (reportPosition & (capacity - 1)) + fillerBytes > capacity
    var fillerValid = false
    let result = replacement.step(
      loss: { _ in false },
      report: { validation, get in
        var expected = ordinaryCrashSnapshot(thread: 0x6000 &+ fillerIndex)
        expected.process = 0x3_0000_0000 &+ fillerIndex
        fillerValid = crashValidationMatches(validation, get, expected)
        return true
      })
    if result != .report || !fillerValid { fillerOrderValid = false }
    if result == .report && fillerValid && wrapsRingEnd { wrappedReports &+= 1 }
    fillerIndex &+= 1
  }
  checks.expect(
    fillerOrderValid && wrappedReports != 0
      && replacement.consumed == consumedBeforeLarge &+ occupied
      && view.tail() == replacement.consumed && view.head() == replacement.consumed,
    "reports split by the circular end are copied whole, validated and consumed in order")

  let recovered = ordinaryCrashSnapshot(thread: 0x70)
  let recoveredWrite = producer.publishDetailed(snapshot: recovered, cpu: 1)
  var recoveredValid = false
  let recoveredDelivery = replacement.step(
    loss: { _ in false },
    report: { validation, get in
      recoveredValid = crashValidationMatches(validation, get, recovered)
      return true
    })
  checks.expect(
    recoveredWrite == CrashReportRingWrite(.stored, wakeReader: false)
      && recoveredDelivery == .report && recoveredValid && view.tail() == view.head(),
    "the ring accepts and delivers a complete report again after full-ring loss is drained")

  checks.expect(
    ringPages.guardsIntact && scratchPages.guardsIntact && replacementScratchPages.guardsIntact,
    "crash-report capture and transport write no byte outside their pinned regions")
  checks.completeSegment(0)
}

func traceCases() -> [GuestCase] {
  [
    GuestCase("trace.log-filter-ring") { context in
      let actors = context.actors
      measuredBehavior(
        &context, rowKind: "trace-behavior", health: "tarwin-trace-health",
        behavior: "log-filter-ring"
      ) { logFilterAndRing(&$0, actors: actors) }
    },
    GuestCase("trace.counters-ownership") { context in
      measuredBehavior(
        &context, rowKind: "trace-behavior", health: "tarwin-trace-health",
        behavior: "counters-ownership", countersOwnership)
    },
    GuestCase("trace.per-cpu-events") { context in
      let actors = context.actors
      measuredBehavior(
        &context, rowKind: "trace-behavior", health: "tarwin-trace-health",
        behavior: "per-cpu-events"
      ) { perProcessorEvents(&$0, actors: actors) }
    },
    GuestCase("trace.user-ring") { context in
      let actors = context.actors
      measuredBehavior(
        &context, rowKind: "trace-behavior", health: "tarwin-trace-health",
        behavior: "user-ring"
      ) { userRing(&$0, actors: actors) }
    },
    GuestCase("trace.monotonic") { context in
      let actors = context.actors
      measuredBehavior(
        &context, rowKind: "trace-behavior", health: "tarwin-trace-health",
        behavior: "monotonic"
      ) { monotonicTimes(&$0, actors: actors) }
    },
    GuestCase("trace.counter-callchains") { context in
      measuredBehavior(
        &context, rowKind: "trace-behavior", health: "tarwin-trace-health",
        behavior: "counter-callchains", counterCallChains)
    },
    GuestCase("trace.crash-report") { context in
      measuredBehavior(
        &context, rowKind: "trace-behavior", health: "tarwin-trace-health",
        behavior: "crash-report", crashReportTransport)
    },
  ]
}
