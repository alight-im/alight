import XCTest

@testable import TarwinObject

private func withLargeProcess(
  _ count: Int,
  _ body: (inout ProcessExecution, borrowing JobTree, UnsafeMutableBufferPointer<ThreadExecution>) -> Void
) {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  let slots = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: count)
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  let headers = UnsafeMutableBufferPointer<ObjectHeader>.allocate(capacity: count + 2)
  let records = UnsafeMutableBufferPointer<ThreadExecution>.allocate(capacity: count)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  slots.initialize(repeating: ThreadSlot())
  defer {
    for i in 0..<count {
      (records.baseAddress! + i).deinitialize(count: 1)
      (headers.baseAddress! + 2 + i).deinitialize(count: 1)
    }
    (headers.baseAddress! + 1).deinitialize(count: 1)
    headers.baseAddress!.deinitialize(count: 1)
    cells.deinitialize()
    cells.deallocate()
    records.deallocate()
    headers.deallocate()
    slots.deinitialize()
    slots.deallocate()
    members.deinitialize()
    members.deallocate()
    jobs.deinitialize()
    jobs.deallocate()
  }

  let ids = KoidSource()
  let root = headers.baseAddress!
  root.initialize(to: ObjectHeader(source: ids, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!)
  let limits = JobLimits(
    processes: 1, threadsPerProcess: UInt32(count), handlesPerProcess: 32,
    footprint: .max, cpuShare: 10, maxQos: 5, jetsamBand: 3, ioRank: 2,
    entitlements: .max, denials: 0, killOnClose: false)
  guard let tree = JobTree(jobs: jobs, members: members, root: root.pointee, limits: limits)
  else { return XCTFail("job tree setup") }
  let processHeader = root + 1
  processHeader.initialize(
    to: ObjectHeader(
      source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.process, maximumRights: 0)!)
  guard var process = ProcessExecution(
    header: .init(processHeader), job: tree.root, tree: tree,
    slots: slots, cells: cells, salt: 91)
  else { return XCTFail("process setup") }
  for i in 0..<count {
    let header = root + 2 + i
    header.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: root.pointee.koid, kind: TarwinKind.thread, maximumRights: 0)!)
    (records.baseAddress! + i).initialize(
      to: ThreadExecution(header: .init(header), process: process.member, job: tree.root)!)
  }
  body(&process, tree, records)
}

final class ProcessScalingTests: XCTestCase {
  func testThreadIndexSurvivesLargeCancellationAndReadmission() {
    let count = 512
    withLargeProcess(count) { process, tree, records in
      var live: [Int] = []
      for i in 0..<count {
        XCTAssertEqual(
          process.join(records.baseAddress! + i, qos: 0, realtimeEntitled: false, tree: tree),
          .added)
        live.append(i)
      }

      var removed: [Int] = []
      var random: UInt64 = 0x243F_6A88_85A3_08D3
      while live.count > count / 2 {
        random ^= random << 13
        random ^= random >> 7
        random ^= random << 17
        let index = Int(random % UInt64(live.count))
        let i = live.remove(at: index)
        let id = (records.baseAddress! + i).pointee.header.pointee.koid
        XCTAssertTrue(process.cancelJoin(id, retire: { _ in XCTFail("live thread retired") }))
        XCTAssertNil(process.threadPhase(id))
        XCTAssertFalse(process.cancelJoin(id, retire: { _ in }))
        removed.append(i)
      }
      for i in live {
        let id = (records.baseAddress! + i).pointee.header.pointee.koid
        XCTAssertEqual(process.threadPhase(id), .created)
      }
      for i in removed.reversed() {
        XCTAssertEqual(
          process.join(records.baseAddress! + i, qos: 0, realtimeEntitled: false, tree: tree),
          .added)
      }
      for i in 0..<count {
        let id = (records.baseAddress! + i).pointee.header.pointee.koid
        XCTAssertEqual(process.threadPhase(id), .created)
        XCTAssertTrue(process.cancelJoin(id, retire: { _ in XCTFail("live thread retired") }))
      }
      XCTAssertEqual(process.threadCount, 0)
    }
  }

  func testExitStopVisitsOnlyAdmittedThreadsInIndexOrder() {
    let count = 128
    withLargeProcess(count) { process, tree, records in
      var expected: [UInt64] = []
      for i in stride(from: 0, to: count, by: 3) {
        XCTAssertEqual(
          process.join(records.baseAddress! + i, qos: 0, realtimeEntitled: false, tree: tree),
          .added)
        expected.append((records.baseAddress! + i).pointee.header.pointee.koid)
      }
      // Remove every fifth admitted thread. Exit still visits exactly the
      // remaining live registry entries, never empty slots or cancelled nodes.
      for i in stride(from: 0, to: count, by: 15) {
        let id = (records.baseAddress! + i).pointee.header.pointee.koid
        XCTAssertTrue(process.cancelJoin(id, retire: { _ in XCTFail("live thread retired") }))
        expected.removeAll { $0 == id }
      }
      expected.sort()
      var stopped: [UInt64] = []
      XCTAssertTrue(process.requestExit(TaskExit(.killed, code: 9), tree: tree) { stopped.append($0) })
      XCTAssertEqual(stopped, expected)
    }
  }

  /// Exit-stop publication is a lifecycle hot path for large processes. This
  /// sparse-but-large registry would make a slot-array scan proportional to
  /// capacity; the intrusive in-order walk is proportional only to the two
  /// admitted threads. Repeated visits keep the workload measurable without
  /// mutating registry state.
  func testActiveThreadVisitBenchmarkAtSparseCapacity() {
    let count = 4096
    withLargeProcess(count) { process, tree, records in
      for i in [0, count - 1] {
        guard process.join(records.baseAddress! + i, qos: 0, realtimeEntitled: false, tree: tree)
          == .added
        else { return XCTFail("initial join failed") }
      }
      var visited = 0
      measureKernelOperations {
        for _ in 0..<1024 {
          process.visitActiveThreads { _ in visited &+= 1 }
        }
      }
      XCTAssertGreaterThan(visited, 0)
    }
  }

  /// Admission and completion are process hot paths. The self-restoring
  /// cancel/rejoin rotation keeps a full thread table occupied; slot scanning
  /// would make every iteration proportional to capacity, while the intrusive
  /// index and free chain remain logarithmic/constant.
  func testThreadCancelAndRejoinBenchmarkAtScale() {
    let count = 1024
    withLargeProcess(count) { process, tree, records in
      for i in 0..<count {
        guard process.join(records.baseAddress! + i, qos: 0, realtimeEntitled: false, tree: tree)
          == .added
        else { return XCTFail("initial join failed") }
      }
      var random: UInt64 = 0x9E37_79B9_7F4A_7C15
      var failed = false
      measureKernelOperations {
        for _ in 0..<1024 {
          random ^= random << 13
          random ^= random >> 7
          random ^= random << 17
          let i = Int(random % UInt64(count))
          let thread = records.baseAddress! + i
          let id = thread.pointee.header.pointee.koid
          if !process.cancelJoin(id, retire: { _ in failed = true }) {
            failed = true
            continue
          }
          if process.join(thread, qos: 0, realtimeEntitled: false, tree: tree) != .added {
            failed = true
          }
        }
      }
      XCTAssertFalse(failed)
    }
  }
}
