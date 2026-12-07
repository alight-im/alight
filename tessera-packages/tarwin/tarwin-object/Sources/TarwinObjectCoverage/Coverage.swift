import TarwinObject

/// Complete object type, right and signal numbering-boundary probe. This is
/// host/guest evidence machinery, not kernel code; it exercises TarwinObject's
/// real allocation, handle-enforcement and observer paths and reports explicit
/// acceptance or fail-closed refusal rows rather than omitting unimplemented
/// numbering from the evidence population.
public enum ObjectCoveragePopulation {
  /// Tarwin's implemented LibTessera numbering plus every Tessera-reserved
  /// code through 255 and the first future-backend code. A population that
  /// stopped at 32 could not distinguish a correct allocation refusal from a
  /// code path that accidentally minted reserved or backend object types.
  public static let types: [UInt32] = Array(0...256)
  /// The complete 64-bit capability numbering. Bits 0...15 are generic,
  /// bits 16...31 are type-specific capability bits the same handle
  /// enforcement mechanism must honor, and bits 32...63 are reserved and
  /// must fail closed before a maximum-rights object can be created.
  public static let rights: [UInt32] = Array(0...63)
  /// The complete 32-bit signal numbering. Bits 7...15 are presently
  /// unassigned per-object low bits, bits 16...23 are architecturally
  /// reserved, and bits 24...31 are user signals; every row must still show
  /// the exact acceptance or refusal behavior rather than disappearing from
  /// the evidence population.
  public static let signals: [UInt32] = Array(0...31)

  /// The expected type row for the current implementation epoch. Type zero
  /// is the defined absence-of-object marker; codes 1...16 and Tarwin's
  /// 19...32 must allocate, while 17/18 and the not-yet-implemented Tessera
  /// range 33...255 must refuse closed. Code 256 is outside both populations.
  public static func expectedTypeOutcome(_ code: UInt32) -> String {
    switch code {
    case 0, 1...16, 19...32:
      return "defined-pass"
    case 17, 18, 33...255:
      return "reserved-rejected"
    default:
      return "unknown-rejected"
    }
  }

  /// The expected right row. Every bit the architecture defines as a
  /// capability bit (including the type-specific half) must be enforced by the
  /// handle table; every reserved high bit must be refused at object creation.
  public static func expectedRightOutcome(_ bit: UInt32) -> String {
    switch bit {
    case 0...31:
      return "enforced"
    case 32...63:
      return "reserved-rejected"
    default:
      return "unknown-rejected"
    }
  }

  /// The expected signal row. Defined bits must both observe through a kind
  /// that defines them and refuse through a kind that does not. Unassigned
  /// low bits and architecturally reserved bits must refuse closed.
  public static func expectedSignalOutcome(_ bit: UInt32) -> String {
    switch bit {
    case 0...6, 24...31:
      return "observed"
    case 7...15:
      return "undefined-rejected"
    case 16...23:
      return "reserved-rejected"
    default:
      return "unknown-rejected"
    }
  }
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
  case 17, 18, 33...255:
    return created ? "reserved-accepted" : "reserved-rejected"
  case 0:
    return created ? "defined-allocated" : "defined-pass"
  case 1...16, 19...32:
    return created ? "defined-pass" : "defined-rejected"
  default:
    return created ? "unknown-allocated" : "unknown-rejected"
  }
}

