import TarwinObject
import TarwinObjectCalls

// Invariant: The lookup failures already carry their distinction; a nested
// lookup only moves the inner value out without changing it.
private func flatten<Value>(_ lookup: ObjectLookup<ObjectLookup<Value>>) -> ObjectLookup<Value> {
  switch lookup {
  case .invalidHandle: return .invalidHandle
  case .wrongType: return .wrongType
  case .accessDenied: return .accessDenied
  case .value(let inner):
    switch inner {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .value(let value): return .value(value)
    }
  }
}

// Invariant: `header` is read while the caller's pin keeps the object alive.
@_semantics("tarwin.context.any")
private func exceptionLane(of header: UnsafePointer<ObjectHeader>) -> ExceptionLane? {
  switch unsafe header.pointee.kind {
  case TarwinKind.thread: return unsafe .thread(header)
  case TarwinKind.process: return unsafe .process(header)
  case TarwinKind.job: return unsafe .job(header)
  default: return nil
  }
}


extension KernelTaskContext {
  /// Resolve one handle publication inside the object space's read epoch,
  /// requiring `kind` (zero for any) and every right in `need`, and run
  /// `body` with the object reference held for the whole body. This is the
  /// task-context form of the same one-publication rule used by the object
  /// call context: type and rights cannot be checked by separate lookups
  /// because a close/reuse race could make them describe different objects.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised. The header comes from a grant that holds a reference
  // until the body has returned.
  @_semantics("tarwin.context.any")
  func withPinnedObject<R>(
    _ name: UInt64, kind: UInt32, need: UInt64,
    _ body: (UnsafePointer<ObjectHeader>) -> R
  ) -> ObjectLookup<R> {
    let machine = self.machine
    let space = unsafe tasks.pointee.space
    let reader = unsafe process.pointee.reader
    let found = unsafe space.pointee.reclaimer.domain.withRead(slot: machine.cpuSlot) {
      reader.pinWithinEpoch(name, kind: kind, need: need)
    }
    switch consume found {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .found(let grant):
      let value = unsafe body(grant.header)
      unsafe grant.drop { unsafe destroyObject(space, machine, $0) }
      return .value(value)
    }
  }
}

extension KernelTaskContext: ExceptionControlContext where M: CallMachine {
  /// `Debug.bindException`: attach a channel to a thread, process or job
  /// exception lane. The first handle is authority, not merely a name: it
  /// must be the registered Debug resource. The subject needs Inspect so the
  /// caller names an object it may know, while the Debug resource is what
  /// authorizes observability; the channel needs Write because the kernel
  /// writes exception offers to that end. The subject's type selects the
  /// lane in the same pinned publication that proves the handle.
  ///
  /// The cost is three handle lookups plus one hashed lane insertion; no
  /// operation scans unrelated lanes or objects.
  // Invariant: `tasks` and `process` are the pinned storage the initializer
  // was promised. Both object headers are followed only while their nested
  // pins hold references.
  public mutating func bindException(resource: UInt64, subject: UInt64, channel: UInt64)
    -> ExceptionControlOutcome
  {
    guard let exceptions = unsafe tasks.pointee.exceptions else { return .badState }
    switch proveResource(resource, kind: .debug) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .notEntitled
    case .proven:
      let machine = self.machine
      let resolved = unsafe withPinnedObject(subject, kind: 0, need: TarwinRights.inspect) { subjectHeader in
        guard let lane = unsafe exceptionLane(of: subjectHeader) else {
          return ObjectLookup<ExceptionControlOutcome>.wrongType
        }
        return unsafe withPinnedObject(channel, kind: TarwinKind.channel, need: TarwinRights.write) {
          handler in
          switch unsafe exceptions.pointee.bind(lane, to: handler, machine: machine) {
          case .bound: return .bound
          case .exhausted: return .outOfMemory
          case .badState, .handlerGone: return .badState
          case .notAChannel: return .wrongType
          }
        }
      }
      switch flatten(resolved) {
      case .invalidHandle: return .invalidHandle
      case .wrongType: return .wrongType
      case .accessDenied: return .accessDenied
      case .value(let outcome): return outcome
      }
    }
  }

  /// `Debug.unbindException`: detach the handler of one live thread, process
  /// or job lane. Detaching never answers an open exchange; the exchange is
  /// ended by the handler object's destruction or by the faulting thread's
  /// own termination edges, preserving exactly-once ownership.
  // Invariant: As `bindException`; the subject header is pinned for lane
  // construction and the space drops the handler reference itself.
  public mutating func unbindException(resource: UInt64, subject: UInt64) -> ExceptionControlOutcome
  {
    guard let exceptions = unsafe tasks.pointee.exceptions else { return .badState }
    switch proveResource(resource, kind: .debug) {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .notEntitled
    case .proven:
      let machine = self.machine
      let resolved = unsafe withPinnedObject(subject, kind: 0, need: TarwinRights.inspect) { subjectHeader in
        guard let lane = unsafe exceptionLane(of: subjectHeader) else {
          return ExceptionControlOutcome.wrongType
        }
        return unsafe exceptions.pointee.unbind(lane, machine: machine) ? .unbound : .notFound
      }
      switch resolved {
      case .invalidHandle: return .invalidHandle
      case .wrongType: return .wrongType
      case .accessDenied: return .accessDenied
      case .value(let outcome): return outcome
      }
    }
  }

  /// `Debug.answerException`: the holder of the handler channel answers the
  /// exact open exchange. Read is the least right that proves the answerer
  /// can consume exception offers from that channel. No Debug resource is
  /// needed here: the channel handle itself is the capability the binder
  /// selected, while the exchange serial and handler koid are never-reused
  /// evidence against stale or cross-channel answers.
  // Invariant: The handler header is read while its pin holds the object;
  // the exception space owns the exchange lookup and wake.
  public mutating func answerException(
    channel: UInt64, thread: UInt64, exchange: UInt64, response: UInt64
  ) -> ExceptionControlOutcome {
    guard let exceptions = unsafe tasks.pointee.exceptions else { return .badState }
    let machine = self.machine
    let answer: ExceptionResponse
    switch response {
    case 0: answer = .unhandled
    case 1: answer = .resumeThread
    default: answer = .terminateThread
    }
    let resolved = unsafe withPinnedObject(channel, kind: TarwinKind.channel, need: TarwinRights.read) {
      handler in
      unsafe exceptions.pointee.answer(
        thread: thread, exchange: exchange, handler: handler.pointee.koid, response: answer,
        machine: machine)
    }
    switch resolved {
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied: return .accessDenied
    case .value(let accepted): return accepted ? .answered : .notFound
    }
  }
}
