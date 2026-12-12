#if os(Linux)
import Glibc
#elseif os(macOS)
import Darwin
#endif
import TVMM

// Destination-side waiting is part of machine composition, not part of the
// migration endpoint. The endpoint already knows the ownership phase; this
// file supplies the host evidence that the endpoint cannot observe — local
// storage durability and the embedding checkpoint's durable decision — and
// keeps two rules separate that are easy to conflate: commit alone permits
// execution, while acknowledgement of commit is only the source's retirement
// evidence. A network that cannot carry the acknowledgement therefore never
// delays or reverses an already committed destination machine.

/// The terminal answer of waiting for a migration destination to become
/// runnable. `committed` means the authenticated commit record moved machine
/// ownership to this host; its associated value says whether the commit
/// acknowledgement was also accepted into the connection's output queue.
/// A false acknowledgement value is not an ownership problem: the source may
/// retransmit commit on a replacement connection and the destination control
/// plane can acknowledge there. `abandoned`, `cancelled` and
/// `connectionFailed` all happen before commit, while the source still owns
/// the machine, so the partial installation must never run.
public enum MigrationDestinationStartResult: Equatable, Sendable {
  case committed(commitAcknowledgementQueued: Bool)
  case abandoned
  case cancelled
  case connectionFailed(MigrationNetworkConnectionStatus)
}

extension MigrationNetworkDestinationConnection {
  /// Wait until this connection either moves machine ownership to the
  /// destination or ends before ownership moves. The machine target must be
  /// the same object whose closures compose this connection; passing another
  /// target is a composition error and simply cannot provide truthful
  /// completion or durability evidence.
  ///
  /// Once the transfer is prepared this waits for whole-plan storage
  /// synchronization and the caller's durable-decision evidence. Evidence is
  /// sampled only after the storage stream finish position, so later writes
  /// cannot be covered retroactively. If commit arrives, one acknowledgement
  /// emission is attempted when that evidence exists, but the result is
  /// committed even if output backpressure or network failure prevents it:
  /// the authenticated commit is the atomic ownership move and a lost
  /// acknowledgement is never an abort.
  ///
  /// `cancellation` is honored only before the destination's prepared promise.
  /// In that phase abandonment is atomic with the control endpoint; closing
  /// afterwards joins the reader so no later commit can be accepted on this
  /// connection. Once prepared exists, cancellation cannot safely discard the
  /// installation: the source may already have committed, and only its abort
  /// or commit record can resolve the epoch without stranding a fenced machine.
  public func waitForMachineStart(
    machine: MigrationDestinationMachine,
    decisionDurable: @escaping @Sendable () -> Bool,
    cancellation: @escaping @Sendable () -> Bool = { false },
    pollMicroseconds: UInt32 = 2_000
  ) -> MigrationDestinationStartResult {
    var storageDurable = machine.storagePlan.objects.isEmpty
    var decisionIsDurable = false

    func committedResult() -> MigrationDestinationStartResult {
      machine.markCommitted()
      if !acknowledgementIsQueuedOnConnection, storageDurable, decisionIsDurable {
        _ = makeCommitAcknowledged(decisionDurable: true)
      }
      return .committed(
        commitAcknowledgementQueued: acknowledgementIsQueuedOnConnection)
    }

    while true {
      let snapshot = inspectEndpoint { endpoint in
        (
          control: endpoint.endpoint.session.control.phase,
          transfer: endpoint.endpoint.session.transfer.phase
        )
      }

      if (snapshot.transfer == .prepared || snapshot.transfer == .committed),
        machine.installationComplete
      {
        if !storageDurable { storageDurable = machine.synchronizeStorage() }
        if storageDurable, !decisionIsDurable { decisionIsDurable = decisionDurable() }
      }

      if snapshot.control == .committed {
        // Execution ownership moved when the authenticated commit record was
        // accepted. The acknowledgement is retirement evidence for the source,
        // not a second ownership gate for this machine. If the output queue
        // cannot take it now, report that fact exactly rather than treating a
        // network artifact as migration failure.
        return committedResult()
      }

      if snapshot.control == .abandoned {
        machine.markAbandoned()
        return .abandoned
      }

      if cancellation(), snapshot.control == .receiving {
        // Abandonment itself is the atomic local decision. If it succeeds,
        // no commit was accepted first; closing then joins the reader, so no
        // later commit can be accepted on this connection either. If output
        // backpressure refuses the record the epoch is still receiving and a
        // later wait iteration retries; if prepared won the race instead, the
        // destination has promised not to resolve the epoch unilaterally.
        guard abandon() else { usleep(pollMicroseconds); continue }
        close()
        machine.markAbandoned()
        return .cancelled
      }

      let status = self.status
      if status.inputFailure != nil || status.output.failed || status.inputEnded {
        return .connectionFailed(status)
      }

      usleep(pollMicroseconds)
    }
  }

  /// Synchronously finish one already committed connection's acknowledgement.
  /// This is deliberately separate from machine-start waiting: commit alone
  /// permits execution, but the source's retirement evidence can appear only
  /// after the embedding control plane has made its decision durable. A host
  /// composition normally runs this on one small auxiliary thread while the
  /// machine executes. True means the acknowledgement record was accepted by
  /// this connection's output queue (or had already been); false means the
  /// connection or control epoch ended before that happened. It is not a
  /// network-delivery claim.
  @discardableResult public func finishCommitAcknowledgement(
    decisionDurable: @escaping @Sendable () -> Bool,
    pollMicroseconds: UInt32 = 2_000
  ) -> Bool {
    while true {
      let control = inspectEndpoint { endpoint in
        endpoint.endpoint.session.control.phase
      }
      if acknowledgementIsQueuedOnConnection { return true }
      guard control == .committed else { return false }

      let status = self.status
      if status.closed || status.output.closed || status.output.failed
        || status.inputEnded || status.inputFailure != nil
      { return false }
      if makeCommitAcknowledged(decisionDurable: decisionDurable()) { return true }
      usleep(pollMicroseconds)
    }
  }
}
