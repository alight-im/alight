import TarwinIPC
import TarwinIPCChannels
import TarwinSched
import Testing

// Tarwin §34 massive-scale conformance for synchronous service calls:
// thousands of blocked callers admitted at once, caller/server lookup exact
// across the population, end exactness once each, and priority donation
// propagating through a chain of thousands of nested calls. Host component
// evidence; the on-target acceptance keys still require execution on Tarwin.

private final class ServiceWaitFixture {
  let waitSlots: UnsafeMutableBufferPointer<QueuedServiceWaitSlot>
  var waits: QueuedServiceWaits
  let edgeStorage: UnsafeMutableBufferPointer<WaitPropagationSlot>
  let waiterIndex: UnsafeMutableBufferPointer<Int>
  let ownerIndex: UnsafeMutableBufferPointer<Int>
  var graph: WaitPropagation
  // Recorded propagated classes: thread id -> latest applied class.
  var applied = [UInt64: UInt8]()
  // Every thread's own base class.
  var base = [UInt64: UInt8]()

  init?(calls: Int) {
    waitSlots = .allocate(capacity: calls)
    for i in 0..<calls {
      waitSlots.baseAddress!.advanced(by: i).initialize(to: QueuedServiceWaitSlot())
    }
    guard let waits = QueuedServiceWaits(slots: waitSlots) else { return nil }
    self.waits = waits
    let indexCount = max(2, calls).nearestPowerOfTwo
    edgeStorage = .allocate(capacity: calls)
    waiterIndex = .allocate(capacity: indexCount)
    ownerIndex = .allocate(capacity: indexCount)
    graph = WaitPropagation(storage: edgeStorage, waiterIndex: waiterIndex, ownerIndex: ownerIndex)
  }

  func baseClass(_ thread: UInt64) -> UInt8? {
    base[thread]
  }

  func apply(_ thread: UInt64, _ qos: UInt8) -> Bool {
    applied[thread] = qos
    return true
  }

  func teardown() {
    waitSlots.deallocate()
    edgeStorage.deallocate()
    waiterIndex.deallocate()
    ownerIndex.deallocate()
  }
}

extension Int {
  fileprivate var nearestPowerOfTwo: Int {
    var value = 1
    while value < self { value <<= 1 }
    return value
  }
}

@Test func thousandsOfBlockedCallersAdmitLookUpAndEndExactly() {
  let services = 1_024
  let perService = 8
  let calls = services * perService
  guard let fixture = ServiceWaitFixture(calls: calls) else {
    Issue.record("fixture construction refused")
    return
  }
  defer { fixture.teardown() }
  // Admit the full population: each service carries eight transactions, one
  // blocked caller per transaction.
  var admitted = 0
  for s in 0..<services {
    for t in 0..<perService {
      let service = UInt64(s + 1)
      let transaction = UInt64(t + 1)
      let caller = UInt64(1_000_000 + s * perService + t)
      if fixture.waits.admit(service: service, transaction: transaction, caller: caller) == .admitted {
        admitted += 1
      }
    }
  }
  #expect(admitted == calls)
  #expect(fixture.waits.count == calls)
  // Capacity is exact at the population: one more admission is noSpace, and
  // a duplicate admission of a live call is refused as duplicate.
  let overflow = fixture.waits.admit(service: 1, transaction: 999, caller: 5_000_001)
  #expect(overflow == .noSpace)
  let duplicate = fixture.waits.admit(service: 1, transaction: 1, caller: 5_000_002)
  #expect(duplicate == .duplicate)
  // Every caller lookup is exact across the whole population.
  var lookupFailures = 0
  for s in stride(from: 0, to: services, by: 3) {
    for t in 0..<perService {
      let expected = UInt64(1_000_000 + s * perService + t)
      if fixture.waits.caller(service: UInt64(s + 1), transaction: UInt64(t + 1)) != expected {
        lookupFailures += 1
      }
    }
  }
  #expect(lookupFailures == 0)
  // End half the population: each end answers its exact caller exactly
  // once; a repeated end finds nothing.
  var endFailures = 0
  for s in 0..<services {
    for t in 0..<(perService / 2) {
      let service = UInt64(s + 1)
      let transaction = UInt64(t + 1)
      let expected = UInt64(1_000_000 + s * perService + t)
      let ended = fixture.waits.end(
        service: service, transaction: transaction, graph: &fixture.graph,
        baseClass: fixture.baseClass, apply: fixture.apply)
      if ended != expected { endFailures += 1 }
      let repeated = fixture.waits.end(
        service: service, transaction: transaction, graph: &fixture.graph,
        baseClass: fixture.baseClass, apply: fixture.apply)
      if repeated != nil { endFailures += 1 }
    }
  }
  #expect(endFailures == 0)
  #expect(fixture.waits.count == calls / 2)
  // The survivors still look up exactly; the ended ones are gone.
  var survivorFailures = 0
  for s in stride(from: 0, to: services, by: 5) {
    for t in 0..<perService {
      let service = UInt64(s + 1)
      let transaction = UInt64(t + 1)
      let lookedUp = fixture.waits.caller(service: service, transaction: transaction)
      if t < perService / 2 {
        if lookedUp != nil { survivorFailures += 1 }
      } else {
        let expected = UInt64(1_000_000 + s * perService + t)
        if lookedUp != expected { survivorFailures += 1 }
      }
    }
  }
  #expect(survivorFailures == 0)
  // The freed capacity admits again: slots recycle without leaking count.
  var readmitted = 0
  for s in 0..<services {
    for t in 0..<(perService / 2) {
      if fixture.waits.admit(
        service: UInt64(s + 1), transaction: UInt64(100 + t), caller: UInt64(2_000_000 + s)) == .admitted
      {
        readmitted += 1
      }
    }
  }
  #expect(readmitted == calls / 2)
  #expect(fixture.waits.count == calls)
}

