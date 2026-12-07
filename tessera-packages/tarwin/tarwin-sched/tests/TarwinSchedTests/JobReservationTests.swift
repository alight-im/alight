import XCTest

@testable import TarwinSched

/// Section 12.3 rule 3: a job's policy caps the total budget its processes
/// may reserve, and the cap holds for the job's whole subtree.
final class JobReservationTests: XCTestCase {
  private func withLedger<Result>(
    jobs: Int, _ body: (inout JobReservationLedger) -> Result
  ) -> Result {
    var slots = [JobReservationSlot](repeating: JobReservationSlot(), count: jobs)
    return slots.withUnsafeMutableBufferPointer { storage in
      var ledger = JobReservationLedger(storage: storage)
      return body(&ledger)
    }
  }

  func testAJobCapBoundsTheReservationsOfItsWholeSubtree() {
    withLedger(jobs: 8) { ledger in
      XCTAssertTrue(ledger.register(job: 0, parent: nil, limitPpb: .max))
      XCTAssertTrue(ledger.register(job: 1, parent: 0, limitPpb: 300))
      XCTAssertTrue(ledger.register(job: 2, parent: 1, limitPpb: .max))
      XCTAssertTrue(ledger.register(job: 3, parent: 1, limitPpb: 250))
      XCTAssertTrue(ledger.register(job: 4, parent: 0, limitPpb: .max))

      XCTAssertTrue(ledger.charge(200, to: 2))
      // Job 3's own cap leaves 250, its parent's only 100.
      XCTAssertEqual(ledger.headroomPpb(of: 3), 100)
      XCTAssertFalse(ledger.charge(101, to: 3))
      XCTAssertEqual(ledger.usedPpb(of: 3), 0)
      XCTAssertEqual(ledger.usedPpb(of: 1), 200)
      XCTAssertTrue(ledger.charge(100, to: 3))
      XCTAssertFalse(ledger.charge(1, to: 1))
      XCTAssertFalse(ledger.charge(1, to: 2))
      // A job outside the capped subtree is not held by it.
      XCTAssertTrue(ledger.charge(1_000_000, to: 4))
      XCTAssertEqual(ledger.usedPpb(of: 0), 1_000_300)

      XCTAssertTrue(ledger.release(200, from: 2))
      XCTAssertEqual(ledger.usedPpb(of: 1), 100)
      XCTAssertEqual(ledger.usedPpb(of: 0), 1_000_100)
      XCTAssertEqual(ledger.headroomPpb(of: 3), 150)
      // Nothing the job does not hold can be given back.
      XCTAssertFalse(ledger.release(1, from: 2))
      XCTAssertFalse(ledger.release(101, from: 3))
      XCTAssertEqual(ledger.usedPpb(of: 1), 100)
    }
  }

  /// The transaction primitive is atomic at the foreign object's commit
  /// boundary: cap refusal does not invoke the object mutation at all, object
  /// refusal publishes no ledger charge, and object commit publishes exactly
  /// the replacement through the job ancestry.
  func testTransactionCommitsOnlyWhenTheForeignMutationCommits() {
    withLedger(jobs: 2) { ledger in
      XCTAssertTrue(ledger.register(job: 0, parent: nil, limitPpb: 500))
      XCTAssertTrue(ledger.register(job: 1, parent: 0, limitPpb: .max))
      var mutations = 0

      let refused: String? = ledger.transact(0, with: 501, in: 1) {
        mutations += 1
        return (result: "unreachable", commit: true)
      }
      XCTAssertNil(refused)
      XCTAssertEqual(mutations, 0)
      XCTAssertEqual(ledger.usedPpb(of: 0), 0)

      let admitted: String? = ledger.transact(0, with: 400, in: 1) {
        mutations += 1
        return (result: "admitted", commit: true)
      }
      XCTAssertEqual(admitted, "admitted")
      XCTAssertEqual(ledger.usedPpb(of: 0), 400)
      XCTAssertEqual(ledger.usedPpb(of: 1), 400)

      let objectRefused: String? = ledger.transact(400, with: 500, in: 1) {
        mutations += 1
        return (result: "queue-refused", commit: false)
      }
      XCTAssertEqual(objectRefused, "queue-refused")
      XCTAssertEqual(ledger.usedPpb(of: 0), 400)
      XCTAssertEqual(ledger.usedPpb(of: 1), 400)

      let released: String? = ledger.transact(400, with: 0, in: 1) {
        mutations += 1
        return (result: "released", commit: true)
      }
      XCTAssertEqual(released, "released")
      XCTAssertEqual(ledger.usedPpb(of: 0), 0)
      XCTAssertEqual(ledger.usedPpb(of: 1), 0)
      XCTAssertEqual(mutations, 3)
    }
  }

