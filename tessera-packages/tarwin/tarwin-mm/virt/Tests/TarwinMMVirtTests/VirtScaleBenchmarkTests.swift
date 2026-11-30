import Foundation
import TarwinMMVirt
import XCTest

/// Scale evidence for the virtual-memory reverse index and the bounded
/// translation revocation executor. One insertion, lookup or revocation
/// quantum may cost the translations it names, never the number of unrelated
/// page-consumer relations that happen to exist elsewhere in memory. Both
/// measurements use the fastest of repeated runs so host preemption does not
/// become a false scaling signal, and every table is sized proportionally to
/// its population exactly as a fixed machine table is sized to the machine.
final class VirtScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func withDirector(
    shareCapacity: Int,
    handoffCapacity: Int = 4,
    transactionCapacity: Int = 2,
    _ body: (borrowing VirtFaultDirector) -> Void
  ) {
    var shareRecords = [VirtShareRecord](repeating: VirtShareRecord(), count: shareCapacity)
    var shareState = VirtShareIndexState()
    var handoffRecords = [VirtHandoffRecord](repeating: VirtHandoffRecord(), count: handoffCapacity)
    var handoffState = VirtHandoffIndexState()
    var transactions = [VirtFaultTransactionRecord](
      repeating: VirtFaultTransactionRecord(), count: transactionCapacity)
    var transactionState = VirtFaultTransactionIndexState()
    shareRecords.withUnsafeMutableBufferPointer { shareBuffer in
      handoffRecords.withUnsafeMutableBufferPointer { handoffBuffer in
        transactions.withUnsafeMutableBufferPointer { transactionBuffer in
          let shares = VirtShareIndex(records: shareBuffer, state: &shareState)
          let handoffs = VirtHandoffLedger(records: handoffBuffer, state: &handoffState)
          let director = VirtFaultDirector(
            transactions: transactionBuffer, transactionState: &transactionState,
            shares: shares, handoffs: handoffs)
          body(director)
        }
      }
    }
  }

  /// One unrelated backing page translated by one consumer of its own. The
  /// serial walks the typed resident-frame namespace so an unrelated entry
  /// can never collide in identity with the measured backing.
  private func unrelatedIdentity(_ serial: UInt64) -> VirtBackingIdentity {
    VirtBackingIdentity(object: 4000 + serial, page: 0, backing: .residentFrame(serial))
  }

  /// Fill the index with `count` independent page-consumer relations. These
  /// inserts are the population the measured operation must never pay for;
  /// they are outside every timed region.
  @discardableResult
  private func fillUnrelated(
    _ director: borrowing VirtFaultDirector, count: Int, serialBase: UInt64
  ) -> Int {
    var inserted = 0
    for index in 0..<count {
      let serial = serialBase + UInt64(index)
      guard director.shares.insert(
        unrelatedIdentity(serial),
        consumer: VirtConsumer.cpu(addressSpace: 5000 + serial),
        virtualAddress: 0x1_0000 + serial * 0x1000,
        write: false, execute: false) != nil
      else { break }
      inserted += 1
    }
    return inserted
  }

  /// Admit one consumer of the measured backing through the full handoff
  /// path, exactly as the revocation batch tests do, so ledger accounting and
  /// reverse-index publication agree.
  private func admitTarget(
    _ director: borrowing VirtFaultDirector, backing backingID: VirtBackingIdentity,
    consumerIndex: Int
  ) {
    let consumer = VirtConsumer.cpu(addressSpace: UInt64(1000 + consumerIndex))
    guard let handoff = director.handoffs.openForPublication(
      backingID, kind: .copyOnWrite, lease: nil),
      director.handoffs.publish(handoff, write: consumerIndex == 0),
      director.shares.insert(
        backingID, consumer: consumer,
        virtualAddress: UInt64(0x40_0000 + consumerIndex * 0x1000),
        write: consumerIndex == 0, execute: false) != nil
    else {
      fatalError("failed to admit target translation")
    }
  }

  /// Measure one insertion of a fresh page-consumer relation, averaged over
  /// 64 measured insertions, into a table already holding `population`
  /// unrelated relations. Setup is outside the timed region.
  private func measureInsertion(population: Int) -> Double {
    let capacity = max(population * 2, 256)
    var best = UInt64.max
    for _ in 0..<5 {
      var perInsert = UInt64.max
      withDirector(shareCapacity: capacity) { director in
        let filled = fillUnrelated(director, count: population, serialBase: 100_000)
        guard filled == population else {
          XCTFail("unrelated population \(filled) fell short of \(population)")
          return
        }
        let start = Self.nanoseconds()
        var inserted = 0
        for index in 0..<64 {
          let serial = UInt64(index)
          if director.shares.insert(
            unrelatedIdentity(serial),
            consumer: VirtConsumer.cpu(addressSpace: 9000 + serial),
            virtualAddress: 0x100_0000 + serial * 0x1000,
            write: false, execute: false) != nil
          {
            inserted += 1
          }
        }
        let elapsed = Self.nanoseconds() - start
        guard inserted == 64 else {
          XCTFail("measured insertions fell short at population \(population)")
          return
        }
        perInsert = elapsed / UInt64(inserted)
      }
      best = min(best, perInsert)
    }
    return Double(best)
  }

  func testInsertionCostDoesNotGrowWithUnrelatedPopulation() {
    _ = measureInsertion(population: 128)
    let small = measureInsertion(population: 512)
    let large = measureInsertion(population: 8192)
    print("share insertion: \(small) ns beside 512 relations, \(large) ns beside 8192")
    XCTAssertLessThan(large, small * 4)
  }

  /// Measure one exact lookup of an already indexed relation, averaged over
  /// 256 lookups spread across the population's insertion history, in a table
  /// holding `population` relations.
  private func measureLookup(population: Int) -> Double {
    let capacity = max(population * 2, 256)
    var best = UInt64.max
    for _ in 0..<5 {
      var perLookup = UInt64.max
      withDirector(shareCapacity: capacity) { director in
        let filled = fillUnrelated(director, count: population, serialBase: 300_000)
        guard filled == population else {
          XCTFail("unrelated population \(filled) fell short of \(population)")
          return
        }
        // Sample evenly across insertion order so the measurement pays for
        // typical chain positions rather than only chain heads.
        let samples = 256
        let stride = max(population / samples, 1)
        let lookups = min(samples, population)
        let start = Self.nanoseconds()
        var found = 0
        for index in 0..<lookups {
          let serial = 300_000 + UInt64(index * stride)
          if director.shares.lookup(
            unrelatedIdentity(serial),
            consumer: VirtConsumer.cpu(addressSpace: 5000 + serial),
            virtualAddress: 0x1_0000 + serial * 0x1000) != nil
          {
            found += 1
          }
        }
        let elapsed = Self.nanoseconds() - start
        guard found == lookups else {
          XCTFail("measured lookups missed indexed relations at population \(population)")
          return
        }
        perLookup = elapsed / UInt64(lookups)
      }
      best = min(best, perLookup)
    }
    return Double(best)
  }

  func testLookupCostDoesNotGrowWithUnrelatedPopulation() {
    _ = measureLookup(population: 128)
    let small = measureLookup(population: 512)
    let large = measureLookup(population: 8192)
    print("share lookup: \(small) ns beside 512 relations, \(large) ns beside 8192")
    XCTAssertLessThan(large, small * 4)
  }

  /// Drain one backing page shared by `fanout` consumers through repeated
  /// bounded revocation batches in a table also holding `population`
  /// unrelated relations, and report the fastest per-batch cost. The fan-out
  /// chain itself is the exact work revocation owes; what must stay flat is
  /// the cost beside unrelated sharing history.
  private func measureRevocationBatch(population: Int, fanout: Int) -> Double {
    let capacity = max((population + fanout) * 2, 512)
    var best = UInt64.max
    for _ in 0..<5 {
      var perBatch = UInt64.max
      withDirector(shareCapacity: capacity) { director in
        let filled = fillUnrelated(director, count: population, serialBase: 700_000)
        guard filled == population else {
          XCTFail("unrelated population \(filled) fell short of \(population)")
          return
        }
        let backingID = VirtBackingIdentity(
          object: 91, page: 4, backing: .residentFrame(91004))
        // The measured fan-out is admitted after the unrelated population,
        // so its records sit consecutively at its bucket chain's head: the
        // scan evidence below separates the exact-chain cost revocation must
        // pay from any collision noise the population adds behind it.
        for index in 0..<fanout {
          admitTarget(director, backing: backingID, consumerIndex: index)
        }
        guard case .revokeRequired = director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .compression)
        else {
          XCTFail("backing transfer did not open for revocation")
          return
        }
        var cursor = VirtTranslationRevocationCursor()
        var batches = 0
        let start = Self.nanoseconds()
        while true {
          let report = director.executeTranslationRevocationBatch(
            backingID, scope: .allConsumers, cursor: &cursor, invalidate: { _ in true })
          batches += 1
          if report.exhaustedTargets { break }
          if report.completed == 0 {
            XCTFail("a revocation batch neither completed targets nor reached the chain end")
            return
          }
        }
        let elapsed = Self.nanoseconds() - start
        perBatch = elapsed / UInt64(max(batches, 1))
      }
      best = min(best, perBatch)
    }
    return Double(best)
  }

  func testRevocationBatchCostDoesNotGrowWithUnrelatedPopulation() {
    _ = measureRevocationBatch(population: 128, fanout: 128)
    let small = measureRevocationBatch(population: 512, fanout: 128)
    let large = measureRevocationBatch(population: 8192, fanout: 128)
    print(
      "revocation batch: \(small) ns beside 512 relations, "
        + "\(large) ns beside 8192 (fan-out 128)")
    XCTAssertLessThan(large, small * 4)
  }

  /// Deterministic scan evidence: the first batch of a backing whose fan-out
  /// was admitted last examines exactly the fan-out's own chain nodes, one
  /// probe per collected target, at every unrelated population size. Unlike
  /// the timing evidence this cannot be noise: any walk paid for by unrelated
  /// memory would show up here probe for probe.
  func testRevocationCollectionProbesStayExactAtScale() {
    let backingID = VirtBackingIdentity(
      object: 77, page: 2, backing: .residentFrame(77002))
    for population in [512, 8192] {
      let capacity = (population + 64) * 2
      withDirector(shareCapacity: capacity) { director in
        XCTAssertEqual(fillUnrelated(director, count: population, serialBase: 900_000), population)
        for index in 0..<32 {
          admitTarget(director, backing: backingID, consumerIndex: index)
        }
        guard case .revokeRequired = director.beginBackingTransfer(
          backingID, kind: .copyOnWrite, lease: nil, mutation: .compression)
        else {
          XCTFail("backing transfer did not open for revocation")
          return
        }
        var cursor = VirtTranslationRevocationCursor()
        let report = director.executeTranslationRevocationBatch(
          backingID, scope: .allConsumers, cursor: &cursor, invalidate: { _ in true })
        XCTAssertEqual(report.targetCount, 32)
        XCTAssertEqual(report.completed, 32)
        XCTAssertEqual(director.shares.revocationTargetProbeCount(), 32)
      }
    }
  }
}
