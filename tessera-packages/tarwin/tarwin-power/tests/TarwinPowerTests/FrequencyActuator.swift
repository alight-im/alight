import Foundation
import Synchronization
import TarwinPower
import TarwinSched
import XCTest

/// A port that keeps each CPU's register as a word and can be told to
/// refuse a CPU's writes.
private final class ModelPort: PerformanceRequestPort, @unchecked Sendable {
  let registers: UnsafeMutablePointer<Atomic<UInt64>>
  let count: Int
  var refusing: Set<Int> = []
  var writes: [(cpu: Int, control: UInt64)] = []
  let record: Bool
  /// CPUs whose request is one shared register: the index it is kept at.
  var shared: [Int: Int] = [:]

  init(cpuCount: Int, record: Bool = true) {
    registers = .allocate(capacity: cpuCount)
    for cpu in 0..<cpuCount { (registers + cpu).initialize(to: Atomic(0)) }
    count = cpuCount
    self.record = record
  }

  deinit {
    registers.deinitialize(count: count)
    registers.deallocate()
  }

  func request(_ control: UInt64, cpu: Int) -> Bool {
    if record {
      guard !refusing.contains(cpu) else { return false }
      writes.append((cpu, control))
    }
    registers[shared[cpu] ?? cpu].store(control, ordering: .sequentiallyConsistent)
    return true
  }

  func value(_ cpu: Int) -> UInt64 { registers[cpu].load(ordering: .sequentiallyConsistent) }
}

private struct RecordingObserver: FrequencyWriteObserver {
  private(set) var cpus: [Int] = []
  private(set) var frequencies: [UInt64] = []

  mutating func frequencyWriteAccepted(cpu: Int, hz: UInt64) {
    cpus.append(cpu)
    frequencies.append(hz)
  }
}

private final class ModelCPUs: FrequencyActuatorCPUs, @unchecked Sendable {
  var current = 0
  var idle: Set<Int> = []
  var prompted: [Int] = []
  let record: Bool

  init(record: Bool = true) { self.record = record }

  func currentCPU() -> Int { current }

  func prompt(cpu: Int) -> Bool {
    guard record else { return true }
    guard !idle.contains(cpu) else { return false }
    prompted.append(cpu)
    return true
  }
}

/// An actuator with its pinned tables, freed with the fixture.
private final class Fixture {
  typealias Actuator = ClusterFrequencyActuator<ModelPort, ModelCPUs>
  let memory: UnsafeMutableRawBufferPointer
  let clusters: UnsafeMutableBufferPointer<FrequencyClusterDescription>
  let cpuClusters: UnsafeMutableBufferPointer<UInt32>
  let points: UnsafeMutableBufferPointer<FrequencyControlPoint>
  let port: ModelPort
  let cpus: ModelCPUs
  var actuator: Actuator

  /// `clusters[i]` is (coordination, the CPUs of the cluster); every
  /// cluster has the same three points, with control values that tell
  /// clusters apart.
  init?(
    _ shape: [(FrequencyCoordination, [Int])], cpuCount: Int, remoteDelay: UInt64 = 1_000,
    record: Bool = true
  ) {
    clusters = .allocate(capacity: shape.count)
    cpuClusters = .allocate(capacity: cpuCount)
    points = .allocate(capacity: shape.count * 3)
    cpuClusters.initialize(repeating: Actuator.noCluster)
    for (index, cluster) in shape.enumerated() {
      clusters.initializeElement(
        at: index,
        to: FrequencyClusterDescription(
          pointStart: index * 3, pointCount: 3, coordination: cluster.0))
      for (step, hz) in [1_000_000_000, 2_000_000_000, 3_000_000_000].enumerated() {
        points.initializeElement(
          at: index * 3 + step,
          to: FrequencyControlPoint(
            hz: UInt64(hz), control: UInt64(index * 16 + step + 1),
            transitionNanoseconds: UInt64(10_000 * (step + 1))))
      }
      for cpu in cluster.1 { cpuClusters[cpu] = UInt32(index) }
    }
    let bytes = Actuator.byteCount(clusterCount: shape.count, cpuCount: cpuCount)!
    memory = .allocate(byteCount: bytes, alignment: 8)
    port = ModelPort(cpuCount: cpuCount, record: record)
    cpus = ModelCPUs(record: record)
    guard
      let made = Actuator(
        initializing: memory, clusters: UnsafeBufferPointer(clusters),
        cpuClusters: UnsafeBufferPointer(cpuClusters), points: UnsafeBufferPointer(points),
        remoteDelayNanoseconds: remoteDelay, port: port, cpus: cpus)
    else { return nil }
    actuator = made
  }

