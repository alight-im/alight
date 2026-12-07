import TarwinTrace
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import PerfettoExport

private func kernelUserFanInBenchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private final class FanInKernelUserBox {
  let traceStorage: UnsafeMutableRawBufferPointer
  let logStorage: UnsafeMutableRawBufferPointer
  let fallbackStorage: UnsafeMutableRawBufferPointer
  let rings: KernelTraceRings
  let log: KernelLog
  var evidence: PerfettoTraceEvidence
  let fallbackToken: PerfettoTraceEvidenceKernelUserToken
  let capacity: UInt64 = 64

  init?(rings ringCount: Int = 2, slots kernelUserSlots: Int = 2) {
    guard let traceBytes = KernelTraceRings.storageBytes(cpus: 1, capacity: 64),
      let logBytes = KernelLog.storageBytes(capacity: 64),
      let fallbackBytes = KernelUserTraceRingLayout.regionBytes(rings: UInt64(ringCount), capacity: 64)
    else { return nil }
    let traceStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(traceBytes), alignment: 4096)
    let logStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(logBytes), alignment: 4096)
    let fallbackStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: Int(fallbackBytes), alignment: 4096)
    fallbackStorage.initializeMemory(as: UInt8.self, repeating: 0)
    func put(_ offset: Int, _ value: UInt64, _ count: Int) {
      for index in 0..<count {
        fallbackStorage.storeBytes(
          of: UInt8((value >> UInt64(index * 8)) & 255), toByteOffset: offset + index, as: UInt8.self)
      }
    }
    put(0, UInt64(KernelUserTraceRingLayout.magic), 4)
    put(4, UInt64(KernelUserTraceRingLayout.version), 2)
    put(6, UInt64(ringCount), 2)
    put(8, 64, 4)
    put(12, KernelUserTraceRingLayout.slotBytes, 4)
    guard let rings = KernelTraceRings(storage: traceStorage, cpus: 1, capacity: 64),
      let log = KernelLog(storage: logStorage, capacity: 64, filter: KernelLogFilter(defaultLevel: .trace)),
      let traceRegion = rings.ringRegion(cpu: 0),
      var evidence = PerfettoTraceEvidence(
        logMapping: log.ringRegion, traceMappings: [traceRegion],
        userCapacity: 0, counterCapacity: 8, kernelUserCapacity: kernelUserSlots),
      let fallbackToken = evidence.attachKernelUserTrace(mapping: fallbackStorage, ring: 0)
    else {
      traceStorage.deallocate()
      logStorage.deallocate()
      fallbackStorage.deallocate()
      return nil
    }
    self.traceStorage = traceStorage
    self.logStorage = logStorage
    self.fallbackStorage = fallbackStorage
    self.rings = rings
    self.log = log
    self.evidence = evidence
    self.fallbackToken = fallbackToken
  }

  deinit {
    traceStorage.deallocate()
    logStorage.deallocate()
    fallbackStorage.deallocate()
  }

  private func ringBase(_ ring: UInt64) -> UnsafeMutableRawPointer {
    let ringBytes = KernelUserTraceRingLayout.ringBytes(capacity: capacity)!
    return fallbackStorage.baseAddress! + Int(4096 + ring * ringBytes)
  }

  func writeFallback(
    ring: UInt64 = 0, event: UInt64, thread: UInt64 = 300, monotonic: UInt64 = 70
  ) {
    let slot = event & 63
    let slotBase = ringBase(ring) + Int(4096 + slot * KernelUserTraceRingLayout.slotBytes)
    for index in 0..<8 {
      slotBase.storeBytes(of: 0, toByteOffset: index, as: UInt8.self)
      slotBase.storeBytes(of: UInt8((thread >> UInt64(index * 8)) & 255), toByteOffset: 8 + index, as: UInt8.self)
    }
    slotBase.storeBytes(of: 111, toByteOffset: 0, as: UInt8.self)
    let record = slotBase + Int(KernelUserTraceRingLayout.attributionBytes)
    let encoded = encodeUserTraceRecord(
      monotonic, .instant, 0, 0, 3, { UInt8(97 + Int($0)) },
      4, { UInt8(110 + Int($0)) }, 0, { _ in 0 },
      { offset, byte in record.storeBytes(of: byte, toByteOffset: Int(offset), as: UInt8.self) })
    precondition(encoded)
    let head = event + 1
    for index in 0..<8 {
      ringBase(ring).storeBytes(
        of: UInt8((head >> UInt64(index * 8)) & 255), toByteOffset: 64 + index, as: UInt8.self)
    }
  }

  func step() -> DrainResult { evidence.step { _ in true } }
  func attachDuplicate() -> PerfettoTraceEvidenceKernelUserToken? {
    evidence.attachKernelUserTrace(mapping: fallbackStorage, ring: 0)
  }
  func detach() -> Bool { evidence.detachKernelUserTrace(fallbackToken) }
  func detach(_ token: PerfettoTraceEvidenceKernelUserToken) -> Bool {
    evidence.detachKernelUserTrace(token)
  }
  func attachDirectory() -> [PerfettoTraceEvidenceKernelUserToken]? {
    evidence.attachKernelUserTraceDirectory(mapping: fallbackStorage)
  }
}