@Test func donationPropagatesThroughAChainOfThousandsOfNestedCalls() {
  // Thread 1 (interactive) is blocked on service 1; thread 2 serves it and
  // is itself blocked on service 2, served by thread 3, and so on — a
  // donation chain 2,048 deep. The interactive class at the head must reach
  // every server down the chain.
  let depth = 2_048
  guard let fixture = ServiceWaitFixture(calls: depth) else {
    Issue.record("fixture construction refused")
    return
  }
  defer { fixture.teardown() }
  for thread in 1...UInt64(depth + 1) {
    fixture.base[thread] = thread == 1 ? SchedClass.interactive : SchedClass.background
  }
  // Every thread from 1 to depth is a blocked caller on its own service.
  var admitted = 0
  for i in 1...depth {
    if fixture.waits.admit(service: UInt64(i), transaction: 1, caller: UInt64(i)) == .admitted {
      admitted += 1
    }
  }
  #expect(admitted == depth)
  // Serve the chain in reverse: thread depth+1 serves service depth, and so
  // on up, so each serve links into a graph whose downstream is already
  // built.
  var serveFailures = 0
  for i in stride(from: depth, through: 1, by: -1) {
    let outcome = fixture.waits.serve(
      service: UInt64(i), transaction: 1, server: UInt64(i + 1),
      graph: &fixture.graph, baseClass: fixture.baseClass, apply: fixture.apply)
    if outcome != .lent { serveFailures += 1 }
  }
  #expect(serveFailures == 0)
  // Donation exactness: the deepest server's propagated class is the head's
  // interactive class, carried the whole length of the chain.
  #expect(fixture.applied[UInt64(depth + 1)] == SchedClass.interactive)
  // Server lookups are exact across the chain population.
  var serverFailures = 0
  for i in stride(from: 1, through: depth, by: 97) {
    if fixture.waits.server(service: UInt64(i), transaction: 1) != UInt64(i + 1) {
      serverFailures += 1
    }
  }
  #expect(serverFailures == 0)
  // Ending the head call releases its edge; the end answers the exact
  // caller.
  let ended = fixture.waits.end(
    service: 1, transaction: 1, graph: &fixture.graph,
    baseClass: fixture.baseClass, apply: fixture.apply)
  #expect(ended == 1)
}

@Test func serverExitAtScaleStopsLendingExactly() {
  // Thousands of served calls whose server threads exit: releaseServer
  // drops exactly that thread's lends, callers keep waiting, and lookups
  // stay exact for the survivors.
  let services = 2_048
  guard let fixture = ServiceWaitFixture(calls: services) else {
    Issue.record("fixture construction refused")
    return
  }
  defer { fixture.teardown() }
  for thread in 1...UInt64(services * 2 + 1) {
    fixture.base[thread] = SchedClass.normal
  }
  // One call per service, alternating served by two server threads.
  let serverA = UInt64(services * 2 + 1)
  let serverB = UInt64(services * 2)
  var admitted = 0
  for s in 1...services {
    if fixture.waits.admit(service: UInt64(s), transaction: 1, caller: UInt64(s)) == .admitted {
      admitted += 1
    }
  }
  #expect(admitted == services)
  var served = 0
  for s in 1...services {
    let server = s % 2 == 0 ? serverA : serverB
    let outcome = fixture.waits.serve(
      service: UInt64(s), transaction: 1, server: server,
      graph: &fixture.graph, baseClass: fixture.baseClass, apply: fixture.apply)
    if outcome == .lent { served += 1 }
  }
  #expect(served == services)
  // Server A exits: exactly its half of the calls loses the server link;
  // the callers remain admitted, and server B's half is undisturbed.
  _ = fixture.waits.releaseServer(
    serverA, graph: &fixture.graph, baseClass: fixture.baseClass, apply: fixture.apply)
  var lossFailures = 0
  for s in stride(from: 1, through: services, by: 7) {
    let server = fixture.waits.server(service: UInt64(s), transaction: 1)
    if s % 2 == 0 {
      if server != nil { lossFailures += 1 }
    } else {
      if server != serverB { lossFailures += 1 }
    }
    if fixture.waits.caller(service: UInt64(s), transaction: 1) != UInt64(s) {
      lossFailures += 1
    }
  }
  #expect(lossFailures == 0)
  #expect(fixture.waits.count == services)
}
