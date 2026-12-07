import Foundation
import TarwinBootOpts
import TarwinSecurity
import Testing

@Suite struct KernelStartupCheckPlanTests {
  private func security(debug: Bool) -> BootSecurityState {
    BootSecurityState(
      secureBoot: true, debugImage: debug, developerMode: false,
      installationKind: .certified, softReboot: false)
  }

  private func options(extended: Bool) -> KernelBootOptions {
    KernelBootOptions(
      suppressBootSplash: false, suppressEarlyConsole: false, keepEarlyConsole: false,
      verboseBootstrapLog: false, extendedStartupChecks: extended)
  }

  private func steps(_ plan: KernelStartupSelfCheckPlan) -> [KernelStartupSelfCheckStep] {
    (0..<plan.count).compactMap { plan.step(at: $0) }
  }

  private let domains: [KernelStartupSelfCheckDomain] = [
    .compositionHeap, .memory, .scheduler, .objects,
  ]

  private func rejection(
    of result: Result<Void, KernelStartupSelfCheckRecordingRejection>
  ) -> KernelStartupSelfCheckRecordingRejection? {
    switch result {
    case .success: return nil
    case .failure(let rejection): return rejection
    }
  }

  @Test func ordinaryPolicyOwesEveryRequiredPassAndNoSlowPass() throws {
    let policy = try #require(
      KernelBootPolicy(slot: .a, security: security(debug: false), options: options(extended: false)))
    let plan = KernelStartupSelfCheckPlan(policy: policy)
    let checklist = steps(plan)