/// Exercise one defined capability bit through the production handle table.
/// The bit must both authorize its own lookup and be insufficient for a
/// different absent capability bit; only the pair proves enforcement rather
/// than a table that accepts or rejects everything. The row then narrows the
/// same capability and requires exact replacement publication evidence whose
/// withdrawn mask is precisely the probed bit. Type-specific bits use exactly
/// the same exact-subset mechanism even though individual object operation
/// surfaces own their meanings.
public func objectRightEnforced(bit: UInt32) -> Bool {
  guard bit < 32 else { return false }
  let right = UInt64(1) << bit
  // The negative probe stays inside the bit's own half of the numbering:
  // generic bits prove independence from another generic right, and
  // type-specific bits prove independence from another type-specific right.
  let otherBit = bit < 16 ? (bit + 1) & 15 : 16 + ((bit - 15) & 15)
  let absentBit = bit < 16 ? (bit + 2) & 15 : 16 + ((bit - 14) & 15)
  let other = UInt64(1) << otherBit
  let absent = UInt64(1) << absentBit
  let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
  defer {
    storage.deinitialize()
    storage.deallocate()
  }
  guard var table = HandleTable(storage: storage, salt: 0x5a) else { return false }
  let ids = KoidSource()
  guard let object = makeHeader(ids, kind: TarwinKind.port, rights: TarwinRights.validMask)
  else { return false }
  var enforced = false
  if case .installed(let name) = table.install(object, rights: right | other) {
    if case .found(let pin) = table.reader.pinWithinEpoch(
      name, kind: TarwinKind.port, need: right)
    {
      pin.drop { _ in }
      if case .accessDenied = table.reader.pinWithinEpoch(
        name, kind: TarwinKind.port, need: absent)
      {
        var publication: HandleReplacementPublication?
        if case .installed(let replacement) = table.derive(
          name, rights: other, duplicate: false,
          replacementPublished: { publication = $0 }),
          publication?.oldName == name,
          publication?.replacementName == replacement,
          publication?.sourceRights == (right | other),
          publication?.replacementRights == other,
          publication?.revokedRights == right,
          case .invalidHandle = table.reader.pinWithinEpoch(name, kind: 0, need: 0),
          case .found(let replacementPin) = table.reader.pinWithinEpoch(
            replacement, kind: TarwinKind.port, need: other)
        {
          replacementPin.drop { _ in }
          enforced = true
        }
      }
    }
  }
  table.drain { _ in }
  destroyHeader(object)
  return enforced
}

/// Produce the exact evidence row for one capability bit. Defined low bits
/// must pass the positive/negative handle-enforcement probe. Reserved high
/// bits are healthy only when the object creation boundary refuses them, so
/// the report cannot be green merely because no type-specific operation yet
/// consumes such a bit.
public func objectRightOutcome(bit: UInt32) -> String {
  switch bit {
  case 0...31:
    return objectRightEnforced(bit: bit) ? "enforced" : "not-enforced"
  case 32...63:
    let right = UInt64(1) << bit
    guard !TarwinObjectRights.maximumRightsValid(kind: TarwinKind.port, rights: right)
    else { return "reserved-accepted" }
    let ids = KoidSource()
    guard let object = makeHeader(ids, kind: TarwinKind.port, rights: right)
    else { return "reserved-rejected" }
    destroyHeader(object)
    return "reserved-accepted"
  default:
    return "unknown-rejected"
  }
}

private func objectSignalArm(
  kind: UInt32, bit: UInt32, deliver: Bool
) -> SignalObserverArm? {
  guard bit < 32 else { return nil }
  let flag = UInt32(1) << bit
  let storage = UnsafeMutableBufferPointer<SignalObserver>.allocate(capacity: 1)
  storage.initialize(repeating: SignalObserver())
  let state = UnsafeMutablePointer<SignalObserverState>.allocate(capacity: 1)
  state.initialize(to: SignalObserverState())
  guard let observers = SignalObserverSet(observers: storage, state: state) else {
    storage.deinitialize()
    storage.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
    return nil
  }
  let ids = KoidSource()
  guard let object = makeHeader(ids, kind: kind, rights: 0xffff) else {
    storage.deinitialize()
    storage.deallocate()
    state.deinitialize(count: 1)
    state.deallocate()
    return nil
  }

  var posted: [UInt32] = []
  var portWord: UInt64 = 0x5150
  let observed = withUnsafePointer(to: &portWord) { port -> SignalObserverArm? in
    let arm = ObjectLifetime.armObserver(
      header: object.pointee, observers: observers,
      signals: flag, mode: .once, port: UnsafeRawPointer(port), key: 7,
      post: { posted.append($0.signals) })
    guard deliver, case .armed(_, delivered: false) = arm else { return arm }
    _ = object.pointee.updateSignals(clear: 0, set: flag)
    observers.signalChanged(object.pointee.signals) { posted.append($0.signals) }
    return posted == [flag] ? arm : nil
  }

  if let observed, case .armed(let ticket, delivered: _) = observed {
    _ = observers.cancel(ticket)
  }
  destroyHeader(object)
  storage.deinitialize()
  storage.deallocate()
  state.deinitialize(count: 1)
  state.deallocate()
  return observed
}

