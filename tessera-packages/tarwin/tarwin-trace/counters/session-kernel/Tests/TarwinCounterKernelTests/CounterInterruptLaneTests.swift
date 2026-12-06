import TarwinCounterKernel
import TarwinCounters
import TarwinTrace
import XCTest

/// The architecture-facing composition half of OB-141: fixed per-CPU scratch,
/// validated frame/return-stack walking and the canonical overflow bridge as
/// one live-PMU entry surface.
final class CounterInterruptLaneTests: XCTestCase {
  private let sampling = PerformanceSessionCreateFlags.sampleRing

  private func makeLanes(_ count: UInt64 = 2) -> (
    lanes: KernelCounterInterruptLanes, region: UnsafeMutableRawBufferPointer
  )? {
    guard let bytes = KernelCounterInterruptLanes.regionBytes(cpuCount: count) else { return nil }
    let region = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(bytes), alignment: 64)
    guard let lanes = KernelCounterInterruptLanes(region: region, cpuCount: count) else {
      region.deallocate()
      return nil
    }
    return (lanes, region)
  }

  private func startSamplingSession(_ host: Host) -> (client: Client, thread: (name: UInt64, koid: UInt64))? {
    var client = Client(host)
    let thread = client.thread()
    host.run(thread: thread.koid, process: client.koid, on: 0)
    let selection = CounterSelection(event: .instructions, period: 4096)!
    let created = client.create(scope: 1 | sampling, target: thread.name)
    guard created.status == 0, client.start(created.first, selection) == 0 else { return nil }
    return (client, thread)
  }

  private func littleEndian(_ byte: (UInt64) -> UInt8, _ at: UInt64, _ count: UInt64) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<count { value |= UInt64(byte(at + index)) << (index * 8) }
    return value
  }

  private func drainSamplePCs(_ region: UnsafeMutableRawBufferPointer) -> (
    frameCount: UInt64, shadowCount: UInt64, pcs: [UInt64]
  )? {
    guard var service = PerformanceSampleServiceRing(mapping: region) else { return nil }
    var answer: (frameCount: UInt64, shadowCount: UInt64, pcs: [UInt64])?
    _ = service.step { count, byte in
      guard let header = parsePerformanceSample(count, byte) else { return false }
      var pcs: [UInt64] = []
      for index in 0..<header.frameCount + header.shadowCount {
        pcs.append(littleEndian(byte, PerformanceSampleLayout.headerBytes + index * 8, 8))
      }
      answer = (header.frameCount, header.shadowCount, pcs)
      return true
    }
    return answer
  }

  func testWalkerBridgeStoresTheExactInterruptedFrameAndShadowEvidence() throws {
    let host = Host()
    guard let started = startSamplingSession(host),
      let laneBox = makeLanes()
    else { return XCTFail("the sampling lane composition did not initialize") }
    defer { laneBox.region.deallocate() }

    let frameMemory = try XCTUnwrap(PerformanceMemoryRange(base: 0x1000, end: 0x2000))
    let frameWalker = PerformanceFrameWalker(layout: .x64, memory: frameMemory)
    let frameWords: [UInt64: UInt64] = [
      0x1000: 0x1080, 0x1008: 0xaaa,
      0x1080: 0, 0x1088: 0xbbb,
    ]
    let shadowMemory = try XCTUnwrap(PerformanceMemoryRange(base: 0x2000, end: 0x3000))
    let returnStack = try XCTUnwrap(
      PerformanceReturnStack(memory: shadowMemory, newestPointer: 0x2fe8))
    let shadowWords: [UInt64: UInt64] = [0x2fe8: 0xddd, 0x2ff0: 0xeee]

    host.units[0].overflowPending = 1
    let report = performanceCounterOverflowWithWalkers(
      machine: host.machine(), space: UnsafePointer(host.counters),
      lanes: laneBox.lanes, cpu: 0,
      monotonicNanos: 99, target: started.thread.koid,
      interruptedProcess: started.client.koid,
      interruptedPC: 0x5000, firstFrame: 0x1000,
      frameWalker: frameWalker, returnStack: returnStack,
      readFrameWord: { frameWords[$0] },
      readShadowWord: { shadowWords[$0] })
    XCTAssertEqual(report?.stored, 1)

    let sample = try XCTUnwrap(drainSamplePCs(host.sampleRingRegions[0]))
    XCTAssertEqual(
      [sample.frameCount, sample.shadowCount] + sample.pcs,
      [3, 2, 0x5000, 0xaaa, 0xbbb, 0xddd, 0xeee])
  }

  func testInvalidChainLinksTruncateEvidenceWithoutTouchingTheInterruptedPC() throws {
    let host = Host()
    guard let started = startSamplingSession(host),
      let laneBox = makeLanes()
    else { return XCTFail("the sampling lane composition did not initialize") }
    defer { laneBox.region.deallocate() }

    let frameMemory = try XCTUnwrap(PerformanceMemoryRange(base: 0x1000, end: 0x2000))
    let frameWalker = PerformanceFrameWalker(layout: .x64, memory: frameMemory)
    // The caller link regresses, so even this frame's return PC cannot become
    // evidence: accepting it would reward one corrupted link with a plausible
    // chain prefix. The interrupted PC remains exact evidence of the sample.
    let frameWords: [UInt64: UInt64] = [0x1080: 0x1000, 0x1088: 0xaaa]
    let shadowMemory = try XCTUnwrap(PerformanceMemoryRange(base: 0x2000, end: 0x3000))
    let returnStack = try XCTUnwrap(
      PerformanceReturnStack(memory: shadowMemory, newestPointer: 0x3000))

    host.units[0].overflowPending = 1
    let report = performanceCounterOverflowWithWalkers(
      machine: host.machine(), space: UnsafePointer(host.counters),
      lanes: laneBox.lanes, cpu: 0,
      monotonicNanos: 99, target: started.thread.koid,
      interruptedProcess: started.client.koid,
      interruptedPC: 0x5000, firstFrame: 0x1080,
      frameWalker: frameWalker, returnStack: returnStack,
      readFrameWord: { frameWords[$0] },
      readShadowWord: { _ in 0xddd })
    XCTAssertEqual(report?.stored, 1)

    let sample = try XCTUnwrap(drainSamplePCs(host.sampleRingRegions[0]))
    XCTAssertEqual(sample.frameCount, 1)
    XCTAssertEqual(sample.shadowCount, 0)
    XCTAssertEqual(sample.pcs, [0x5000])
  }

  func testACPUWithoutALaneDoesNotAcknowledgeThePMU() throws {
    let host = Host()
    guard let started = startSamplingSession(host),
      let laneBox = makeLanes(1)
    else { return XCTFail("the sampling lane composition did not initialize") }
    defer { laneBox.region.deallocate() }
    host.units[1].overflowPending = 1

    let frameMemory = try XCTUnwrap(PerformanceMemoryRange(base: 0x1000, end: 0x2000))
    let report = performanceCounterOverflowWithWalkers(
      machine: host.machine(cpu: 1), space: UnsafePointer(host.counters),
      lanes: laneBox.lanes, cpu: 1,
      monotonicNanos: 99, target: started.thread.koid,
      interruptedProcess: started.client.koid,
      interruptedPC: 0x5000, firstFrame: 0,
      frameWalker: PerformanceFrameWalker(layout: .x64, memory: frameMemory),
      returnStack: nil,
      readFrameWord: { _ in nil },
      readShadowWord: { _ in nil })
    XCTAssertTrue(report == nil && host.units[1].overflowPending == 1)
  }

  func testInterruptLanesAreCacheLineIsolatedPerCPU() throws {
    guard let laneBox = makeLanes(2) else { return XCTFail("the lanes did not initialize") }
    defer { laneBox.region.deallocate() }
    let zero = try XCTUnwrap(laneBox.lanes.scratch(forCPU: 0))
    let one = try XCTUnwrap(laneBox.lanes.scratch(forCPU: 1))
    let zeroBase = try XCTUnwrap(zero.baseAddress)
    let oneBase = try XCTUnwrap(one.baseAddress)
    XCTAssertEqual(
      UInt(bitPattern: oneBase) - UInt(bitPattern: zeroBase),
      UInt(KernelCounterInterruptLanes.laneBytes))
  }
}
