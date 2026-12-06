import TarwinObject

/// Controller-sealed object type, right and signal population. This probe is
/// host/guest evidence machinery, not kernel code; it exercises TarwinObject's
/// real allocation, handle-enforcement and observer paths and reports the
/// exact outcome vocabulary of the acceptance definition.
public enum ObjectCoveragePopulation {
  public static let types: [UInt32] = Array(0...32)
  public static let rights: [UInt32] = Array(0...15)
  public static let signals: [UInt32] = Array(0...6) + Array(24...31)
}

private func makeHeader(
  _ source: borrowing KoidSource, kind: UInt32, rights: UInt64
) -> UnsafeMutablePointer<ObjectHeader>? {
  let pointer = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  if kind == TarwinKind.ring {
    // Type 29 must come from its object maker, not from the generic header
    // constructor: the probe proves the Ring implementation itself can mint
    // the kind a handle may name.
    guard let value = KernelRingObject.createHeader(
      source: source, ownerJob: 1, maximumRights: rights)
    else {
      pointer.deallocate()
      return nil
    }
    pointer.initialize(to: value)
    return pointer
  }
  guard let value = ObjectHeader(
    source: source, ownerJob: 1, kind: kind, maximumRights: rights)
  else {
    pointer.deallocate()
    return nil
  }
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

/// Type zero is the defined absence-of-object type, not an allocatable kernel
/// object. Defined allocatable types must construct a header; both reserved
/// codes and None must be rejected by object creation.
public func objectTypeOutcome(_ source: borrowing KoidSource, code: UInt32) -> String {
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

/// Exercise one generic right through the production handle table. The bit
/// must both authorize its own lookup and be insufficient for a different
/// generic right; only the pair proves enforcement rather than a table that
/// accepts or rejects everything.
public func objectRightEnforced(bit: UInt32) -> Bool {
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

/// Exercise one signal through the object-owned observer mechanism, not just
/// the atomic word. A one-shot observer must receive exactly the asserted bit.
public func objectSignalObserved(bit: UInt32) -> Bool {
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

public struct ObjectCoverageReport: Sendable {
  public var typeOutcomes: [UInt32: String] = [:]
  public var rightOutcomes: [UInt32: String] = [:]
  public var signalOutcomes: [UInt32: String] = [:]

  public init() {
    let ids = KoidSource()
    for code in ObjectCoveragePopulation.types {
      typeOutcomes[code] = objectTypeOutcome(ids, code: code)
    }
    for bit in ObjectCoveragePopulation.rights {
      rightOutcomes[bit] = objectRightEnforced(bit: bit) ? "enforced" : "not-enforced"
    }
    for bit in ObjectCoveragePopulation.signals {
      signalOutcomes[bit] = objectSignalObserved(bit: bit) ? "observed" : "not-observed"
    }
  }

  public var healthy: Bool {
    ObjectCoveragePopulation.types.allSatisfy {
      typeOutcomes[$0] == ($0 == 17 || $0 == 18 ? "reserved-rejected" : "defined-pass")
    }
      && ObjectCoveragePopulation.rights.allSatisfy { rightOutcomes[$0] == "enforced" }
      && ObjectCoveragePopulation.signals.allSatisfy { signalOutcomes[$0] == "observed" }
  }

  public func render(collection: String, arch: String, build: String) -> String {
    var lines = [
      "tarwin-object-coverage\tv1\t26.11.1",
      "collection\t\(collection)",
      "key\tobjects.types-rights-signals",
      "arch\t\(arch)",
      "build\t\(build)",
    ]
    for code in ObjectCoveragePopulation.types {
      lines.append("object-type\t\(code)\t\(typeOutcomes[code] ?? "missing")")
    }
    for bit in ObjectCoveragePopulation.rights {
      lines.append("object-right\t\(bit)\t\(rightOutcomes[bit] ?? "missing")")
    }
    for bit in ObjectCoveragePopulation.signals {
      lines.append("object-signal\t\(bit)\t\(signalOutcomes[bit] ?? "missing")")
    }
    lines.append("end\ttarwin-object-coverage")
    return lines.joined(separator: "\n") + "\n"
  }
}
