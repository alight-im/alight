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

private func withCounters(
  capacity: Int = 8,
  operations: UInt64 = KMetalOperation.render | KMetalOperation.performance,
  _ body: (inout KMetalCounterTable<CounterHarness>, inout KMetalContext) -> Void
) {
  var counterSlots = [KMetalCounterSlot](repeating: KMetalCounterSlot(), count: capacity)
  counterSlots.withUnsafeMutableBufferPointer { counterSlots in
    let harness = CounterHarness()
    guard var counters = KMetalCounterTable(slots: counterSlots, device: harness),
      var context = KMetalContext(
        process: 5, adapter: 31, id: 44, epoch: 7, operations: operations)
    else { return XCTFail("setup refused") }
    body(&counters, &context)
  }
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
      XCTAssertNotNil(counters.open(counter: 3, context: context, adapterWideAuthority: true))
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
      XCTAssertEqual(counters.read(counter, context: context), 77)
      // Another context of the same epoch, and a stale epoch, read nothing.
      guard var other = KMetalContext(process: 5, adapter: 31, id: 45, epoch: 7, operations: KMetalOperation.performance)
      else { return XCTFail() }
      XCTAssertNil(counters.read(counter, context: other))
      context.indicate(.reset)
      XCTAssertNil(counters.read(counter, context: context))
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
      XCTAssertEqual(counters.read(again, context: context), 0)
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
}
