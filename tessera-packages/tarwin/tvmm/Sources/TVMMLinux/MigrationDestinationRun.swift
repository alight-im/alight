#if os(Linux) && arch(x86_64)
import Glibc
import Synchronization
import TVMM

// Complete hosted destination composition for §24.4. The control plane
// supplies the admitted confidential endpoint, network streams, durable
// decision evidence and replacement-connection policy; the machine supplies
// memory, devices and backing objects. This boundary owns the temporal fact
// neither half can express alone: the destination connection must live after
// commit because its acknowledgement and possible control retransmission are
// still migration protocol state while the machine is already rightfully
// running.


private func migrationDestinationConnectionIsFailed(
  _ status: MigrationNetworkConnectionStatus
) -> Bool {
  status.closed || status.output.closed || status.output.failed
    || status.inputEnded || status.inputFailure != nil
}

/// The one active destination connection while a committed machine runs.
/// Commit moves machine ownership, but acknowledgement delivery is still
/// uncertain transport evidence; replacement therefore remains an ownership
/// recovery operation after installation start rather than ordinary network
/// cleanup. The owner also makes machine-end teardown race-free with the
/// small acknowledgement watcher.
private final class HostMigrationDestinationConnectionOwner: @unchecked Sendable {
  private struct State: @unchecked Sendable {
    var connection: MigrationNetworkDestinationConnection?
    var closed = false
  }

  private let state = Mutex(State())

  func install(_ connection: MigrationNetworkDestinationConnection) {
    state.withLock { $0.connection = connection }
  }

  var isClosed: Bool {
    state.withLock { $0.closed }
  }

  func replaceCurrent(
    _ old: MigrationNetworkDestinationConnection,
    with next: MigrationNetworkDestinationConnection
  ) -> Bool {
    state.withLock {
      guard !$0.closed, let current = $0.connection, current === old
      else { return false }
      $0.connection = next
      return true
    }
  }

  func close() {
    let connection = state.withLock {
      $0.closed = true
      defer { $0.connection = nil }
      return $0.connection
    }
    connection?.close()
  }
}

/// Run one x64 Linux-hosted machine as a live-migration destination.
public enum HostMigrationDestination {
  /// Construct the replacement connection for the same migration attempt
  /// after transport failure. The failed connection is still open when this
  /// is called so its exact endpoint positions can move to the replacement;
  /// the runner closes it afterwards. Before commit, returning nil makes the
  /// transport failure terminal while ownership remains with the source.
  /// After commit it only ends acknowledgement recovery; machine ownership
  /// has already moved exactly once.
  public typealias Replacement =
    @Sendable (
      MigrationNetworkDestinationConnection, MigrationNetworkConnectionStatus
    ) -> MigrationNetworkDestinationConnection?

