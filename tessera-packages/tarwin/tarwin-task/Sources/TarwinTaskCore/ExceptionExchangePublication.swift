/// Outcome of opening one exception exchange and serializing its canonical
/// public offer as one synchronous composition edge.
///
/// `.published` deliberately carries the exchange token: byte publication is
/// not the wait itself. The execution owner must still send the bytes on the
/// handler channel, wait for the answer or interruption, and close the exact
/// token. Publication refusal closes the just-opened pending record before
/// returning, so malformed evidence or a short channel buffer can never leak
/// fixed exchange capacity or make a serial answerable without an offer.
public enum ExceptionExchangeOfferPublicationOutcome: Equatable, Sendable {
  case published(token: ExceptionExchangeToken, serial: UInt64, byteCount: Int)
  case invalidIdentity
  case duplicateThread
  case capacityExhausted
  case serialExhausted
  case diagnosticNotProjectable
  case wireRefused(ExceptionOfferWireWriteIssue)
}

/// Composition of exception-exchange opening with canonical
/// `TarwinException/offer` byte publication.
///
/// The ordering is exact exchange evidence first, wire evidence second. A
/// serial is never written unless it came from the table's once-only issuer
/// for the same thread/handler pair. If the wire codec or diagnostic register
/// projection refuses, the pending record is closed immediately through its
/// exact owner token. That consumed serial is never reused even though no
/// offer escaped; nonzero never-reused identity is more important than
/// conserving the numbering across malformed trap evidence.
///
/// Channel sending, sleeping and answer waking remain outside this boundary.
/// In particular `.published` does not mean the handler received the bytes.
public enum ExceptionExchangeOfferPublication {
  private enum Opening {
    case opened(token: ExceptionExchangeToken, serial: UInt64)
    case refused(ExceptionExchangeOfferPublicationOutcome)
  }

  private static func assessOpening(
    _ outcome: ExceptionExchangeOpenOutcome
  ) -> Opening {
    switch outcome {
    case .opened(let token, let serial): .opened(token: token, serial: serial)
    case .refused(.invalidIdentity): .refused(.invalidIdentity)
    case .refused(.duplicateThread): .refused(.duplicateThread)
    case .refused(.capacityExhausted): .refused(.capacityExhausted)
    case .refused(.serialExhausted): .refused(.serialExhausted)
    }
  }

  private static func closeRefusedPublication(
    _ table: inout ExceptionExchangeTable,
    token: ExceptionExchangeToken
  ) {
    // Publication happens before the offer can be answered or interrupted,
    // so the exact token is necessarily still pending in a consistent table.
    // The close edge is still consumed rather than asserted: malformed user
    // evidence must not become a kernel trap, and fixed storage must be
    // recycled even if the state bits were corrupted.
    _ = table.close(token)
  }

  private static func finish(
    _ table: inout ExceptionExchangeTable,
    token: ExceptionExchangeToken,
    serial: UInt64,
    publication: ExceptionOfferPublicationOutcome
  ) -> ExceptionExchangeOfferPublicationOutcome {
    switch publication {
    case .written(let byteCount):
      return .published(token: token, serial: serial, byteCount: byteCount)
    case .diagnosticNotProjectable:
      closeRefusedPublication(&table, token: token)
      return .diagnosticNotProjectable
    case .refused(let issue):
      closeRefusedPublication(&table, token: token)
      return .wireRefused(issue)
    }
  }

  private static func openAndFinish(
    table: inout ExceptionExchangeTable,
    thread: UInt64,
    handler: UInt64,
    publish: (UInt64) -> ExceptionOfferPublicationOutcome
  ) -> ExceptionExchangeOfferPublicationOutcome {
    switch assessOpening(table.open(thread: thread, handler: handler)) {
    case .refused(let issue):
      return issue
    case .opened(let token, let serial):
      return finish(
        &table, token: token, serial: serial,
        publication: publish(serial))
    }
  }

  /// Open an exchange for `(thread, handler)` and write its offer from a
  /// collector-proved public register vector. Every lane and object scalar is
  /// the same evidence the router supplied; the exchange serial is never a
  /// caller input. Success leaves the exchange open and returns its owner
  /// token. Refusal before byte one closes the pending record and leaves no
  /// answerable exchange behind.
  public static func openAndWrite(
    table: inout ExceptionExchangeTable,
    thread: UInt64,
    handler: UInt64,
    lane: ExceptionOfferLane,
    message: ExceptionMessage,
    registers vector: PublicCrashRegisterVector,
    isa: TaskISA,
    threadKoid: UInt64,
    processKoid: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionExchangeOfferPublicationOutcome {
    openAndFinish(table: &table, thread: thread, handler: handler) { serial in
      ExceptionOfferPublication.write(
        exchange: serial,
        lane: lane,
        message: message,
        registers: vector,
        isa: isa,
        threadKoid: threadKoid,
        processKoid: processKoid,
        into: output)
    }
  }

  /// Open an exchange and write its offer by projecting the diagnostic
  /// register snapshot, under the same projection-totality rules as
  /// `ExceptionOfferPublication.writeProjectingDiagnostic`. An unprojectable
  /// snapshot closes the pending exchange exactly like malformed wire input.
  public static func openAndWriteProjectingDiagnostic(
    table: inout ExceptionExchangeTable,
    thread: UInt64,
    handler: UInt64,
    lane: ExceptionOfferLane,
    message: ExceptionMessage,
    isa: TaskISA,
    threadKoid: UInt64,
    processKoid: UInt64,
    into output: UnsafeMutableRawBufferPointer
  ) -> ExceptionExchangeOfferPublicationOutcome {
    openAndFinish(table: &table, thread: thread, handler: handler) { serial in
      ExceptionOfferPublication.writeProjectingDiagnostic(
        exchange: serial,
        lane: lane,
        message: message,
        isa: isa,
        threadKoid: threadKoid,
        processKoid: processKoid,
        into: output)
    }
  }
}
