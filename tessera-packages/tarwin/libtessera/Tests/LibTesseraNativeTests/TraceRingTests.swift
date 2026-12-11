import Foundation
import LibTesseraNative
import Synchronization
import TarwinTime
import TarwinTrace
import Testing

// Section 28.2: user trace events go into a per-thread ring with no system
// call. The writer is LibTessera's; the record format, its parser and the
// ring's geometry are the trace package's, and the two are held together
// here.

/// A counter the test moves, and that says how often it was read.
private final class SteppedCounter: CounterSource, @unchecked Sendable {
  let value = Atomic<UInt64>(1_000)
  let reads = Atomic<UInt64>(0)
  func ticks() -> UInt64 {
    reads.add(1, ordering: .relaxed)
    return value.load(ordering: .relaxed)
  }
}

/// What the trace service shares with one thread: the ring's canonical
/// region, the enable bitmap, and the time page. The service side is the
/// trace package's own reading end over the same region, so what LibTessera
/// initializes and publishes is what the service validates and consumes.
private final class TraceWorld {
  let capacity: Int
  let region: UnsafeMutableRawBufferPointer
  let bitmap: UnsafeMutableRawBufferPointer
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
  let counter = SteppedCounter()
  /// The composition's opaque identity of the thread the writer belongs to.
  /// Tests move it to stand for the value a foreign thread would supply.
  let thread = Atomic<UInt64>(0x5448_5244)

  init(capacity: Int = 64, bitmapBytes: Int = 4096, publishTime: Bool = true) {
    self.capacity = capacity
    let bytes = Int(LibTesseraNative.UserTraceRingLayout.regionBytes(capacity: UInt64(capacity)) ?? 0)
    region = .allocate(byteCount: bytes, alignment: 4096)
    // The memory a Memory object is recycled from is not zero: initialization
    // must leave none of it behind.
    region.initializeMemory(as: UInt8.self, repeating: 0xff)
    // The process-wide publication is a Memory page in the real composition;
    // keeping the model page-aligned lets the high-level thread surface test
    // exactly the addresses it would discover from a control block.
    bitmap = .allocate(byteCount: bitmapBytes, alignment: 4096)
    bitmap.initializeMemory(as: UInt8.self, repeating: 0)
    page.initializeMemory(as: UInt8.self, repeating: 0)
    if let writer = TimePageWriter(freshPage: page), publishTime,
      let clocks = SystemClocks(frequency: 1_000_000_000, counter: 0)
    {
      _ = writer.publish(clocks)
    }
  }

  deinit {
    region.deallocate()
    bitmap.deallocate()
    page.deallocate()
  }

  /// The trace service's reading end of the canonical region, as the trace
  /// package validates it.
  var service: UserTraceRingView? {
    UserTraceRingView(mapping: region)
  }

  func ring(
    capacity: UInt64? = nil, bytes: Int? = nil, thread: UInt64? = nil,
    in storage: UnsafeMutableRawBufferPointer? = nil
  ) -> Writer? {
    guard let enables = TraceEnableMap(bitmap: UnsafeRawBufferPointer(bitmap)),
      let clock = TimePage(page: UnsafeRawBufferPointer(page), counter: counter)
    else { return nil }
    let target = storage ?? region
    let sized = UnsafeMutableRawBufferPointer(rebasing: target[0..<(bytes ?? target.count)])
    guard
      let ring = ThreadTraceRing(
        region: sized, capacity: capacity ?? UInt64(self.capacity),
        thread: thread ?? self.thread.load(ordering: .relaxed), enables: enables, clock: clock)
    else { return nil }
    return Writer(ring, world: self)
  }

  /// The trace service starts or stops recording a category: it sets the
  /// bit the category's name hashes to.
  func record(_ name: String, _ on: Bool = true) {
    let bits = UInt64(bitmap.count) * 8
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in name.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
    let bit = Int((hash ^ (hash >> 32)) & (bits - 1))
    if on { bitmap[bit / 8] |= 1 << UInt8(bit % 8) } else { bitmap[bit / 8] &= ~(1 << UInt8(bit % 8)) }
  }

  var written: UInt64 { service?.head() ?? UInt64.max }
  var serviceDropped: UInt64 { service?.dropped ?? UInt64.max }
  func release(_ count: UInt64) { service?.releaseTail(count) }
  func slot(_ index: UInt64) -> [UInt8] {
    guard let view = service else { return [] }
    let slot = index % UInt64(capacity)
    var out = [UInt8]()
    for byte in 0..<UInt64(256) { out.append(view.copyByte(slot, byte) ?? 0xaa) }
    return out
  }
}

