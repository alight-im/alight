import Foundation

/// What the client currently knows about reaching its server group.
///
/// This is transport evidence, never a gate: a request is always attempted
/// when its caller asks for it. A stale negative answer can therefore never
/// wedge the client the way a persistent health-probe verdict can.
public enum ServerHealthState: String, Sendable, Equatable {
  /// No request or probe has answered yet.
  case unknown
  /// A request answered, or a health probe reached the server's health
  /// route. Positive evidence wins immediately.
  case online
  /// The last transport evidence could not reach a healthy server. This is
  /// only backoff input for retries, never proof that the next request must
  /// not be attempted.
  case offline
}

/// The in-memory reachability state of one ``ClientApi``.
///
/// Failed requests start lightweight health probes while their retry pause
/// runs. Every waiter shares one probe loop, so a fleet of concurrent reads
/// does not turn recovery detection into a second traffic flood. Positive
/// evidence — from the real request as much as from the health route — moves
/// the state online immediately; negative probe evidence never does so when
/// a real request has said otherwise in the meantime, and never blocks the
/// request's own scheduled retry.
actor ServerHealthMonitor {
  private(set) var state: ServerHealthState = .unknown
  /// Incremented by real request evidence, so a probe that started before
  /// that evidence cannot overwrite it with an older negative verdict.
  private var evidenceGeneration: UInt64 = 0
  /// Incremented only when the server group itself changes. A positive probe
  /// is allowed to win over a request failure that raced it on the same
  /// group, but never over this boundary: an answer from the group just left
  /// is no evidence at all about the group now configured.
  private var serverGroupGeneration: UInt64 = 0
  /// Retry waiters interested in recovery. Probes stop shortly after the
  /// last one leaves.
  private var waiters = 0
  private var probing = false
  /// One continuation sleeping until positive evidence or its own backoff
  /// deadline. Waking waiters is O(waiters) once per recovery, not a polling
  /// loop for every millisecond of the outage; the timeout task is cancelled
  /// with the continuation so a short outage never leaves hundreds of sleeper
  /// tasks alive for the whole original backoff. The answer is whether
  /// positive evidence — rather than the deadline or a cancellation — ended
  /// the wait, so the caller can spread the recovery wave it is part of.
  private struct EvidenceWaiter {
    var continuation: CheckedContinuation<Bool, Never>
    var timeout: Task<Void, Never>?
  }

  private var evidenceWaiters: [UInt64: EvidenceWaiter] = [:]
  private var nextEvidenceWaiter: UInt64 = 0

  /// The first delay between health probes, doubled up to `longestProbePause`.
  private let firstProbePause: Duration = .milliseconds(250)
  private let longestProbePause: Duration = .seconds(5)

  /// A real request reached the server application (even if the application
  /// refused that request). This is stronger evidence than a probe.
  func noteRequestAnswered() {
    evidenceGeneration += 1
    state = .online
    resumeEvidenceWaiters(recovered: true)
  }

  /// Every server a request was allowed to try failed in transport or
  /// behind an unavailable gateway. One member's failure is never offline
  /// evidence for the group while another member may still answer.
  func noteRequestGroupUnreachable() {
    evidenceGeneration += 1
    state = .offline
  }

  /// The followed configuration now names another server group. Evidence
  /// gathered from the old group says nothing about the new one; sleepers
  /// retry at once because their next request is the first evidence there,
  /// but the answer is not recovery and must not be spread as a herd wave.
  func noteServerGroupChanged() {
    evidenceGeneration += 1
    serverGroupGeneration += 1
    state = .unknown
    resumeEvidenceWaiters(recovered: false)
  }

  /// Runs one explicit health check and records only current evidence. A
  /// negative answer that was already in flight when a real request answered
  /// is stale and must not overwrite that newer positive evidence.
  func check(probe: @Sendable () async -> Bool) async -> Bool {
    let started = evidenceGeneration
    let serverGroup = serverGroupGeneration
    let healthy = await probe()
    recordProbe(healthy: healthy, started: started, serverGroup: serverGroup)
    return healthy
  }

  /// Waits up to `pause` for positive recovery evidence, running or joining
  /// the shared probe loop while waiting. Returns `true` when positive
  /// evidence ended the wait early: every waiter wakes in the same instant
  /// then, so the caller spreading its retry over a short random pause keeps
  /// one process's recovery wave from hitting a just-recovered server in
  /// lockstep. Returns `false` after the full pause, when no positive
  /// evidence arrived: the caller then tries the real request, which remains
  /// the ultimate health check.
  func waitForRecovery(
    for pause: Duration,
    probe: @escaping @Sendable () async -> Bool
  ) async throws -> Bool {
    guard pause > .zero, state != .online else { return state == .online }
    waiters += 1
    ensureProbing(probe)
    defer { waiters -= 1 }
    let recovered = await waitForEvidence(for: pause)
    if Task.isCancelled {
      throw CancellationError()
    }
    return recovered
  }

  /// Sleeps until positive evidence or `pause`, whichever comes first. The
  /// timeout task is the one sleeping operation each waiter needs; there is
  /// no polling while the outage lasts. The answer is whether positive
  /// evidence, rather than the deadline, ended the wait.
  private func waitForEvidence(for pause: Duration) async -> Bool {
    let id = nextEvidenceWaiter
    nextEvidenceWaiter += 1
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        evidenceWaiters[id] = EvidenceWaiter(continuation: continuation)
        if Task.isCancelled {
          cancelEvidenceWaiter(id)
        } else if state == .online {
          // Recovery may have been proven between joining the probe loop and
          // registering here: that evidence still wins, or this waiter would
          // sleep its whole backoff for an outage that is already over.
          evidenceWaiters.removeValue(forKey: id)
          continuation.resume(returning: true)
        } else {
          let timeout = Task {
            try? await Task.sleep(for: pause)
            self.timeoutEvidenceWaiter(id)
          }
          evidenceWaiters[id]?.timeout = timeout
        }
      }
    } onCancel: {
      Task {
        await self.cancelEvidenceWaiter(id)
      }
    }
  }

  private func timeoutEvidenceWaiter(_ id: UInt64) {
    guard let waiter = evidenceWaiters.removeValue(forKey: id) else { return }
    waiter.timeout?.cancel()
    waiter.continuation.resume(returning: false)
  }

  private func cancelEvidenceWaiter(_ id: UInt64) {
    timeoutEvidenceWaiter(id)
  }

  private func resumeEvidenceWaiters(recovered: Bool) {
    let waiters = Array(evidenceWaiters.values)
    evidenceWaiters.removeAll()
    for waiter in waiters {
      waiter.timeout?.cancel()
      waiter.continuation.resume(returning: recovered)
    }
  }

  private func ensureProbing(_ probe: @escaping @Sendable () async -> Bool) {
    guard !probing else { return }
    probing = true
    Task {
      await self.runProbes(probe: probe)
    }
  }

  /// Probes while any retry waiter remains, backing off between probes. The
  /// loop never writes a persistent verdict anywhere: its only purpose is to
  /// discover positive evidence early enough to shorten a backoff pause.
  private func runProbes(probe: @Sendable () async -> Bool) async {
    var pause = firstProbePause
    while waiters > 0 {
      let started = evidenceGeneration
      let serverGroup = serverGroupGeneration
      let healthy = await probe()
      recordProbe(healthy: healthy, started: started, serverGroup: serverGroup)
      if healthy { break }
      // Every client process keeps its own monitor, so one fleet outage
      // otherwise wakes every process's probe loop on the same exponential
      // schedule. Spread each pause around its nominal length while keeping
      // the same mean: recovery detection is no longer a lockstep fleet
      // probe wave, and the retry wave it releases is spread in turn.
      // There is nothing to wait out after the last waiter leaves, either.
      guard waiters > 0 else { break }
      let pauseNanoseconds =
        pause.components.seconds * 1_000_000_000
        + pause.components.attoseconds / 1_000_000_000
      let half = max(1, pauseNanoseconds / 2)
      let jittered = pauseNanoseconds > 0
        ? Int64.random(in: half...pauseNanoseconds + half)
        : 0
      do {
        try await Task.sleep(for: .nanoseconds(jittered))
      } catch {
        break
      }
      pause = min(pause * 2, longestProbePause)
    }
    probing = false
  }

  private func recordProbe(healthy: Bool, started: UInt64, serverGroup: UInt64) {
    guard serverGroup == serverGroupGeneration else { return }
    if healthy {
      // Positive evidence wins even over a request failure that raced it:
      // the server is reachable again, and the real request retried now is
      // the authoritative check of the route it needs.
      evidenceGeneration += 1
      state = .online
      resumeEvidenceWaiters(recovered: true)
    } else if started == evidenceGeneration {
      // Nothing succeeded while this probe was in flight, so its negative
      // answer is current. It still only shapes backoff; it is not a gate.
      state = .offline
    }
  }
}
