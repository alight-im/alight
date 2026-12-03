import TarwinABI
import TarwinIPC
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

private struct PollWork: PortRingWork {
  var captured: [UInt64] = []
  mutating func capture(
    process: UInt64, port: UInt64, record: borrowing RingRecord,
    table: inout HandleTable, at now: UInt64, queue: inout CompletionPort
  ) -> Bool {
    captured.append(port)
    return true
  }
  mutating func portEvent(_ event: PortQueueEvent) {}
  mutating func wakeOne(port: UInt64) {}
  mutating func scheduleCancel(port: UInt64, source: UInt64, operation: PortOperation) {}
}

private struct ServicePolicy: RingPollingPolicy {
  var services: Set<UInt64>
  func allowsDedicatedPolling(process: UInt64, cpu: UInt32) -> Bool { services.contains(process) }
}

private final class PortBox {
  var port: PortObject
  var producer: RingEndpoint
  init(port: consuming PortObject, producer: consuming RingEndpoint) {
    self.port = port
    self.producer = producer
  }
}

/// One process (koid 22) with several ring ports, a polling directory and the
/// process side of each submission ring.
private final class PollMachine: RingPollMachine {
  static let process: UInt64 = 22
  let count: Int
  let headers: UnsafeMutableBufferPointer<ObjectHeader>
  let slabs: UnsafeMutableBufferPointer<PortSlot>
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 4)
  let processSlots = UnsafeMutableBufferPointer<RingPollProcessSlot>.allocate(capacity: 4)
  let portSlots = UnsafeMutableBufferPointer<RingPollPortSlot>.allocate(capacity: 8)
  let cpus = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 2)
  var memories: [SharedMemory] = []
  var table: HandleTable
  var directory: RingPollDirectory
  var entries: [UInt64: Int] = [:]
  var ports: [PortBox] = []
  var work = PollWork()
  var now: UInt64 = 1

  init(ports count: Int) {
    self.count = count
    headers = .allocate(capacity: count)
    slabs = .allocate(capacity: count * 8)
    slabs.initialize(repeating: PortSlot())
    processSlots.initialize(repeating: RingPollProcessSlot())
    portSlots.initialize(repeating: RingPollPortSlot())
    cpus.initialize(repeating: 0)
    table = HandleTable(storage: cells, salt: 9)!
    directory = RingPollDirectory(processes: processSlots, ports: portSlots, cpus: cpus)!
    let ids = KoidSource()
    for i in 0..<count {
      (headers.baseAddress! + i).initialize(
        to: ObjectHeader(
          source: ids, ownerJob: 4, kind: TarwinKind.port,
          maximumRights: PortObject.initialRights)!)
      let memory = SharedMemory(stride: 64)
      memories.append(memory)
      var port = PortObject(
        header: .init(headers.baseAddress! + i),
        storage: .init(rebasing: slabs[(i * 8)..<(i * 8 + 8)]))!
      XCTAssertTrue(port.bindFreshRing(process: Self.process, words: memory.view))
      // The process's producer attaches while the ring is still quiescent.
      ports.append(
        PortBox(
          port: port,
          producer: RingEndpoint(fresh: memory.view, completion: false, producer: true)!))
      entries[headers[i].koid] = i
      XCTAssertEqual(
        directory.enroll(port: headers[i].koid, process: Self.process), .enrolled)
    }
  }
  deinit {
    ports.removeAll()
    table.drain { _ in }
    for i in 0..<count { XCTAssertEqual(headers[i].release(), .destroy) }
    headers.deinitialize()
    headers.deallocate()
    slabs.deallocate()
    cells.deinitialize()
    cells.deallocate()
    processSlots.deallocate()
    portSlots.deallocate()
    cpus.deallocate()
  }

  func koid(_ index: Int) -> UInt64 { headers[index].koid }

  /// The process writes one operation; the result says whether it has to
  /// enter the kernel to announce it.
  func submit(_ index: Int) -> RingStep {
    var record = RingRecord()
    record.words[0] = 7
    return ports[index].producer.push(record)
  }

  func withDirectory<R>(_ body: (inout RingPollDirectory) -> R) -> R { body(&directory) }

  func withPolledPort(
    _ port: UInt64, process: UInt64,
    _ body: (inout PortObject, inout HandleTable, inout PollWork, UInt64) -> RingPollTurn
  ) -> RingPollTurn? {
    guard let index = entries[port] else { return nil }
    now += 1
    return body(&ports[index].port, &table, &work, now)
  }

  func pass(cpu: UInt32 = 0, budget: UInt32 = 16) -> RingPollPass {
    var machine = self
    return ringPollPass(cpu: cpu, budget: budget, machine: &machine)
  }

  func grant(_ policy: ServicePolicy, cpu: UInt32 = 0) -> RingPollAdmission {
    var machine = self
    return grantRingPolling(process: Self.process, cpu: cpu, policy: policy, machine: &machine)
  }
}

