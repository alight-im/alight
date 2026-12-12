#if os(Linux)
import Glibc
#elseif os(macOS)
import Darwin
#endif
import TVMM

// Source-side migration orchestration is ownership recovery, not a transport
// convenience. Precopy, terminal capture and storage emission are all
// retryable from the migration positions carried by a replacement connection;
// commit is not retryable in the same sense because once emitted it is the
// source's ownership decision. This file therefore changes recovery behavior
// at that exact boundary: before commit an unrecovered connection is a failed
// or cancelled attempt while the source remains owner, while after commit the
// machine can never be resumed and recovery may end only by reporting the
// committed-but-unretired state explicitly.

/// The machine operations a hosted source migration needs. Admission outside
/// this orchestrator must already have begun the machine's migration
/// dirty-log/shape ownership; `HostMachineControl.beginMigrationAdmission`
/// is the hosted operation that does so while constructing the exact offer.
/// `HostMachineControl` conforms directly; the small protocol keeps the
/// orchestrator testable without requiring a kernel-backed virtual machine.
public protocol HostMigrationSourceMachine: Sendable {
  func migrationPrecopyController(
    policy: MigrationPrecopyPolicy
  ) -> MigrationPrecopyController?

  func driveMigrationPrecopy(
    over connection: MigrationNetworkSourceConnection,
    controller: inout MigrationPrecopyController,
    cancellation: @escaping () -> Bool
  ) -> Result<MigrationPrecopyOutcome, MigrationPrecopyFailure>?

  @discardableResult func stopAndCaptureMigration(
    over connection: MigrationNetworkSourceConnection,
    controller: inout MigrationPrecopyController,
    destinationMemoryDurable: Bool,
    cancellation: @escaping () -> Bool
  ) -> Bool

  func migrationStoragePlan() -> MigrationStoragePlan?

  @discardableResult func emitMigrationStorage(
    over connection: MigrationNetworkSourceConnection,
    cancellation: @escaping () -> Bool
  ) -> Bool

  @discardableResult func endMigrationDirtyTracking() -> Bool
}

#if os(Linux) && arch(x86_64)
extension HostMachineControl: HostMigrationSourceMachine {}
#endif

/// A definite source-side failure before ownership committed. Network loss is
/// recovered through replacement connections until no replacement exists;
/// these cases are machine, backing or composition failures instead.
public enum MigrationSourceRunFailure: Error, Equatable, Sendable {
  /// The machine control object has no running migratable machine or another
  /// exclusive memory/storage operation owns the required machine evidence.
  case machineUnavailable
  /// The backend's destructive dirty log could not be sampled or armed. Any
  /// generation already consumed remains retained by the controller.
  case dirtyLog
  /// Guest memory needed by precopy could not be read or emitted while the
  /// connection itself was healthy and its replacement frontier was exact.
  case memoryEmission
  /// Terminal stop-and-capture did not complete for a machine/backend reason.
  /// The machine adapter resumes the guest after such a failure.
  case capture
  /// A backing object's extents, bytes or stream finish could not be emitted
  /// while the connection itself was healthy and exactly reconciled.
  case storage
  /// The connection was lost before commit and the caller supplied no
  /// replacement. The source remains owner; `sourceStopped` in the result
  /// says whether a successful terminal capture had already fenced the guest.
  case connectionUnavailable
}

/// The terminal ownership result of one source-side migration run.
///
/// `migrated` means commit was acknowledged and the migration checkpoint
/// retired. `committedAwaitingRetirement` means the commit record exists and
/// the guest is fenced forever, but acknowledgement/retirement recovery ended
/// because no replacement connection was available; the `inout` connection is
/// the newest recovery state and `finishRetirement` can continue it. Both
/// cancellation and failure carry whether terminal capture had completed —
/// after that point the source machine must never be resumed even though it
/// remains the owner — and whether a pre-commit abort record at least entered
/// the authoritative connection's output queue. Queueing is not delivery; it
/// is reported because delivery is unknowable and ownership does not depend
/// on it before commit.
public enum MigrationSourceRunResult: Equatable, Sendable {
  case migrated(MigrationPrecopyOutcome)
  case committedAwaitingRetirement(MigrationPrecopyOutcome)
  case cancelled(sourceStopped: Bool, abortQueued: Bool)
  case abandoned(sourceStopped: Bool)
  case failed(MigrationSourceRunFailure, sourceStopped: Bool, abortQueued: Bool)
}

