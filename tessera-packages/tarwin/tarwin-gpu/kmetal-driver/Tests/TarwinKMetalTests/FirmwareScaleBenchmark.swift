import TarwinKMetal
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func firmwareClock() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_MONOTONIC, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// One complete firmware image/start/stop/drain/retire lifecycle over fixed
/// caller storage. The lifecycle deliberately reuses slots so the measurement
/// includes generation replacement rather than only first-use admission.
private func firmwareLifecycleCost(capacity: Int, iterations: Int) -> UInt64? {
  let slots = UnsafeMutableBufferPointer<KMetalFirmwareImageSlot>.allocate(capacity: capacity)
  slots.initialize(repeating: KMetalFirmwareImageSlot())
  defer {
    slots.deinitialize()
    slots.deallocate()
  }
  guard let adapter = KMetalFirmwareAdapter(
    adapter: 31, family: 7, hardwareRevision: 3, epoch: 7,
    preservesExecutionState: false),
    var firmware = KMetalFirmwareController(slots: slots, adapter: adapter, initialPhase: .stopped)
  else { return nil }
  let memory = KMetalFirmwareMemoryProof(
    allocation: 71, translation: 81, address: 0x20_0000, offset: 0, bytes: 4096,
    access: KMetalBufferAccess.deviceRead, slotEpoch: 7, frozen: true)
  let evidence = KMetalFirmwareEvidence(
    form: .verifiedImage, verifier: 91, family: 7, hardwareRevision: 3,
    firmwareRevision: 19, interface: 5,
    digest: KMetalFirmwareDigest(1, 2, 3, 4), bytes: 4096)
  var completed = 0
  var best = UInt64.max
  for _ in 0..<8 {
    let start = firmwareClock()
    for _ in 0..<iterations {
      guard let image = firmware.admit(memory: memory, evidence: evidence),
        let startTicket = firmware.beginStart(image),
        firmware.complete(startTicket, evidence: .completed(.running)) == .accepted,
        let stopTicket = firmware.beginStop(),
        firmware.complete(stopTicket, evidence: .completed(.stopped)) == .accepted,
        firmware.imageReferenceDrained(image),
        firmware.retire(image, translationDrained: { true }) == .released
      else { continue }
      completed &+= 1
    }
    best = min(best, firmwareClock() - start)
  }
  guard completed != 0 else { return nil }
  return best
}

/// Firmware admission and lifecycle operations are direct-indexed generation
/// work. Their cost may not grow with image-table capacity or lifecycle
/// history, because adapter power transitions sit on reset and recovery paths.
final class KMetalFirmwareScaleBenchmarkTests: XCTestCase {
  func testLifecycleCostDoesNotGrowWithCapacityOrHistory() {
    let iterations = 8_000
    guard let few = firmwareLifecycleCost(capacity: 4, iterations: iterations),
      let many = firmwareLifecycleCost(capacity: 1024, iterations: iterations)
    else { return XCTFail("firmware benchmark setup refused") }
    print(
      "kmetal firmware lifecycle: \(Double(few) / Double(iterations)) ns with 4 slots, "
        + "\(Double(many) / Double(iterations)) with 1024")
    XCTAssertLessThanOrEqual(
      many, few * 3, "firmware lifecycle grew from \(few) to \(many) ns")
  }
}
