import TarwinABI
import TarwinCounterKernel
import TarwinCounters
import TarwinObject
import TarwinSyscall
import TarwinTrace
import XCTest

/// The OB-136 composition: a PerformanceSession that asks for sampling owns
/// a canonical TPSR Memory object, counter tokens are reverse-associated
/// before adoption, and the overflow path writes through the persistent
/// producer without waiting.
final class SampleRingTests: XCTestCase {
  private func testLittleEndian(_ byte: (UInt64) -> UInt8, _ at: UInt64, _ count: UInt64) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<count { value |= UInt64(byte(at + index)) << (index * 8) }
    return value
  }

  private let instructions = CounterSelection(event: .instructions)!
  private let sampling = PerformanceSessionCreateFlags.sampleRing

  private func threadMembership(_ scope: CounterScope, _ target: UInt64, _ actual: UInt64) -> Bool {
    scope == .system || target == actual
  }

  private func scanForStoredSample(
    _ host: Host, target: UInt64, generation: UInt64 = 1
  ) -> (token: UInt64, result: PerformanceSampleRingWriteResult) {
    let scratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(PerformanceSampleLayout.recordBytes), alignment: 64)
    defer { scratch.deallocate() }
    var last: PerformanceSampleRingWriteResult = .noSample
    for number: UInt64 in 1...64 {
      let token = generation << 17 | number
      let result = host.counters.pointee.performanceOverflowSample(
        token: token, cpu: 0, monotonicNanos: 99, target: target,
        precise: nil, interruptedPC: 0x5000, framePointer: true, shadowStack: false,
        firstFrame: 0, targetInScope: threadMembership,
        frameStep: { _ in nil }, shadowPC: { _ in nil }, scratch: scratch)
      last = result
      if result == .stored { return (token, result) }
    }
    return (0, last)
  }

  func testSamplingCreationReturnsSessionAndReadOnlyRingHandles() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let created = client.create(scope: 1 | sampling, target: thread.name)
    XCTAssertEqual(created.status, 0)
    XCTAssertNotEqual(created.first, 0)
    XCTAssertNotEqual(created.second, 0)
    XCTAssertNotEqual(created.first, created.second)
    XCTAssertEqual(host.sampleRingRegions.count, 1)
    XCTAssertEqual(host.sampleRingHeaders[0].pointee.kind, TarwinKind.memory)

    // The transport exists before the session starts and has the canonical
    // version-1 TPSR header the owner can map.
    let ring = PerformanceSampleRingView(mapping: host.sampleRingRegions[0])
    XCTAssertNotNil(ring)
    XCTAssertEqual(ring?.capacity, 4096)
    XCTAssertEqual(ring?.head(), 0)
    XCTAssertEqual(ring?.lost, 0)

    // A plain creation is unchanged: no second result word and no Memory.
    let plain = client.create(scope: 1, target: thread.name)
    XCTAssertEqual(plain.status, 0)
    XCTAssertEqual(plain.second, 0)
    XCTAssertEqual(host.sampleRingRegions.count, 1)
  }

  func testOverflowTokenWritesOneCanonicalSampleBeforeAdoptionBoundary() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let created = client.create(scope: 1 | sampling, target: thread.name)
    XCTAssertEqual(created.status, 0)
    XCTAssertEqual(client.start(created.first, instructions), 0)

    let found = scanForStoredSample(host, target: thread.koid)
    XCTAssertEqual(found.result, .stored)
    XCTAssertNotEqual(found.token, 0)

    guard var service = PerformanceSampleServiceRing(mapping: host.sampleRingRegions[0]) else {
      return XCTFail("the created transport is a canonical TPSR ring")
    }
    var length: UInt64 = 0
    var backend: UInt8 = 0
    var sampledPC: UInt64 = 0
    var sampleTarget: UInt64 = 0
    XCTAssertEqual(
      service.step { count, byte in
        length = count
        backend = byte(1)
        sampleTarget = testLittleEndian(byte, 16, 8)
        sampledPC = testLittleEndian(byte, PerformanceSampleLayout.headerBytes, 8)
        return true
      }, .progress)
    XCTAssertEqual(length, PerformanceSampleLayout.headerBytes + 8)
    XCTAssertEqual(backend, PerformanceSampleBackend.framePointer.rawValue)
    XCTAssertEqual(sampleTarget, thread.koid)
    XCTAssertEqual(sampledPC, 0x5000)
    XCTAssertEqual(service.view.lost, 0)
  }

  func testStopWithdrawsTheTokenAndRestartPublishesANewGeneration() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let created = client.create(scope: 1 | sampling, target: thread.name)
    XCTAssertEqual(client.start(created.first, instructions), 0)
    let first = scanForStoredSample(host, target: thread.koid)
    XCTAssertEqual(first.result, .stored)
    XCTAssertEqual(client.stop(created.first), 0)

    // The exact old token no longer resolves to the object, while a restart
    // receives and publishes the table's next generation for that slot.
    let scratch = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(PerformanceSampleLayout.recordBytes), alignment: 64)
    defer { scratch.deallocate() }
    XCTAssertEqual(
      host.counters.pointee.performanceOverflowSample(
        token: first.token, cpu: 0, monotonicNanos: 100, target: thread.koid,
        precise: nil, interruptedPC: 0x5000, framePointer: true, shadowStack: false,
        firstFrame: 0, targetInScope: threadMembership,
        frameStep: { _ in nil }, shadowPC: { _ in nil }, scratch: scratch),
      .noSample)

    XCTAssertEqual(client.start(created.first, instructions), 0)
    var restarted: (token: UInt64, result: PerformanceSampleRingWriteResult) = (0, .noSample)
    for generation: UInt64 in 1...4 {
      restarted = scanForStoredSample(host, target: thread.koid, generation: generation)
      if restarted.result == .stored { break }
    }
    XCTAssertEqual(restarted.result, .stored)
    XCTAssertNotEqual(restarted.token, first.token)
  }

  func testSessionDestructionKeepsUserRingAliveButEndsKernelWrites() {
    let host = Host()
    var client = Client(host)
    let thread = client.thread()
    let created = client.create(scope: 1 | sampling, target: thread.name)
    XCTAssertEqual(client.start(created.first, instructions), 0)
    client.close(created.first)
    XCTAssertEqual(host.counters.pointee.sessionCount, 0)
    // The user-visible handle is a live Memory reference, so session
    // destruction releases only the kernel writer's reference.
    XCTAssertEqual(host.read { $0.destroyedMemoryObjects }, 0)

    let closed = scanForStoredSample(host, target: thread.koid)
    XCTAssertNotEqual(closed.result, .stored)
    client.close(created.second)
    XCTAssertEqual(host.read { $0.destroyedMemoryObjects }, 1)
  }

  func testCreationRollbackLeavesNoRingBehindWhenTheHandleTableIsFull() {
    let host = Host()
    var small = Client(host, handles: 1)
    let thread = small.thread()
    XCTAssertNotEqual(thread.name, 0)
    XCTAssertEqual(small.create(scope: 1 | sampling, target: thread.name).status, status(33))
    host.tick()
    XCTAssertEqual(host.counters.pointee.sessionCount, 0)
    XCTAssertEqual(host.read { $0.destroyedMemoryObjects }, 1)
  }
}