  /// Run the destination over a caller-supplied host gate. This call blocks
  /// first in the machine's installer until the migration is committed or
  /// ends before commit, then — only after authenticated commit — runs the
  /// machine on the calling thread until the machine ends.
  ///
  /// The endpoint must already name exactly this machine configuration's
  /// memory shape, CPU count, required devices and storage plan; composition
  /// refuses a mismatch rather than letting a partial machine hang behind a
  /// network frontier. The initial connection is made from `stream`. If it
  /// fails before commit and `replacement` is present, the replacement closure
  /// is asked for the next confidential connection carrying the same attempt
  /// positions. There is at most one active connection object; failed ones are
  /// closed exactly once. After commit the same replacement policy remains
  /// available to the acknowledgement watcher for the machine's whole run:
  /// machine ownership never moves back, but the source's retirement evidence
  /// still depends on carrying the idempotent acknowledgement across an
  /// uncertain failed stream. If commit arrives before the host's
  /// durable-decision evidence is visible, one small watcher retries the
  /// acknowledgement while the machine rightfully executes; it never gates or
  /// reverses execution ownership.
  public static func run<Gate: TvmmHostGate>(
    _ configuration: HostMachineConfiguration, gate: Gate,
    endpoint: MigrationConfidentialDestinationEndpoint,
    stream: MigrationNetworkStream,
    decisionDurable: @escaping @Sendable () -> Bool,
    cancellation: @escaping @Sendable () -> Bool = { false },
    replacement: Replacement? = nil,
    outputCapacity: Int = migrationNetworkDefaultOutputCapacity
  ) -> Result<TvmmMachineEnd, LinuxGuestError> {
    // These variables are deliberately outside `HostMachine.run` and are used
    // by the defer: the active connection's writer/reader threads therefore
    // live for the entire synchronous machine run and are torn down only with
    // the machine. Dropping the connection when the installer returned could
    // pin or destroy an unwritten commit acknowledgement even though ownership
    // had already moved correctly.
    let activeConnections = HostMigrationDestinationConnectionOwner()
    var acknowledgementWatcher: HostThread?
    defer {
      activeConnections.close()
      acknowledgementWatcher?.join()
    }

    return HostMachine.run(configuration, gate: gate) { parts in
      guard let target = parts.migrationTarget,
        let first = target.makeConnection(
          endpoint: endpoint, stream: stream, outputCapacity: outputCapacity)
      else { return .failure(.migration) }

      activeConnections.install(first)
      var connection = first
      while true {
        switch connection.waitForMachineStart(
          machine: target,
          decisionDurable: decisionDurable,
          cancellation: cancellation)
        {
        case .committed:
          // Queueing the acknowledgement is not delivery evidence. This
          // watcher therefore lasts for the machine run: while the stream is
          // healthy there is nothing to do, but if it fails after queueing —
          // the exact case in which the old ciphertext is unknowable — the
          // same replacement policy carries the idempotent acknowledgement on
          // the next authoritative connection. Automatic replacement recovery
          // may already have replayed it; explicit acknowledgement then only
          // fills the gap before that replay is queued.
          let committedConnection = connection
          acknowledgementWatcher = HostThread {
            var recovering = committedConnection
            while !activeConnections.isClosed {
              if !recovering.acknowledgementIsQueuedOnConnection {
                _ = recovering.finishCommitAcknowledgement(
                  decisionDurable: decisionDurable, pollMicroseconds: 10_000)
              }

              let status = recovering.status
              guard migrationDestinationConnectionIsFailed(status) else {
                if !activeConnections.isClosed { usleep(10_000) }
                continue
              }
              guard !activeConnections.isClosed,
                let replacement,
                let next = replacement(recovering, status), next !== recovering
              else { return }
              recovering.close()
              guard activeConnections.replaceCurrent(recovering, with: next)
              else {
                next.close()
                return
              }
              recovering = next
            }
          }
          return .success(.migrated)
        case .abandoned, .cancelled:
          return .failure(.migration)
        case .connectionFailed(let status):
          guard let replacement,
            let next = replacement(connection, status),
            next !== connection
          else {
            connection.close()
            return .failure(.migration)
          }
          connection.close()
          guard activeConnections.replaceCurrent(connection, with: next)
          else {
            next.close()
            return .failure(.migration)
          }
          connection = next
        }
      }
    }
  }

  /// The same destination over the machine's KVM gate. Nil hypervisor access
  /// is `.noHypervisor`, exactly as for an ordinary directly booted guest.
  public static func run(
    _ configuration: HostMachineConfiguration,
    endpoint: MigrationConfidentialDestinationEndpoint,
    stream: MigrationNetworkStream,
    decisionDurable: @escaping @Sendable () -> Bool,
    cancellation: @escaping @Sendable () -> Bool = { false },
    replacement: Replacement? = nil,
    outputCapacity: Int = migrationNetworkDefaultOutputCapacity
  ) -> Result<TvmmMachineEnd, LinuxGuestError> {
    guard let gate = KvmCallGate() else { return .failure(.noHypervisor) }
    return run(
      configuration,
      gate: gate,
      endpoint: endpoint,
      stream: stream,
      decisionDurable: decisionDurable,
      cancellation: cancellation,
      replacement: replacement,
      outputCapacity: outputCapacity)
  }
}
#endif
