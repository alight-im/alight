import TarwinObserve
import TarwinProbe
import TarwinTrace

/// The architecture a test kernel runs on: a clock that advances on every
/// reading, an instruction meter, and a probe entry that records the lanes
/// it was handed and answers with a chosen verdict.
final class TestPlatform: KernelObserverPlatform, @unchecked Sendable {
  var clock: UInt64 = 1_000
  var clockReadings = 0
  var meterReadings = 0
  var instructions: UInt64 = 0
  var instructionsPerProbe: UInt64 = 3
  var verdict: UInt64 = 0
  var entered: [(image: UInt64, hook: ProbeHook, lanes: [UInt64])] = []
  /// What the probe found at the first two bytes of each hit's packet.
  var packetHeads: [UInt64?] = []

  func monotonicNanos() -> UInt64 {
    clockReadings += 1
    clock += 7
    return clock
  }

  func retiredInstructions() -> UInt64 {
    meterReadings += 1
    return instructions
  }

  func enterProbe(image: UInt64, context: borrowing ProbeContext, packet: ProbePacket) -> UInt64 {
    entered.append((image, context.hook, context.withLanes { Array($0) }))
    packetHeads.append(packet.read(at: 0, width: 2))
    instructions += instructionsPerProbe
    return verdict
  }
}

/// A booted observer with the storage it lives in. Tests call
/// `kernel.observer` in statements: test macros cannot capture a noncopyable
/// value.
final class TestKernel {
  let platform = TestPlatform()
  let traceStorage: UnsafeMutableRawBufferPointer
  let hookStorage: UnsafeMutableRawBufferPointer
  var observer: KernelObserver<TestPlatform>

  init?(cpus: UInt64 = 4, capacity: UInt64 = 64, additionalPoints: UInt64 = 8) {
    guard let traceBytes = KernelTraceRings.storageBytes(cpus: cpus, capacity: capacity),
      let hookBytes = KernelObserver<TestPlatform>.hookStorageBytes(
        additionalPoints: additionalPoints)
    else { return nil }
    traceStorage = .allocate(byteCount: Int(traceBytes), alignment: 4096)
    hookStorage = .allocate(
      byteCount: Int(hookBytes), alignment: MemoryLayout<ProbeHookPoint>.alignment)
    guard
      let observer = KernelObserver(
        platform: platform, cpus: cpus, ringCapacity: capacity, traceStorage: traceStorage,
        hookStorage: hookStorage)
    else {
      traceStorage.deallocate()
      hookStorage.deallocate()
      return nil
    }
    self.observer = observer
  }

  deinit {
    traceStorage.deallocate()
    hookStorage.deallocate()
  }

  func point(_ identifier: UInt64) -> UnsafePointer<ProbeHookPoint>? {
    observer.point(identifier)
  }
  func region(_ cpu: UInt64) -> UnsafeMutableRawBufferPointer? {
    observer.trace.ringRegion(cpu: cpu)
  }

  var hooks: KernelHookIdentifiers { observer.hooks }

  func trace(_ kinds: TraceKind...) {
    for kind in kinds { _ = observer.trace.gate.set(kind, enabled: true) }
  }

  /// Arm `image` at a hook point the way a completed attach leaves it.
  func arm(_ identifier: UInt64, image: UInt64, bound: UInt64 = 1_000) -> Bool {
    guard let point = observer.point(identifier) else { return false }
    return point.pointee.claim(image: image)
      && point.pointee.arm(image: image, worstCaseCost: bound)
  }

  func failures(_ identifier: UInt64) -> UInt64 {
    observer.point(identifier)?.pointee.failureCount ?? .max
  }

  func register(_ hook: ProbeHook) -> UInt64? { observer.registerPoint(hook) }

  /// Everything the trace service finds on `cpu`'s ring, in order.
  func events(cpu: UInt64) -> [(time: UInt64, event: KernelEvent)] {
    guard let region = observer.trace.ringRegion(cpu: cpu),
      let view = KernelTraceRingView(mapping: region)
    else { return [] }
    var found: [(UInt64, KernelEvent)] = []
    var tail: UInt64 = 0
    while tail < view.head() {
      let slot = tail & (view.capacity - 1)
      guard let record = parseKernelTraceRecord({ view.copyByte(slot, $0) ?? 0xFF }),
        let event = KernelEvent(record)
      else { break }
      found.append((record.monotonicNanos, event))
      tail += 1
    }
    return found
  }
}
