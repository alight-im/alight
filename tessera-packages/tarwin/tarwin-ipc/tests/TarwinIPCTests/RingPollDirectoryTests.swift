import TarwinIPC
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class PollStorage {
  let processes: UnsafeMutableBufferPointer<RingPollProcessSlot>
  let ports: UnsafeMutableBufferPointer<RingPollPortSlot>
  let cpus: UnsafeMutableBufferPointer<Int32>
  var directory: RingPollDirectory

  init(processes p: Int, ports q: Int, cpus c: Int) {
    processes = .allocate(capacity: p)
    ports = .allocate(capacity: q)
    cpus = .allocate(capacity: c)
    processes.initialize(repeating: RingPollProcessSlot())
    ports.initialize(repeating: RingPollPortSlot())
    cpus.initialize(repeating: 0)
    directory = RingPollDirectory(processes: processes, ports: ports, cpus: cpus)!
  }
  deinit {
    processes.deallocate()
    ports.deallocate()
    cpus.deallocate()
  }

  /// Poll steps until the directory asks for something else; the ports in
  /// visiting order.
  func polls(cpu: UInt32, _ count: Int, consumed: UInt32 = 1) -> [UInt64] {
    var seen: [UInt64] = []
    for _ in 0..<count {
      guard case .poll(let port, _) = directory.step(cpu: cpu) else { break }
      seen.append(port)
      _ = directory.finished(cpu: cpu, consumed: consumed)
    }
    return seen
  }
}

final class RingPollDirectoryTests: XCTestCase {
  func testACPUServesOneProcessAndAProcessHoldsOneCPU() {
    let s = PollStorage(processes: 4, ports: 4, cpus: 2)
    XCTAssertEqual(s.directory.step(cpu: 0), .unassigned)
    XCTAssertEqual(s.directory.grant(process: 10, cpu: 0), .granted)
    XCTAssertEqual(s.directory.grant(process: 10, cpu: 0), .unchanged)
    XCTAssertEqual(s.directory.grant(process: 10, cpu: 1), .processBusy)
    XCTAssertEqual(s.directory.grant(process: 11, cpu: 0), .cpuBusy)
    XCTAssertEqual(s.directory.grant(process: 11, cpu: 2), .invalid)
    XCTAssertEqual(s.directory.grant(process: 0, cpu: 1), .invalid)
    XCTAssertEqual(s.directory.process(on: 0), 10)
    XCTAssertEqual(s.directory.pollingCPU(of: 10), 0)
    XCTAssertNil(s.directory.pollingCPU(of: 11))
    // A granted process without ring ports gives its CPU nothing to do.
    XCTAssertEqual(s.directory.step(cpu: 0), .empty)
    XCTAssertEqual(s.directory.revoke(process: 10), .released(cpu: 0))
    XCTAssertEqual(s.directory.revoke(process: 10), .notGranted)
    XCTAssertEqual(s.directory.grant(process: 11, cpu: 0), .granted)
  }

  func testAGrantCoversPortsThatAlreadyExistAndVisitsThemInTurn() {
    let s = PollStorage(processes: 4, ports: 8, cpus: 2)
    XCTAssertEqual(s.directory.enroll(port: 100, process: 10), .enrolled)
    XCTAssertEqual(s.directory.enroll(port: 101, process: 10), .enrolled)
    XCTAssertEqual(s.directory.enroll(port: 100, process: 10), .duplicate)
    XCTAssertEqual(s.directory.enroll(port: 200, process: 20), .enrolled)
    XCTAssertEqual(s.directory.grant(process: 10, cpu: 1), .granted)
    XCTAssertEqual(s.polls(cpu: 1, 4), [100, 101, 100, 101])
    // A port created under the grant waits behind those already due, and
    // another process's port is never visited.
    XCTAssertEqual(s.directory.enroll(port: 102, process: 10), .enrolled)
    XCTAssertEqual(s.polls(cpu: 1, 6), [100, 101, 102, 100, 101, 102])
    XCTAssertTrue(s.directory.isPolled(port: 102))
    XCTAssertFalse(s.directory.isPolled(port: 200))
    // Closing the port that is due next moves on to its successor.
    XCTAssertEqual(s.directory.withdraw(port: 100), .withdrawn(released: nil))
    XCTAssertEqual(s.directory.withdraw(port: 100), .notEnrolled)
    XCTAssertEqual(s.polls(cpu: 1, 3), [101, 102, 101])
  }