private typealias Outcome = ThreadTraceRing<SteppedCounter>.Outcome
private typealias Bytes = UnsafeRawBufferPointer

/// The thread's ring, held where a test expectation can name it.
private final class Writer {
  private var ring: ThreadTraceRing<SteppedCounter>
  private let world: TraceWorld
  init(_ ring: consuming ThreadTraceRing<SteppedCounter>, world: TraceWorld) {
    self.ring = ring
    self.world = world
  }
  private var currentThread: UInt64 { world.thread.load(ordering: .relaxed) }
  var produced: UInt64 { ring.produced }
  var dropped: UInt64 { ring.dropped }
  func enabled(_ category: TraceCategory) -> Bool { ring.enabled(category) }
  func begin(_ category: TraceCategory, name: Bytes, arguments: Bytes = Bytes(start: nil, count: 0))
    -> Outcome
  { ring.begin(category, name: name, arguments: arguments, currentThread: currentThread) }
  func instant(
    _ category: TraceCategory, name: Bytes, arguments: Bytes = Bytes(start: nil, count: 0)
  ) -> Outcome {
    ring.instant(category, name: name, arguments: arguments, currentThread: currentThread)
  }
  func end(_ category: TraceCategory) -> Outcome {
    ring.end(category, currentThread: currentThread)
  }
  func counter(_ category: TraceCategory, name: Bytes, value: Int64) -> Outcome {
    ring.counter(category, name: name, value: value, currentThread: currentThread)
  }
  func flow(_ category: TraceCategory, name: Bytes, flowId: UInt64, phase: FlowPhase) -> Outcome {
    ring.flow(category, name: name, flowId: flowId, phase: phase, currentThread: currentThread)
  }
}

private func withCategory<R>(
  _ name: String, _ body: (TraceCategory) -> R
) -> R? {
  var copy = name
  return copy.withUTF8 { bytes in
    TraceCategory(UnsafeRawBufferPointer(bytes)).map(body)
  }
}

private func inCategory(_ name: String, _ body: (TraceCategory) -> Void) {
  if withCategory(name, body) == nil { Issue.record("no category \(name)") }
}

private func bytes<R>(_ text: [UInt8], _ body: (UnsafeRawBufferPointer) -> R) -> R {
  text.withUnsafeBytes(body)
}

/// Whether attaching accepts these bytes, without putting a noncopyable ring
/// through the generic testing macros.
private func attaches<C: CounterSource>(
  to region: UnsafeMutableRawBufferPointer, thread: UInt64 = 1,
  enables: TraceEnableMap, clock: TimePage<C>
) -> Bool {
  guard let ring = ThreadTraceRing(
    attaching: region, thread: thread, enables: enables, clock: clock)
  else {
    return false
  }
  _ = consume ring
  return true
}

private func attaches<C: CounterSource>(
  base: UInt64, thread: UInt64 = 1, enables: TraceEnableMap, clock: TimePage<C>
) -> Bool {
  guard let ring = ThreadTraceRing(
    attachingBase: base, thread: thread, enables: enables, clock: clock)
  else {
    return false
  }
  _ = consume ring
  return true
}

/// The same event as the trace package encodes it.
private func reference(
  _ time: UInt64, _ kind: UserTraceKind, value: UInt64 = 0, phase: UInt8 = 0, _ category: String,
  _ name: [UInt8], _ arguments: [UInt8] = []
) -> [UInt8]? {
  var out = [UInt8](repeating: 0xee, count: 256)
  let category = Array(category.utf8)
  let ok = encodeUserTraceRecord(
    time, kind, value, phase, UInt64(category.count), { category[Int($0)] }, UInt64(name.count),
    { name[Int($0)] }, UInt64(arguments.count), { arguments[Int($0)] }, { out[Int($0)] = $1 })
  return ok ? out : nil
}

