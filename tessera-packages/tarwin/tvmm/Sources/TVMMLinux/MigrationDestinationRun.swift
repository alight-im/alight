#if os(Linux) && arch(x86_64)
import TVMM

// Complete hosted destination composition for §24.4. The control plane
// supplies the admitted confidential endpoint, network streams, durable
// decision evidence and replacement-connection policy; the machine supplies
// memory, devices and backing objects. This boundary owns the temporal fact
// neither half can express alone: the destination connection must live after
// commit because its acknowledgement and possible control retransmission are
// still migration protocol state while the machine is already rightfully
// running.

/// Run one x64 Linux-hosted machine as a live-migration destination.
public enum HostMigrationDestination {
  /// Construct the replacement connection for the same migration attempt
  /// after transport failure. The failed connection is still open when this
  /// is called so its exact endpoint positions can move to the replacement;
  /// the runner closes it afterwards. Returning nil makes the transport
  /// failure terminal before commit, while ownership remains with the source.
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
  /// closed exactly once, while the committed connection remains alive for the
  /// machine's whole run so acknowledgement ciphertext is never dropped as an
  /// installation-side lifetime artifact. If commit arrives before the host's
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
    var activeConnection: MigrationNetworkDestinationConnection?
    var acknowledgementWatcher: HostThread?
    defer {
      activeConnection?.close()
      acknowledgementWatcher?.join()
    }

    return HostMachine.run(configuration, gate: gate) { parts in
      guard let target = parts.migrationTarget,
        let first = target.makeConnection(
          endpoint: endpoint, stream: stream, outputCapacity: outputCapacity)
      else { return .failure(.migration) }

      activeConnection = first
      var connection = first
      while true {
        switch connection.waitForMachineStart(
          machine: target,
          decisionDurable: decisionDurable,
          cancellation: cancellation)
        {
        case .committed(let acknowledgementQueued):
          if !acknowledgementQueued {
            let committedConnection = connection
            acknowledgementWatcher = HostThread {
              _ = committedConnection.finishCommitAcknowledgement(
                decisionDurable: decisionDurable, pollMicroseconds: 10_000)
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
            if activeConnection === connection { activeConnection = nil }
            return .failure(.migration)
          }
          connection.close()
          connection = next
          activeConnection = next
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
