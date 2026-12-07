import TarwinKMetal
import XCTest

private func proofResolved(_ proof: consuming KMetalContext?) -> Bool {
  if case .some(_) = proof { return true }
  return false
}

/// Context admission is on object creation and command validation paths.
/// Its cost must stay flat as generations and unrelated live contexts
/// accumulate.
final class KMetalContextTableScaleBenchmarkTests: XCTestCase {
  func testContextLifecycleCostDoesNotGrowWithHistoryOrPopulation() {
    let capacity = 4096
    var slotStorage = [KMetalContextSlot](repeating: KMetalContextSlot(), count: capacity)
    slotStorage.withUnsafeMutableBufferPointer { slots in
      guard
        let facts = KMetalAdapterEpochFacts(
          adapter: 31, device: 41, epoch: 7,
          supportedOperations: KMetalOperation.render, capabilities: 0),
        var adapter = KMetalAdapterEpoch(facts: facts),
        var contexts = KMetalContextTable(slots: slots)
      else { return XCTFail("setup refused") }
      var retained: [KMetalDriverContext] = []
      for process in 1..<UInt64(capacity - 1) {
        guard
          let context = contexts.create(
            process: process, adapter: &adapter,
            operations: KMetalOperation.render,
            entitledOperations: KMetalOperation.render)
        else { return XCTFail("population setup refused") }
        retained.append(context)
      }
      flat("kmetal context create+resolve+use+close", iterations: 30_000, batch: 3000) { iteration in
        guard
          let context = contexts.create(
            process: 9000, adapter: &adapter,
            operations: KMetalOperation.render,
            entitledOperations: KMetalOperation.render),
          proofResolved(contexts.resolve(
            context, adapter: adapter, process: 9000,
            requiredOperations: KMetalOperation.render,
            entitledOperations: KMetalOperation.render)),
          proofResolved(contexts.beginUse(
            context, adapter: adapter, process: 9000,
            requiredOperations: KMetalOperation.render,
            entitledOperations: KMetalOperation.render)),
          contexts.endUse(context),
          contexts.close(context, adapter: &adapter, referencesDrained: { true }) == .released
        else { return false }
        return true
      }
    }
  }
}