/// Source-side live-migration orchestration over an admitted confidential
/// connection. The runner is synchronous because every machine and transfer
/// operation is synchronous; embedders normally dedicate one control-plane
/// thread to it while the guest continues running.
public enum HostMigrationSource {
  /// Constructs a replacement for a failed connection. The current connection
  /// is supplied only so the closure can invoke its endpoint-preserving
  /// replacement constructor on a freshly connected stream. It must return a
  /// new object; returning the same object is refused. Returning nil ends
  /// recovery. Before commit that is a migration failure while the source
  /// remains owner; after commit it produces `committedAwaitingRetirement`.
  public typealias Replacement = @Sendable (
    MigrationNetworkSourceConnection, MigrationNetworkConnectionStatus
  ) -> MigrationNetworkSourceConnection?

  private static func connectionIsFailed(_ status: MigrationNetworkConnectionStatus) -> Bool {
    status.inputFailure != nil || status.output.failed || status.output.closed || status.inputEnded
  }

  private static func replaceConnection(
    _ connection: inout MigrationNetworkSourceConnection,
    replacement: Replacement?,
    status: MigrationNetworkConnectionStatus
  ) -> Bool {
    guard let replacement,
      let next = replacement(connection, status), next !== connection
    else { return false }
    // The replacement copies endpoint positions before the old stream is
    // closed. Closing afterwards retires the old stream's authority; queued
    // ciphertext that never reached TCP is recovered from the replacement's
    // positions frontier rather than reused.
    connection.close()
    connection = next
    return true
  }

  /// Wait until the active connection is usable, replacing failed ones. With
  /// `requireDataFrontier` this also waits for a replacement connection's
  /// first authenticated positions record: only then are memory, stopped-state
  /// and storage sequence positions exact for renewed emission.
  private static func ensureConnection(
    _ connection: inout MigrationNetworkSourceConnection,
    replacement: Replacement?,
    requireDataFrontier: Bool,
    cancellation: () -> Bool,
    pollMicroseconds: UInt32
  ) -> Bool {
    while true {
      if cancellation() { return false }
      let status = connection.status
      if connectionIsFailed(status) {
        guard replaceConnection(&connection, replacement: replacement, status: status)
        else { return false }
        continue
      }
      if !requireDataFrontier || connection.dataEmissionHasCurrentFrontier {
        return true
      }
      usleep(pollMicroseconds)
    }
  }

  /// Queue the pre-commit abort record if the epoch still permits it. The
  /// attempt is deliberately time-bounded: ownership stays with the source
  /// whether or not this record reaches the destination, so cancellation or a
  /// definite source failure must not turn into a second indefinite migration
  /// wait. If the record enters the queue the endpoint mutation and ciphertext
  /// acceptance were atomic; later network delivery remains unknowable.
  private static func abortBestEffort(
    connection: inout MigrationNetworkSourceConnection,
    replacement: Replacement?,
    pollMicroseconds: UInt32
  ) -> Bool {
    var remainingMicroseconds = 200_000
    while remainingMicroseconds >= 0 {
      let terminalKind = connection.inspectEndpoint {
        $0.endpoint.session.control.terminalRecord?.kind
      }
      if terminalKind == .aborted { return true }
      if connection.abort() { return true }

      let status = connection.status
      if connectionIsFailed(status) {
        guard replaceConnection(&connection, replacement: replacement, status: status)
        else { return false }
        continue
      }
      usleep(pollMicroseconds)
      remainingMicroseconds -= Int(pollMicroseconds)
    }
    return connection.inspectEndpoint {
      $0.endpoint.session.control.terminalRecord?.kind == .aborted
    }
  }

  private static func finishBeforeCommit<Machine: HostMigrationSourceMachine>(
    machine: Machine,
    connection: inout MigrationNetworkSourceConnection,
    replacement: Replacement?,
    sourceStopped: Bool,
    pollMicroseconds: UInt32
  ) -> Bool {
    let abortQueued = abortBestEffort(
      connection: &connection,
      replacement: replacement,
      pollMicroseconds: pollMicroseconds)
    _ = machine.endMigrationDirtyTracking()
    return abortQueued
  }

