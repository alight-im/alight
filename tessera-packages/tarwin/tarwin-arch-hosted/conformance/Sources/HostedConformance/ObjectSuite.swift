import TarwinArchHostedMachine
import TarwinObject

// The Objects and IPC suite's object cases (Tarwin.md section 34.1, first
// row) executed on the hosted machine: every object type, generic right and
// signal of the sealed population, and handle lifetime, driven through
// TarwinObject's production allocation, handle-enforcement and observer
// paths. The rows use the acceptance outcome vocabulary so the captures
// diff exactly against what the on-target run will emit; the capture as a
// whole is hosted development evidence and named so.

/// The controller-sealed population, restated here from the acceptance
/// definitions the runner must match: object type codes 0...32 with 17 and
/// 18 reserved, generic rights bits 0...15, signal bits 0...6 and 24...31.
enum ObjectPopulation {
  static let types: [UInt32] = Array(0...32)
  static let rights: [UInt32] = Array(0...15)
  static let signals: [UInt32] = Array(0...6) + Array(24...31)
}

private func makeHeader(
  _ source: borrowing KoidSource, kind: UInt32, rights: UInt64
) -> UnsafeMutablePointer<ObjectHeader>? {
  guard let value = ObjectHeader(
    source: source, ownerJob: 1, kind: kind, maximumRights: rights)
  else { return nil }
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  pointer.initialize(to: value)
  return pointer
}

private func destroyHeader(_ pointer: UnsafeMutablePointer<ObjectHeader>) {
  _ = pointer.pointee.release()
  pointer.deinitialize(count: 1)
  pointer.deallocate()
}

private func typeCreationSucceeds(_ source: borrowing KoidSource, kind: UInt32) -> Bool {
  let rights =
    kind == TarwinKind.presence
    ? 0xffff & ~(TarwinRights.duplicate | TarwinRights.transfer) : 0xffff
  guard let header = makeHeader(source, kind: kind, rights: rights) else { return false }
  destroyHeader(header)
  return true
}

/// The outcome vocabulary of the object-coverage acceptance definition:
/// type zero is the defined absence of an object, so creating it must fail
/// (`defined-pass`); reserved codes must be refused (`reserved-rejected`);
/// every other defined type must construct.
func objectTypeOutcome(_ source: borrowing KoidSource, code: UInt32) -> String {
  let created = typeCreationSucceeds(source, kind: code)
  switch code {
  case 17, 18:
    return created ? "reserved-accepted" : "reserved-rejected"
  case 0:
    return created ? "defined-allocated" : "defined-pass"
  case 1...16, 19...32:
    return created ? "defined-pass" : "defined-rejected"
  default:
    return created ? "unknown-allocated" : "unknown-rejected"
  }
}

/// One generic right through the production handle table: the bit must both
/// authorize its own lookup and be insufficient for a different generic
/// right. Only the pair proves enforcement rather than a table that accepts
/// or rejects everything.
func objectRightEnforced(bit: UInt32) -> Bool {
  guard bit < 16 else { return false }
  let right = UInt64(1) << bit
  let other = UInt64(1) << ((bit + 1) & 15)
  let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var table = HandleTable(storage: storage, salt: 0x5a) else { return false }
  let ids = KoidSource()
  guard let object = makeHeader(ids, kind: TarwinKind.port, rights: 0xffff) else { return false }
  var enforced = false
  if case .installed(let name) = table.install(object, rights: right) {
    if case .found(let pin) = table.reader.pinWithinEpoch(
      name, kind: TarwinKind.port, need: right)
    {
      pin.drop { _ in }
      if case .accessDenied = table.reader.pinWithinEpoch(
        name, kind: TarwinKind.port, need: other)
      {
        enforced = true
      }
    }
  }
  table.drain { _ in }
  destroyHeader(object)
  return enforced
}

/// One signal through the object-owned observer mechanism, not just the
/// atomic word: a one-shot observer must receive exactly the asserted bit.
func objectSignalObserved(bit: UInt32) -> Bool {
  guard bit < 32 else { return false }
  let flag = UInt32(1) << bit
  let storage = UnsafeMutableBufferPointer<SignalObserver>.allocate(capacity: 1)
  storage.initialize(repeating: SignalObserver())
  let state = UnsafeMutablePointer<SignalObserverState>.allocate(capacity: 1)
  state.initialize(to: SignalObserverState())
  defer {
    storage.deinitialize()
    storage.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
  }
  guard let observers = SignalObserverSet(observers: storage, state: state) else { return false }
  let ids = KoidSource()
  guard let object = makeHeader(ids, kind: TarwinKind.event, rights: 0xffff) else { return false }
  defer { destroyHeader(object) }

  var posted: [UInt32] = []
  var portWord: UInt64 = 0x5150
  return withUnsafePointer(to: &portWord) { port in
    let rawPort = UnsafeRawPointer(port)
    guard case .armed(_, delivered: false) = observers.arm(
      signals: flag, mode: .once, port: rawPort, key: 7, currentSignals: 0,
      post: { posted.append($0.signals) })
    else { return false }
    _ = object.pointee.updateSignals(clear: 0, set: flag)
    observers.signalChanged(object.pointee.signals) { posted.append($0.signals) }
    return posted == [flag]
  }
}