  deinit {
    memory.deallocate()
    clusters.deallocate()
    cpuClusters.deallocate()
    points.deallocate()
  }
}

final class FrequencyActuatorTests: XCTestCase {
  func testEveryCPUOfAClusterWritesItsOwnRequest() throws {
    let fixture = try XCTUnwrap(Fixture([(.everyCPU, [0, 1, 2]), (.everyCPU, [3])], cpuCount: 4))
    fixture.cpus.current = 1
    XCTAssertNotNil(fixture.actuator.requestFrequency(cluster: 0, hz: 2_000_000_000, now: 0))
    // The calling CPU wrote at once; the others were asked and have not yet.
    XCTAssertEqual(fixture.port.value(1), 2)
    XCTAssertEqual(fixture.port.value(0), 0)
    XCTAssertEqual(fixture.port.value(2), 0)
    XCTAssertEqual(fixture.cpus.prompted.sorted(), [0, 2])
    XCTAssertEqual(fixture.actuator.status(cluster: 0)?.pendingCPUs, 2)
    XCTAssertEqual(fixture.actuator.status(cluster: 0)?.requestedHz, 2_000_000_000)

    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1), .current)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 0), .applied)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 2), .applied)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 2), .current)
    XCTAssertEqual((0..<3).map(fixture.port.value), [2, 2, 2])
    XCTAssertEqual(fixture.actuator.status(cluster: 0)?.pendingCPUs, 0)
    // Another cluster's CPU has nothing to do with it.
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 3), .current)
    XCTAssertEqual(fixture.port.value(3), 0)
    XCTAssertEqual(fixture.port.writes.count, 3)
  }

  func testOneWriteChangesAClusterAnyCPUCanChange() throws {
    let fixture = try XCTUnwrap(Fixture([(.anyCPU, [0, 1]), (.anyCPU, [2, 3])], cpuCount: 4))
    fixture.cpus.current = 0
    XCTAssertNotNil(fixture.actuator.requestFrequency(cluster: 0, hz: 3_000_000_000, now: 0))
    XCTAssertEqual(fixture.port.value(0), 3)
    XCTAssertTrue(fixture.cpus.prompted.isEmpty)
    XCTAssertEqual(fixture.actuator.status(cluster: 0)?.pendingCPUs, 0)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1), .current)
    XCTAssertEqual(fixture.port.writes.count, 1)

    // From outside the cluster: the first CPU that can be asked is, and
    // whichever CPU of the cluster passes first writes for both.
    fixture.cpus.idle = [2]
    XCTAssertNotNil(fixture.actuator.requestFrequency(cluster: 1, hz: 1_000_000_000, now: 0))
    XCTAssertEqual(fixture.cpus.prompted, [3])
    XCTAssertEqual(fixture.actuator.status(cluster: 1)?.pendingCPUs, 1)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 3), .applied)
    XCTAssertEqual(fixture.port.value(3), 17)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 2), .current)
    XCTAssertEqual(fixture.port.value(2), 0)
    XCTAssertEqual(fixture.actuator.status(cluster: 1)?.pendingCPUs, 0)
  }

  func testASharedFrequencyWriteIsObservedOnEveryMemberAtItsOwnPass() throws {
    let fixture = try XCTUnwrap(Fixture([(.anyCPU, [0, 1])], cpuCount: 2))
    var observer = RecordingObserver()
    fixture.cpus.current = 0

    XCTAssertNotNil(
      fixture.actuator.requestFrequency(
        cluster: 0, hz: 2_000_000_000, now: 0, observer: &observer))
    XCTAssertEqual(observer.cpus, [0])
    XCTAssertEqual(observer.frequencies, [2_000_000_000])
    XCTAssertEqual(fixture.port.writes.count, 1)

    // CPU 1 did not write the shared register, but the write changed its
    // frequency too. Its own pass is where its per-CPU accounting may be
    // touched, so that is where it observes the accepted frequency.
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1, observer: &observer), .current)
    XCTAssertEqual(observer.cpus, [0, 1])
    XCTAssertEqual(observer.frequencies, [2_000_000_000, 2_000_000_000])
    XCTAssertEqual(fixture.port.writes.count, 1)

    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1, observer: &observer), .current)
    XCTAssertEqual(observer.cpus, [0, 1], "an already-observed frequency is not a new boundary")
  }

  func testASharedFrequencyRefusalCrossesNoAccountingBoundary() throws {
    let fixture = try XCTUnwrap(Fixture([(.anyCPU, [0, 1])], cpuCount: 3))
    var observer = RecordingObserver()
    fixture.cpus.current = 2
    fixture.port.refusing = [0]

    XCTAssertNotNil(
      fixture.actuator.requestFrequency(
        cluster: 0, hz: 1_000_000_000, now: 0, observer: &observer))
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 0, observer: &observer), .refused)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1, observer: &observer), .current)
    XCTAssertTrue(observer.cpus.isEmpty)

    fixture.port.refusing = []
    fixture.actuator.invalidate(cpu: 0)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 0, observer: &observer), .applied)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1, observer: &observer), .current)
    XCTAssertEqual(observer.cpus, [0, 1])
    XCTAssertEqual(observer.frequencies, [1_000_000_000, 1_000_000_000])
  }

  func testARefusedSharedPublicationDoesNotHideTheAcceptedFrequency() throws {
    let fixture = try XCTUnwrap(Fixture([(.anyCPU, [0, 1])], cpuCount: 3))
    var observer = RecordingObserver()
    fixture.cpus.current = 0

    XCTAssertNotNil(
      fixture.actuator.requestFrequency(
        cluster: 0, hz: 2_000_000_000, now: 0, observer: &observer))
    XCTAssertEqual(observer.cpus, [0])

    // CPU 1 has not reached its own pass when a newer request is published
    // from outside the cluster. Its refusal of that newer request leaves the
    // shared hardware at the older accepted frequency, so its next pass still
    // has to cross that accepted frequency's accounting boundary.
    fixture.cpus.current = 2
    fixture.port.refusing = [1]
    XCTAssertNotNil(fixture.actuator.requestFrequency(cluster: 0, hz: 3_000_000_000, now: 0))
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1, observer: &observer), .refused)
    XCTAssertEqual(observer.cpus, [0])

    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1, observer: &observer), .current)
    XCTAssertEqual(observer.cpus, [0, 1])
    XCTAssertEqual(observer.frequencies, [2_000_000_000, 2_000_000_000])
  }

  func testARequestTheClusterCannotTakeChangesNothing() throws {
    let fixture = try XCTUnwrap(
      Fixture([(.everyCPU, [0, 1]), (.everyCPU, [])], cpuCount: 3))
    // Not one of the cluster's points, no such cluster, a cluster with no CPU.
    XCTAssertNil(fixture.actuator.requestFrequency(cluster: 0, hz: 2_500_000_000, now: 0))
    XCTAssertNil(fixture.actuator.requestFrequency(cluster: 2, hz: 2_000_000_000, now: 0))
    XCTAssertNil(fixture.actuator.requestFrequency(cluster: 1, hz: 2_000_000_000, now: 0))
    XCTAssertTrue(fixture.port.writes.isEmpty)
    XCTAssertTrue(fixture.cpus.prompted.isEmpty)
    XCTAssertNil(fixture.actuator.status(cluster: 0)?.requestedHz)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 0), .current)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 2), .notDriven)
    XCTAssertNil(fixture.actuator.status(cluster: 2))
  }

  func testARefusalOnTheCallingCPUIsTheSchedulersRefusal() throws {
    let fixture = try XCTUnwrap(Fixture([(.everyCPU, [0, 1])], cpuCount: 2))
    XCTAssertNotNil(fixture.actuator.requestFrequency(cluster: 0, hz: 3_000_000_000, now: 0))
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1), .applied)
    fixture.port.refusing = [0]
    XCTAssertNil(fixture.actuator.requestFrequency(cluster: 0, hz: 1_000_000_000, now: 0))
    // Nothing was published: the other CPU keeps the point both run at.
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1), .current)
    XCTAssertEqual((0..<2).map(fixture.port.value), [3, 3])
    let status = try XCTUnwrap(fixture.actuator.status(cluster: 0))
    XCTAssertEqual(status.requestedHz, 3_000_000_000)
    XCTAssertEqual(status.refusedWrites, 1)
    XCTAssertFalse(status.refusedCurrent)
  }

  func testARefusalOnAnotherCPUIsReportedAndNotRepeated() throws {
    let fixture = try XCTUnwrap(Fixture([(.everyCPU, [0, 1])], cpuCount: 2))
    fixture.port.refusing = [1]
    XCTAssertNotNil(fixture.actuator.requestFrequency(cluster: 0, hz: 1_000_000_000, now: 0))
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1), .refused)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1), .current)
    var status = try XCTUnwrap(fixture.actuator.status(cluster: 0))
    XCTAssertTrue(status.refusedCurrent)
    XCTAssertEqual(status.refusedWrites, 1)
    XCTAssertEqual(fixture.port.value(1), 0)

    // The CPU tries again when told to, and a new request starts clean.
    fixture.port.refusing = []
    fixture.actuator.invalidate(cpu: 1)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 1), .applied)
    XCTAssertEqual(fixture.port.value(1), 1)
    XCTAssertNotNil(fixture.actuator.requestFrequency(cluster: 0, hz: 2_000_000_000, now: 0))
    status = try XCTUnwrap(fixture.actuator.status(cluster: 0))
    XCTAssertFalse(status.refusedCurrent)
    XCTAssertEqual(status.refusedWrites, 1)
  }

  func testACPUThatLostItsContextWritesTheRequestAgain() throws {
    let fixture = try XCTUnwrap(Fixture([(.everyCPU, [0]), (.anyCPU, [1, 2])], cpuCount: 3))
    XCTAssertNotNil(fixture.actuator.requestFrequency(cluster: 0, hz: 2_000_000_000, now: 0))
    fixture.cpus.current = 1
    XCTAssertNotNil(fixture.actuator.requestFrequency(cluster: 1, hz: 2_000_000_000, now: 0))
    fixture.port.registers[0].store(0, ordering: .sequentiallyConsistent)
    fixture.port.registers[2].store(0, ordering: .sequentiallyConsistent)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 0), .current)
    fixture.actuator.invalidate(cpu: 0)
    fixture.actuator.invalidate(cpu: 2)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 0), .applied)
    XCTAssertEqual(fixture.actuator.applyPending(cpu: 2), .applied)
    XCTAssertEqual(fixture.port.value(0), 2)
    XCTAssertEqual(fixture.port.value(2), 18)
    fixture.actuator.invalidate(cpu: 7)
  }

  func testTheEffectiveTimeCountsTheTransitionAndAnotherCPUsDelay() throws {
    let fixture = try XCTUnwrap(
      Fixture([(.everyCPU, [0]), (.everyCPU, [1, 2])], cpuCount: 3, remoteDelay: 4_000_000))
    let alone = try XCTUnwrap(
      fixture.actuator.requestFrequency(cluster: 0, hz: 1_000_000_000, now: 500))
    let slower = try XCTUnwrap(
      fixture.actuator.requestFrequency(cluster: 0, hz: 3_000_000_000, now: 500))
    let shared = try XCTUnwrap(
      fixture.actuator.requestFrequency(cluster: 1, hz: 1_000_000_000, now: 500))
    XCTAssertGreaterThan(alone, 500)
    // A longer transition is effective later, and waiting for another CPU later still.
    XCTAssertGreaterThan(slower, alone)
    XCTAssertEqual(shared - alone, 4_000_000)
    XCTAssertEqual(
      fixture.actuator.requestFrequency(cluster: 0, hz: 1_000_000_000, now: .max - 1), .max)
  }

  func testADescriptionThatCannotBeDrivenIsRefusedWithItsReason() {
    typealias Actuator = ClusterFrequencyActuator<ModelPort, ModelCPUs>
    func failure(
      _ clusters: [FrequencyClusterDescription], _ cpuClusters: [UInt32], hz: [UInt64],
      bytes: Int? = nil, aligned: Bool = true
    ) -> FrequencyActuatorFailure? {
      let points = hz.map { FrequencyControlPoint(hz: $0, control: 1, transitionNanoseconds: 0) }
      let need = Actuator.byteCount(clusterCount: clusters.count, cpuCount: cpuClusters.count) ?? 0
      return clusters.withUnsafeBufferPointer { clusters in
        cpuClusters.withUnsafeBufferPointer { cpuClusters in
          points.withUnsafeBufferPointer { points in
            Actuator.failure(
              memoryBytes: bytes ?? need, aligned: aligned, clusters: clusters,
              cpuClusters: cpuClusters, points: points)
          }
        }
      }
    }
    let one = FrequencyClusterDescription(pointStart: 0, pointCount: 2, coordination: .everyCPU)
    XCTAssertNil(failure([one], [0, Actuator.noCluster], hz: [1, 2]))
    XCTAssertEqual(failure([], [0], hz: [1, 2]), .empty)
    XCTAssertEqual(failure([one], [], hz: [1, 2]), .empty)
    XCTAssertEqual(failure([one], [0], hz: [1, 2], bytes: 8), .storage)
    XCTAssertEqual(failure([one], [0], hz: [1, 2], aligned: false), .storage)
    XCTAssertEqual(failure([one], [0], hz: [2, 2]), .points)
    XCTAssertEqual(failure([one], [0], hz: [0, 2]), .points)
    XCTAssertEqual(failure([one], [0], hz: [1]), .points)
    XCTAssertEqual(
      failure(
        [FrequencyClusterDescription(pointStart: 0, pointCount: 0, coordination: .anyCPU)], [0],
        hz: [1]), .points)
    XCTAssertEqual(failure([one], [1], hz: [1, 2]), .cpuCluster)
  }

  /// CPUs that pass on their own threads while the scheduler keeps asking:
  /// when the asking stops, every CPU's register holds the last request.
  func testCPUsConvergeOnTheLastRequestWhileRequestsKeepComing() throws {
    // CPUs 2 to 4 share one request register; the requester is CPU 4, a
    // CPU of that cluster and none of the other.
    let fixture = try XCTUnwrap(
      Fixture([(.everyCPU, [0, 1]), (.anyCPU, [2, 3, 4])], cpuCount: 5, record: false))
    fixture.port.shared = [2: 2, 3: 2, 4: 2]
    fixture.cpus.current = 4
    let actuator = fixture.actuator
    let stop = Atomic<Bool>(false)
    let group = DispatchGroup()
    for cpu in 0..<4 {
      group.enter()
      Thread.detachNewThread {
        while !stop.load(ordering: .relaxed) { _ = actuator.applyPending(cpu: cpu) }
        _ = actuator.applyPending(cpu: cpu)
        group.leave()
      }
    }
    let frequencies: [UInt64] = [1_000_000_000, 2_000_000_000, 3_000_000_000]
    var last: [UInt64] = [0, 0]
    for round in 0..<200_000 {
      let cluster = round & 1
      last[cluster] = frequencies[(round / 2 + round / 7) % 3]
      XCTAssertNotNil(
        fixture.actuator.requestFrequency(cluster: UInt32(cluster), hz: last[cluster], now: 0))
      if round % 1_000 == 0 {
        // Let the shared cluster be changed from outside it too.
        fixture.cpus.current = fixture.cpus.current == 4 ? 5 : 4
      }
    }
    stop.store(true, ordering: .relaxed)
    group.wait()
    _ = actuator.applyPending(cpu: 2)
    let first = UInt64(frequencies.firstIndex(of: last[0])! + 1)
    let second = UInt64(16 + frequencies.firstIndex(of: last[1])! + 1)
    XCTAssertEqual(fixture.port.value(0), first)
    XCTAssertEqual(fixture.port.value(1), first)
    XCTAssertEqual(fixture.port.value(2), second)
    XCTAssertEqual(fixture.actuator.status(cluster: 0)?.pendingCPUs, 0)
    XCTAssertEqual(fixture.actuator.status(cluster: 1)?.pendingCPUs, 0)
  }

  /// A request and a CPU's pass cost the same on a small machine and a
  /// large one: both read one cluster and one CPU.
  func testRequestAndPassDoNotGrowWithTheMachine() throws {
    func measure(clusterCount: Int) throws -> (request: Double, pass: Double) {
      let shape = (0..<clusterCount).map { cluster in
        (FrequencyCoordination.everyCPU, Array(cluster * 4..<cluster * 4 + 4))
      }
      let fixture = try XCTUnwrap(Fixture(shape, cpuCount: clusterCount * 4, record: false))
      let frequencies: [UInt64] = [1_000_000_000, 2_000_000_000, 3_000_000_000]
      let rounds = 200_000
      var best = (request: Double.infinity, pass: Double.infinity)
      for _ in 0..<5 {
        var clock = ContinuousClock.now
        for round in 0..<rounds {
          let cluster = (round &* 7919) % clusterCount
          fixture.cpus.current = cluster * 4
          _ = fixture.actuator.requestFrequency(
            cluster: UInt32(cluster), hz: frequencies[round % 3], now: 0)
        }
        var elapsed = ContinuousClock.now - clock
        best.request = min(
          best.request, Double(elapsed.components.attoseconds) / 1e9 / Double(rounds)
            + Double(elapsed.components.seconds) * 1e9 / Double(rounds))
        clock = ContinuousClock.now
        for round in 0..<rounds {
          _ = fixture.actuator.applyPending(cpu: (round &* 7919) % (clusterCount * 4))
        }
        elapsed = ContinuousClock.now - clock
        best.pass = min(
          best.pass, Double(elapsed.components.attoseconds) / 1e9 / Double(rounds)
            + Double(elapsed.components.seconds) * 1e9 / Double(rounds))
      }
      return best
    }
    let small = try measure(clusterCount: 4)
    let large = try measure(clusterCount: 1_024)
    print(
      "frequency actuator: request \(small.request) ns on 16 CPUs, \(large.request) ns on 4,096;"
        + " pass \(small.pass) ns and \(large.pass) ns")
    XCTAssertLessThan(large.request, small.request * 4 + 200)
    XCTAssertLessThan(large.pass, small.pass * 4 + 200)
  }
}