  func testAQuietRoundIsReportedOnlyAfterEveryPortFoundNothing() {
    let s = PollStorage(processes: 2, ports: 4, cpus: 1)
    for port in UInt64(1)...3 { XCTAssertEqual(s.directory.enroll(port: port, process: 9), .enrolled) }
    XCTAssertEqual(s.directory.grant(process: 9, cpu: 0), .granted)
    var paces: [RingPollPace] = []
    for consumed: UInt32 in [0, 0, 1, 0, 0, 0, 0] {
      _ = s.directory.step(cpu: 0)
      paces.append(s.directory.finished(cpu: 0, consumed: consumed))
    }
    XCTAssertEqual(paces, [.busy, .busy, .busy, .busy, .busy, .quiet, .quiet])
    // A new ring may hold work, so the quiet round no longer stands.
    XCTAssertEqual(s.directory.enroll(port: 4, process: 9), .enrolled)
    _ = s.directory.step(cpu: 0)
    XCTAssertEqual(s.directory.finished(cpu: 0, consumed: 0), .busy)
  }

  func testARevokedCPUStaysUntilEveryPolledRingIsHandedBack() {
    let s = PollStorage(processes: 4, ports: 8, cpus: 2)
    for port in UInt64(1)...3 { XCTAssertEqual(s.directory.enroll(port: port, process: 9), .enrolled) }
    XCTAssertEqual(s.directory.grant(process: 9, cpu: 0), .granted)
    XCTAssertEqual(s.polls(cpu: 0, 2), [1, 2])
    XCTAssertEqual(s.directory.revoke(process: 9), .retiring(cpu: 0))
    // While retiring neither the CPU nor the process can be granted again.
    XCTAssertNil(s.directory.pollingCPU(of: 9))
    XCTAssertEqual(s.directory.grant(process: 8, cpu: 0), .cpuBusy)
    XCTAssertEqual(s.directory.grant(process: 9, cpu: 1), .processBusy)
    var retired: Set<UInt64> = []
    var steps = 0
    while case .retire(let port, let process) = s.directory.step(cpu: 0) {
      XCTAssertEqual(process, 9)
      retired.insert(port)
      steps += 1
      XCTAssertLessThanOrEqual(steps, 3)
    }
    XCTAssertTrue(retired.isSuperset(of: [1, 2]))
    XCTAssertEqual(s.directory.step(cpu: 0), .unassigned)
    for port in UInt64(1)...3 { XCTAssertFalse(s.directory.isPolled(port: port)) }
    XCTAssertEqual(s.directory.grant(process: 8, cpu: 0), .granted)
    XCTAssertEqual(s.directory.grant(process: 9, cpu: 1), .granted)
    XCTAssertEqual(s.polls(cpu: 1, 3).sorted(), [1, 2, 3])
  }

  func testClosingTheLastPolledRingOfARevokedGrantFreesTheCPU() {
    let s = PollStorage(processes: 2, ports: 4, cpus: 1)
    XCTAssertEqual(s.directory.enroll(port: 1, process: 9), .enrolled)
    XCTAssertEqual(s.directory.enroll(port: 2, process: 9), .enrolled)
    XCTAssertEqual(s.directory.grant(process: 9, cpu: 0), .granted)
    XCTAssertEqual(s.polls(cpu: 0, 1), [1])
    XCTAssertEqual(s.directory.revoke(process: 9), .retiring(cpu: 0))
    XCTAssertEqual(s.directory.withdraw(port: 1), .withdrawn(released: 0))
    XCTAssertEqual(s.directory.step(cpu: 0), .unassigned)
    XCTAssertEqual(s.directory.withdraw(port: 2), .withdrawn(released: nil))
    XCTAssertEqual(s.directory.portCount, 0)
    XCTAssertEqual(s.directory.grantCount, 0)
  }

  func testStorageIsBoundedAndReused() {
    let s = PollStorage(processes: 2, ports: 3, cpus: 1)
    XCTAssertEqual(s.directory.enroll(port: 1, process: 1), .enrolled)
    XCTAssertEqual(s.directory.enroll(port: 2, process: 2), .enrolled)
    XCTAssertEqual(s.directory.enroll(port: 3, process: 3), .full)
    XCTAssertEqual(s.directory.grant(process: 3, cpu: 0), .full)
    XCTAssertEqual(s.directory.enroll(port: 3, process: 2), .enrolled)
    XCTAssertEqual(s.directory.enroll(port: 4, process: 2), .full)
    for round in UInt64(0)..<200 {
      XCTAssertEqual(s.directory.withdraw(port: 1 + round), .withdrawn(released: nil))
      XCTAssertEqual(s.directory.enroll(port: 4 + round, process: 1 + round % 2), .enrolled)
    }
    XCTAssertEqual(s.directory.portCount, 3)
  }

