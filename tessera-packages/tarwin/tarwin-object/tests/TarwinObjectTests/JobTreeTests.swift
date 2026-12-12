@testable import TarwinObject
import XCTest

private let ceiling = JobLimits(
  processes: 3, threadsPerProcess: 4, handlesPerProcess: 32,
  footprint: .max, cpuShare: 80, maxQos: 4, jetsamBand: 4, ioRank: 3, entitlements: 0b1111,
  denials: 0, killOnClose: false)

private func graph(_ body: (borrowing JobTree, borrowing KoidSource) -> Void) {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 8)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 8)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  defer {
    jobs.deinitialize()
    members.deinitialize()
    jobs.deallocate()
    members.deallocate()
  }
  let source = KoidSource()
  let root = ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
  let tree = JobTree(jobs: jobs, members: members, root: root, limits: ceiling)!
  body(tree, source)
}

private func childJobAdmitted(footprint: UInt64) -> Bool {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 2)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  defer {
    jobs.deinitialize()
    members.deinitialize()
    jobs.deallocate()
    members.deallocate()
  }
  let source = KoidSource()
  let root = ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
  let tree = JobTree(jobs: jobs, members: members, root: root, limits: ceiling)!
  var narrow = ceiling
  narrow.footprint = footprint
  guard tree.tighten(tree.root, to: narrow) else { return false }
  return tree.create(
    ObjectHeader(source: source, ownerJob: root.koid, kind: TarwinKind.job, maximumRights: 0)!,
    under: tree.root, policy: narrow) != nil
}

private func minimumChildJobAdmissionFootprint() -> UInt64 {
  var refused: UInt64 = 0
  var admitted: UInt64 = 1 << 20
  while refused + 1 < admitted {
    let middle = refused + (admitted - refused) / 2
    if childJobAdmitted(footprint: middle) {
      admitted = middle
    } else {
      refused = middle
    }
  }
  return admitted
}
private func largeGraph(_ body: (borrowing JobTree, borrowing KoidSource) -> Void) {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 8)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 8)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  defer {
    jobs.deinitialize()
    members.deinitialize()
    jobs.deallocate()
    members.deallocate()
  }
  let source = KoidSource()
  let root = ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
  var wide = ceiling
  wide.processes = 8
  let tree = JobTree(jobs: jobs, members: members, root: root, limits: wide)!
  body(tree, source)
}

private func header(_ ids: borrowing KoidSource, _ owner: JobKey, _ kind: UInt32) -> ObjectHeader {
  ObjectHeader(source: ids, ownerJob: owner.id, kind: kind, maximumRights: 0)!
}

private func memberIDs(_ tree: borrowing JobTree, of job: JobKey) -> Set<UInt64> {
  var result: Set<UInt64> = []
  tree.visitMembers(of: job) { result.insert($0.id) }
  return result
}