final class PerformanceRegisterTests: XCTestCase {
  private func memoryRegister(
    width: UInt8, offset: UInt8, access: UInt8 = 0
  ) -> PerformanceRegister {
    PerformanceRegister(
      space: PerformanceRegister.systemMemory, bitWidth: width, bitOffset: offset,
      accessSize: access, address: 0)
  }

  func testAFieldIsReplacedAndItsNeighboursKept() {
    let field = memoryRegister(width: 8, offset: 16)
    XCTAssertEqual(field.merging(0x7f, into: 0xaabb_ccdd), 0xaa7f_ccdd)
    XCTAssertEqual(field.merging(0, into: .max), 0xffff_ffff_ff00_ffff)
    // A value wider than the field is not cut down to another request.
    XCTAssertNil(field.merging(0x100, into: 0))
    XCTAssertEqual(memoryRegister(width: 64, offset: 0).merging(.max, into: 0), .max)
    XCTAssertNil(memoryRegister(width: 0, offset: 0).merging(0, into: 0))
    XCTAssertNil(memoryRegister(width: 16, offset: 56).merging(0, into: 0))
  }

  func testAnAccessCoversItsField() {
    XCTAssertEqual(memoryRegister(width: 8, offset: 0).accessBytes, 1)
    XCTAssertEqual(memoryRegister(width: 8, offset: 16).accessBytes, 4)
    XCTAssertEqual(memoryRegister(width: 32, offset: 8).accessBytes, 8)
    XCTAssertEqual(memoryRegister(width: 8, offset: 0, access: 3).accessBytes, 4)
    // A stated access that does not reach the field, and an unknown code.
    XCTAssertNil(memoryRegister(width: 8, offset: 16, access: 1).accessBytes)
    XCTAssertNil(memoryRegister(width: 8, offset: 0, access: 5).accessBytes)
  }

