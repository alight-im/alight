/// What the death of one process means to the boot chain. Until
/// `tessera.init` is running and holding its channels to the services it
/// must watch and restart (Tarwin section 30.2 rule 3), the registry is
/// the only place that can say whether a dying process is one of the
/// kernel-started services of section 6.1: the composition asks it when
/// any process of the boot window dies, and a hit is a failed boot —
/// reported exactly, with the service's name, because the boot chain
/// treats the loss of an early service before init took over as fatal,
/// and a debug boot's report is worth nothing if it cannot say which one.
public enum BootServiceDeathOutcome: Equatable {
  /// The dead process or closed endpoint is no boot service's: an ordinary
  /// process of the boot window, or one whose registration was already
  /// withdrawn. The boot chain has nothing to report.
  case notBootService
  /// The dead process or closed endpoint was this registration's. The
  /// registration is withdrawn as part of the attribution — a dead service
  /// is never discovered again, and a later death of the same process
  /// answers `notBootService`. The service's name is copied into the
  /// caller's report storage when it fits; `nameLength` is the name's
  /// full length either way, so a short buffer is exact about the
  /// truncation rather than silently dropping the end of the one word the
  /// panic record exists to carry.
  case bootService(BootServiceRegistration, nameLength: Int)
}

public enum BootServiceDeath {

  /// Attribute the death of process `process`. Reverse lookup by process
  /// koid, withdrawal of the registration, and the name copied into
  /// `report` — at most `report.count` bytes, with the full length in the
  /// outcome. Constant time in the number of unrelated services: one hash,
  /// one chain walk, one unchain.
  // Invariant: `report` is written only below its count and only as many
  // bytes as the name holds; the caller's serialization of the table keeps
  // the registration live across the lookup, the copy and the withdrawal.
  @_semantics("tarwin.context.any")
  public static func processDied(
    _ process: UInt64,
    registry table: inout BootServiceTable,
    report: UnsafeMutableBufferPointer<UInt8>
  ) -> BootServiceDeathOutcome {
    guard let registration = table.lookupProcess(process) else { return .notBootService }
    // The token is live here: the same serialization that returned the
    // registration still holds, so the copy cannot answer nil.
    let length = unsafe table.copyName(of: registration.token, into: report) ?? 0
    table.withdraw(token: registration.token)
    return .bootService(registration, nameLength: length)
  }

  /// Attribute the close of endpoint `endpoint` while it is still
  /// registered. A bootstrap peer end already consumed into a startup
  /// message never reaches this lookup — consumption retired the endpoint
  /// reverse lookup with the write — and an unconsumed end terminally closed
  /// by completed-chain cleanup is retired before that deliberate close. A
  /// hit here is therefore exact: the kernel-held end of a live service
  /// registration is gone before the wiring gave it to anyone or the chain
  /// completed, and the registration is withdrawn with the same reporting as
  /// a death.
  @_semantics("tarwin.context.any")
  public static func endpointClosed(
    _ endpoint: UInt64,
    registry table: inout BootServiceTable,
    report: UnsafeMutableBufferPointer<UInt8>
  ) -> BootServiceDeathOutcome {
    guard let registration = table.lookupEndpoint(endpoint) else { return .notBootService }
    let length = unsafe table.copyName(of: registration.token, into: report) ?? 0
    table.withdraw(token: registration.token)
    return .bootService(registration, nameLength: length)
  }
}