  /// Random operations against a plain model: the directory must visit, in
  /// each round, exactly the ports the model says the process owns.
  func testAgreesWithAModelUnderRandomOperations() {
    let s = PollStorage(processes: 16, ports: 64, cpus: 4)
    var owner: [UInt64: UInt64] = [:]
    var holder: [UInt32: UInt64] = [:]
    var seed: UInt64 = 0x1234_5678_9abc_def1
    func random(_ bound: UInt64) -> UInt64 {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return (seed >> 33) % bound
    }
    var nextPort: UInt64 = 1
    for _ in 0..<20_000 {
      switch random(6) {
      case 0, 1:
        let process = 1 + random(12)
        let result = s.directory.enroll(port: nextPort, process: process)
        if owner.count < 64 {
          XCTAssertEqual(result, .enrolled)
          owner[nextPort] = process
        } else {
          XCTAssertEqual(result, .full)
        }
        nextPort += 1
      case 2:
        guard let port = owner.keys.sorted().first(where: { _ in random(3) == 0 }) else { continue }
        XCTAssertEqual(s.directory.withdraw(port: port), .withdrawn(released: nil))
        owner[port] = nil
      case 3:
        let process = 1 + random(12)
        let cpu = UInt32(random(4))
        let result = s.directory.grant(process: process, cpu: cpu)
        if holder[cpu] == process {
          XCTAssertEqual(result, .unchanged)
        } else if holder.values.contains(process) {
          XCTAssertEqual(result, .processBusy)
        } else if holder[cpu] != nil {
          XCTAssertEqual(result, .cpuBusy)
        } else {
          XCTAssertEqual(result, .granted)
          holder[cpu] = process
        }
      case 4:
        let cpu = UInt32(random(4))
        guard let process = holder[cpu] else {
          XCTAssertEqual(s.directory.step(cpu: cpu), .unassigned)
          continue
        }
        let mine = owner.filter { $0.value == process }.keys.sorted()
        XCTAssertEqual(s.polls(cpu: cpu, mine.count).sorted(), mine)
      default:
        let cpu = UInt32(random(4))
        guard let process = holder[cpu] else { continue }
        holder[cpu] = nil
        if case .retiring = s.directory.revoke(process: process) {
          var steps = 0
          while case .retire = s.directory.step(cpu: cpu) { steps += 1 }
          XCTAssertLessThanOrEqual(steps, owner.filter { $0.value == process }.count)
        }
        XCTAssertEqual(s.directory.step(cpu: cpu), .unassigned)
      }
      XCTAssertEqual(s.directory.portCount, owner.count)
      XCTAssertEqual(s.directory.grantCount, holder.count)
    }
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// One operation is a ring port's whole life in the directory beside a
  /// polling step of a granted process: enroll, step, report, withdraw. Its
  /// batches are timed between untimed loads of other processes' ports, so
  /// the directory and the polled process's own round are far fuller for the
  /// last batch than for the first; a scan of either table would make late batches cost more.
  func testOperationsDoNotGrowWithTheNumberOfProcessesAndPorts() {
    let rounds = 10
    let load = 20_000
    let batch = 5_000
    let s = PollStorage(processes: rounds * load + 8, ports: rounds * load + 8, cpus: 4)
    XCTAssertEqual(s.directory.enroll(port: 1, process: 1), .enrolled)
    XCTAssertEqual(s.directory.enroll(port: 2, process: 1), .enrolled)
    XCTAssertEqual(s.directory.grant(process: 1, cpu: 3), .granted)
    var batches: [UInt64] = []
    var failures = 0
    var unrelated: UInt64 = 1_000
    var own: UInt64 = 1 << 40
    for _ in 0..<rounds {
      for _ in 0..<load {
        // Half the load is other processes, half lengthens the polled
        // process's own round.
        let owner = unrelated % 2 == 0 ? unrelated : 1
        if s.directory.enroll(port: unrelated, process: owner) != .enrolled { failures += 1 }
        unrelated += 1
      }
      let start = Self.nanoseconds()
      for _ in 0..<batch {
        if s.directory.enroll(port: own, process: 1) != .enrolled { failures += 1 }
        if case .poll = s.directory.step(cpu: 3) {} else { failures += 1 }
        _ = s.directory.finished(cpu: 3, consumed: 1)
        if s.directory.withdraw(port: own) != .withdrawn(released: nil) { failures += 1 }
        own += 1
      }
      batches.append(Self.nanoseconds() - start)
    }
    XCTAssertEqual(failures, 0)
    XCTAssertEqual(s.directory.portCount, rounds * load + 2)
    guard let (first, last) = steadyEnds(batches) else { return }
    print("ring poll directory: \(Double(last) / Double(batch)) ns per enroll+step+withdraw")
    print("ring poll directory batch times (ns per \(batch)): \(batches)")
    XCTAssertLessThanOrEqual(
      last, first * 3, "directory cost grew from \(first) to \(last) ns per batch")
  }
}
