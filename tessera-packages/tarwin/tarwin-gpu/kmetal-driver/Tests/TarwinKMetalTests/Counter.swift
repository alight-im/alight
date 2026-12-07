import TarwinKMetal
import XCTest

/// A memory-backed counter device: two hardware counters whose values the
/// test sets, with every reset recorded.
private final class CounterHarness: KMetalCounterDevice {
  var values: [UInt64: UInt64] = [:]
  var resets: [UInt64] = []
  var refuseReset = false

  func readCounter(_ familyIndex: UInt64) -> UInt64? {
    values[familyIndex] ?? 0
  }

  func resetCounter(_ familyIndex: UInt64) -> Bool {
    resets.append(familyIndex)
    if refuseReset { return false }
    values[familyIndex] = 0
    return true
  }
}

private func withCounterDevice<Device: KMetalCounterDevice>(
  capacity: Int = 8,
  device: Device,
  operations: UInt64 = KMetalOperation.render | KMetalOperation.performance,
  _ body: (inout KMetalCounterTable<Device>, inout KMetalContext) -> Void
) {
  var counterSlots = [KMetalCounterSlot](repeating: KMetalCounterSlot(), count: capacity)
  var indexSlots = [KMetalCounterIndexSlot](repeating: KMetalCounterIndexSlot(), count: capacity * 2)
  counterSlots.withUnsafeMutableBufferPointer { counterSlots in
    indexSlots.withUnsafeMutableBufferPointer { indexSlots in
      guard var counters = KMetalCounterTable(
        slots: counterSlots, index: indexSlots, device: device),
        var context = KMetalContext(
          process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
      else { return XCTFail("setup refused") }
      body(&counters, &context)
    }
  }
}

private func withCounters(
  capacity: Int = 8,
  operations: UInt64 = KMetalOperation.render | KMetalOperation.performance,
  _ body: (inout KMetalCounterTable<CounterHarness>, inout KMetalContext) -> Void
) {
  withCounterDevice(
    capacity: capacity, device: CounterHarness(), operations: operations, body)
}

/// Performance counters as device resources (Tarwin.md section 22.10 rule 3).
final class KMetalCounterTests: XCTestCase {
  private func registered(
    _ counters: inout KMetalCounterTable<CounterHarness>
  ) {
    // 1: context-scoped with exact hardware attribution isolation.
    // 2: context-scoped without it. 3: adapter-wide.
    XCTAssertTrue(counters.register(familyIndex: 1, scope: .context, contextIsolated: true))
    XCTAssertTrue(counters.register(familyIndex: 2, scope: .context, contextIsolated: false))
    XCTAssertTrue(counters.register(familyIndex: 3, scope: .adapter, contextIsolated: false))
  }

  func testOpeningRequiresThePerformanceOperationClass() {
    withCounters(operations: KMetalOperation.render) { counters, context in
      registered(&counters)
      XCTAssertNil(counters.open(counter: 1, context: context, adapterWideAuthority: true))
      XCTAssertNil(counters.open(counter: 3, context: context, adapterWideAuthority: true))
    }
    withCounters { counters, context in
      registered(&counters)
      XCTAssertNotNil(counters.open(counter: 1, context: context, adapterWideAuthority: false))
    }
  }

  func testScopeAndAuthorityAdmission() {
    withCounters { counters, context in
      registered(&counters)
      // An unisolated "context" counter never opens: it would report other
      // clients' work.
      XCTAssertNil(counters.open(counter: 2, context: context, adapterWideAuthority: true))
      // An adapter-wide counter opens only with the broader profiling
      // authority.
      XCTAssertNil(counters.open(counter: 3, context: context, adapterWideAuthority: false))
      guard let wide = counters.open(counter: 3, context: context, adapterWideAuthority: true)
      else { return XCTFail("adapter-wide counter refused") }
      XCTAssertNil(counters.read(wide, context: context, adapterWideAuthority: false))
      XCTAssertNotNil(counters.read(wide, context: context, adapterWideAuthority: true))
      // An unregistered counter and an already held one do not open.
      XCTAssertNil(counters.open(counter: 9, context: context, adapterWideAuthority: true))
      XCTAssertNil(counters.open(counter: 3, context: context, adapterWideAuthority: true))
    }
  }

  func testAReadAnswersTheDeviceOnlyForTheHoldingLiveContext() {
    withCounters { counters, context in
      registered(&counters)
      guard let counter = counters.open(counter: 1, context: context, adapterWideAuthority: false)
      else { return XCTFail() }
      counters.withDevice { $0.values[1] = 77 }
      XCTAssertEqual(counters.read(counter, context: context, adapterWideAuthority: false), 77)
      // Another context of the same epoch, and a stale epoch, read nothing.
      guard var other = KMetalContext(process: 5, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.performance)
      else { return XCTFail() }
      XCTAssertNil(counters.read(counter, context: other, adapterWideAuthority: false))
      guard var unprivileged = KMetalContext(
        process: 5, adapter: 31, id: 44, epoch: 7, operations: KMetalOperation.render)
      else { return XCTFail() }
      XCTAssertNil(counters.read(counter, context: unprivileged, adapterWideAuthority: false))
      context.indicate(.reset)
      XCTAssertNil(counters.read(counter, context: context, adapterWideAuthority: false))
    }
  }

  func testCloseResetsTheCounterBeforeItReopens() {
    withCounters { counters, context in
      registered(&counters)
      guard let counter = counters.open(counter: 1, context: context, adapterWideAuthority: false)
      else { return XCTFail() }
      counters.withDevice { $0.values[1] = 500 }
      XCTAssertTrue(counters.close(counter))
      counters.withDevice { harness in
        XCTAssertEqual(harness.resets, [1])
        XCTAssertEqual(harness.values[1], 0)
      }
      // The stale reference resolves nowhere, and the counter opens again.
      XCTAssertFalse(counters.isOpen(counter))
      XCTAssertFalse(counters.close(counter))
      guard
        let again = counters.open(counter: 1, context: context, adapterWideAuthority: false)
      else { return XCTFail() }
      XCTAssertEqual(counters.read(again, context: context, adapterWideAuthority: false), 0)
    }
  }

  func testAnEndedContextLeavesNoReadableCounterState() {
    withCounters { counters, context in
      registered(&counters)
      guard let first = counters.open(counter: 1, context: context, adapterWideAuthority: false),
        let wide = counters.open(counter: 3, context: context, adapterWideAuthority: true)
      else { return XCTFail() }
      counters.withDevice { $0.values[1] = 61; $0.values[3] = 99 }
      counters.contextEnded(context: context.id, epoch: context.epoch)
      counters.withDevice { harness in
        XCTAssertEqual(harness.resets.sorted(), [1, 3])
        XCTAssertEqual(harness.values[1], 0)
        XCTAssertEqual(harness.values[3], 0)
      }
      XCTAssertFalse(counters.isOpen(first))
      XCTAssertFalse(counters.isOpen(wide))
      // A context of another epoch is untouched.
      guard let fresh = counters.open(counter: 1, context: context, adapterWideAuthority: false)
      else { return XCTFail() }
      counters.contextEnded(context: context.id, epoch: context.epoch + 1)
      XCTAssertTrue(counters.isOpen(fresh))
    }
  }

  func testACounterTheDeviceDoesNotResetIsNotReusable() {
    withCounters { counters, context in
      registered(&counters)
      counters.withDevice { $0.refuseReset = true }
      guard let counter = counters.open(counter: 1, context: context, adapterWideAuthority: false)
      else { return XCTFail() }
      counters.withDevice { $0.values[1] = 40 }
      XCTAssertTrue(counters.close(counter))
      // Uncertain state never reaches a later holder: the counter is gone
      // from the registry rather than reusable.
      XCTAssertNil(counters.open(counter: 1, context: context, adapterWideAuthority: false))
      XCTAssertNil(counters.registration(of: 1))
      XCTAssertNotNil(counters.registration(of: 2))
    }
  }

  func testAFailedCounterReentersOnlyThroughFreshExplicitRegistration() {
    withCounters { counters, context in
      registered(&counters)
      counters.withDevice { $0.refuseReset = true }
      guard let counter = counters.open(counter: 1, context: context, adapterWideAuthority: false)
      else { return XCTFail() }
      XCTAssertTrue(counters.close(counter))
      XCTAssertNil(counters.registration(of: 1))

      counters.withDevice { $0.refuseReset = false }
      XCTAssertTrue(
        counters.register(familyIndex: 1, scope: .context, contextIsolated: true),
        "positive fresh hardware evidence could not replace dead registration state")
      XCTAssertFalse(counters.isOpen(counter), "the reset failure resurrected a stale counter ticket")
      guard let fresh = counters.open(counter: 1, context: context, adapterWideAuthority: false)
      else { return XCTFail() }
      XCTAssertTrue(counters.close(fresh))
      XCTAssertTrue(
        counters.register(familyIndex: 1, scope: .context, contextIsolated: true) == false,
        "the live counter was registered twice")
    }
  }
}

private final class ScaleCounterDevice: KMetalCounterDevice {
  var reads = 0
  var resets = 0
  var refuseReset = false

  func readCounter(_ familyIndex: UInt64) -> UInt64? {
    reads += 1
    return 1
  }

  func resetCounter(_ familyIndex: UInt64) -> Bool {
    resets += 1
    return !refuseReset
  }
}

/// Counter lookup is on the profiling path of a busy driver: it must stay
/// proportional to the one named counter, not to how many hardware counters
/// the adapter registered or how many generations retired.
final class KMetalCounterScaleBenchmarkTests: XCTestCase {
  func testOpenReadCloseCostDoesNotGrowWithRegisteredCounterCountOrHistory() {
    withCounterDevice(capacity: 1024, device: ScaleCounterDevice()) { counters, context in
      for family in 1...UInt64(1023) {
        XCTAssertTrue(counters.register(familyIndex: family, scope: .context, contextIsolated: true))
      }

      // Retire and explicitly re-register the same uncertain counter many
      // times before measuring. Its index entry is replaced in place, so this
      // history neither consumes index cells nor lengthens later probes.
      XCTAssertTrue(counters.register(familyIndex: 4096, scope: .context, contextIsolated: true))
      for _ in 0..<2_048 {
        counters.withDevice { $0.refuseReset = true }
        guard let failed = counters.open(counter: 4096, context: context, adapterWideAuthority: false),
          counters.close(failed)
        else { return XCTFail("failed-reset history setup refused") }
        counters.withDevice { $0.refuseReset = false }
        guard counters.register(familyIndex: 4096, scope: .context, contextIsolated: true)
        else { return XCTFail("failed-reset history setup could not re-register") }
      }

      var completed = 0
      flat(
        "kmetal counter open+read+close beside 1,024 registrations and 2,048 reset failures",
        iterations: 40_000, batch: 4_000
      ) { iteration in
        let family = UInt64(iteration % 1023 + 1)
        guard let counter = counters.open(counter: family, context: context, adapterWideAuthority: false),
          counters.read(counter, context: context, adapterWideAuthority: false) == 1,
          counters.close(counter)
        else { return false }
        completed += 1
        return true
      }
      XCTAssertEqual(completed, 40_000)
    }
  }
}