@Suite struct TraceRingTests {
  @Test func initializationWritesTheCanonicalHeaderTheServiceValidates() throws {
    let world = TraceWorld(capacity: 128)
    guard world.ring() != nil else {
      Issue.record("no ring")
      return
    }
    // The exact canonical bytes: magic, version, record size, capacity,
    // zero; head, tail and dropped all zero; every other byte of the region
    // zero, whatever the memory held before.
    let header = Array(world.region[0..<16])
    #expect(
      header == [0x54, 0x55, 0x54, 0x52, 1, 0, 0, 1, 128, 0, 0, 0, 0, 0, 0, 0])
    #expect(world.region[16..<4_096].allSatisfy { $0 == 0 })
    #expect(world.region[4_096..<world.region.count].allSatisfy { $0 == 0 })
    // The trace package's reading end accepts the region as a canonical
    // ring of exactly this capacity.
    let view = try #require(world.service)
    #expect(view.capacity == 128 && view.head() == 0 && view.tail() == 0 && view.dropped == 0)
  }

  @Test func everyTraceCallWritesTheRecordTheTraceServiceReads() throws {
    let world = TraceWorld()
    world.record("render")
    guard let ring = world.ring() else {
      Issue.record("no ring")
      return
    }
    let name = Array("frame".utf8)
    let arguments: [UInt8] = [1, 2, 3, 4, 5, 6, 7]
    let outcomes = try #require(
      withCategory("render") { category -> [Outcome] in
        var all: [Outcome] = []
        #expect(ring.enabled(category))
        world.counter.value.store(5_000, ordering: .relaxed)
        all.append(bytes(name) { n in bytes(arguments) { ring.begin(category, name: n, arguments: $0) } })
        world.counter.value.store(6_000, ordering: .relaxed)
        all.append(bytes(name) { n in bytes(arguments) { ring.instant(category, name: n, arguments: $0) } })
        all.append(bytes(name) { ring.counter(category, name: $0, value: -42) })
        all.append(bytes(name) { ring.flow(category, name: $0, flowId: 0xfeed_beef, phase: .step) })
        world.counter.value.store(9_000, ordering: .relaxed)
        all.append(ring.end(category))
        return all
      })
    #expect(outcomes == [.stored, .stored, .stored, .stored, .stored])
    #expect(world.written == 5 && ring.produced == 5 && ring.dropped == 0)

    // The trace service's parser reads each as the event that was traced.
    let expected: [(UserTraceKind, UInt64, UInt8, [UInt8], [UInt8])] = [
      (.begin, 0, 0, name, arguments), (.instant, 0, 0, name, arguments),
      (.counter, UInt64(bitPattern: -42), 0, name, []), (.flow, 0xfeed_beef, 1, name, []),
      (.end, 0, 0, [], []),
    ]
    var last: UInt64 = 0
    for (index, want) in expected.enumerated() {
      let slot = world.slot(UInt64(index))
      let header = try #require(parseUserTraceRecord { slot[Int($0)] })
      #expect(header.kind == want.0 && header.value == want.1 && header.phase == want.2)
      #expect(
        Array(slot[Int(header.categoryOffset)..<Int(header.categoryOffset + header.categoryBytes)])
          == Array("render".utf8))
      #expect(Array(slot[Int(header.nameOffset)..<Int(header.nameOffset + header.nameBytes)]) == want.3)
      #expect(Array(slot[Int(header.argsOffset)..<Int(header.argsOffset + header.argsBytes)]) == want.4)
      // Monotonic, as the time page gave it when the event was written.
      #expect(header.monotonicNanos >= last)
      last = header.monotonicNanos
      // And byte for byte what the trace package's own encoder writes.
      #expect(
        slot
          == reference(
            header.monotonicNanos, want.0, value: want.1, phase: want.2, "render", want.3, want.4))
    }
    let first = try #require(parseUserTraceRecord { world.slot(0)[Int($0)] })
    #expect(last - first.monotonicNanos == 4_000)
  }

  @Test func anEnabledWriteOnAnotherThreadIsRejectedBeforeAnyWork() throws {
    let world = TraceWorld()
    world.record("render")
    guard let ring = world.ring() else {
      Issue.record("no ring")
      return
    }
    let owner = world.thread.load(ordering: .relaxed)
    world.thread.store(owner + 1, ordering: .relaxed)
    let name = Array("frame".utf8)
    inCategory("render", { category in
        // Even malformed content is not inspected: the ownership refusal
        // follows the enabled bit and precedes timestamp, shape and ring work.
        #expect(bytes(name) { ring.instant(category, name: $0) } == .wrongThread)
        let empty = Bytes(start: nil, count: 0)
        #expect(ring.begin(category, name: empty) == .wrongThread)
        #expect(world.counter.reads.load(ordering: .relaxed) == 0)
        #expect(
          world.written == 0 && ring.produced == 0 && ring.dropped == 0
            && world.serviceDropped == 0)
        #expect(world.slot(0).allSatisfy { $0 == 0 })
      })
    // The ownership test itself is behind the bitmap: a disabled category
    // remains the zero-work refusal even when the thread token is wrong.
    inCategory("off", { category in
        #expect(bytes(name) { ring.instant(category, name: $0) } == .disabled)
      })
    world.thread.store(owner, ordering: .relaxed)
    inCategory("render", { category in
        #expect(bytes(name) { ring.instant(category, name: $0) } == .stored)
      })
    #expect(world.written == 1 && ring.dropped == 0)
  }

  @Test func aDisabledCategoryCostsOneLookAtTheBitmap() throws {
    let world = TraceWorld()
    guard let ring = world.ring() else {
      Issue.record("no ring")
      return
    }
    let name = Array("frame".utf8)
    inCategory("render", { category in
        #expect(!ring.enabled(category))
        // Even an event no record could hold is not looked at.
        let long = [UInt8](repeating: 65, count: 300)
        #expect(bytes(long) { ring.begin(category, name: $0) } == .disabled)
        #expect(bytes(name) { ring.counter(category, name: $0, value: 1) } == .disabled)
        #expect(ring.end(category) == .disabled)
        #expect(world.counter.reads.load(ordering: .relaxed) == 0)
        #expect(world.written == 0 && ring.dropped == 0)
        // Initialization zeroed the slots the memory held, and a disabled
        // category writes nothing.
        #expect(world.slot(0).allSatisfy { $0 == 0 })

        // The trace service starts recording: the next event is written.
        world.record("render")
        #expect(bytes(name) { ring.instant(category, name: $0) } == .stored)
        // And stops again.
        world.record("render", false)
        #expect(bytes(name) { ring.instant(category, name: $0) } == .disabled)
        #expect(world.written == 1)
      })
    // Another category's bit does not turn this one on.
    world.record("network")
    inCategory("render", { #expect(!ring.enabled($0)) })
    inCategory("network", { #expect(ring.enabled($0)) })
  }

  @Test func aFullRingDropsAndCountsUntilTheTraceServiceMakesRoom() throws {
    let world = TraceWorld()
    world.record("io")
    guard let ring = world.ring() else {
      Issue.record("no ring")
      return
    }
    inCategory("io", { category in
        let long = [UInt8](repeating: 0x5a, count: 128)
        let arguments = [UInt8](repeating: 0xa5, count: 256 - 32 - 2 - 128)
        for _ in 0..<64 {
          #expect(bytes(long) { n in bytes(arguments) { ring.begin(category, name: n, arguments: $0) } } == .stored)
        }
        let full = world.slot(0)
        #expect(ring.end(category) == .full && ring.end(category) == .full)
        // Fullness is reached only after the disabled-bit and shape checks:
        // neither kind of refusal is an enabled event lost to a full ring.
        let empty = Bytes(start: nil, count: 0)
        #expect(ring.begin(category, name: empty) == .invalid)
        inCategory("off") { off in
          bytes([120]) { name in
            #expect(ring.instant(off, name: name) == .disabled)
          }
        }
        // Even at the capacity boundary a foreign thread is refused as a
        // foreign thread rather than as the owner losing an event.
        let owner = world.thread.load(ordering: .relaxed)
        world.thread.store(owner + 1, ordering: .relaxed)
        #expect(ring.end(category) == .wrongThread)
        world.thread.store(owner, ordering: .relaxed)
        // The drop is counted where the trace service reads it: the shared
        // header, not the thread's own bookkeeping.
        #expect(
          ring.dropped == 2 && world.serviceDropped == 2 && world.written == 64
            && world.slot(0) == full)

        // Many laps, one slot released at a time. A short record in a slot
        // a full one used leaves none of the older bytes behind.
        var released: UInt64 = 0
        while released < 1_000 {
          released += 1
          world.release(released)
          #expect(ring.end(category) == .stored)
          let slot = world.slot(released - 1)
          let header = parseUserTraceRecord { slot[Int($0)] }
          #expect(header?.kind == .end)
          #expect(ring.end(category) == .full)
        }
        #expect(world.written == 64 + released && ring.dropped == 2 + released)

        // A count read that cannot be right gives no slot to write.
        world.release(world.written + 1)
        let before = world.slot(world.written)
        #expect(ring.end(category) == .full)
        #expect(world.slot(world.written) == before)
      })
  }

  @Test func anEventTheRecordCannotHoldIsRefusedAsTheTracePackageRefusesIt() throws {
    let world = TraceWorld(capacity: 1024)
    world.record("c")
    world.record(String(repeating: "c", count: 64))
    guard let ring = world.ring() else {
      Issue.record("no ring")
      return
    }
    for categoryCount in [1, 64] {
      let text = String(repeating: "c", count: categoryCount)
      inCategory(text, { category in
          for nameCount in [0, 1, 128, 129, 200] {
            for argumentCount in [0, 1, 31, 32, 95, 96, 159, 160, 222, 223, 224] {
              let name = [UInt8](repeating: 7, count: nameCount)
              let arguments = [UInt8](repeating: 9, count: argumentCount)
              let fits = userTraceShape(
                .begin, 0, UInt64(categoryCount), UInt64(nameCount), UInt64(argumentCount), 0)
              let outcome = bytes(name) { n in
                bytes(arguments) { ring.begin(category, name: n, arguments: $0) }
              }
              #expect((outcome == .stored) == fits && (outcome == .invalid) == !fits)
              let counted = bytes(name) { ring.counter(category, name: $0, value: 3) }
              #expect(
                (counted == .stored)
                  == userTraceShape(.counter, 3, UInt64(categoryCount), UInt64(nameCount), 0, 0))
              world.release(world.written)
            }
          }
        })
    }
    #expect(ring.dropped == 0)
    // A category is one to sixty-four bytes of UTF-8, and an event name is
    // UTF-8 too. Opaque argument bytes are not text and stay unrestricted.
    #expect(withCategory("", { _ in true }) == nil)
    #expect(withCategory(String(repeating: "c", count: 65), { _ in true }) == nil)
    #expect(withCategory(String(repeating: "c", count: 64), { _ in true }) != nil)
    let malformed: [UInt8] = [0xED, 0xA0, 0x80]
    #expect(bytes(malformed, { TraceCategory($0) != nil }) == false)
    inCategory("c", { category in
        #expect(bytes(malformed, { ring.begin(category, name: $0) }) == .invalid)
        #expect(bytes(malformed, { ring.counter(category, name: $0, value: 1) }) == .invalid)
      })
  }

  @Test func aRingOrBitmapTheTraceServiceWouldNotMakeIsNotWritten() {
    let world = TraceWorld(capacity: 128)
    for capacity in [UInt64(0), 32, 63, 64, 96, 128, 256] {
      // Whatever geometry the trace package's producer refuses, the writer
      // refuses; and the region must hold the whole canonical ring.
      let theirs = UserTraceProducer(thread: 1, capacity: capacity) != nil
      let mine = world.ring(capacity: capacity) != nil
      #expect(mine == (theirs && capacity <= 128))
    }
    // A region one byte short of the canonical extent, or one whose base is
    // not page-aligned, is not a ring.
    let needed = Int(LibTesseraNative.UserTraceRingLayout.regionBytes(capacity: 64)!)
    #expect(world.ring(capacity: 64, bytes: needed - 1) == nil)
    #expect(world.ring(capacity: 64, bytes: needed) != nil)
    #expect(world.ring(capacity: 64, bytes: needed + 1) != nil)
    let unaligned = UnsafeMutableRawBufferPointer(rebasing: world.region[8..<world.region.count])
    #expect(world.ring(capacity: 64, in: unaligned) == nil)
    for count in [0, 4, 8, 24, 512, 16_384, 32_768] {
      let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: max(count, 8), alignment: 8)
      defer { storage.deallocate() }
      let map = TraceEnableMap(
        bitmap: UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(storage)[0..<count]))
      #expect((map != nil) == [8, 512, 16_384].contains(count))
    }
  }

  @Test func withoutATimeAnEventIsRefusedWithoutRingLoss() throws {
    // The kernel has not published the page: no instant can be given. The
    // synchronous refusal is the evidence; the shared count is exactly for
    // enabled valid events the ring could not take because it was full.
    let world = TraceWorld(publishTime: false)
    world.record("io")
    guard let ring = world.ring() else {
      Issue.record("no ring")
      return
    }
    inCategory("io", { category in
        #expect(ring.end(category) == .noTime)
        #expect(ring.dropped == 0 && world.serviceDropped == 0 && world.written == 0)
      })
  }

  @Test func aConsumerOnAnotherThreadTakesEveryEventInOrder() throws {
    let world = TraceWorld()
    world.record("sched")
    guard let ring = world.ring() else {
      Issue.record("no ring")
      return
    }
    let total: UInt64 = 20_000
    nonisolated(unsafe) let shared = world
    let seen = Atomic<UInt64>(0)
    let inOrder = Atomic<Bool>(true)
    let consumer = Thread {
      var next: UInt64 = 0
      while next < total {
        let written = shared.written
        while next < written {
          let slot = shared.slot(next)
          if parseUserTraceRecord({ slot[Int($0)] })?.value != next {
            inOrder.store(false, ordering: .relaxed)
          }
          next += 1
          shared.release(next)
        }
      }
      seen.store(next, ordering: .releasing)
    }
    consumer.start()
    let name = Array("n".utf8)
    inCategory("sched", { category in
        var value: UInt64 = 0
        while value < total {
          // A full ring drops; the thread tries the same event again.
          if bytes(name, { ring.counter(category, name: $0, value: Int64(value)) }) == .stored {
            value += 1
          }
        }
      })
    while seen.load(ordering: .acquiring) != total { Thread.sleep(forTimeInterval: 0.001) }
    #expect(inOrder.load(ordering: .relaxed) && ring.produced == total)
  }
  @Test func attachingToAnInitializedRingKeepsItsPublicationPosition() throws {
    let world = TraceWorld()
    world.record("render")
    guard let first = world.ring() else {
      Issue.record("no ring")
      return
    }
    let name = Array("frame".utf8)
    inCategory("render", { category in
        #expect(bytes(name, { first.counter(category, name: $0, value: 1) }) == .stored)
      })
    #expect(world.written == 1)

    guard let enables = TraceEnableMap(bitmap: UnsafeRawBufferPointer(world.bitmap)),
      let clock = TimePage(page: UnsafeRawBufferPointer(world.page), counter: world.counter),
      var attached = ThreadTraceRing(
        attaching: world.region, thread: world.thread.load(ordering: .relaxed),
        enables: enables, clock: clock)
    else {
      Issue.record("the initialized ring was not accepted")
      return
    }
    #expect(attached.produced == 1 && attached.capacity == 64)
    inCategory("render", { category in
        #expect(
          bytes(
            name,
            {
              attached.counter(
                category, name: $0, value: 2,
                currentThread: world.thread.load(ordering: .relaxed))
            }) == .stored)
      })
    #expect(world.written == 2 && attached.produced == 2)
    let slot = world.slot(1)
    let record = try #require(parseUserTraceRecord { slot[Int($0)] })
    #expect(record.kind == .counter && record.value == 2)

    // The base-address form is how a thread uses the control block: it reads
    // the first page, learns the capacity from the initialized header, and
    // attaches over exactly the canonical extent.
    let base = UInt64(UInt(bitPattern: world.region.baseAddress!))
    #expect(attaches(base: base, enables: enables, clock: clock))
    #expect(!attaches(base: base + 8, enables: enables, clock: clock))
    let bitmapBase = UInt64(UInt(bitPattern: world.bitmap.baseAddress!))
    guard var trace = ThreadTrace(clock: clock, ringBase: base, enableMapBase: bitmapBase) else {
      Issue.record("no thread trace surface")
      return
    }
    inCategory("render", { category in
        let enabled = trace.traceEnabled(category: category)
        let outcome = bytes(name, { trace.traceCounter(category: category, name: $0, value: 3) })
        #expect(enabled)
        #expect(outcome == .stored)
      })
    #expect(world.written == 3)
  }

  @Test func attachingRefusesBytesThatAreNotAnInitializedCanonicalRing() throws {
    let world = TraceWorld()
    guard let enables = TraceEnableMap(bitmap: UnsafeRawBufferPointer(world.bitmap)),
      let clock = TimePage(page: UnsafeRawBufferPointer(world.page), counter: world.counter)
    else {
      Issue.record("no trace inputs")
      return
    }
    // Never initialized: the trace service would refuse it, and so does the
    // writer rather than publishing into memory of unknown meaning.
    #expect(!attaches(to: world.region, enables: enables, clock: clock))
    guard world.ring() != nil else {
      Issue.record("no ring")
      return
    }
    let original = world.region[0]
    world.region[0] = original ^ 1
    #expect(!attaches(to: world.region, enables: enables, clock: clock))
    world.region[0] = original
    let short = UnsafeMutableRawBufferPointer(rebasing: world.region[0..<(world.region.count - 1)])
    #expect(!attaches(to: short, enables: enables, clock: clock))
  }

}