/// Exercise one signal through the validated object-lifetime observer edge,
/// not just the atomic word or the raw observer set. A one-shot observer must
/// receive exactly the asserted bit on a kind whose vocabulary defines it.
public func objectSignalObserved(kind: UInt32, bit: UInt32) -> Bool {
  guard let arm = objectSignalArm(kind: kind, bit: bit, deliver: true) else { return false }
  if case .armed = arm { return true }
  return false
}

/// A mask outside one kind's signal vocabulary must be refused before any
/// observer publication. Returning true means the invalid admission never
/// existed, not merely that no signal happened to arrive.
public func objectSignalRefused(kind: UInt32, bit: UInt32) -> Bool {
  guard let arm = objectSignalArm(kind: kind, bit: bit, deliver: false) else { return false }
  if case .invalid = arm { return true }
  return false
}

private let coverageSignalKinds: [UInt32] = Array(1...16) + Array(19...32)

private func firstSignalKind(defining flag: UInt32, _ expected: Bool) -> UInt32? {
  coverageSignalKinds.first {
    (TarwinObjectSignals.definedMask(kind: $0) & flag != 0) == expected
  }
}

/// Produce the exact evidence row for one signal bit. For a defined bit the
/// row is healthy only after both halves of the kind-specific vocabulary are
/// exercised: admission and delivery on one defining kind, refusal on one
/// non-defining kind. Bits 7...15 are currently unassigned low bits and bits
/// 16...23 are architecturally reserved, so no defining kind may exist and a
/// representative Event admission must fail closed.
public func objectSignalOutcome(bit: UInt32) -> String {
  guard bit < 32 else { return "unknown-rejected" }
  let flag = UInt32(1) << bit
  switch bit {
  case 16...23:
    guard firstSignalKind(defining: flag, true) == nil else { return "reserved-defined" }
    return objectSignalRefused(kind: TarwinKind.event, bit: bit)
      ? "reserved-rejected" : "reserved-accepted"
  case 7...15:
    guard firstSignalKind(defining: flag, true) == nil else { return "undefined-defined" }
    return objectSignalRefused(kind: TarwinKind.event, bit: bit)
      ? "undefined-rejected" : "undefined-accepted"
  default:
    guard let positive = firstSignalKind(defining: flag, true),
      let negative = firstSignalKind(defining: flag, false)
    else { return "vocabulary-incomplete" }
    guard objectSignalObserved(kind: positive, bit: bit) else { return "not-observed" }
    guard objectSignalRefused(kind: negative, bit: bit) else { return "foreign-kind-accepted" }
    return "observed"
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
      rightOutcomes[bit] = objectRightOutcome(bit: bit)
    }
    for bit in ObjectCoveragePopulation.signals {
      signalOutcomes[bit] = objectSignalOutcome(bit: bit)
    }
  }

  public var healthy: Bool {
    ObjectCoveragePopulation.types.allSatisfy {
      typeOutcomes[$0] == ObjectCoveragePopulation.expectedTypeOutcome($0)
    }
      && ObjectCoveragePopulation.rights.allSatisfy {
        rightOutcomes[$0] == ObjectCoveragePopulation.expectedRightOutcome($0)
      }
      && ObjectCoveragePopulation.signals.allSatisfy {
        signalOutcomes[$0] == ObjectCoveragePopulation.expectedSignalOutcome($0)
      }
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
