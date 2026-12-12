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
  /// `cancellation` is honored only before commit. Cancellation closes this
  /// connection to resolve the race with an incoming commit, then locally
  /// discards the partial installation while ownership remains with the
  /// source. If the race resolution shows commit was accepted first, the
  /// result is committed rather than cancelled: after commit the machine is
  /// this host's and cancellation no longer exists in the epoch.
  public func waitForMachineStart(
    machine: MigrationDestinationMachine,
    decisionDurable: @escaping @Sendable () -> Bool,
    cancellation: @escaping @Sendable () -> Bool = { false },
    pollMicroseconds: UInt32 = 2_000
  ) -> MigrationDestinationStartResult {
    var storageDurable = machine.storagePlan.objects.isEmpty
    var decisionIsDurable = false

    func committedResult(acknowledgementSent: Bool) -> MigrationDestinationStartResult {
      machine.markCommitted()
      if !acknowledgementSent, storageDurable, decisionIsDurable {
        _ = makeCommitAcknowledged(decisionDurable: true)
      }
      let queued = inspectEndpoint {
        $0.endpoint.session.control.commitAcknowledgementSent
      }
      return .committed(commitAcknowledgementQueued: queued)
    }

    while true {
      let snapshot = inspectEndpoint { endpoint in
        (
          control: endpoint.endpoint.session.control.phase,
          transfer: endpoint.endpoint.session.transfer.phase,
          acknowledgementSent: endpoint.endpoint.session.control.commitAcknowledgementSent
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
        return committedResult(acknowledgementSent: snapshot.acknowledgementSent)
      }

      if snapshot.control == .abandoned {
        machine.markAbandoned()
        return .abandoned
      }

      if cancellation() {
        // Cancellation must close the race with an incoming commit rather
        // than merely hope abandonment won it. Closing joins the reader, so
        // the phase read afterwards is final for this connection. If commit
        // was accepted first, ownership has moved and cancellation no longer
        // exists; otherwise the partially installed machine is locally
        // abandoned while the source retains ownership.
        _ = abandon()
        close()
        let finalPhase = inspectEndpoint { $0.endpoint.session.control.phase }
        if finalPhase == .committed {
          return committedResult(acknowledgementSent: false)
        }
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
      let snapshot = inspectEndpoint { endpoint in
        (
          control: endpoint.endpoint.session.control.phase,
          sent: endpoint.endpoint.session.control.commitAcknowledgementSent
        )
      }
      if snapshot.sent { return true }
      guard snapshot.control == .committed else { return false }

      let status = self.status
      if status.closed || status.output.closed || status.output.failed { return false }
      if makeCommitAcknowledged(decisionDurable: decisionDurable()) { return true }
      usleep(pollMicroseconds)
    }
  }
}
