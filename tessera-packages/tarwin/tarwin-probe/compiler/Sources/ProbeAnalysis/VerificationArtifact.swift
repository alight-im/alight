import TarwinProbe

// Canonical train-private verifier artifact. The Embedded Swift compiler's
// analysis phase emits this postorder DAG after decoding instructions, proving
// bounds and establishing the kernel-probe compilation mode; it is not the
// signed probe image and carries no authority by itself. Fixed 40-byte records
// make every operand explicit and let the compile service reject reserved bytes
// instead of accepting hidden analysis metadata.
public enum ProbeVerificationArtifactLayout {
  public static let headerBytes: UInt64 = 16
  public static let termBytes: UInt64 = 40
  public static let maxTerms: UInt64 = 1_000_000
  public static let bindingBytes: UInt64 = 32
  public static let version: UInt8 = 2

  /// Compiler-mode evidence bits in header byte 5. The control-flow terms can
  /// be reanalyzed by the compile service; the compiler's language and code-
  /// model facts cannot, so the artifact either carries all three bits or is
  /// not verification evidence for a kernel probe at all.
  public static let embeddedSwiftMode: UInt8 = 1
  public static let strictConcurrencyMode: UInt8 = 2
  public static let kernelCodeModel: UInt8 = 4
  public static let requiredCompilerModes: UInt8 = 7

  public static func bytes(terms: UInt64) -> UInt64? {
    guard terms <= maxTerms, terms <= (UInt64.max - headerBytes) / termBytes else { return nil }
    return headerBytes + terms * termBytes
  }
}

func artifactByte(_ get: (UInt64) -> UInt8, _ at: UInt64) -> UInt64 {
  UInt64(get(at))
}

func artifact16(_ get: (UInt64) -> UInt8, _ at: UInt64) -> UInt64 {
  artifactByte(get, at) | (artifactByte(get, at + 1) << 8)
}

func artifact32(_ get: (UInt64) -> UInt8, _ at: UInt64) -> UInt64 {
  artifact16(get, at) | (artifact16(get, at + 2) << 16)
}

func artifact64(_ get: (UInt64) -> UInt8, _ at: UInt64) -> UInt64 {
  artifact32(get, at) | (artifact32(get, at + 4) << 32)
}

func artifactIndex(_ value: UInt64) -> Int? {
  value <= UInt64(Int.max) ? Int(value) : nil
}

func artifactEffect(_ value: UInt64) -> ProbeEffect? {
  switch value {
  case 1: return .readContext
  case 2: return .mapAccess
  case 3: return .ringWrite
  case 4: return .pass
  case 5: return .drop
  case 6: return .redirect
  case 7: return .mark
  case 8: return .mapRead
  default: return nil
  }
}

func artifactHelperOperation(_ value: UInt64) -> ProbeMapHelperOperation? {
  switch value {
  case 1: return .hashLookup
  case 2: return .hashInsert
  case 3: return .hashErase
  case 4: return .ringEmit
  default: return nil
  }
}

func artifactMapAccess(_ a: UInt64, _ b: UInt64, _ c: UInt64, _ d: UInt64) -> MapAccess? {
  guard let map = artifactIndex(a) else { return nil }
  return MapAccess(map: map, elementBound: b, elementOffset: c, width: d)
}

