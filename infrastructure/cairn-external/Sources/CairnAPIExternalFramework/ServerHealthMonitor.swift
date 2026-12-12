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
  /// Retry waiters interested in recovery. Probes stop shortly after the
  /// last one leaves.
  private var waiters = 0
  private var probing = false
  /// One continuation sleeping until positive evidence or its own backoff
  /// deadline. Waking waiters is O(waiters) once per recovery, not a polling
  /// loop for every millisecond of the outage; the timeout task is cancelled
  /// with the continuation so a short outage never leaves hundreds of sleeper
  /// tasks alive for the whole original backoff.
  private struct EvidenceWaiter {
    var continuation: CheckedContinuation<Void, Never>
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
    resumeEvidenceWaiters()
  }

  /// A real request failed in transport. Other servers in the group may
  /// still answer, so this only becomes authoritative when they all fail.
  func noteRequestUnreachable() {
    evidenceGeneration += 1
    state = .offline
  }

  /// Runs one explicit health check and records only current evidence. A
  /// negative answer that was already in flight when a real request answered
  /// is stale and must not overwrite that newer positive evidence.
  func check(probe: @Sendable () async -> Bool) async -> Bool {
    let started = evidenceGeneration
    let healthy = await probe()
    recordProbe(healthy: healthy, started: started)
    return healthy
  }

  /// Waits up to `pause` for positive recovery evidence, running or joining
  /// the shared probe loop while waiting. Returns after the full pause when
  /// no positive evidence arrives: the caller then tries the real request,
  /// which remains the ultimate health check.
  func waitForRecovery(
    for pause: Duration,
    probe: @escaping @Sendable () async -> Bool
  ) async throws {
    guard pause > .zero, state != .online else { return }
    waiters += 1
    ensureProbing(probe)
    defer { waiters -= 1 }
    await waitForEvidence(for: pause)
    if Task.isCancelled {
      throw CancellationError()
    }
  }

  /// Sleeps until positive evidence or `pause`, whichever comes first. The
  /// timeout task is the one sleeping operation each waiter needs; there is
  /// no polling while the outage lasts.
  private func waitForEvidence(for pause: Duration) async {
    let id = nextEvidenceWaiter
    nextEvidenceWaiter += 1
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        evidenceWaiters[id] = EvidenceWaiter(continuation: continuation)
        if Task.isCancelled {
          cancelEvidenceWaiter(id)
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
    waiter.continuation.resume()
  }

  private func cancelEvidenceWaiter(_ id: UInt64) {
    timeoutEvidenceWaiter(id)
  }

  private func resumeEvidenceWaiters() {
    let waiters = Array(evidenceWaiters.values)
    evidenceWaiters.removeAll()
    for waiter in waiters {
      waiter.timeout?.cancel()
      waiter.continuation.resume()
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
      let healthy = await probe()
      recordProbe(healthy: healthy, started: started)
      if healthy { break }
      do {
        try await Task.sleep(for: pause)
      } catch {
        break
      }
      pause = min(pause * 2, longestProbePause)
    }
    probing = false
  }

  private func recordProbe(healthy: Bool, started: UInt64) {
    if healthy {
      // Positive evidence wins even over a request failure that raced it:
      // the server is reachable again, and the real request retried now is
      // the authoritative check of the route it needs.
      evidenceGeneration += 1
      state = .online
      resumeEvidenceWaiters()
    } else if started == evidenceGeneration {
      // Nothing succeeded while this probe was in flight, so its negative
      // answer is current. It still only shapes backoff; it is not a gate.
      state = .offline
    }
  }
}