  private static func cancelledResult<Machine: HostMigrationSourceMachine>(
    machine: Machine,
    connection: inout MigrationNetworkSourceConnection,
    replacement: Replacement?,
    sourceStopped: Bool,
    pollMicroseconds: UInt32
  ) -> MigrationSourceRunResult {
    let queued = finishBeforeCommit(
      machine: machine,
      connection: &connection,
      replacement: replacement,
      sourceStopped: sourceStopped,
      pollMicroseconds: pollMicroseconds)
    return .cancelled(sourceStopped: sourceStopped, abortQueued: queued)
  }

  private static func failureResult<Machine: HostMigrationSourceMachine>(
    _ failure: MigrationSourceRunFailure,
    machine: Machine,
    connection: inout MigrationNetworkSourceConnection,
    replacement: Replacement?,
    sourceStopped: Bool,
    pollMicroseconds: UInt32
  ) -> MigrationSourceRunResult {
    let queued = finishBeforeCommit(
      machine: machine,
      connection: &connection,
      replacement: replacement,
      sourceStopped: sourceStopped,
      pollMicroseconds: pollMicroseconds)
    return .failed(failure, sourceStopped: sourceStopped, abortQueued: queued)
  }

  /// Run precopy, terminal stop-and-capture, explicit storage emission,
  /// prepared waiting, fenced commit and acknowledgement-driven retirement.
  ///
  /// The connection must already be admitted for this machine and epoch. The
  /// caller retains it through `inout` because recovery replaces the object:
  /// when the result is `committedAwaitingRetirement` the value left there is
  /// the newest connection and still carries the endpoint positions needed by
  /// `finishRetirement`. Cancellation is meaningful only before commit. It
  /// should be monotonic; transfer emission treats the first observed true
  /// answer as terminal so that a cancelled migration cannot continue behind
  /// the caller's back.
  ///
  /// `destinationMemoryDurable` is sampled for every terminal-capture attempt
  /// before stopped memory is emitted. `decisionDurable` is sampled while
  /// committing; commit is retried across replacement connections until the
  /// authenticated prepared evidence and both fencing/durability facts exist.
  /// After commit the cancellation closure is never consulted again.
  public static func run<Machine: HostMigrationSourceMachine>(
    machine: Machine,
    connection: inout MigrationNetworkSourceConnection,
    policy: MigrationPrecopyPolicy,
    destinationMemoryDurable: @escaping () -> Bool,
    decisionDurable: @escaping () -> Bool,
    cancellation: @escaping () -> Bool = { false },
    replacement: Replacement? = nil,
    pollMicroseconds: UInt32 = 2_000
  ) -> MigrationSourceRunResult {
    guard var controller = machine.migrationPrecopyController(policy: policy)
    else {
      let queued = finishBeforeCommit(
        machine: machine,
        connection: &connection,
        replacement: replacement,
        sourceStopped: false,
        pollMicroseconds: pollMicroseconds)
      return .failed(.machineUnavailable, sourceStopped: false, abortQueued: queued)
    }

    var precopyOutcome: MigrationPrecopyOutcome?
    while precopyOutcome == nil {
      if cancellation() {
        return cancelledResult(
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: false,
          pollMicroseconds: pollMicroseconds)
      }
      guard ensureConnection(
        &connection,
        replacement: replacement,
        requireDataFrontier: true,
        cancellation: cancellation,
        pollMicroseconds: pollMicroseconds)
      else {
        if cancellation() {
          return cancelledResult(
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: false,
            pollMicroseconds: pollMicroseconds)
        }
        return failureResult(
          .connectionUnavailable,
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: false,
          pollMicroseconds: pollMicroseconds)
      }

      guard let driven = machine.driveMigrationPrecopy(
        over: connection,
        controller: &controller,
        cancellation: cancellation)
      else {
        return failureResult(
          .machineUnavailable,
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: false,
          pollMicroseconds: pollMicroseconds)
      }

      switch driven {
      case .success(let outcome):
        precopyOutcome = outcome
      case .failure(.cancelled):
        return cancelledResult(
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: false,
          pollMicroseconds: pollMicroseconds)
      case .failure(.dirtyLog):
        return failureResult(
          .dirtyLog,
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: false,
          pollMicroseconds: pollMicroseconds)
      case .failure(.initialCopy):
        if !controller.initialCopyStarted {
          return failureResult(
            .dirtyLog,
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: false,
            pollMicroseconds: pollMicroseconds)
        }
        let transferCancelled = connection.inspectEndpoint {
          $0.endpoint.session.transfer.cancelled
        }
        if transferCancelled {
          return cancelledResult(
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: false,
            pollMicroseconds: pollMicroseconds)
        }
        if !connectionIsFailed(connection.status), connection.dataEmissionHasCurrentFrontier {
          return failureResult(
            .memoryEmission,
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: false,
            pollMicroseconds: pollMicroseconds)
        }
        // Otherwise the interrupted copy is resumed from migration positions
        // after the loop replaces the failed connection and reconciles its
        // frontier.
      case .failure(.dirtyPass):
        let transferCancelled = connection.inspectEndpoint {
          $0.endpoint.session.transfer.cancelled
        }
        if transferCancelled {
          return cancelledResult(
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: false,
            pollMicroseconds: pollMicroseconds)
        }
        if !connectionIsFailed(connection.status), connection.dataEmissionHasCurrentFrontier {
          return failureResult(
            .memoryEmission,
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: false,
            pollMicroseconds: pollMicroseconds)
        }
      }
    }

    guard let outcome = precopyOutcome else {
      return failureResult(
        .memoryEmission,
        machine: machine,
        connection: &connection,
        replacement: replacement,
        sourceStopped: false,
        pollMicroseconds: pollMicroseconds)
    }

    // Terminal stop-and-copy. Failed attempts resume the guest and are
    // retried across connection recovery; a true attempt is permanent fencing
    // evidence even though ownership has not yet committed.
    var terminalCaptured = false
    while !terminalCaptured {
      if cancellation() {
        return cancelledResult(
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: false,
          pollMicroseconds: pollMicroseconds)
      }
      guard ensureConnection(
        &connection,
        replacement: replacement,
        requireDataFrontier: true,
        cancellation: cancellation,
        pollMicroseconds: pollMicroseconds)
      else {
        if cancellation() {
          return cancelledResult(
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: false,
            pollMicroseconds: pollMicroseconds)
        }
        return failureResult(
          .connectionUnavailable,
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: false,
          pollMicroseconds: pollMicroseconds)
      }

      if machine.stopAndCaptureMigration(
        over: connection,
        controller: &controller,
        destinationMemoryDurable: destinationMemoryDurable(),
        cancellation: cancellation)
      {
        terminalCaptured = true
        continue
      }

      let transferCancelled = connection.inspectEndpoint {
        $0.endpoint.session.transfer.cancelled
      }
      if cancellation() || transferCancelled {
        return cancelledResult(
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: false,
          pollMicroseconds: pollMicroseconds)
      }
      if !connectionIsFailed(connection.status), connection.dataEmissionHasCurrentFrontier {
        return failureResult(
          .capture,
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: false,
          pollMicroseconds: pollMicroseconds)
      }
    }

    // Storage bytes are immutable after terminal capture. Positions carried
    // by a replacement reconstruct the storage source at the exact object and
    // byte frontier, so an interrupted stream is simply emitted again.
    guard let storagePlan = machine.migrationStoragePlan() else {
      return failureResult(
        .machineUnavailable,
        machine: machine,
        connection: &connection,
        replacement: replacement,
        sourceStopped: true,
        pollMicroseconds: pollMicroseconds)
    }
    if !storagePlan.objects.isEmpty {
      var storageFinished = false
      while !storageFinished {
        if cancellation() {
          return cancelledResult(
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: true,
            pollMicroseconds: pollMicroseconds)
        }
        guard ensureConnection(
          &connection,
          replacement: replacement,
          requireDataFrontier: true,
          cancellation: cancellation,
          pollMicroseconds: pollMicroseconds)
        else {
          if cancellation() {
            return cancelledResult(
              machine: machine,
              connection: &connection,
              replacement: replacement,
              sourceStopped: true,
              pollMicroseconds: pollMicroseconds)
          }
          return failureResult(
            .connectionUnavailable,
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: true,
            pollMicroseconds: pollMicroseconds)
        }

        let alreadyFinished = connection.inspectEndpoint {
          $0.endpoint.storage?.finished ?? false
        }
        if alreadyFinished || machine.emitMigrationStorage(over: connection, cancellation: cancellation) {
          storageFinished = true
          continue
        }
        let storageCancelled = connection.inspectEndpoint {
          $0.endpoint.storage?.cancelled ?? false
        }
        if cancellation() || storageCancelled {
          return cancelledResult(
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: true,
            pollMicroseconds: pollMicroseconds)
        }
        if !connectionIsFailed(connection.status), connection.dataEmissionHasCurrentFrontier {
          return failureResult(
            .storage,
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: true,
            pollMicroseconds: pollMicroseconds)
        }
      }
    }

    // Wait for the destination's prepared fact. A replacement destination
    // connection re-emits that fact when it is already true, so connection
    // loss in this window does not deadlock the epoch.
    while true {
      let snapshot = connection.inspectEndpoint {
        (
          control: $0.endpoint.session.control.phase,
          prepared: $0.endpoint.session.control.preparedReceived
        )
      }
      if snapshot.prepared { break }
      if snapshot.control == .aborted {
        _ = machine.endMigrationDirtyTracking()
        return .abandoned(sourceStopped: terminalCaptured)
      }
      if cancellation() {
        return cancelledResult(
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: true,
          pollMicroseconds: pollMicroseconds)
      }
      guard ensureConnection(
        &connection,
        replacement: replacement,
        requireDataFrontier: false,
        cancellation: cancellation,
        pollMicroseconds: pollMicroseconds)
      else {
        if cancellation() {
          return cancelledResult(
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: true,
            pollMicroseconds: pollMicroseconds)
        }
        return failureResult(
          .connectionUnavailable,
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: true,
          pollMicroseconds: pollMicroseconds)
      }
      usleep(pollMicroseconds)
    }

    // Commit is the ownership boundary. Before it cancellation can still
    // abort; afterwards cancellation no longer exists in this epoch. The
    // source-fencing evidence is the successful terminal capture itself.
    var commitQueued = false
    while !commitQueued {
      let snapshot = connection.inspectEndpoint {
        (
          control: $0.endpoint.session.control.phase,
          prepared: $0.endpoint.session.control.preparedReceived
        )
      }
      if snapshot.control == .aborted {
        _ = machine.endMigrationDirtyTracking()
        return .abandoned(sourceStopped: true)
      }
      if cancellation() {
        return cancelledResult(
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: true,
          pollMicroseconds: pollMicroseconds)
      }
      guard ensureConnection(
        &connection,
        replacement: replacement,
        requireDataFrontier: false,
        cancellation: cancellation,
        pollMicroseconds: pollMicroseconds)
      else {
        if cancellation() {
          return cancelledResult(
            machine: machine,
            connection: &connection,
            replacement: replacement,
            sourceStopped: true,
            pollMicroseconds: pollMicroseconds)
        }
        return failureResult(
          .connectionUnavailable,
          machine: machine,
          connection: &connection,
          replacement: replacement,
          sourceStopped: true,
          pollMicroseconds: pollMicroseconds)
      }
      if snapshot.prepared,
        connection.commit(sourceFenced: true, decisionDurable: decisionDurable())
      {
        commitQueued = true
      } else {
        usleep(pollMicroseconds)
      }
    }

    // Commit has been accepted into the authoritative output queue. From here
    // network loss can never make the source runnable again; recovery exists
    // only to carry an uncertain commit and obtain retirement evidence.
    while true {
      if connection.retire() { return .migrated(outcome) }
      let phase = connection.inspectEndpoint {
        $0.endpoint.session.transfer.checkpoint.phase
      }
      if phase == .retired { return .migrated(outcome) }
      guard ensureConnection(
        &connection,
        replacement: replacement,
        requireDataFrontier: true,
        cancellation: { false },
        pollMicroseconds: pollMicroseconds)
      else { return .committedAwaitingRetirement(outcome) }
      usleep(pollMicroseconds)
    }
  }

  /// Continue retirement recovery for a connection left in
  /// `committedAwaitingRetirement`. True means the checkpoint is retired;
  /// false means the connection either is not committed or recovery again
  /// ended without a replacement. This function never consults cancellation:
  /// after commit there is no safe ownership outcome other than retirement.
  public static func finishRetirement(
    connection: inout MigrationNetworkSourceConnection,
    replacement: Replacement? = nil,
    pollMicroseconds: UInt32 = 2_000
  ) -> Bool {
    while true {
      if connection.retire() { return true }
      let phase = connection.inspectEndpoint {
        $0.endpoint.session.transfer.checkpoint.phase
      }
      switch phase {
      case .committed: break
      case .retired: return true
      case .running, .precopy, .stopped, .captured, .prepared, .aborted:
        return false
      }
      guard ensureConnection(
        &connection,
        replacement: replacement,
        requireDataFrontier: true,
        cancellation: { false },
        pollMicroseconds: pollMicroseconds)
      else { return false }
      usleep(pollMicroseconds)
    }
  }
}