final class JobTreeTests: XCTestCase {
  /// Tarwin §11.1: a process's standing is its job's policy as narrowed by
  /// every ancestor, with the freeze or kill of any of them, and follows
  /// later changes to any job on its path.
  func testAProcessStandingFollowsEveryAncestor() {
    graph { tree, ids in
      var narrow = ceiling
      narrow.jetsamBand = 2
      narrow.cpuShare = 40
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: narrow)!
      var narrower = narrow
      narrower.ioRank = 1
      narrower.footprint = 1 << 20
      let grand = tree.create(header(ids, child, TarwinKind.job), under: child, policy: narrower)!
      let inside = tree.attach(header(ids, grand, TarwinKind.process), to: grand)!
      let beside = tree.attach(header(ids, tree.root, TarwinKind.process), to: tree.root)!

      let before = tree.standing(inside)!
      XCTAssertEqual(before.gate, .run)
      XCTAssertEqual(before.jetsamBand, tree.policy(grand)!.jetsamBand)
      XCTAssertEqual(before.ioRank, tree.policy(grand)!.ioRank)
      XCTAssertEqual(before.cpuShare, tree.policy(grand)!.cpuShare)
      XCTAssertEqual(before.maxQos, tree.policy(grand)!.maxQos)
      XCTAssertEqual(before.footprint, tree.policy(grand)!.footprint)
      XCTAssertEqual(tree.standing(beside)!.cpuShare, tree.policy(tree.root)!.cpuShare)
      XCTAssertGreaterThan(tree.standing(beside)!.cpuShare, before.cpuShare)

      // An ancestor narrowed later reaches the process; a job beside it does
      // not change.
      var tightened = narrow
      tightened.cpuShare = 10
      tightened.maxQos = 1
      XCTAssertTrue(tree.tighten(child, to: tightened))
      XCTAssertEqual(tree.standing(inside)!.cpuShare, 10)
      XCTAssertEqual(tree.standing(inside)!.maxQos, 1)
      XCTAssertEqual(tree.standing(inside)!.footprint, before.footprint)
      XCTAssertEqual(tree.standing(beside)!.maxQos, tree.policy(tree.root)!.maxQos)

      XCTAssertTrue(tree.setFrozen(true, job: child))
      XCTAssertEqual(tree.standing(inside)!.gate, .frozen)
      XCTAssertEqual(tree.standing(beside)!.gate, .run)
      XCTAssertTrue(tree.setFrozen(false, job: child))
      XCTAssertEqual(tree.standing(inside)!.gate, .run)
      XCTAssertTrue(tree.setFrozen(true, job: grand))
      XCTAssertTrue(tree.kill(child))
      XCTAssertEqual(tree.standing(inside)!.gate, .terminate)
      XCTAssertEqual(tree.standing(inside)!.gate, tree.returnGate(inside))
      XCTAssertEqual(tree.standing(beside)!.gate, .run)

      XCTAssertTrue(tree.detach(inside))
      XCTAssertNil(tree.standing(inside))
    }
  }

  func testRealtimeLimitIsInheritedAndTightestWins() {
    graph { tree, ids in
      var branchPolicy = ceiling
      branchPolicy.realtimeLimitPpb = 600_000_000
      let child = tree.create(
        header(ids, tree.root, TarwinKind.job), under: tree.root, policy: branchPolicy)!

      var widened = branchPolicy
      widened.realtimeLimitPpb = 700_000_000
      XCTAssertFalse(tree.tighten(child, to: widened))
      XCTAssertNil(tree.create(header(ids, child, TarwinKind.job), under: child, policy: widened))
      widened.realtimeLimitPpb = UInt64.max
      XCTAssertNil(tree.create(header(ids, child, TarwinKind.job), under: child, policy: widened))

      var unstated = branchPolicy
      unstated.realtimeLimitPpb = nil
      let inherited = tree.create(
        header(ids, child, TarwinKind.job), under: child, policy: unstated)!
      XCTAssertEqual(tree.policy(inherited)?.realtimeLimitPpb, 600_000_000)
      XCTAssertTrue(tree.tighten(inherited, to: unstated))
      XCTAssertFalse(tree.tighten(child, to: unstated))

      var leafPolicy = branchPolicy
      leafPolicy.realtimeLimitPpb = 400_000_000
      let leaf = tree.create(header(ids, child, TarwinKind.job), under: child, policy: leafPolicy)!
      let inside = tree.attach(header(ids, leaf, TarwinKind.process), to: leaf)!
      let beside = tree.attach(header(ids, tree.root, TarwinKind.process), to: tree.root)!
      XCTAssertEqual(tree.policy(leaf)?.realtimeLimitPpb, 400_000_000)
      XCTAssertEqual(tree.standing(inside)?.realtimeLimitPpb, 400_000_000)
      XCTAssertEqual(tree.standing(beside)?.realtimeLimitPpb, UInt64.max)

      var tightened = branchPolicy
      tightened.realtimeLimitPpb = 200_000_000
      XCTAssertTrue(tree.tighten(child, to: tightened))
      XCTAssertEqual(tree.policy(leaf)?.realtimeLimitPpb, 200_000_000)
      XCTAssertEqual(tree.standing(inside)?.realtimeLimitPpb, 200_000_000)
    }
  }

  func testMaskedRealtimeCapStillTightensMonotonically() {
    graph { tree, ids in
      var branchPolicy = ceiling
      branchPolicy.realtimeLimitPpb = 600_000_000
      let branch = tree.create(
        header(ids, tree.root, TarwinKind.job), under: tree.root, policy: branchPolicy)!
      var childPolicy = branchPolicy
      childPolicy.realtimeLimitPpb = 500_000_000
      let child = tree.create(header(ids, branch, TarwinKind.job), under: branch, policy: childPolicy)!

      var masked = branchPolicy
      masked.realtimeLimitPpb = 400_000_000
      XCTAssertTrue(tree.tighten(branch, to: masked))
      XCTAssertEqual(tree.policy(child)?.realtimeLimitPpb, 400_000_000)

      var tightened = childPolicy
      tightened.realtimeLimitPpb = 450_000_000
      XCTAssertTrue(tree.tighten(child, to: tightened))

      var loosened = tightened
      loosened.realtimeLimitPpb = 475_000_000
      XCTAssertFalse(tree.tighten(child, to: loosened))
      var reset = tightened
      reset.realtimeLimitPpb = nil
      XCTAssertFalse(tree.tighten(child, to: reset))
    }
  }

  /// Tarwin §12.3 rule 3: one reservation is charged to its job and every
  /// ancestor, admission sees the tightest subtree cap, and removal is
  /// impossible while committed budget still stands.
  func testRealtimeReservationAccountingAggregatesCapsAndRemovalExactly() {
    graph { tree, ids in
      var rootPolicy = ceiling
      rootPolicy.realtimeLimitPpb = 600_000_000
      XCTAssertTrue(tree.tighten(tree.root, to: rootPolicy))
      var branchPolicy = ceiling
      branchPolicy.realtimeLimitPpb = 500_000_000
      let branch = tree.create(
        header(ids, tree.root, TarwinKind.job), under: tree.root, policy: branchPolicy)!
      var leafPolicy = branchPolicy
      leafPolicy.realtimeLimitPpb = nil
      let leaf = tree.create(header(ids, branch, TarwinKind.job), under: branch, policy: leafPolicy)!

      XCTAssertEqual(tree.realtimeTerms(for: leaf), JobRealtimeTerms(usedPpb: 0, limitPpb: 500_000_000))
      XCTAssertTrue(tree.replaceRealtimeReservation(0, with: 250_000_000, in: leaf))
      XCTAssertEqual(tree.realtimeUsedPpb(of: leaf), 250_000_000)
      XCTAssertEqual(tree.realtimeUsedPpb(of: branch), 250_000_000)
      XCTAssertEqual(tree.realtimeUsedPpb(of: tree.root), 250_000_000)
      XCTAssertEqual(tree.realtimeHeadroomPpb(of: leaf), 250_000_000)
      XCTAssertEqual(tree.realtimeHeadroomPpb(of: tree.root), 350_000_000)

      XCTAssertTrue(tree.replaceRealtimeReservation(0, with: 150_000_000, in: leaf))
      XCTAssertFalse(tree.canReplaceRealtimeReservation(0, with: 100_000_001, in: leaf))
      XCTAssertFalse(tree.replaceRealtimeReservation(0, with: 100_000_001, in: leaf))
      XCTAssertEqual(tree.realtimeUsedPpb(of: leaf), 400_000_000)

      XCTAssertTrue(tree.replaceRealtimeReservation(250_000_000, with: 300_000_000, in: leaf))
      XCTAssertEqual(tree.realtimeUsedPpb(of: leaf), 450_000_000)
      XCTAssertEqual(tree.realtimeUsedPpb(of: branch), 450_000_000)
      XCTAssertFalse(tree.remove(leaf))

      XCTAssertTrue(tree.replaceRealtimeReservation(300_000_000, with: 0, in: leaf))
      XCTAssertTrue(tree.replaceRealtimeReservation(150_000_000, with: 0, in: leaf))
      XCTAssertEqual(tree.realtimeUsedPpb(of: leaf), 0)
      XCTAssertEqual(tree.realtimeUsedPpb(of: branch), 0)
      XCTAssertEqual(tree.realtimeUsedPpb(of: tree.root), 0)
      XCTAssertTrue(tree.remove(leaf))
      XCTAssertNil(tree.realtimeTerms(for: leaf))
      XCTAssertFalse(tree.replaceRealtimeReservation(0, with: 1, in: leaf))
    }
  }

  /// The transaction is atomic across the foreign scheduler mutation: a
  /// refused mutation publishes no accounting, while a committed one is
  /// visible in the same replacement edge.
  func testRealtimeReservationTransactionCommitsOnlyWithSchedulerMutation() {
    graph { tree, ids in
      var policy = ceiling
      policy.realtimeLimitPpb = 500_000_000
      let job = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: policy)!
      var invocations = 0

      let refused = tree.transactRealtimeReservation(0, with: 200_000_000, in: job) {
        invocations += 1
        return (result: false, commit: false)
      }
      XCTAssertEqual(refused, false)
      XCTAssertEqual(invocations, 1)
      XCTAssertEqual(tree.realtimeUsedPpb(of: job), 0)

      let overCap = tree.transactRealtimeReservation(0, with: 500_000_001, in: job) {
        invocations += 1
        return (result: true, commit: true)
      }
      XCTAssertNil(overCap)
      XCTAssertEqual(invocations, 1)
      XCTAssertEqual(tree.realtimeUsedPpb(of: job), 0)

      let admitted = tree.transactRealtimeReservation(0, with: 200_000_000, in: job) {
        invocations += 1
        return (result: true, commit: true)
      }
      XCTAssertEqual(admitted, true)
      XCTAssertEqual(invocations, 2)
      XCTAssertEqual(tree.realtimeUsedPpb(of: job), 200_000_000)
      XCTAssertEqual(tree.realtimeUsedPpb(of: tree.root), 200_000_000)

      // The replacement subtracts its old budget before measuring the cap:
      // the old 200 leaves no used budget against the request, so the full
      // 500 cap exactly fits as the replacement total.
      let replaced = tree.transactRealtimeReservation(200_000_000, with: 500_000_000, in: job) {
        return (result: true, commit: true)
      }
      XCTAssertEqual(replaced, true)
      XCTAssertEqual(tree.realtimeUsedPpb(of: job), 500_000_000)
      XCTAssertFalse(tree.canReplaceRealtimeReservation(500_000_000, with: 500_000_001, in: job))
      XCTAssertNil(tree.realtimeHeadroomPpb(of: job, replacing: 500_000_001))
      XCTAssertFalse(tree.replaceRealtimeReservation(500_000_001, with: 0, in: job))
      XCTAssertEqual(tree.realtimeUsedPpb(of: job), 500_000_000)
      XCTAssertTrue(tree.replaceRealtimeReservation(500_000_000, with: 0, in: job))
    }
  }

  /// An explicit zero cap is a valid tightening of §12.3 policy: it admits
  /// no positive deadline reservation, without making the no-op replacement
  /// malformed.
  func testZeroRealtimeCapAdmitsNoPositiveReservation() {
    graph { tree, ids in
      var policy = ceiling
      policy.realtimeLimitPpb = 0
      let job = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: policy)!
      XCTAssertEqual(tree.realtimeTerms(for: job), JobRealtimeTerms(usedPpb: 0, limitPpb: 0))
      XCTAssertFalse(tree.canReplaceRealtimeReservation(0, with: 1, in: job))
      XCTAssertFalse(tree.replaceRealtimeReservation(0, with: 1, in: job))
      XCTAssertTrue(tree.replaceRealtimeReservation(0, with: 0, in: job))
      XCTAssertEqual(tree.realtimeUsedPpb(of: job), 0)
    }
  }

  func testAncestorProcessAndFootprintReservationsAreAtomic() {
    graph { tree, ids in
      let branch = tree.create(
        header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      let a = tree.attach(header(ids, branch, TarwinKind.process), to: branch)!
      let b = tree.attach(header(ids, tree.root, TarwinKind.process), to: tree.root)!
      let c = tree.attach(header(ids, branch, TarwinKind.process), to: branch)!
      let kernel = tree.usage(tree.root)!.kernelMemory
      let maximumFootprint = UInt64.max - kernel
      XCTAssertTrue(tree.resizeFootprint(a, to: maximumFootprint - 4))
      XCTAssertTrue(tree.resizeFootprint(b, to: 4))
      XCTAssertFalse(tree.resizeFootprint(a, to: maximumFootprint - 3))
      XCTAssertEqual(tree.usage(tree.root)?.footprint, maximumFootprint)
      XCTAssertEqual(tree.usage(branch)?.footprint, maximumFootprint - 4)
      XCTAssertNil(tree.attach(header(ids, branch, TarwinKind.process), to: branch))
      XCTAssertEqual(tree.usage(branch)?.processes, 2)
      var lower = ceiling
      lower.footprint = kernel + 10
      lower.processes = 1
      XCTAssertTrue(tree.tighten(tree.root, to: lower))
      XCTAssertTrue(tree.resizeFootprint(a, to: 7))
      XCTAssertFalse(tree.resizeFootprint(b, to: 5))
      XCTAssertTrue(tree.detach(b))
      XCTAssertTrue(tree.resizeFootprint(a, to: 10))
      XCTAssertFalse(tree.detach(b))
      XCTAssertTrue(tree.detach(a))
      XCTAssertTrue(tree.detach(c))
      XCTAssertEqual(tree.usage(tree.root)?.processes, 0)
      XCTAssertEqual(tree.usage(tree.root)?.footprint, 0)
    }
  }

  func testFixedProcessBackingIsChargedAtomicallyAndReleasedAtDetach() {
    graph { tree, ids in
      let fixed = UInt64(128)
      let memberBytes = UInt64(MemoryLayout<JobMember>.stride)
      var narrow = ceiling
      narrow.footprint = fixed + memberBytes
      XCTAssertTrue(tree.tighten(tree.root, to: narrow))

      let first = tree.attach(
        header(ids, tree.root, TarwinKind.process), to: tree.root, fixedFootprint: fixed)
      XCTAssertEqual(first?.fixedFootprint, fixed)
      XCTAssertEqual(tree.usage(tree.root)?.footprint, fixed)
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, memberBytes)

      // One more member plus even one more byte of immutable backing cannot
      // fit: population, backing and registry memory share one atomic ceiling.
      XCTAssertNil(
        tree.attach(
          header(ids, tree.root, TarwinKind.process), to: tree.root, fixedFootprint: 1))
      XCTAssertFalse(tree.resizeFootprint(first!, to: fixed - 1))
      XCTAssertTrue(tree.resizeFootprint(first!, to: fixed))

      XCTAssertTrue(tree.detach(first!))
      XCTAssertEqual(tree.usage(tree.root)?.footprint, 0)
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, 0)
    }
  }

  func testInheritedCeilingsAndDenialsSurviveIndependentChildChanges() {
    graph { tree, ids in
      var lower = ceiling
      lower.ioRank = 2
      lower.jetsamBand = 2
      lower.entitlements = 3
      lower.killOnClose = true
      lower.denials = 2
      let child = tree.create(
        header(ids, tree.root, TarwinKind.job), under: tree.root, policy: lower)!
      let grand = tree.create(header(ids, child, TarwinKind.job), under: child, policy: lower)!
      for invalid in [
        { (p: inout JobLimits) in p.ioRank += 1 }, { $0.jetsamBand += 1 }, { $0.entitlements |= 4 },
        { $0.killOnClose = false }, { $0.denials = 0 }, { $0.threadsPerProcess += 1 },
        { $0.maxQos += 1 }, { $0.processes = 1_048_577 },
        { $0.threadsPerProcess = 65_537 }, { $0.handlesPerProcess = 1_048_577 },
        { $0.handlesPerProcess += 1 }, { $0.cpuShare += 1 }, { $0.denials = 8 },
      ] {
        var policy = lower
        invalid(&policy)
        XCTAssertFalse(tree.tighten(child, to: policy))
        XCTAssertNil(tree.create(header(ids, child, TarwinKind.job), under: child, policy: policy))
      }
      var p = ceiling
      p.entitlements = 5
      p.cpuShare = 3
      p.denials = 1
      XCTAssertTrue(tree.tighten(tree.root, to: p))
      let effective = tree.policy(grand)!
      XCTAssertEqual(effective.entitlements, 1)
      XCTAssertEqual(effective.denials, 3)
      XCTAssertEqual(effective.cpuShare, 3)
      XCTAssertTrue(effective.killOnClose)
      XCTAssertNil(tree.attach(header(ids, grand, TarwinKind.process), to: grand))
    }
  }

  func testForEachJobVisitsRootAndEveryLiveJobOnce() {
    graph { tree, ids in
      let child = tree.create(
        header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      let grand = tree.create(header(ids, child, TarwinKind.job), under: child, policy: ceiling)!
      var visited: [UInt64] = []
      tree.forEachJob { visited.append($0.id) }
      XCTAssertEqual(visited.count, 3)
      XCTAssertEqual(Set(visited), [tree.root.id, child.id, grand.id])
    }
  }

  func testFreezeThawAndKillTraverseOnlyAffectedSubtrees() {
    graph { tree, ids in
      var p = ceiling
      p.killOnClose = true
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: p)!
      let grand = tree.create(header(ids, child, TarwinKind.job), under: child, policy: p)!
      let a = tree.attach(header(ids, grand, TarwinKind.process), to: grand)!
      let b = tree.attach(header(ids, tree.root, TarwinKind.process), to: tree.root)!
      XCTAssertEqual(tree.frozenTransition(true, job: tree.root), .changed)
      XCTAssertEqual(tree.frozenTransition(true, job: tree.root), .unchanged)
      XCTAssertEqual(tree.frozenTransition(true, job: child), .latent)
      XCTAssertEqual(tree.frozenTransition(false, job: child), .latent)
      XCTAssertEqual(tree.frozenTransition(true, job: child), .latent)
      XCTAssertEqual(tree.frozenTransition(false, job: tree.root), .changed)
      XCTAssertEqual(tree.frozenTransition(false, job: tree.root), .unchanged)
      XCTAssertEqual(tree.returnGate(a), .frozen)
      XCTAssertEqual(tree.returnGate(b), .run)
      var kicks: [ProcessKey] = []
      tree.lastHandleClosed(tree.root) { kicks.append($0) }
      XCTAssertEqual(tree.returnGate(b), .run)
      XCTAssertEqual(kicks, [])
      var visits: [ProcessKey] = []
      tree.visitMembers(of: child) { visits.append($0) }
      XCTAssertEqual(visits, [a])
      tree.lastHandleClosed(child) { kicks.append($0) }
      XCTAssertEqual(kicks, [a])
      tree.lastHandleClosed(child) { kicks.append($0) }
      XCTAssertEqual(kicks, [a], "an already killed job must not kick members again")
      XCTAssertFalse(tree.setFrozen(false, job: grand))
      XCTAssertEqual(tree.returnGate(a), .terminate)
      XCTAssertEqual(tree.returnGate(b), .run)
      XCTAssertNil(tree.attach(header(ids, grand, TarwinKind.process), to: grand))
      XCTAssertNil(tree.create(header(ids, grand, TarwinKind.job), under: grand, policy: p))
      XCTAssertFalse(tree.resizeFootprint(a, to: 1))
      XCTAssertTrue(tree.detach(a))
      XCTAssertFalse(tree.remove(child))
      XCTAssertTrue(tree.remove(grand))
      XCTAssertTrue(tree.remove(child))
    }
  }

  func testStaleKeysAndWrongObjectOwnersCannotAffectReplacement() {
    graph { tree, ids in
      let h = header(ids, tree.root, TarwinKind.job)
      let child = tree.create(h, under: tree.root, policy: ceiling)!
      XCTAssertNil(tree.create(h, under: tree.root, policy: ceiling))
      XCTAssertNil(tree.attach(h, to: tree.root))
      XCTAssertNil(tree.attach(header(ids, tree.root, TarwinKind.process), to: child))
      let a = tree.attach(header(ids, child, TarwinKind.process), to: child)!
      XCTAssertFalse(tree.remove(child))
      XCTAssertTrue(tree.detach(a))
      XCTAssertTrue(tree.remove(child))
      let repl = tree.create(
        header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      let b = tree.attach(header(ids, repl, TarwinKind.process), to: repl)!
      XCTAssertNil(tree.policy(child))
      XCTAssertFalse(tree.kill(child))
      XCTAssertFalse(tree.detach(a))
      XCTAssertFalse(tree.resizeFootprint(a, to: 5))
      XCTAssertEqual(tree.returnGate(a), .terminate)
      XCTAssertEqual(tree.returnGate(b), .run)
      XCTAssertFalse(tree.remove(tree.root))
    }
  }

  func testSubtreeVisitsFollowOnlyLiveChildAndMemberLinks() {
    largeGraph { tree, ids in
      let left = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      let right = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      let grandA = tree.create(header(ids, left, TarwinKind.job), under: left, policy: ceiling)!
      let grandB = tree.create(header(ids, left, TarwinKind.job), under: left, policy: ceiling)!
      let outsideRoot = tree.attach(header(ids, tree.root, TarwinKind.process), to: tree.root)!
      let inLeft = tree.attach(header(ids, left, TarwinKind.process), to: left)!
      let inGrandA = tree.attach(header(ids, grandA, TarwinKind.process), to: grandA)!
      let inGrandB = tree.attach(header(ids, grandB, TarwinKind.process), to: grandB)!
      let inRight = tree.attach(header(ids, right, TarwinKind.process), to: right)!

      XCTAssertEqual(memberIDs(tree, of: left), [inLeft.id, inGrandA.id, inGrandB.id])
      XCTAssertEqual(memberIDs(tree, of: right), [inRight.id])
      XCTAssertEqual(
        memberIDs(tree, of: tree.root),
        [outsideRoot.id, inLeft.id, inGrandA.id, inGrandB.id, inRight.id])

      // Detaching either end or the middle of a direct-member list leaves the
      // remaining members linked and does not admit members of a sibling job.
      XCTAssertTrue(tree.detach(inGrandA))
      XCTAssertEqual(memberIDs(tree, of: left), [inLeft.id, inGrandB.id])
      XCTAssertTrue(tree.detach(inGrandB))
      XCTAssertEqual(memberIDs(tree, of: left), [inLeft.id])
      XCTAssertTrue(tree.detach(inLeft))
      XCTAssertEqual(memberIDs(tree, of: left), [])

      // An empty child unlinks from its parent's sibling list; reuse of the
      // slot never resurrects the old branch in a later subtree walk.
      XCTAssertTrue(tree.remove(grandA))
      let replacement = tree.create(
        header(ids, right, TarwinKind.job), under: right, policy: ceiling)!
      let inReplacement = tree.attach(
        header(ids, replacement, TarwinKind.process), to: replacement)!
      XCTAssertEqual(memberIDs(tree, of: right), [inRight.id, inReplacement.id])
      XCTAssertFalse(memberIDs(tree, of: left).contains(inReplacement.id))
      XCTAssertTrue(tree.detach(inReplacement))
      XCTAssertTrue(tree.remove(replacement))
      XCTAssertTrue(tree.detach(inRight))
      XCTAssertTrue(tree.remove(grandB))
      XCTAssertTrue(tree.remove(left))
      XCTAssertTrue(tree.remove(right))
      XCTAssertTrue(tree.detach(outsideRoot))
    }
  }

  func testKoidIndexesSurviveLargeInsertionRemovalAndReuse() {
    let jobCount = 1200
    let memberCount = 900
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: jobCount)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: memberCount)
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    defer {
      jobs.deinitialize()
      members.deinitialize()
      jobs.deallocate()
      members.deallocate()
    }
    let source = KoidSource()
    let rootObject = ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
    var wide = ceiling
    wide.processes = 4096
    let tree = JobTree(jobs: jobs, members: members, root: rootObject, limits: wide)!

    var liveJobs: [JobKey] = []
    for _ in 1..<jobCount {
      let object = ObjectHeader(
        source: source, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0)!
      guard let key = tree.create(object, under: tree.root, policy: wide) else {
        return XCTFail("job index population stopped early")
      }
      liveJobs.append(key)
    }
    for key in liveJobs {
      XCTAssertEqual(tree.key(ofKoid: key.id), key)
    }

    // Remove in an order uncorrelated with insertion order. The treap must
    // rotate every shape back to a leaf without losing unrelated keys.
    var removedJobs: [JobKey] = []
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    while liveJobs.count > jobCount / 2 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      let index = Int(state % UInt64(liveJobs.count))
      let key = liveJobs.remove(at: index)
      XCTAssertTrue(tree.remove(key))
      XCTAssertNil(tree.key(ofKoid: key.id))
      removedJobs.append(key)
    }
    for key in liveJobs {
      XCTAssertEqual(tree.key(ofKoid: key.id), key)
    }

    // Member deletion uses an independent treap in the same fixed storage.
    // Live keys must remain valid while every detached key is generation-dead.
    var liveMembers: [ProcessKey] = []
    for _ in 0..<memberCount {
      let object = ObjectHeader(
        source: source, ownerJob: tree.root.id, kind: TarwinKind.process, maximumRights: 0)!
      guard let key = tree.attach(object, to: tree.root) else {
        return XCTFail("member index population stopped early")
      }
      liveMembers.append(key)
    }
    while liveMembers.count > memberCount / 2 {
      state ^= state << 13
      state ^= state >> 7
      state ^= state << 17
      let index = Int(state % UInt64(liveMembers.count))
      let key = liveMembers.remove(at: index)
      XCTAssertTrue(tree.detach(key))
      XCTAssertEqual(tree.returnGate(key), .terminate)
    }
    for key in liveMembers {
      XCTAssertEqual(tree.returnGate(key), .run)
    }

    // Free-list reuse after both kinds of removal cannot resurrect generation-
    // stale keys or corrupt the indexes of still-live objects.
    for _ in removedJobs {
      let object = ObjectHeader(
        source: source, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0)!
      guard let replacement = tree.create(object, under: tree.root, policy: wide) else {
        return XCTFail("job slot reuse failed")
      }
      XCTAssertEqual(tree.key(ofKoid: replacement.id), replacement)
      XCTAssertTrue(tree.remove(replacement))
    }
    for key in liveJobs {
      XCTAssertEqual(tree.key(ofKoid: key.id), key)
    }
    for key in liveMembers {
      XCTAssertEqual(tree.returnGate(key), .run)
    }
  }

  func testLaunchRollbackDoesNotReviveOutstandingKeysToTheSameObject() {
    graph { tree, ids in
      let h = header(ids, tree.root, TarwinKind.job)
      let first = tree.create(h, under: tree.root, policy: ceiling)!
      let obj = header(ids, first, TarwinKind.process)
      let ticket = tree.attach(obj, to: first)!
      XCTAssertTrue(tree.detach(ticket))
      XCTAssertTrue(tree.remove(first))
      let second = tree.create(h, under: tree.root, policy: ceiling)!
      let retry = tree.attach(obj, to: second)!
      XCTAssertNotEqual(ticket, retry)
      XCTAssertNotEqual(first, second)
      XCTAssertFalse(tree.kill(first))
      XCTAssertFalse(tree.detach(ticket))
      XCTAssertEqual(tree.returnGate(retry), .run)
    }
  }
  func testJobInfoValuesReflectTreeAndTerminalState() {
    graph { tree, ids in
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      let grand = tree.create(header(ids, child, TarwinKind.job), under: child, policy: ceiling)!
      let member = tree.attach(header(ids, child, TarwinKind.process), to: child)!
      let grandMember = tree.attach(header(ids, grand, TarwinKind.process), to: grand)!
      XCTAssertTrue(tree.resizeFootprint(member, to: 128))
      let values = tree.infoValues(child, cpuTime: 99)!
      XCTAssertEqual(values.jobId, child.id)
      XCTAssertEqual(values.parentJobId, tree.root.id)
      XCTAssertEqual(values.processCount, 1, "processCount is direct membership, not subtree population")
      XCTAssertEqual(values.childJobCount, 1)
      XCTAssertEqual(values.state, 0)
      XCTAssertEqual(values.residentBytes, 128 + tree.usage(child)!.kernelMemory)
      XCTAssertGreaterThan(values.residentBytes, 128)
      XCTAssertEqual(values.cpuTime, 99)
      XCTAssertEqual(tree.infoValues(tree.root, cpuTime: 0)?.childJobCount, 1)
      var wire = [UInt8](repeating: 0xaa, count: 48)
      XCTAssertTrue(wire.withUnsafeMutableBytes {
        tree.writeInfo(child, version: 1, into: $0, cpuTime: 99)
      })
      XCTAssertEqual(wire[16], 1)
      XCTAssertEqual(wire[24], 0)
      XCTAssertFalse(wire.withUnsafeMutableBytes {
        tree.writeInfo(child, version: 2, into: $0, cpuTime: 99)
      })

      var terminalJobs: [UInt64] = []
      XCTAssertTrue(tree.kill(child, terminationReady: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [], "populated jobs are killing, not yet dead")
      XCTAssertEqual(tree.infoValues(child, cpuTime: 0)?.state, 1)
      XCTAssertEqual(tree.infoValues(grand, cpuTime: 0)?.state, 1,
        "a descendant job of a killed job is terminal even before its own kill call")
      XCTAssertTrue(tree.detach(member, terminationReady: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [])
      XCTAssertEqual(tree.infoValues(child, cpuTime: 0)?.state, 1, "a descendant process keeps the subtree populated")
      XCTAssertTrue(tree.detach(grandMember, terminationReady: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [grand.id, child.id])
      XCTAssertEqual(tree.infoValues(child, cpuTime: 0)?.state, 2)
      XCTAssertEqual(tree.infoValues(grand, cpuTime: 0)?.state, 2)
      XCTAssertTrue(tree.kill(child, terminationReady: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [grand.id, child.id], "Dead publication is exactly once")
      XCTAssertTrue(tree.remove(grand))
      XCTAssertTrue(tree.remove(child))
      XCTAssertNil(tree.infoValues(child, cpuTime: 0))
      XCTAssertEqual(tree.infoValues(tree.root, cpuTime: 0)?.childJobCount, 0)
    }
  }

  /// Tarwin §11.5: a job with no process left that can have none again
  /// signals TERMINATED exactly once. An observerless kill of an already
  /// empty job must not eat that publication: the observer-carrying kill the
  /// composition performs afterwards still reports the Dead transition.
  func testObserverlessKillOfEmptyJobKeepsDeadTransitionPublishable() {
    graph { tree, ids in
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      XCTAssertTrue(tree.kill(child), "the observerless compatibility form still kills")
      var terminalJobs: [UInt64] = []
      XCTAssertTrue(tree.kill(child, terminationReady: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [child.id],
        "the first observer-carrying call publishes what the observerless kill could not")
      XCTAssertEqual(tree.infoValues(child, cpuTime: 0)?.state, 2)
      XCTAssertTrue(tree.kill(child, terminationReady: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [child.id], "Dead publication stays exactly once")
      XCTAssertTrue(tree.remove(child))
    }
  }

  /// The same rule through population: an observerless detach that empties a
  /// killed job leaves the transition publishable rather than consuming it.
  func testObserverlessDetachOfKilledJobKeepsDeadTransitionPublishable() {
    graph { tree, ids in
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      let member = tree.attach(header(ids, child, TarwinKind.process), to: child)!
      XCTAssertTrue(tree.kill(child))
      XCTAssertTrue(tree.detach(member))
      var terminalJobs: [UInt64] = []
      XCTAssertTrue(tree.kill(child, terminationReady: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [child.id])
      XCTAssertEqual(tree.infoValues(child, cpuTime: 0)?.state, 2)
      XCTAssertTrue(tree.remove(child))
    }
  }

  /// Publication order is irrelevant to the exactly-once rule: an
  /// observer-carrying kill that publishes first leaves nothing for a later
  /// observerless or observer-carrying call.
  func testObserverCarryingKillPublishesEmptyJobExactlyOnce() {
    graph { tree, ids in
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      var terminalJobs: [UInt64] = []
      XCTAssertTrue(tree.kill(child, terminationReady: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [child.id])
      XCTAssertTrue(tree.kill(child), "observerless repeat is idempotent and reports nothing")
      XCTAssertTrue(tree.kill(child, terminationReady: { terminalJobs.append($0) }))
      XCTAssertEqual(terminalJobs, [child.id])
      XCTAssertTrue(tree.remove(child))
    }
  }

  /// Occupied job-tree registry slots are kernel memory held for their
  /// objects. A child job slot is charged to the owning parent for the whole
  /// child-object lifetime, a process member slot to its containing job for
  /// the process lifetime, and both destruction edges reverse exactly.
  func testOccupiedRegistrySlotsAreChargedToTheirOwnersAndReleasedExactly() {
    graph { tree, ids in
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, 0)
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      let childSlotCharge = tree.usage(tree.root)!.kernelMemory
      XCTAssertGreaterThan(childSlotCharge, 0)
      XCTAssertEqual(tree.usage(child)?.kernelMemory, 0,
        "the child object slot belongs to its owner parent, not to the child")

      let member = tree.attach(header(ids, child, TarwinKind.process), to: child)!
      let memberSlotCharge = tree.usage(child)!.kernelMemory
      XCTAssertGreaterThan(memberSlotCharge, 0)
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, childSlotCharge + memberSlotCharge)

      XCTAssertTrue(tree.detach(member))
      XCTAssertEqual(tree.usage(child)?.kernelMemory, 0)
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, childSlotCharge)
      XCTAssertTrue(tree.remove(child))
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, 0)
    }
  }

  /// A registry slot is not outside the job's memory policy merely because
  /// its backing slab is fixed: when the containing job has no headroom, the
  /// process cannot be admitted and no partial charge is left behind.
  func testMemberRegistrySlotAdmissionConsumesTheContainingJobsCeiling() {
    graph { tree, ids in
      var narrow = ceiling
      narrow.footprint = 1
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: narrow)!
      let before = tree.usage(child)!.kernelMemory
      XCTAssertNil(tree.attach(header(ids, child, TarwinKind.process), to: child))
      XCTAssertEqual(tree.usage(child)?.kernelMemory, before)
    }
  }

  /// Tarwin §9.1 and §13.13: kernel memory allocated on a job's behalf is
  /// charged to the job and consumes the same memory ceiling as process
  /// footprint, exactly and atomically across the whole ancestry.
  func testKernelMemoryChargesConsumeTheSameCeilingAsFootprintAtomically() {
    graph { tree, ids in
      var narrow = ceiling
      narrow.footprint = 4096
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: narrow)!
      let grand = tree.create(header(ids, child, TarwinKind.job), under: child, policy: narrow)!
      XCTAssertEqual(tree.usage(grand)?.kernelMemory, 0)

      let childBefore = tree.usage(child)!.kernelMemory
      let rootBefore = tree.usage(tree.root)!.kernelMemory
      XCTAssertFalse(tree.chargeKernelMemory(grand, bytes: 0))
      XCTAssertTrue(tree.chargeKernelMemory(grand, bytes: 60))
      XCTAssertEqual(tree.usage(grand)?.kernelMemory, 60)
      XCTAssertEqual(tree.usage(child)?.kernelMemory, childBefore + 60)
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, rootBefore + 60)

      // Charges and process footprints share one headroom: the process can
      // grow only into what the charges left, and charges only into what the
      // footprint left. Occupied registry slots are part of the charged side.
      let member = tree.attach(header(ids, grand, TarwinKind.process), to: grand)!
      let occupied = tree.usage(child)!.kernelMemory
      let room = narrow.footprint - occupied
      XCTAssertFalse(tree.resizeFootprint(member, to: room + 1))
      XCTAssertTrue(tree.resizeFootprint(member, to: room))
      XCTAssertFalse(tree.chargeKernelMemory(grand, bytes: 1))
      let grandOccupied = tree.usage(grand)!.kernelMemory
      XCTAssertTrue(tree.unchargeKernelMemory(grand, bytes: 60))
      XCTAssertEqual(tree.usage(grand)?.kernelMemory, grandOccupied - 60)
      XCTAssertEqual(tree.usage(child)?.kernelMemory, occupied - 60)
      XCTAssertTrue(tree.resizeFootprint(member, to: room + 60))
      XCTAssertTrue(tree.resizeFootprint(member, to: 0))

      // A charge that fits the job's own ceiling but not an ancestor's
      // charges nothing anywhere.
      var rootNarrow = ceiling
      let kernelBefore = tree.usage(tree.root)!.kernelMemory
      let grandBefore = tree.usage(grand)!.kernelMemory
      rootNarrow.footprint = kernelBefore + 34
      XCTAssertTrue(tree.tighten(tree.root, to: rootNarrow))
      XCTAssertFalse(tree.chargeKernelMemory(grand, bytes: 35))
      XCTAssertEqual(tree.usage(grand)?.kernelMemory, grandBefore)
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, kernelBefore)
      XCTAssertTrue(tree.chargeKernelMemory(grand, bytes: 34))
      XCTAssertEqual(tree.usage(grand)?.kernelMemory, grandBefore + 34)
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, kernelBefore + 34)
    }
  }

  /// A charge's destruction edge is exact even after the job is killed and
  /// emptied: uncharging never depends on job state, removal is refused while
  /// any charge stands, and a stale key can neither charge nor uncharge.
  func testKernelMemoryOutlivesKillAndGatesJobRemovalExactly() {
    graph { tree, ids in
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      XCTAssertTrue(tree.chargeKernelMemory(child, bytes: 512))
      XCTAssertTrue(tree.kill(child))
      XCTAssertFalse(tree.chargeKernelMemory(child, bytes: 1), "a killed job admits no new charge")
      XCTAssertFalse(tree.remove(child), "charged kernel memory keeps the job non-empty")
      XCTAssertTrue(tree.unchargeKernelMemory(child, bytes: 512))
      XCTAssertGreaterThan(tree.usage(tree.root)!.kernelMemory, 0)
      XCTAssertTrue(tree.remove(child))
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, 0)
      XCTAssertFalse(tree.unchargeKernelMemory(child, bytes: 1))
      XCTAssertFalse(tree.chargeKernelMemory(child, bytes: 1))
    }
  }

  /// Charges near the integer edge are exact: nothing wraps, and JobInfo's
  /// residentBytes is the §13.13 footprint including charged kernel memory.
  func testKernelMemoryChargingIsExactAtTheIntegerEdgeAndInJobInfo() {
    graph { tree, ids in
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      let member = tree.attach(header(ids, child, TarwinKind.process), to: child)!
      let occupied = tree.usage(tree.root)!.kernelMemory
      XCTAssertTrue(tree.resizeFootprint(member, to: .max - occupied - 4))
      XCTAssertTrue(tree.chargeKernelMemory(child, bytes: 4))
      XCTAssertFalse(tree.chargeKernelMemory(child, bytes: 1))
      XCTAssertFalse(tree.resizeFootprint(member, to: .max - occupied - 3))
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, occupied + 4)
      XCTAssertEqual(tree.usage(tree.root)?.footprint, .max - occupied - 4)
      let childResident = tree.usage(child)!.kernelMemory + tree.usage(child)!.footprint
      let info = tree.infoValues(child, cpuTime: 0)!
      XCTAssertEqual(info.residentBytes, childResident)
      XCTAssertEqual(tree.infoValues(tree.root, cpuTime: 0)?.residentBytes, .max)
      XCTAssertTrue(tree.unchargeKernelMemory(child, bytes: 4))
      XCTAssertEqual(tree.infoValues(child, cpuTime: 0)!.residentBytes, childResident - 4)
      XCTAssertEqual(tree.infoValues(tree.root, cpuTime: 0)?.residentBytes, .max - 4)
    }
  }

  /// The admission boundary is the behavioral evidence that a child job's
  /// object header is part of its kernel-memory charge: one byte less than
  /// the header-plus-registry occupation refuses creation, while that exact
  /// size admits it. The sizes come from the live layouts, so the test moves
  /// with the object representation instead of fixing a number.
  func testChildJobAdmissionBoundaryIncludesTheObjectHeader() {
    XCTAssertEqual(
      minimumChildJobAdmissionFootprint(),
      UInt64(MemoryLayout<JobNode>.stride + MemoryLayout<ObjectHeader>.stride))
  }

  /// Composition-owned registration storage joins the child-job charge at the
  /// same atomic admission edge, is remembered exactly rather than recomputed,
  /// and returns only inside removal; arithmetic that cannot represent the
  /// whole charge admits neither the job nor any bytes.
  func testCompositionJobRegistrationBytesAreChargedAndReversedExactly() {
    graph { tree, ids in
      let additional: UInt64 = 104
      let before = tree.usage(tree.root)!.kernelMemory
      let child = tree.create(
        header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling,
        additionalOccupiedBytes: additional)!
      let occupied = UInt64(MemoryLayout<JobNode>.stride + MemoryLayout<ObjectHeader>.stride)
        + additional
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, before + occupied)

      let unrepresentable = header(ids, tree.root, TarwinKind.job)
      XCTAssertNil(
        tree.create(
          unrepresentable, under: tree.root, policy: ceiling,
          additionalOccupiedBytes: .max))
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, before + occupied)

      XCTAssertTrue(tree.remove(child))
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, before)
    }
  }

  /// Accounted object construction carries the complete fixed memory charge
  /// in the object header, charges the owning job and every ancestor before
  /// identity issuance, refuses reclamation while references remain and
  /// reverses exactly that charge once at terminal storage reclamation.
  func testAccountedObjectMemoryCreationAndReclamationAreExact() {
    graph { tree, ids in
      var narrow = ceiling
      narrow.footprint = 1 << 20
      let child = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: narrow)!
      let childBefore = tree.usage(child)!.kernelMemory
      let rootBefore = tree.usage(tree.root)!.kernelMemory
      guard
        let object = ObjectLifetime.createAccountedHeader(
          source: ids, tree: tree, ownerJob: child.id, kind: TarwinKind.event,
          maximumRights: TarwinRights.validMask, additionalBytes: 128)
      else { return XCTFail("accounted object creation refused inside the memory ceiling") }

      let charged = tree.usage(child)!.kernelMemory - childBefore
      XCTAssertGreaterThan(charged, 128, "the object header itself is part of the fixed charge")
      XCTAssertEqual(object.chargedKernelMemory, charged)
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, rootBefore + charged)
      XCTAssertEqual(ObjectLifetime.reclaimMemory(of: object, in: tree), .objectLive)
      XCTAssertEqual(tree.usage(child)?.kernelMemory, childBefore + charged)

      XCTAssertEqual(object.release(), .destroy)
      XCTAssertEqual(ObjectLifetime.reclaimMemory(of: object, in: tree), .released(charged))
      XCTAssertEqual(tree.usage(child)?.kernelMemory, childBefore)
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, rootBefore)
      XCTAssertEqual(ObjectLifetime.reclaimMemory(of: object, in: tree), .alreadyReclaimed)
      XCTAssertEqual(tree.usage(child)?.kernelMemory, childBefore)
    }
  }

  /// Memory-ceiling refusal publishes neither an object nor a charge, invalid
  /// object input rolls back the charge it transiently admitted, and a killed
  /// job remains unremovable until the object it owns reaches its exact
  /// reclamation edge.
  func testAccountedObjectMemoryRefusalAndKillLifecycleAreExact() {
    graph { tree, ids in
      var tiny = ceiling
      tiny.footprint = 1
      let constrained = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: tiny)!
      if let rejected = ObjectLifetime.createAccountedHeader(
        source: ids, tree: tree, ownerJob: constrained.id, kind: TarwinKind.event,
        maximumRights: TarwinRights.validMask, additionalBytes: 0)
      {
        XCTFail("object creation crossed the owning job's memory ceiling")
        XCTAssertEqual(rejected.release(), .destroy)
        _ = ObjectLifetime.reclaimMemory(of: rejected, in: tree)
      }
      XCTAssertEqual(tree.usage(constrained)?.kernelMemory, 0)

      var overflowWasMemoryRefusal = true
      if let rejected = ObjectLifetime.createAccountedHeader(
        source: ids, tree: tree, ownerJob: constrained.id, kind: TarwinKind.event,
        maximumRights: TarwinRights.validMask, additionalBytes: .max,
        memoryAdmissionRefused: &overflowWasMemoryRefusal)
      {
        XCTFail("object construction accepted an unrepresentable fixed-memory size")
        XCTAssertEqual(rejected.release(), .destroy)
        _ = ObjectLifetime.reclaimMemory(of: rejected, in: tree)
      }
      XCTAssertFalse(overflowWasMemoryRefusal)
      XCTAssertEqual(tree.usage(constrained)?.kernelMemory, 0)

      let open = tree.create(header(ids, tree.root, TarwinKind.job), under: tree.root, policy: ceiling)!
      let beforeInvalid = tree.usage(open)!.kernelMemory
      if let rejected = ObjectLifetime.createAccountedHeader(
        source: ids, tree: tree, ownerJob: open.id, kind: 17,
        maximumRights: 0, additionalBytes: 256)
      {
        XCTFail("object construction accepted a reserved object kind")
        XCTAssertEqual(rejected.release(), .destroy)
        _ = ObjectLifetime.reclaimMemory(of: rejected, in: tree)
      }
      XCTAssertEqual(tree.usage(open)?.kernelMemory, beforeInvalid)

      guard
        let object = ObjectLifetime.createAccountedHeader(
          source: ids, tree: tree, ownerJob: open.id, kind: TarwinKind.event,
          maximumRights: TarwinRights.validMask, additionalBytes: 256)
      else { return XCTFail("accounted object creation refused inside the memory ceiling") }
      XCTAssertTrue(tree.kill(open))
      XCTAssertFalse(tree.remove(open), "an owned object's charge keeps the job non-empty")
      XCTAssertEqual(object.release(), .destroy)
      guard case .released = ObjectLifetime.reclaimMemory(of: object, in: tree) else {
        return XCTFail("terminal reclamation did not release the exact charge")
      }
      XCTAssertTrue(tree.remove(open))
    }
  }
}