    #expect(!plan.extended)
    #expect(policy.startupSelfChecks == plan)
    #expect(checklist == domains.map {
      KernelStartupSelfCheckStep(domain: $0, pass: .required)
    })
    #expect(domains.allSatisfy { plan.includes(domain: $0, pass: .required) })
    #expect(plan.includes(KernelStartupSelfCheckStep(domain: .memory, pass: .required)))
    #expect(!plan.includes(KernelStartupSelfCheckStep(domain: .memory, pass: .extendedSlow)))
    #expect(!domains.contains(where: { plan.extendedSlowPassIncluded(in: $0) }))
    #expect(plan.step(at: checklist.count) == nil)
  }

  @Test func extendedOptionAddsEverySlowPassWithoutReplacingRequiredCoverage() throws {
    let ordinaryPolicy = try #require(
      KernelBootPolicy(slot: .a, security: security(debug: false), options: options(extended: false)))
    let extendedPolicy = try #require(
      KernelBootPolicy(slot: .a, security: security(debug: false), options: options(extended: true)))
    let ordinary = KernelStartupSelfCheckPlan(policy: ordinaryPolicy)
    let extended = KernelStartupSelfCheckPlan(policy: extendedPolicy)
    let ordinaryChecklist = steps(ordinary)
    let extendedChecklist = steps(extended)

    #expect(extended.extended)
    #expect(extendedPolicy.startupSelfChecks == extended)
    #expect(Array(extendedChecklist.prefix(ordinaryChecklist.count)) == ordinaryChecklist)
    #expect(Array(extendedChecklist.dropFirst(ordinaryChecklist.count)) == domains.map {
      KernelStartupSelfCheckStep(domain: $0, pass: .extendedSlow)
    })
    #expect(domains.allSatisfy {
      extended.includes(domain: $0, pass: .required)
        && extended.includes(domain: $0, pass: .extendedSlow)
    })
    #expect(domains.allSatisfy { extended.extendedSlowPassIncluded(in: $0) })
  }

  @Test func fixedCapacityPlanConstructionIsBoundedAtScale() throws {
    let policy = try #require(
      KernelBootPolicy(slot: .a, security: security(debug: false), options: options(extended: true)))
    var totalSteps = 0
    var allExtended = true
    let elapsed = ContinuousClock().measure {
      for _ in 0..<100_000 {
        let plan = KernelStartupSelfCheckPlan(policy: policy)
        totalSteps += plan.count
        allExtended = allExtended && domains.allSatisfy { plan.extendedSlowPassIncluded(in: $0) }
      }
    }
    let one = KernelStartupSelfCheckPlan(policy: policy)
    #expect(allExtended)
    #expect(totalSteps == one.count * 100_000)
    print("startup-check plan construction: 100000 policies in \(elapsed)")
  }

  @Test func completionRecordingAndQueriesAreBoundedAtScale() throws {
    let policy = try #require(
      KernelBootPolicy(slot: .a, security: security(debug: false), options: options(extended: true)))
    let plan = policy.startupSelfChecks
    let rounds = 20_000
    var successfulRecords = 0
    var exactReads = 0
    var missingReads = 0
    var completeCount = 0
    let elapsed = ContinuousClock().measure {
      for _ in 0..<rounds {
        var completion = KernelStartupSelfCheckCompletion(plan: plan)
        for index in 0..<plan.count {
          guard let step = plan.step(at: index) else { continue }
          if case .success = completion.record(step) { successfulRecords += 1 }
          if completion.recorded(step) { exactReads += 1 }
          if index == 0, completion.missing(at: 0) != nil { missingReads += 1 }
        }
        if completion.complete && completion.missingCount == 0 { completeCount += 1 }
      }
    }
    #expect(successfulRecords == rounds * plan.count)
    #expect(exactReads == rounds * plan.count)
    #expect(missingReads == rounds)
    #expect(completeCount == rounds)
    print("startup-check completion: \(rounds) extended checklists in \(elapsed)")
  }

  @Test func completionRequiresEveryOwedPassExactlyOnce() throws {
    let policy = try #require(
      KernelBootPolicy(slot: .a, security: security(debug: false), options: options(extended: false)))
    var completion = KernelStartupSelfCheckCompletion(plan: policy.startupSelfChecks)

    #expect(!completion.complete)
    #expect(completion.completedCount == 0)
    #expect(completion.missing(at: 0) == KernelStartupSelfCheckStep(domain: .compositionHeap, pass: .required))
    #expect(completion.missing(at: completion.missingCount) == nil)

    let memoryRequired = KernelStartupSelfCheckStep(domain: .memory, pass: .required)
    switch completion.record(memoryRequired) {
    case .success: break
    case .failure(let rejection): Issue.record("required memory pass rejected: \(rejection)")
    }
    #expect(completion.recorded(memoryRequired))
    #expect(!completion.recorded(domain: .memory, pass: .extendedSlow))
    #expect(completion.completedCount == 1)
    #expect(completion.missingCount == 3)
    #expect(completion.missing(at: 0) == KernelStartupSelfCheckStep(domain: .compositionHeap, pass: .required))

    #expect(rejection(of: completion.record(domain: .memory, pass: .required)) == .duplicate)
    #expect(rejection(of: completion.record(domain: .memory, pass: .extendedSlow)) == .notOwed)
    #expect(completion.completedCount == 1)

    for domain in [KernelStartupSelfCheckDomain.compositionHeap, .scheduler, .objects] {
      #expect(rejection(of: completion.record(domain: domain, pass: .required)) == nil)
    }
    #expect(completion.complete)
    #expect(completion.missingCount == 0)
    #expect(completion.missing(at: 0) == nil)
  }

  @Test func extendedCompletionCannotFinishWithOnlyProductionPasses() throws {
    let policy = try #require(
      KernelBootPolicy(slot: .b, security: security(debug: false), options: options(extended: true)))
    var completion = KernelStartupSelfCheckCompletion(plan: policy.startupSelfChecks)

    for domain in domains {
      #expect(rejection(of: completion.record(domain: domain, pass: .required)) == nil)
    }
    #expect(!completion.complete)
    #expect(completion.missingCount == domains.count)
    #expect(completion.missing(at: 0) == KernelStartupSelfCheckStep(domain: .compositionHeap, pass: .extendedSlow))

    for domain in domains {
      #expect(rejection(of: completion.record(domain: domain, pass: .extendedSlow)) == nil)
    }
    #expect(completion.complete)
    #expect(completion.completedCount == completion.plan.count)
  }

  @Test func coverageDependsOnlyOnTheAuthenticatedExtendedBit() throws {
    var outcomes: [Bool] = []
    for slot in [KernelBootedSlot.a, .b, .recovery] {
      for debug in [false, true] {
        for extended in [false, true] {
          let policy = try #require(
            KernelBootPolicy(
              slot: slot, security: security(debug: debug), options: options(extended: extended)))
          let plan = KernelStartupSelfCheckPlan(policy: policy)
          outcomes.append(plan.extended == extended)
          outcomes.append(policy.startupSelfChecks == plan)
          outcomes.append(
            domains.allSatisfy { plan.extendedSlowPassIncluded(in: $0) == extended })
          outcomes.append(plan.step(at: -1) == nil)
          outcomes.append(plan.step(at: plan.count) == nil)
        }
      }
    }
    #expect(outcomes.allSatisfy { $0 })
  }
}