  func testReplacingAReservationGivesTheOldOneBackFirst() {
    withLedger(jobs: 2) { ledger in
      XCTAssertTrue(ledger.register(job: 0, parent: nil, limitPpb: 500))
      XCTAssertTrue(ledger.register(job: 1, parent: 0, limitPpb: .max))
      XCTAssertTrue(ledger.charge(400, to: 1))
      XCTAssertFalse(ledger.canReplace(400, with: 501, in: 1))
      XCTAssertTrue(ledger.replace(400, with: 500, in: 1))
      XCTAssertEqual(ledger.usedPpb(of: 0), 500)
      XCTAssertFalse(ledger.replace(500, with: 501, in: 1))
      XCTAssertEqual(ledger.usedPpb(of: 0), 500)
      XCTAssertEqual(ledger.usedPpb(of: 1), 500)
      XCTAssertNil(ledger.terms(for: 1, replacing: 501))
    }
  }

  func testALoweredCapRevokesNothingAndAdmitsNothingUntilTheTotalIsUnderIt() {
    withLedger(jobs: 1) { ledger in
      XCTAssertTrue(ledger.register(job: 0, parent: nil, limitPpb: 1_000))
      XCTAssertTrue(ledger.charge(600, to: 0))
      XCTAssertTrue(ledger.charge(300, to: 0))
      XCTAssertTrue(ledger.setLimit(job: 0, limitPpb: 500))
      XCTAssertEqual(ledger.usedPpb(of: 0), 900)
      XCTAssertFalse(ledger.charge(1, to: 0))
      XCTAssertTrue(ledger.release(600, from: 0))
      XCTAssertTrue(ledger.charge(200, to: 0))
      XCTAssertFalse(ledger.charge(1, to: 0))
    }
  }

  func testJobsComeAndGoWithTheTree() {
    withLedger(jobs: 3) { ledger in
      XCTAssertFalse(ledger.register(job: 1, parent: 0, limitPpb: 1))
      XCTAssertTrue(ledger.register(job: 0, parent: nil, limitPpb: 10))
      XCTAssertFalse(ledger.register(job: 0, parent: nil, limitPpb: 10))
      XCTAssertFalse(ledger.register(job: 3, parent: 0, limitPpb: 10))
      XCTAssertFalse(ledger.register(job: -1, parent: 0, limitPpb: 10))
      XCTAssertFalse(ledger.register(job: 1, parent: 1, limitPpb: 10))
      XCTAssertTrue(ledger.register(job: 1, parent: 0, limitPpb: 10))
      XCTAssertNil(ledger.headroomPpb(of: 2))
      XCTAssertFalse(ledger.charge(1, to: 2))
      XCTAssertTrue(ledger.charge(4, to: 1))
      // A job with a reservation or a child stays.
      XCTAssertFalse(ledger.retire(job: 1))
      XCTAssertFalse(ledger.retire(job: 0))
      XCTAssertTrue(ledger.release(4, from: 1))
      XCTAssertTrue(ledger.retire(job: 1))
      XCTAssertFalse(ledger.retire(job: 1))
      XCTAssertNil(ledger.usedPpb(of: 1))
      // The position is another job's now, with nothing carried over.
      XCTAssertTrue(ledger.register(job: 1, parent: 0, limitPpb: 7))
      XCTAssertEqual(ledger.headroomPpb(of: 1), 7)
      XCTAssertTrue(ledger.retire(job: 1))
      XCTAssertTrue(ledger.retire(job: 0))
    }
  }

