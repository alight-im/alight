import TarwinCounterKernel
import TarwinCounters
import TarwinTrace
import XCTest

/// The OB-141 interrupt bridge: a PMU interrupt is acknowledged inside the
/// CPU's counter ownership and becomes canonical sample-ring evidence through
/// the counter object's nonwaiting session path.
final class CounterInterruptTests: XCTestCase {
  private let sampling = PerformanceSessionCreateFlags.sampleRing

  private func threadMembership(_ scope: CounterScope, _ target: UInt64, _ actual: UInt64) -> Bool {
    scope == .system || target == actual
  }

  private func overflow(
    _ host: Host, target: UInt64, monotonic: UInt64 = 99
  ) -> KernelCounterOverflowReport {
    let scratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(PerformanceSampleLayout.recordBytes), alignment: 64)
    defer { scratch.deallocate() }
    return performanceCounterOverflow(
      machine: host.machine(), space: UnsafePointer(host.counters), cpu: 0,
      monotonicNanos: monotonic, target: target,
      interruptedPC: 0x5000, framePointer: true, shadowStack: false, firstFrame: 0,
      targetInScope: threadMembership,
      frameStep: { _ in nil }, shadowPC: { _ in nil }, scratch: scratch)
  }

  private func littleEndian(_ byte: (UInt64) -> UInt8, _ at: UInt64, _ count: UInt64) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<count { value |= UInt64(byte(at + index)) << (index * 8) }
    return value
  }

  func testOverflowInterruptStoresOneCanonicalSampleWithoutTokenScanning() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let selection = CounterSelection(event: .instructions, period: 4096)!
    host.run(thread: thread.koid, process: client.koid, on: 0)
    let created = client.create(scope: 1 | sampling, target: thread.name)
    XCTAssertEqual(created.status, 0)
    XCTAssertEqual(client.start(created.first, selection), 0)

    // Only hardware slot zero is busy in this setup. The bridge never sees or
    // scans that slot's token: CpuCounters.overflow supplies it exactly once.
    host.units[0].overflowPending = 1
    let report = overflow(host, target: thread.koid)
    XCTAssertTrue(report.recognized)
    XCTAssertEqual(report.samples, 1)
    XCTAssertEqual(report.stored, 1)
    XCTAssertEqual(report.noSample, 0)
    XCTAssertEqual(report.lost, 0)

    guard var service = PerformanceSampleServiceRing(mapping: host.sampleRingRegions[0]) else {
      return XCTFail("the sampling session created a canonical ring")
    }
    var monotonic: UInt64 = 0
    var target: UInt64 = 0
    var backend: UInt8 = 0
    var pc: UInt64 = 0
    XCTAssertEqual(
      service.step { count, byte in
        XCTAssertEqual(count, PerformanceSampleLayout.headerBytes + 8)
        monotonic = littleEndian(byte, 8, 8)
        target = littleEndian(byte, 16, 8)
        backend = byte(1)
        pc = littleEndian(byte, PerformanceSampleLayout.headerBytes, 8)
        return true
      }, .progress)
    XCTAssertEqual(monotonic, 99)
    XCTAssertEqual(target, thread.koid)
    XCTAssertEqual(backend, PerformanceSampleBackend.framePointer.rawValue)
    XCTAssertEqual(pc, 0x5000)
    XCTAssertEqual(service.view.lost, 0)
  }

  func testStatisticalExtensionSampleUsesPrecisePCAndBackend() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let selection = CounterSelection(event: .instructions, period: 4096)!
    host.units[0].hasStatisticalSampling = true
    host.run(thread: thread.koid, process: client.koid, on: 0)
    let created = client.create(scope: 1 | sampling, target: thread.name)
    XCTAssertEqual(created.status, 0)
    XCTAssertEqual(client.start(created.first, selection), 0)

    guard let slot = host.units[0].selections.firstIndex(where: { $0 != nil }) else {
      return XCTFail("the sampling session adopted a hardware counter")
    }
    host.units[0].preciseSamples[slot].append(
      PreciseSample(source: .intelPEBS, pc: 0x6100, kernel: false, address: 0x7100, latency: 17))
    host.units[0].samplingPending = UInt64(1) << UInt64(slot)
    let report = overflow(host, target: thread.koid)
    XCTAssertEqual(report.stored, 1)
    XCTAssertTrue(host.units[0].detachedSampling[slot])

    guard var service = PerformanceSampleServiceRing(mapping: host.sampleRingRegions[0]) else {
      return XCTFail("the sampling session created a canonical ring")
    }
    var backend: UInt8 = 0
    var pc: UInt64 = 0
    XCTAssertEqual(
      service.step { _, byte in
        backend = byte(1)
        pc = littleEndian(byte, PerformanceSampleLayout.headerBytes, 8)
        return true
      }, .progress)
    XCTAssertEqual(backend, PerformanceSampleBackend.intelPEBS.rawValue)
    XCTAssertEqual(pc, 0x6100)
  }

  func testNonSamplingSessionInterruptIsAcknowledgedWithoutRingEvidence() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let selection = CounterSelection(event: .instructions, period: 4096)!
    host.run(thread: thread.koid, process: client.koid, on: 0)
    let created = client.create(scope: 1, target: thread.name)
    XCTAssertEqual(created.status, 0)
    XCTAssertEqual(client.start(created.first, selection), 0)
    XCTAssertEqual(host.sampleRingRegions.count, 0)

    host.units[0].overflowPending = 1
    let report = overflow(host, target: thread.koid)
    XCTAssertTrue(report.recognized)
    XCTAssertEqual(report.samples, 1)
    XCTAssertEqual(report.stored, 0)
    XCTAssertEqual(report.noSample, 1)
    XCTAssertEqual(report.invalid, 0)
    XCTAssertEqual(report.lost, 0)
  }

  func testNoPendingCounterSampleIsNotRecognizedAsCounterInterrupt() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let report = overflow(host, target: thread.koid)
    XCTAssertFalse(report.recognized)
    XCTAssertEqual(report, KernelCounterOverflowReport())
  }

  func testFullRingLossIsAcknowledgedAndCountedOncePerInterruptSample() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let selection = CounterSelection(event: .instructions, period: 4096)!
    host.run(thread: thread.koid, process: client.koid, on: 0)
    let created = client.create(scope: 1 | sampling, target: thread.name)
    XCTAssertEqual(client.start(created.first, selection), 0)

    // Fill the small 4,096-byte transport without draining it. The records
    // here are 32 bytes, so the 128th sample stores and later samples report
    // full rather than overwriting unconsumed evidence.
    var stored: UInt64 = 0
    for index in 0..<130 {
      host.units[0].overflowPending = 1
      let report = overflow(host, target: thread.koid, monotonic: UInt64(100 + index))
      XCTAssertEqual(report.samples, 1)
      if report.stored == 1 { stored += 1 }
    }
    XCTAssertEqual(stored, 128)
    guard let view = PerformanceSampleRingView(mapping: host.sampleRingRegions[0]) else {
      return XCTFail("the sampling session created a canonical ring")
    }
    XCTAssertGreaterThan(view.lost, 0)

    host.units[0].overflowPending = 1
    let report = overflow(host, target: thread.koid, monotonic: 500)
    XCTAssertEqual(report.samples, 1)
    XCTAssertEqual(report.full, 1)
    XCTAssertEqual(report.lost, 1)
  }

  func testStoredOverflowWakesTheWaitingSampleReaderOnceWithTokenAndOwner() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let selection = CounterSelection(event: .instructions, period: 4096)!
    host.run(thread: thread.koid, process: client.koid, on: 0)
    let created = client.create(scope: 1 | sampling, target: thread.name)
    XCTAssertEqual(created.status, 0)
    XCTAssertEqual(client.start(created.first, selection), 0)
    guard let view = PerformanceSampleRingView(mapping: host.sampleRingRegions[0]) else {
      return XCTFail("the sampling session created a canonical ring")
    }
    view.announceWaiting()

    let scratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(PerformanceSampleLayout.recordBytes), alignment: 64)
    defer { scratch.deallocate() }
    var wakes: [(token: UInt64, owner: UInt64)] = []
    host.units[0].overflowPending = 1
    let report = performanceCounterOverflow(
      machine: host.machine(), space: UnsafePointer(host.counters), cpu: 0,
      monotonicNanos: 99, target: thread.koid,
      interruptedPC: 0x5000, framePointer: true, shadowStack: false, firstFrame: 0,
      targetInScope: threadMembership,
      frameStep: { _ in nil }, shadowPC: { _ in nil },
      wakeReader: { token, owner in wakes.append((token, owner)) },
      scratch: scratch)
    XCTAssertEqual(report.stored, 1)
    XCTAssertEqual(report.readerWakes, 1)
    XCTAssertEqual(wakes.count, 1)
    XCTAssertEqual(wakes.first?.owner, client.koid)
    XCTAssertNotEqual(wakes.first?.token ?? 0, 0)
    XCTAssertFalse(view.waiting)

    host.units[0].overflowPending = 1
    let second = overflow(host, target: thread.koid, monotonic: 100)
    XCTAssertEqual(second.stored, 1)
    XCTAssertEqual(second.readerWakes, 0)
    XCTAssertEqual(wakes.count, 1)
  }
}