@Test func fallbackRingsJoinTheFairFanInWithoutStarvingKernelEvidence() throws {
  let box = try #require(FanInKernelUserBox())
  #expect(box.evidence.activeKernelUserCount == 1)
  #expect(box.attachDuplicate() == nil)

  // Kernel evidence is first in the fair order. With no kernel record, the
  // busy fallback ring is reached and exports one complete attributed event.
  box.writeFallback(event: 0, thread: 300, monotonic: 70)
  var progressed = false
  for _ in 0..<4 where !progressed { progressed = box.step() == .progress }
  #expect(progressed)
  #expect(box.evidence.kernelUserConsumed(box.fallbackToken) == 1)

  // A detached token cannot inspect or detach a later occupant of its slot.
  #expect(box.detach())
  #expect(box.evidence.activeKernelUserCount == 0)
  #expect(box.evidence.kernelUserConsumed(box.fallbackToken) == nil)

  // Directory attachment is the service composition surface for per-CPU
  // fallback rings: every ring becomes an independent fair source in one call.
  let tokens = try #require(box.attachDirectory())
  #expect(tokens.count == 2 && box.evidence.activeKernelUserCount == 2)
}

@Test func fallbackFanInConsumptionIsIndexedAcrossManyEvents() throws {
  let box = try #require(FanInKernelUserBox())
  var produced: UInt64 = 0
  while produced < 64 {
    box.writeFallback(event: produced, thread: 300 + (produced & 3), monotonic: 100 + produced)
    produced += 1
  }
  var accepted: UInt64 = 0
  while accepted < 64 {
    let result = box.step()
    if result == .progress { accepted += 1 }
    if result == .invalid || result == .backpressure { break }
  }
  #expect(box.evidence.kernelUserConsumed(box.fallbackToken) == 64)
}

/// Scale benchmark for fallback fan-in ownership. Attaching, detaching and
/// draining one ring uses generation-indexed fixed slots and the dense active
/// list; neither the configured slot population nor a long replacement history
/// may turn those operations into scans.
@Test func fallbackFanInCostDoesNotGrowWithSlotCapacityOrReplacementHistory() throws {
  func cost(slots: Int, replacements: Int) throws -> Double {
    let box = try #require(FanInKernelUserBox(slots: slots))
    var token = box.fallbackToken
    for _ in 0..<replacements {
      #expect(box.detach(token))
      token = try #require(box.attachDuplicate())
    }
    box.writeFallback(event: 0, thread: 300, monotonic: 100)
    #expect(box.step() == .progress)
    var produced: UInt64 = 1
    var best = UInt64.max
    for _ in 0..<64 {
      box.writeFallback(event: produced, thread: 300, monotonic: 100 + produced)
      let start = kernelUserFanInBenchmarkNanoseconds()
      let result = box.step()
      let elapsed = kernelUserFanInBenchmarkNanoseconds() - start
      #expect(result == .progress)
      best = min(best, elapsed)
      produced += 1
    }
    return Double(best)
  }

  let small = try cost(slots: 2, replacements: 0)
  let large = try cost(slots: 512, replacements: 200)
  print("fallback fan-in: 2 slots \(small) ns/event; 512 slots after 200 replacements \(large) ns/event")
  // Both measurements perform the same kernel-empty check plus one fallback
  // record export. The shared-machine allowance distinguishes a scan of the
  // slot table or replacement history from unoptimized test-build noise.
  #expect(large <= small * 8 + 20_000)
}
