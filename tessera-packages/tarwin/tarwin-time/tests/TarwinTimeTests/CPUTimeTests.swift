import TarwinTime
import Testing

@Test func simultaneousRunsMigrationAndExitKeepExactProcessTime() {
  var lanes = [CPUTimeLane](repeating: CPUTimeLane(), count: 2)
  lanes.withUnsafeMutableBufferPointer {
    guard var p = ProcessCPUTime(id: 99, frequency: 3, lanes: $0),
      var a = ThreadCPUTime(id: 10, process: 99), var b = ThreadCPUTime(id: 11, process: 99),
      var other = ThreadCPUTime(id: 10, process: 100),
      let runA = p.begin(&a, on: 1, counter: 100), let runB = p.begin(&b, on: 0, counter: 2)
    else { Issue.record(); return }
    #expect(p.begin(&a, on: 0, counter: 2) == nil)
    #expect(p.begin(&other, on: 1, counter: 101) == nil)
    #expect(p.processNanoseconds(sample: { $0 == 1 ? 101 : 4 }) == 1_000_000_000)
    #expect(p.processAccounting(sample: { $0 == 1 ? 101 : 4 }) == ProcessCPUAccountingSample(
      nanoseconds: 1_000_000_000, activeConsumers: 2))
    #expect(p.processNanoseconds(sample: { $0 == 1 ? nil : 4 }) == nil)
    #expect(p.processAccounting(sample: { $0 == 1 ? nil : 4 }) == nil)
    #expect(p.threadNanoseconds(a, sample: { _ in 99 }) == nil)
    #expect(p.threadNanoseconds(b, sample: { _ in 4 }) == 666_666_666)
    #expect(p.end(runA, thread: &a, counter: 99) == false)
    #expect(p.end(runA, thread: &b, counter: 102) == false)
    #expect(p.end(runB, thread: &b, counter: 4) == true)
    #expect(p.end(runA, thread: &a, counter: 101) == true)
    #expect(p.processNanoseconds(sample: { _ in Issue.record(); return nil }) == 1_000_000_000)
    #expect(p.processAccounting(sample: { _ in Issue.record(); return nil }) == ProcessCPUAccountingSample(
      nanoseconds: 1_000_000_000, activeConsumers: 0))
    #expect(p.begin(&a, on: 0, counter: 3) == nil)
    guard let migrated = p.begin(&a, on: 0, counter: 5) else { Issue.record(); return }
    #expect(p.end(runA, thread: &a, counter: 102) == false)
    #expect(p.end(migrated, thread: &a, counter: 7) == true)
    guard let resumed = p.begin(&a, on: 0, counter: 9) else { Issue.record(); return }
    #expect(p.end(migrated, thread: &a, counter: 10) == false)
    #expect(p.end(resumed, thread: &a, counter: 9) == true)
    #expect(p.threadNanoseconds(a, sample: { _ in nil }) == 1_000_000_000)
    #expect(p.processNanoseconds(sample: { _ in nil }) == 1_666_666_666)
  }
}

@Test func refusesUnrepresentableCPUTimeWithoutWrapping() {
  var lanes = [CPUTimeLane](repeating: CPUTimeLane(), count: 2)
  lanes.withUnsafeMutableBufferPointer {
    guard var p = ProcessCPUTime(id: 1, frequency: 1_000_000_000, lanes: $0),
      var a = ThreadCPUTime(id: 1, process: 1), var b = ThreadCPUTime(id: 2, process: 1),
      let run = p.begin(&a, on: 0, counter: 0), p.end(run, thread: &a, counter: .max),
      let next = p.begin(&a, on: 1, counter: 1) else { Issue.record(); return }
    #expect(p.threadNanoseconds(a, sample: { _ in 2 }) == nil)
    #expect(p.processNanoseconds(sample: { _ in 2 }) == nil)
    #expect(p.end(next, thread: &a, counter: 2) == false)
    #expect(p.begin(&b, on: 1, counter: 2) == nil)
  }
}

@Test func activeLaneIndexMatchesReferenceAcrossRandomRunBoundaries() {
  var lanes = [CPUTimeLane](repeating: CPUTimeLane(), count: 16)
  lanes.withUnsafeMutableBufferPointer { storage in
    guard var process = ProcessCPUTime(id: 55, frequency: 1_000_000_000, lanes: storage)
    else { Issue.record(); return }
    let threads = UnsafeMutablePointer<ThreadCPUTime>.allocate(capacity: 16)
    var initializedThreads = 0
    defer {
      threads.deinitialize(count: initializedThreads)
      threads.deallocate()
    }
    for index in 0..<16 {
      guard let thread = ThreadCPUTime(id: UInt64(index + 1), process: 55)
      else { Issue.record(); return }
      threads.advanced(by: index).initialize(to: thread)
      initializedThreads += 1
    }
    var counters = [UInt64](repeating: 0, count: 16)
    var runs = [Int: CPUTimeRun]()
    var laneThread = [Int?](repeating: nil, count: 16)
    var laneStart = [UInt64](repeating: 0, count: 16)
    var activeLanes = Set<Int>()
    var completedTicks: UInt64 = 0
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    func random(_ bound: Int) -> Int {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((state >> 11) % UInt64(bound))
    }

    for _ in 0..<1_000 {
      let cpu = random(16)
      counters[cpu] += UInt64(random(5))
      if let run = runs[cpu], random(3) != 0 {
        let threadIndex = laneThread[cpu]!
        let elapsed = counters[cpu] - laneStart[cpu]
        let ended = process.end(run, thread: &threads[threadIndex], counter: counters[cpu])
        #expect(ended)
        guard ended else { return }
        completedTicks += elapsed
        runs[cpu] = nil
        laneThread[cpu] = nil
        activeLanes.remove(cpu)
      } else if runs[cpu] == nil {
        let firstThread = random(16)
        for attempt in 0..<16 {
          let threadIndex = (firstThread + attempt) % 16
          if !laneThread.contains(threadIndex) {
            let begun = process.begin(&threads[threadIndex], on: cpu, counter: counters[cpu])
            #expect(begun != nil)
            guard let begun else { return }
            laneThread[cpu] = threadIndex
            laneStart[cpu] = counters[cpu]
            runs[cpu] = begun
            activeLanes.insert(cpu)
            break
          }
        }
      }

      var expected = completedTicks
      for active in activeLanes {
        expected += counters[active] - laneStart[active]
      }
      let sample = process.processAccounting { lane in
        if !activeLanes.contains(lane) { Issue.record("sampled an inactive lane") }
        return counters[lane]
      }
      #expect(sample == ProcessCPUAccountingSample(
        nanoseconds: expected, activeConsumers: UInt64(activeLanes.count)))
    }

    for cpu in runs.keys.sorted() {
      let threadIndex = laneThread[cpu]!
      let ended = process.end(runs[cpu]!, thread: &threads[threadIndex], counter: counters[cpu])
      #expect(ended)
    }
    #expect(process.processAccounting { _ in
      Issue.record("sampled with no active lanes")
      return nil
    }?.activeConsumers == 0)
  }
}