  /// The ledger's terms are the job inputs of the run queue's admission: a
  /// thread of a capped job is refused the Deadline class once the job's
  /// subtree holds its cap, and admitted again when a reservation is given
  /// back.
  func testTheRunQueueRefusesADeadlineThreadOverItsJobsCap() {
    withLedger(jobs: 2) { ledger in
      XCTAssertTrue(ledger.register(job: 0, parent: nil, limitPpb: 300_000_000))
      XCTAssertTrue(ledger.register(job: 1, parent: 0, limitPpb: .max))
      var cpu = BootstrapCPU(now: 0)
      for id in [UInt64(1), 2] { XCTAssertTrue(cpu.create(id: id, qos: SchedClass.normal)) }

      func reserve(_ id: UInt64, budget: UInt64, now: UInt64) -> Bool {
        let old = cpu.realtimeReservationPpb(of: id) ?? 0
        let request = reservationPpb(budget, 10_000_000, 10_000_000)
        guard let terms = ledger.terms(for: 1, replacing: old) else { return false }
        let admitted: Bool? = ledger.transact(old, with: request, in: 1) {
          guard cpu.reclassifyDeadline(
            id, budget: budget, period: 10_000_000, deadline: 10_000_000, now: now,
            jobUsedPpb: terms.usedPpb, jobLimitPpb: terms.limitPpb, entitled: true),
            cpu.realtimeReservationPpb(of: id) == request
          else { return (result: false, commit: false) }
          return (result: true, commit: true)
        }
        return admitted == true
      }

      XCTAssertTrue(reserve(1, budget: 2_000_000, now: 1))
      XCTAssertFalse(reserve(2, budget: 2_000_000, now: 2))
      XCTAssertEqual(cpu.realtimeReservationPpb(of: 2) ?? 0, 0)
      XCTAssertTrue(reserve(2, budget: 1_000_000, now: 3))
      XCTAssertEqual(ledger.usedPpb(of: 0), 300_000_000)
      // Thread 1 leaves the class; its share is thread 2's to take.
      let held = cpu.realtimeReservationPpb(of: 1) ?? 0
      XCTAssertTrue(cpu.reclassify(1, qos: SchedClass.normal, now: 4))
      XCTAssertTrue(ledger.release(held, from: 1))
      XCTAssertTrue(reserve(2, budget: 3_000_000, now: 5))
      XCTAssertEqual(ledger.usedPpb(of: 1), 300_000_000)
    }
  }

  /// Mean cost of one admission and release for a job at `depth`, in a
  /// ledger of `jobs` jobs of which all but the chain are siblings.
  private func admissionCost(jobs: Int, depth: Int) -> Double {
    withLedger(jobs: jobs) { ledger in
      XCTAssertTrue(ledger.register(job: 0, parent: nil, limitPpb: .max))
      for job in 1..<jobs {
        XCTAssertTrue(
          ledger.register(job: job, parent: job < depth ? job - 1 : 0, limitPpb: 1 << 40))
      }
      for job in depth..<jobs { XCTAssertTrue(ledger.charge(1, to: job)) }
      let leaf = depth - 1
      let rounds = 2_000
      var best = Double.infinity
      for _ in 0..<30 {
        let clock = ContinuousClock()
        let start = clock.now
        for _ in 0..<rounds {
          let admitted: Bool? = ledger.transact(0, with: 1_000, in: leaf) {
            (result: true, commit: true)
          }
          let released: Bool? = ledger.transact(1_000, with: 0, in: leaf) {
            (result: true, commit: true)
          }
          guard admitted == true, released == true else {
            XCTFail("admission refused")
            return best
          }
        }
        let elapsed = clock.now - start
        let ns =
          Double(elapsed.components.seconds) * 1e9
          + Double(elapsed.components.attoseconds) / 1e9
        best = min(best, ns / Double(rounds))
      }
      return best
    }
  }

  func testAdmissionCostIsIndependentOfTheNumberOfJobs() {
    let small = admissionCost(jobs: 64, depth: 8)
    let large = admissionCost(jobs: 1_000_000, depth: 8)
    print("job admission and release at depth 8: \(small) ns among 64 jobs, \(large) ns among 1,000,000")
    XCTAssertLessThan(large, small * 4 + 1_000)
  }
}