/// Shared canonical artifact-term decoder. `trailingBytes` is exact rather
/// than a tolerance: an unbound artifact has none, and a bound artifact has
/// exactly the fixed compile-binding trailer.
func parseProbeVerificationArtifactTerms(
  length: UInt64, byte: (UInt64) -> UInt8, trailingBytes: UInt64
) -> [ProbeTerm]? {
  guard length >= ProbeVerificationArtifactLayout.headerBytes,
    byte(0) == 84, byte(1) == 80, byte(2) == 86, byte(3) == 70,  // TPVF
    byte(4) == ProbeVerificationArtifactLayout.version,
    byte(5) == ProbeVerificationArtifactLayout.requiredCompilerModes,
    byte(6) == 0, byte(7) == 0,
    artifact32(byte, 12) == 0
  else { return nil }
  let count = artifact32(byte, 8)
  guard count <= ProbeVerificationArtifactLayout.maxTerms,
    let expected = ProbeVerificationArtifactLayout.bytes(terms: count),
    expected <= length, length - expected == trailingBytes
  else { return nil }

  var terms: [ProbeTerm] = []
  var record: UInt64 = 0
  while record < count {
    let at = ProbeVerificationArtifactLayout.headerBytes
      + record * ProbeVerificationArtifactLayout.termBytes
    var reserved: UInt64 = 1
    while reserved < 8 {
      if byte(at + reserved) != 0 { return nil }
      reserved += 1
    }
    let opcode = artifactByte(byte, at)
    let a = artifact64(byte, at + 8)
    let b = artifact64(byte, at + 16)
    let c = artifact64(byte, at + 24)
    let d = artifact64(byte, at + 32)
    let noOperands = a == 0 && b == 0 && c == 0 && d == 0
    let term: ProbeTerm
    switch opcode {
    case 1:
      guard noOperands else { return nil }
      term = .definedScalar
    case 2:
      guard c == 0 && d == 0 else { return nil }
      term = .context(ByteRead(offset: a, width: b))
    case 3:
      guard b == 0 && c == 0 && d == 0 else { return nil }
      term = .packet(PacketAccess(width: a))
    case 4:
      guard b == 0 && c == 0 && d == 0, let effect = artifactEffect(a) else { return nil }
      term = .helper(effect)
    case 5:
      guard c == 0 && d == 0, let map = artifactIndex(a),
        let operation = artifactHelperOperation(b)
      else { return nil }
      term = .mapHelper(MapHelperAccess(map: map, operation: operation))
    case 6:
      guard let access = artifactMapAccess(a, b, c, d) else { return nil }
      term = .mapLoad(access)
    case 7:
      guard let access = artifactMapAccess(a, b, c, d) else { return nil }
      term = .mapStore(access)
    case 8:
      guard c == 0 && d == 0, let first = artifactIndex(a), let second = artifactIndex(b)
      else { return nil }
      term = .sequence(Edges(a: first, b: second))
    case 9:
      guard c == 0 && d == 0, let first = artifactIndex(a), let second = artifactIndex(b)
      else { return nil }
      term = .choice(Edges(a: first, b: second))
    case 10:
      guard c == 0 && d == 0, let body = artifactIndex(a) else { return nil }
      term = .counted(Bound(body: body, bound: b))
    case 11:
      guard b == 0 && c == 0 && d == 0, let target = artifactIndex(a) else { return nil }
      term = .directCall(target)
    case 12:
      guard noOperands else { return nil }
      term = .recursiveCall
    case 13:
      guard noOperands else { return nil }
      term = .assembly
    case 14:
      guard noOperands else { return nil }
      term = .targetIntrinsic
    case 15:
      guard noOperands else { return nil }
      term = .rawPointerConversion
    case 16:
      guard noOperands else { return nil }
      term = .unmanagedInstruction
    case 17:
      guard noOperands else { return nil }
      term = .heapAllocation
    case 18:
      guard noOperands else { return nil }
      term = .indirectCall
    case 19:
      guard noOperands else { return nil }
      term = .unprovenLoop
    case 20:
      guard noOperands else { return nil }
      term = .unsupported
    default:
      return nil
    }
    terms.append(term)
    record += 1
  }
  return terms
}

/// Decode exactly one canonical unbound verification artifact. Malformed
/// shapes, trailing bytes, reserved bits, out-of-range scalar indexes and
/// unknown operations are not repairable analysis input. Forbidden constructs
/// still decode as their explicit terms so the verifier rejects them for the
/// reason the compiler reported rather than hiding the diagnostic as a parse
/// error.
public func parseProbeVerificationArtifact(
  length: UInt64, byte: (UInt64) -> UInt8
) -> [ProbeTerm]? {
  parseProbeVerificationArtifactTerms(length: length, byte: byte, trailingBytes: 0)
}