  func testMappedRegistersTakeARequestInTheirOwnWidth() throws {
    let memory = UnsafeMutableRawPointer.allocate(byteCount: 32, alignment: 8)
    defer { memory.deallocate() }
    memory.initializeMemory(as: UInt8.self, repeating: 0xee, count: 32)
    let desired = try XCTUnwrap(
      MappedPerformanceRegister(address: memory, register: memoryRegister(width: 8, offset: 16)))
    let maximum = try XCTUnwrap(
      MappedPerformanceRegister(
        address: memory + 8, register: memoryRegister(width: 16, offset: 0)))
    let byte = try XCTUnwrap(
      MappedPerformanceRegister(
        address: memory + 17, register: memoryRegister(width: 8, offset: 0)))
    let targets = UnsafeMutableBufferPointer<MappedPerformanceTarget>.allocate(capacity: 3)
    defer { targets.deallocate() }
    targets.initializeElement(at: 0, to: MappedPerformanceTarget(desired: desired, maximum: maximum))
    targets.initializeElement(at: 1, to: MappedPerformanceTarget(desired: byte))
    targets.initializeElement(at: 2, to: MappedPerformanceTarget(desired: nil))
    let port = MappedPerformancePort(targets: UnsafeBufferPointer(targets))

    XCTAssertTrue(port.request(0x42, cpu: 0))
    // The field changed inside its 32-bit unit; the two-byte limit was
    // written whole; nothing outside either access was touched.
    XCTAssertEqual(memory.load(as: UInt32.self).littleEndian, 0xee42_eeee)
    XCTAssertEqual(memory.load(fromByteOffset: 4, as: UInt32.self), 0xeeee_eeee)
    XCTAssertEqual(memory.load(fromByteOffset: 8, as: UInt16.self).littleEndian, 0x0042)
    XCTAssertEqual(memory.load(fromByteOffset: 10, as: UInt16.self), 0xeeee)

    // A level one of the two registers cannot hold changes neither.
    XCTAssertFalse(port.request(0x1ff, cpu: 0))
    XCTAssertEqual(memory.load(as: UInt32.self).littleEndian, 0xee42_eeee)
    XCTAssertEqual(memory.load(fromByteOffset: 8, as: UInt16.self).littleEndian, 0x0042)

    XCTAssertTrue(port.request(0x07, cpu: 1))
    XCTAssertEqual(memory.load(fromByteOffset: 16, as: UInt32.self).littleEndian, 0xeeee_07ee)
    XCTAssertTrue(port.drives(cpu: 1))
    XCTAssertFalse(port.drives(cpu: 2))
    XCTAssertFalse(port.request(1, cpu: 2))
    XCTAssertFalse(port.request(1, cpu: 3))
  }