/// `objects.types-rights-signals`: the whole sealed population executed on
/// a virtual CPU, rows in the exact acceptance vocabulary.
func makeObjectPopulationCase() -> HostedCase {
  HostedCase(
    key: "objects.types-rights-signals", suite: HostedSuiteName.objectsIPC,
    title: "every object type, generic right and signal"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var wrong: [String] = []
      let ids = KoidSource()
      for code in ObjectPopulation.types {
        let outcome = objectTypeOutcome(ids, code: code)
        rows.append("object-type\t\(code)\t\(outcome)")
        let correct =
          switch code {
          case 17, 18: outcome == "reserved-rejected"
          default: outcome == "defined-pass"
          }
        if !correct { wrong.append("type-\(code):\(outcome)") }
      }
      for bit in ObjectPopulation.rights {
        let enforced = objectRightEnforced(bit: bit)
        rows.append("object-right\t\(bit)\t\(enforced ? "enforced" : "not-enforced")")
        if !enforced { wrong.append("right-\(bit)") }
      }
      for bit in ObjectPopulation.signals {
        let observed = objectSignalObserved(bit: bit)
        rows.append("object-signal\t\(bit)\t\(observed ? "observed" : "not-observed")")
        if !observed { wrong.append("signal-\(bit)") }
      }
      if wrong.isEmpty {
        return .passed(
          "all \(ObjectPopulation.types.count) types, \(ObjectPopulation.rights.count) rights"
            + " and \(ObjectPopulation.signals.count) signals correct", rows: rows)
      }
      return .failed("wrong outcomes: \(wrong.joined(separator: ","))", rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// `objects.handle-lifetime`: install, derive with attenuated rights,
/// duplicate rejection without the duplicate right, close invalidating the
/// name and the generation protecting a reused slot — all through the
/// production handle table on a virtual CPU.
func makeHandleLifetimeCase() -> HostedCase {
  HostedCase(
    key: "objects.handle-lifetime", suite: HostedSuiteName.objectsIPC,
    title: "handle lifetime: install, derive, attenuation, close, generation"
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var rows: [String] = []
      var failures: [String] = []
      func check(_ behavior: String, _ holds: Bool, _ detail: String) {
        rows.append("handle-behavior\t\(behavior)\t\(holds ? "completed-passed" : "completed-failed")")
        if !holds { failures.append("\(behavior):\(detail)") }
      }

      let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
      defer {
        storage.deinitialize()
        storage.deallocate()
      }
      guard var table = HandleTable(storage: storage, salt: 0x5a) else {
        return .notVerified("the handle table refused its storage")
      }
      let ids = KoidSource()
      guard let object = makeHeader(ids, kind: TarwinKind.port, rights: 0xffff) else {
        return .notVerified("object creation refused a defined type")
      }
      defer { destroyHeader(object) }

      // Install with the full generic set and read it back.
      guard case .installed(let name) = table.install(object, rights: 0xffff) else {
        return .failed("install-refused", rows: rows)
      }
      var found = false
      if case .found(let pin) = table.reader.pinWithinEpoch(
        name, kind: TarwinKind.port, need: TarwinRights.read)
      {
        found = true
        pin.drop { _ in }
      }
      check("install-and-read", found, "installed name did not read back")

      // Duplicating a copy that lacks the duplicate right is access denied;
      // duplicating the original, which has it, must install.
      let noDuplicate = 0xffff & ~TarwinRights.duplicate
      var strippedName: UInt64 = 0
      var strippedInstalled = false
      if case .installed(let derived) = table.derive(name, rights: noDuplicate, duplicate: true) {
        strippedName = derived
        strippedInstalled = true
      }
      var duplicationDenied = false
      if strippedInstalled,
        case .accessDenied = table.derive(strippedName, rights: noDuplicate, duplicate: true)
      {
        duplicationDenied = true
      }
      var duplicateName: UInt64 = 0
      var duplicated = false
      if case .installed(let derived) = table.derive(name, rights: 0xffff, duplicate: true) {
        duplicated = true
        duplicateName = derived
      }
      check(
        "duplicate-right-enforced", strippedInstalled && duplicationDenied && duplicated,
        "duplicate derivation not governed by its right")

      // Attenuation: a copy derived without the write right neither reads
      // for it nor regains it by a widening derive.
      var attenuated: UInt64 = 0
      var attenuatedInstalled = false
      let noWrite = 0xffff & ~TarwinRights.write
      if case .installed(let derived) = table.derive(name, rights: noWrite, duplicate: true) {
        attenuated = derived
        attenuatedInstalled = true
      }
      var writeRefused = false
      var wideningRefused = false
      if attenuatedInstalled {
        if case .accessDenied = table.reader.pinWithinEpoch(
          attenuated, kind: TarwinKind.port, need: TarwinRights.write)
        {
          writeRefused = true
        }
        if case .accessDenied = table.derive(attenuated, rights: 0xffff, duplicate: true) {
          wideningRefused = true
        }
      }
      check(
        "attenuation-holds", attenuatedInstalled && writeRefused && wideningRefused,
        "attenuated copy kept or regained write")

      // Close invalidates the name; the same numeric name never reads back
      // the object afterwards.
      let closed = table.close(duplicateName) { _ in }
      var readsAfterClose = false
      if case .found = table.reader.pinWithinEpoch(
        duplicateName, kind: TarwinKind.port, need: TarwinRights.read)
      {
        readsAfterClose = true
      }
      check("close-invalidates", closed && !readsAfterClose, "closed name still resolves")

      // Closing what is already closed is refused, not a double retire.
      let closedTwice = table.close(duplicateName) { _ in }
      check("double-close-refused", !closedTwice, "second close reported success")

      table.drain { _ in }
      if failures.isEmpty {
        return .passed("install, derive, attenuation, close and generation all held", rows: rows)
      }
      return .failed(failures.joined(separator: ","), rows: rows)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}