/// A verification artifact whose term prefix is followed by the SHA-256
/// compile-input binding. The first `bytes(terms:)` bytes are byte-for-byte
/// the canonical unbound artifact; the fixed trailer is evidence consistency
/// metadata, not a second term or a signature.
public struct BoundProbeVerificationArtifact {
  public let terms: [ProbeTerm]
  public let binding: ProbeCompileBinding
  public let unboundLength: UInt64

  public init(terms: [ProbeTerm], binding: ProbeCompileBinding, unboundLength: UInt64) {
    self.terms = terms
    self.binding = binding
    self.unboundLength = unboundLength
  }
}

/// Decode one artifact with exactly one binding trailer and no trailing bytes.
/// The binding bytes are not interpreted as proof here; the compile/sign
/// pipeline recomputes them over the canonical evidence prefix and every
/// compile input before emitting or signing anything.
public func parseBoundProbeVerificationArtifact(
  length: UInt64, byte: (UInt64) -> UInt8
) -> BoundProbeVerificationArtifact? {
  guard let terms = parseProbeVerificationArtifactTerms(
    length: length, byte: byte, trailingBytes: ProbeVerificationArtifactLayout.bindingBytes),
    let unboundLength = ProbeVerificationArtifactLayout.bytes(terms: UInt64(terms.count))
  else { return nil }
  var digest = [UInt8](repeating: 0, count: Int(ProbeVerificationArtifactLayout.bindingBytes))
  var index: UInt64 = 0
  while index < ProbeVerificationArtifactLayout.bindingBytes {
    digest[Int(index)] = byte(unboundLength + index)
    index += 1
  }
  guard let binding = ProbeCompileBinding(digestBytes: digest) else { return nil }
  return BoundProbeVerificationArtifact(
    terms: terms, binding: binding, unboundLength: unboundLength)
}

func writeArtifactInteger(
  _ at: UInt64, _ value: UInt64, _ bytes: UInt64, _ write: (UInt64, UInt8) -> Bool
) -> Bool {
  var index: UInt64 = 0
  while index < bytes {
    if !write(at + index, UInt8((value >> (index * 8)) & 255)) { return false }
    index += 1
  }
  return true
}

func artifactEffectValue(_ effect: ProbeEffect) -> UInt64 {
  switch effect {
  case .readContext: return 1
  case .mapRead: return 8
  case .mapAccess: return 2
  case .ringWrite: return 3
  case .pass: return 4
  case .drop: return 5
  case .redirect: return 6
  case .mark: return 7
  }
}

func artifactHelperOperationValue(_ operation: ProbeMapHelperOperation) -> UInt64 {
  switch operation {
  case .hashLookup: return 1
  case .hashInsert: return 2
  case .hashErase: return 3
  case .ringEmit: return 4
  }
}


func artifactTermIndexesValid(_ term: ProbeTerm) -> Bool {
  switch term {
  case .mapHelper(let access): return access.map >= 0
  case .mapLoad(let access), .mapStore(let access): return access.map >= 0
  case .sequence(let edges), .choice(let edges): return edges.a >= 0 && edges.b >= 0
  case .counted(let bound): return bound.body >= 0
  case .directCall(let target): return target >= 0
  default: return true
  }
}