final class RingPollingTests: XCTestCase {
  private let service = ServicePolicy(services: [PollMachine.process])

  func testOnlyAProcessThePowerPolicyAllowsGetsAPollingCPU() {
    let m = PollMachine(ports: 1)
    XCTAssertEqual(m.grant(ServicePolicy(services: [])), .refused)
    XCTAssertEqual(m.pass(), .unassigned)
    XCTAssertEqual(m.submit(0), .transferred(notifyPeer: false))
    XCTAssertEqual(m.pass(), .unassigned)
    XCTAssertTrue(m.work.captured.isEmpty)
    XCTAssertEqual(m.grant(service), .admitted(.granted))
    XCTAssertEqual(m.pass(), .quiet(consumed: 1))
    XCTAssertEqual(m.work.captured, [m.koid(0)])
  }

  /// Section 10.5 rule 2: with a dedicated polling CPU the kernel consumes
  /// continuously, so the process never has to enter the kernel to submit.
  func testAPolledRingNeverAsksTheProcessToEnterTheKernel() {
    let m = PollMachine(ports: 1)
    // Without polling, a turn that finds the ring empty leaves the kernel
    // idle and the next submission has to be announced.
    let idle = m.ports[0].port.stopPolling(
      process: PollMachine.process, table: &m.table, now: 1, work: &m.work)
    XCTAssertEqual(idle, RingPollTurn(decision: .wouldSleep, consumed: 0))
    XCTAssertEqual(m.submit(0), .transferred(notifyPeer: true))

    XCTAssertEqual(m.grant(service), .admitted(.granted))
    XCTAssertEqual(m.pass(), .quiet(consumed: 1))
    XCTAssertTrue(m.ports[0].port.isPolled)
    for round in 0..<200 {
      XCTAssertEqual(m.submit(0), .transferred(notifyPeer: false), "round \(round)")
      XCTAssertEqual(m.pass(), .quiet(consumed: 1))
    }
    XCTAssertEqual(m.work.captured.count, 201)
    XCTAssertEqual(m.pass(), .quiet(consumed: 0))
  }

  func testRevokingTheGrantRestoresNotificationsWithoutLosingASubmission() {
    let m = PollMachine(ports: 2)
    XCTAssertEqual(m.grant(service), .admitted(.granted))
    XCTAssertEqual(m.pass(), .quiet(consumed: 0))
    // Written after the last polling turn, unannounced because the ring is
    // polled; the hand-back turn must still consume it.
    XCTAssertEqual(m.submit(1), .transferred(notifyPeer: false))
    XCTAssertEqual(m.directory.revoke(process: PollMachine.process), .retiring(cpu: 0))
    XCTAssertEqual(m.pass(), .unassigned)
    XCTAssertEqual(m.work.captured, [m.koid(1)])
    XCTAssertFalse(m.ports[0].port.isPolled)
    XCTAssertFalse(m.ports[1].port.isPolled)
    // From here on the process is told to announce its submissions again.
    XCTAssertEqual(m.submit(0), .transferred(notifyPeer: true))
    XCTAssertEqual(m.submit(1), .transferred(notifyPeer: true))
    XCTAssertEqual(m.pass(), .unassigned)
    XCTAssertEqual(m.work.captured.count, 1)
  }

  func testEveryRingOfTheProcessIsServedWithinTheBudget() {
    let m = PollMachine(ports: 3)
    XCTAssertEqual(m.grant(service), .admitted(.granted))
    // One ring stays full of work; the others must still get their turns.
    for _ in 0..<40 { XCTAssertEqual(m.submit(0), .transferred(notifyPeer: false)) }
    XCTAssertEqual(m.submit(1), .transferred(notifyPeer: false))
    XCTAssertEqual(m.submit(2), .transferred(notifyPeer: false))
    XCTAssertEqual(m.pass(budget: 3), .busy(consumed: 42))
    XCTAssertEqual(Set(m.work.captured), [m.koid(0), m.koid(1), m.koid(2)])
    XCTAssertEqual(m.pass(budget: 16), .quiet(consumed: 0))
  }

  func testAClosedPortLeavesThePollingRound() {
    let m = PollMachine(ports: 2)
    XCTAssertEqual(m.grant(service), .admitted(.granted))
    XCTAssertEqual(m.pass(), .quiet(consumed: 0))
    m.ports[0].port.withQueue(notify: { _ in }) { $0.close() }
    XCTAssertEqual(m.submit(1), .transferred(notifyPeer: false))
    XCTAssertEqual(m.pass(), .quiet(consumed: 1))
    XCTAssertEqual(m.directory.portCount, 1)
    XCTAssertFalse(m.directory.isPolled(port: m.koid(0)))
    // A port whose object is gone altogether is dropped the same way.
    m.entries[m.koid(1)] = nil
    XCTAssertEqual(m.pass(), .quiet(consumed: 0))
    XCTAssertEqual(m.directory.portCount, 0)
  }
}