  func testOnlyAnAlignedRegisterInSystemMemoryIsMapped() {
    let memory = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 8)
    defer { memory.deallocate() }
    XCTAssertNil(
      MappedPerformanceRegister(address: memory + 2, register: memoryRegister(width: 32, offset: 0)))
    XCTAssertNil(
      MappedPerformanceRegister(
        address: memory,
        register: PerformanceRegister(
          space: PerformanceRegister.fixedHardware, bitWidth: 32, bitOffset: 0, accessSize: 0,
          address: 0x199)))
    XCTAssertNil(
      MappedPerformanceRegister(address: memory, register: memoryRegister(width: 0, offset: 0)))
  }

  func testCollaborativeLevelsFollowTheFirmwaresTwoPoints() throws {
    // 400 MHz at level 10, 2 GHz at level 50, up to level 80.
    let scale = try XCTUnwrap(
      CollaborativePerformanceScale(
        lowestPerformance: 10, nominalPerformance: 50, highestPerformance: 80,
        lowestHz: 400_000_000, nominalHz: 2_000_000_000))
    XCTAssertEqual(scale.performance(hz: 400_000_000), 10)
    XCTAssertEqual(scale.performance(hz: 2_000_000_000), 50)
    XCTAssertEqual(scale.performance(hz: 1_200_000_000), 30)
    XCTAssertEqual(scale.performance(hz: 3_200_000_000), 80)
    // Between two levels the lower one: a cap is not exceeded.
    XCTAssertEqual(scale.performance(hz: 1_239_999_999), 30)
    XCTAssertNil(scale.performance(hz: 399_999_999))
    XCTAssertNil(scale.performance(hz: 3_240_000_000))

    // Without a stated lowest frequency, performance is proportional.
    let proportional = try XCTUnwrap(
      CollaborativePerformanceScale(
        lowestPerformance: 5, nominalPerformance: 100, highestPerformance: 120,
        lowestHz: 0, nominalHz: 2_000_000_000))
    XCTAssertEqual(proportional.performance(hz: 1_000_000_000), 50)
    XCTAssertEqual(proportional.performance(hz: 2_400_000_000), 120)
    XCTAssertNil(proportional.performance(hz: 80_000_000))

    XCTAssertNil(
      CollaborativePerformanceScale(
        lowestPerformance: 60, nominalPerformance: 50, highestPerformance: 80, lowestHz: 0,
        nominalHz: 1))
    XCTAssertNil(
      CollaborativePerformanceScale(
        lowestPerformance: 10, nominalPerformance: 50, highestPerformance: 80,
        lowestHz: 2_000_000_000, nominalHz: 2_000_000_000))
    XCTAssertNil(
      CollaborativePerformanceScale(
        lowestPerformance: 10, nominalPerformance: 50, highestPerformance: 80, lowestHz: 0,
        nominalHz: 0))
  }

  func testCollaborativeControlPointsAreTheSchedulersFrequencies() throws {
    let scale = try XCTUnwrap(
      CollaborativePerformanceScale(
        lowestPerformance: 10, nominalPerformance: 50, highestPerformance: 80,
        lowestHz: 400_000_000, nominalHz: 2_000_000_000))
    let points = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(capacity: 3)
    defer { points.deallocate() }
    let written = [UInt64(400_000_000), 1_200_000_000, 2_000_000_000].withUnsafeBufferPointer {
      scale.controlPoints(frequencies: $0, transitionNanoseconds: 7, into: points)
    }
    XCTAssertEqual(written, 3)
    XCTAssertEqual(points.map(\.control), [10, 30, 50])
    XCTAssertEqual(points.map(\.hz), [400_000_000, 1_200_000_000, 2_000_000_000])
    // Not ascending, a frequency with no level, and too little room.
    XCTAssertNil(
      [UInt64(1_200_000_000), 400_000_000].withUnsafeBufferPointer {
        scale.controlPoints(frequencies: $0, transitionNanoseconds: 7, into: points)
      })
    XCTAssertNil(
      [UInt64(100)].withUnsafeBufferPointer {
        scale.controlPoints(frequencies: $0, transitionNanoseconds: 7, into: points)
      })
    XCTAssertNil(
      [UInt64](repeating: 0, count: 4).withUnsafeBufferPointer {
        scale.controlPoints(frequencies: $0, transitionNanoseconds: 7, into: points)
      })
  }

  /// §26.4 rule 1 from the scheduler's side: the frequency pass keeps a
  /// thermal ceiling in force, and the level it means is what the CPU's
  /// registers hold afterwards.
  func testTheSchedulersCeilingReachesTheRegisters() throws {
    struct OneCPU: FrequencyActuatorCPUs {
      func currentCPU() -> Int { 0 }
      func prompt(cpu: Int) -> Bool { true }
    }
    typealias Actuator = ClusterFrequencyActuator<MappedPerformancePort, OneCPU>
    let registers = UnsafeMutableRawPointer.allocate(byteCount: 8, alignment: 8)
    defer { registers.deallocate() }
    registers.initializeMemory(as: UInt64.self, repeating: 0, count: 1)
    // An HWP-shaped request word: the limit in bits 8 to 15, the desired
    // level in bits 16 to 23.
    let desired = try XCTUnwrap(
      MappedPerformanceRegister(
        address: registers,
        register: PerformanceRegister(
          space: 0, bitWidth: 8, bitOffset: 16, accessSize: 4, address: 0)))
    let maximum = try XCTUnwrap(
      MappedPerformanceRegister(
        address: registers,
        register: PerformanceRegister(
          space: 0, bitWidth: 8, bitOffset: 8, accessSize: 4, address: 0)))
    let targets = UnsafeMutableBufferPointer<MappedPerformanceTarget>.allocate(capacity: 1)
    defer { targets.deallocate() }
    targets.initializeElement(at: 0, to: MappedPerformanceTarget(desired: desired, maximum: maximum))

    let scale = try XCTUnwrap(
      CollaborativePerformanceScale(
        lowestPerformance: 10, nominalPerformance: 50, highestPerformance: 80,
        lowestHz: 400_000_000, nominalHz: 2_000_000_000))
    let hz: [UInt64] = [400_000_000, 1_200_000_000, 2_000_000_000, 3_200_000_000]
    let control = UnsafeMutableBufferPointer<FrequencyControlPoint>.allocate(capacity: 4)
    defer { control.deallocate() }
    XCTAssertEqual(
      hz.withUnsafeBufferPointer {
        scale.controlPoints(frequencies: $0, transitionNanoseconds: 50_000, into: control)
      }, 4)
    let clusters = UnsafeMutableBufferPointer<FrequencyClusterDescription>.allocate(capacity: 1)
    defer { clusters.deallocate() }
    clusters.initializeElement(
      at: 0, to: FrequencyClusterDescription(pointStart: 0, pointCount: 4, coordination: .everyCPU))
    let cpuClusters = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: 1)
    defer { cpuClusters.deallocate() }
    cpuClusters.initializeElement(at: 0, to: 0)
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: try XCTUnwrap(Actuator.byteCount(clusterCount: 1, cpuCount: 1)), alignment: 8)
    defer { memory.deallocate() }
    let actuator = try XCTUnwrap(
      Actuator(
        initializing: memory, clusters: UnsafeBufferPointer(clusters),
        cpuClusters: UnsafeBufferPointer(cpuClusters), points: UnsafeBufferPointer(control),
        remoteDelayNanoseconds: 0, port: MappedPerformancePort(targets: UnsafeBufferPointer(targets)),
        cpus: OneCPU()))
    var hardware = EnergyFrequencyActuator(actuator: actuator, observer: RecordingObserver())

    let points = hz.enumerated().map {
      FrequencyPoint(hz: $0.element, capacity: UInt32($0.offset + 1) * 256, energy: 1)
    }
    var frequency = ClusterFrequencyControl()
    func level() -> (maximum: UInt32, desired: UInt32) {
      let word = registers.load(as: UInt32.self).littleEndian
      return (word >> 8 & 0xff, word >> 16 & 0xff)
    }
    points.withUnsafeBufferPointer { points in
      // The governor wants the fastest point and nothing limits it.
      var step = frequency.apply(
        selection: 3, cluster: 0, now: 0, points: points, thermalCeilingHz: .max,
        hardware: &hardware)
      XCTAssertEqual(step.outcome, .requested(effectiveAt: 50_000))
      XCTAssertEqual(level().desired, 80)
      XCTAssertEqual(level().maximum, 80)
      // The zones heat: with nothing new from the governor the pass still
      // brings the cluster under the ceiling.
      step = frequency.apply(
        selection: nil, cluster: 0, now: 1_000, points: points, thermalCeilingHz: 1_500_000_000,
        hardware: &hardware)
      XCTAssertEqual(step.point, 1)
      XCTAssertEqual(level().desired, 30)
      XCTAssertEqual(level().maximum, 30)
      // A ceiling below every point: the slowest the hardware has.
      step = frequency.apply(
        selection: nil, cluster: 0, now: 2_000, points: points, thermalCeilingHz: 100_000_000,
        hardware: &hardware)
      XCTAssertTrue(step.ceilingUnmet)
      XCTAssertEqual(level().desired, 10)
      XCTAssertEqual(level().maximum, 10)
    }
    XCTAssertEqual(hardware.status(cluster: 0)?.requestedHz, 400_000_000)
    XCTAssertEqual(hardware.observer.cpus, [0, 0, 0])
    XCTAssertEqual(
      hardware.observer.frequencies, [3_200_000_000, 1_200_000_000, 400_000_000])
  }
}