/// Emit the canonical unbound prefix for one postorder term DAG. The writer
/// must accept every byte; failure means no artifact exists.
func writeProbeVerificationArtifactTerms(
  _ terms: [ProbeTerm], write: (UInt64, UInt8) -> Bool
) -> Bool {
  guard ProbeVerificationArtifactLayout.bytes(terms: UInt64(terms.count)) != nil,
    terms.allSatisfy(artifactTermIndexesValid)
  else { return false }
  guard writeArtifactInteger(0, 0x4656_5054, 4, write),  // TPVF little-endian bytes
    writeArtifactInteger(4, UInt64(ProbeVerificationArtifactLayout.version), 1, write),
    writeArtifactInteger(5, UInt64(ProbeVerificationArtifactLayout.requiredCompilerModes), 1, write),
    writeArtifactInteger(6, 0, 2, write),
    writeArtifactInteger(8, UInt64(terms.count), 4, write),
    writeArtifactInteger(12, 0, 4, write)
  else { return false }

  for (index, term) in terms.enumerated() {
    let at = ProbeVerificationArtifactLayout.headerBytes
      + UInt64(index) * ProbeVerificationArtifactLayout.termBytes
    let opcode: UInt64
    var a: UInt64 = 0
    var b: UInt64 = 0
    var c: UInt64 = 0
    var d: UInt64 = 0
    switch term {
    case .definedScalar:
      opcode = 1
    case .context(let read):
      opcode = 2
      a = read.offset
      b = read.width
    case .packet(let access):
      opcode = 3
      a = access.width
    case .helper(let effect):
      opcode = 4
      a = artifactEffectValue(effect)
    case .mapHelper(let access):
      opcode = 5
      a = UInt64(access.map)
      b = artifactHelperOperationValue(access.operation)
    case .mapLoad(let access):
      opcode = 6
      a = UInt64(access.map)
      b = access.elementBound
      c = access.elementOffset
      d = access.width
    case .mapStore(let access):
      opcode = 7
      a = UInt64(access.map)
      b = access.elementBound
      c = access.elementOffset
      d = access.width
    case .sequence(let edges):
      opcode = 8
      a = UInt64(edges.a)
      b = UInt64(edges.b)
    case .choice(let edges):
      opcode = 9
      a = UInt64(edges.a)
      b = UInt64(edges.b)
    case .counted(let bound):
      opcode = 10
      a = UInt64(bound.body)
      b = bound.bound
    case .directCall(let target):
      opcode = 11
      a = UInt64(target)
    case .recursiveCall: opcode = 12
    case .assembly: opcode = 13
    case .targetIntrinsic: opcode = 14
    case .rawPointerConversion: opcode = 15
    case .unmanagedInstruction: opcode = 16
    case .heapAllocation: opcode = 17
    case .indirectCall: opcode = 18
    case .unprovenLoop: opcode = 19
    case .unsupported: opcode = 20
    }
    guard writeArtifactInteger(at, opcode, 1, write),
      writeArtifactInteger(at + 1, 0, 7, write),
      writeArtifactInteger(at + 8, a, 8, write),
      writeArtifactInteger(at + 16, b, 8, write),
      writeArtifactInteger(at + 24, c, 8, write),
      writeArtifactInteger(at + 32, d, 8, write)
    else { return false }
  }
  return true
}


/// Emit exactly the canonical unbound artifact for one postorder term DAG.
public func writeProbeVerificationArtifact(
  _ terms: [ProbeTerm], write: (UInt64, UInt8) -> Bool
) -> Bool {
  writeProbeVerificationArtifactTerms(terms, write: write)
}

/// Emit the canonical term prefix followed by the exact 32-byte compile-input
/// binding. The caller must treat any false return as absence of the artifact
/// because output storage may already contain a partial prefix.
public func writeBoundProbeVerificationArtifact(
  _ terms: [ProbeTerm], binding: ProbeCompileBinding, write: (UInt64, UInt8) -> Bool
) -> Bool {
  guard writeProbeVerificationArtifactTerms(terms, write: write) else { return false }
  guard let unboundLength = ProbeVerificationArtifactLayout.bytes(terms: UInt64(terms.count))
  else { return false }
  var index: UInt64 = 0
  while index < ProbeVerificationArtifactLayout.bindingBytes {
    if !write(unboundLength + index, binding.byte(index)) { return false }
    index += 1
  }
  return true
}
