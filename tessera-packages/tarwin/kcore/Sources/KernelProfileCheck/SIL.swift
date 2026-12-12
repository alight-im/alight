// A reader for the textual SIL the Swift compiler prints with
// `-emit-silgen -Xllvm -sil-print-debuginfo`. It keeps only what the Tarwin
// section 8.1 checks need: every function with its attributes and source
// position, the calls of each body, and the witness and class method tables.

public struct SourcePosition: Equatable, Hashable, Sendable {
  public var file: String
  public var line: Int
  public var column: Int

  public init(file: String, line: Int, column: Int) {
    self.file = file
    self.line = line
    self.column = column
  }
}

/// What a function value in a body is known to be.
enum SILOrigin: Equatable {
  /// `function_ref @symbol`.
  case function(String)
  /// `witness_method $type, #Protocol.requirement`.
  case witness(key: String, type: String)
  /// `class_method %x : $Class, #Class.method`.
  case classMethod(key: String)
  /// An argument of the function's entry block: the caller supplied it.
  case parameter
  case unknown
}

struct SILValue: Equatable {
  var origin: SILOrigin
  /// Whether the value's function type at this point in the dataflow is
  /// non-escaping. This is a fact about the use, not by itself proof that the
  /// caller supplied the body under the checked non-escaping closure rule.
  var noEscape: Bool
  /// Whether the SSA value is a function value rather than the direct
  /// `function_ref`, `witness_method` or `class_method` SSA value of a call
  /// instruction. Swift represents even direct callees as SSA values, so the
  /// distinction has to be dataflow provenance: a thin-to-thick conversion,
  /// a function conversion or a partial application creates a value whose
  /// context the section 8.1 rule cannot know at its use.
  var isFunctionValue = false
  /// Function and value captures of a partial application, in the order the
  /// resulting object saturates its root callee's trailing parameters. The
  /// operands printed by one instruction are the leading part of that suffix
  /// when the instruction partially applies an object that already carries
  /// captures. Reabstraction thunks make the captured closure the only place
  /// where the body that will run can still be named; keeping the capture with
  /// the SSA value lets the context check follow it without guessing through
  /// the compiler-generated thunk's parameter.
  var captures: [SILValue] = []
  /// Whether control flow merged capture suffixes whose lengths disagree. The
  /// flattened array still keeps every trailing capture conservatively for
  /// provenance traversal, but such a merge has no single exact arity at which
  /// explicit operands and captures can be assigned root-callee positions.
  /// Positional users of the suffix therefore treat it as unanalyzed evidence
  /// rather than shifting a capture to a parameter it never occupied.
  var captureSuffixIsAmbiguous = false
  /// Positional elements when the value is an exactly constructed tuple or
  /// struct. Nil means a scalar (or an aggregate whose construction is not
  /// understood); an empty array is the empty tuple. Element provenance is as
  /// exact as SSA construction: destructuring selects only the element at the
  /// same position, never a union of the aggregate.
  var elements: [SILValue]? = nil
  /// Every origin this value may have when control-flow or memory merging
  /// proves a bounded set of possibilities. Nil means `origin` alone. A set
  /// containing `.unknown` remains fail-closed evidence; it is not a licence
  /// to ignore the other possibilities, which still must be checked because
  /// execution may take them.
  var possibleOrigins: [SILOrigin]? = nil
  /// Whether this is representationally the same function object as an
  /// entry-block parameter whose own SIL type was `@noescape`. Representation
  /// and ownership conversions preserve the fact; a partial application does
  /// not, because the object being applied is then the compiler-formed partial
  /// application rather than the caller-supplied parameter itself. This is
  /// deliberately stronger than `noEscape`: `convert_escape_to_noescape` can
  /// make an escaping parameter's type non-escaping inside one body, but it
  /// cannot retroactively make the caller supply that body under the checked
  /// non-escaping closure rule.
  var isDeclaredNonEscapingParameter = false
  /// When a function value is applied, the provenance it had before erasure.
  /// Context discipline still treats the application as indirect; this fact
  /// is for the closed-world recursion graph, where a locally formed value
  /// can contribute the call edge it statically denotes without making the
  /// context proof any less conservative.
  var indirectOrigin: SILOrigin? = nil
  /// A compile-time integer or scalar pack-index value when the instruction
  /// spells it literally. This is layout evidence rather than function-body
  /// provenance: it never makes unknown memory provenance-bearing, but exact
  /// pack projections use it to name the one child slot the index denotes.
  var integerValue: Int? = nil
  /// The exact enum case when this value is an `enum` construction or a
  /// whole-enum memory reconstruction. Payload values deliberately do not
  /// inherit it. Selection instructions use it to discard edges the case
  /// cannot take; merging two different cases erases it rather than choosing
  /// one control-flow alternative.
  var enumCase: String? = nil
  /// Positions of entry-block parameters this value may representationally
  /// be. Control-flow merging forms a bounded union because either supplied
  /// parameter may be the value on the edge actually taken. Unlike
  /// `provenanceID`, this survives SSA redefinition and function conversions:
  /// it is semantic caller-input provenance, not the name of one instruction.
  var parameterPositions: Set<Int> = []
  /// The SSA result that introduced this provenance node, or -1 for an
  /// unknown or synthesized value. It is identity for capture-graph traversal
  /// only; equality deliberately remains semantic so two aliases of one
  /// closure compare as the same memory fact.
  var provenanceID: Int = -1

  /// The complete set of origins represented by this value.
  var provenanceOrigins: [SILOrigin] {
    possibleOrigins ?? [origin]
  }

  static func == (left: SILValue, right: SILValue) -> Bool {
    left.origin == right.origin && left.noEscape == right.noEscape
      && left.isFunctionValue == right.isFunctionValue && left.captures == right.captures
      && left.captureSuffixIsAmbiguous == right.captureSuffixIsAmbiguous
      && left.elements == right.elements
      && left.isDeclaredNonEscapingParameter == right.isDeclaredNonEscapingParameter
      && left.indirectOrigin == right.indirectOrigin
      && left.possibleOrigins == right.possibleOrigins
      && left.integerValue == right.integerValue
      && left.enumCase == right.enumCase
      && left.parameterPositions == right.parameterPositions
  }
}

/// Merge the dataflow facts of two stores that may reach the same later use.
/// The result is exact when both inputs have the same aggregate shape: each
/// element is merged only with the element at its own position. For scalar
/// function values the origins form a bounded union; unknown remains part of
/// that union, so uses of it continue to fail closed. Capture suffixes merge
/// from their trailing ends: equal-length suffixes correlate capture position
/// exactly, while unequal lengths keep every capture conservatively and mark
/// the suffix ambiguous so positional users do not invent arity.
func mergedSILValue(_ left: SILValue, _ right: SILValue) -> SILValue {
  if left == right { return left }

  if let leftElements = left.elements, let rightElements = right.elements,
    leftElements.count == rightElements.count
  {
    var merged = left
    merged.elements = zip(leftElements, rightElements).map { mergedSILValue($0, $1) }
    let captureSuffix = mergedSILCaptureSuffix(left.captures, right.captures)
    merged.captures = captureSuffix.captures
    merged.captureSuffixIsAmbiguous = captureSuffix.ambiguous
      || left.captureSuffixIsAmbiguous || right.captureSuffixIsAmbiguous
    merged.isDeclaredNonEscapingParameter = false
    merged.indirectOrigin = nil
    merged.integerValue = left.integerValue == right.integerValue ? left.integerValue : nil
    merged.enumCase = left.enumCase == right.enumCase ? left.enumCase : nil
    merged.parameterPositions = left.parameterPositions.union(right.parameterPositions)
    return merged
  }
  // A shapeless opaque value can stand for an aggregate of the same type when
  // construction or a call result was not understood. Merging it directly
  // with an exact aggregate would otherwise erase every positional positive
  // alternative. Lift only a scalar without positive provenance into the
  // aggregate shape; a scalar that does carry positive provenance is evidence
  // of an inconsistent or unsupported construction and continues to collapse
  // the merge.
  if left.elements != nil, right.elements == nil, !silValueHasPositiveProvenance(right) {
    return mergedSILValue(left, opaqueSILValue(matching: left))
  }
  if right.elements != nil, left.elements == nil, !silValueHasPositiveProvenance(left) {
    return mergedSILValue(opaqueSILValue(matching: right), right)
  }
  guard left.elements == nil, right.elements == nil else {
    var unknown = SILValue(origin: .unknown, noEscape: left.noEscape && right.noEscape)
    unknown.parameterPositions = left.parameterPositions.union(right.parameterPositions)
    return unknown
  }

  var origins: [SILOrigin] = []
  for origin in left.provenanceOrigins + right.provenanceOrigins where !origins.contains(origin) {
    origins.append(origin)
  }
  var merged = left
  merged.origin = origins.first ?? .unknown
  merged.possibleOrigins = origins
  merged.noEscape = left.noEscape && right.noEscape
  merged.isFunctionValue = left.isFunctionValue || right.isFunctionValue
  let captureSuffix = mergedSILCaptureSuffix(left.captures, right.captures)
  merged.captures = captureSuffix.captures
  merged.captureSuffixIsAmbiguous = captureSuffix.ambiguous
    || left.captureSuffixIsAmbiguous || right.captureSuffixIsAmbiguous
  merged.isDeclaredNonEscapingParameter = false
  merged.indirectOrigin = nil
  merged.integerValue = left.integerValue == right.integerValue ? left.integerValue : nil
  merged.enumCase = left.enumCase == right.enumCase ? left.enumCase : nil
  merged.parameterPositions = left.parameterPositions.union(right.parameterPositions)
  merged.provenanceID = -1
  return merged
}

/// Merge two trailing capture suffixes from the ends inward. Equal-length
/// suffixes are the ordinary SSA case and merge position by position. A
/// length mismatch cannot be represented as one exact application arity: the
/// wider suffix is still retained so capture provenance remains conservative,
/// while the ambiguity bit prevents positional analysis from inventing a
/// correlation between explicit operands and root parameters.
private func mergedSILCaptureSuffix(
  _ left: [SILValue], _ right: [SILValue]
) -> (captures: [SILValue], ambiguous: Bool) {
  if left.count == right.count {
    return (zip(left, right).map { pair in mergedSILValue(pair.0, pair.1) }, false)
  }
  let count = max(left.count, right.count)
  var captures: [SILValue] = []
  captures.reserveCapacity(count)
  for position in 0..<count {
    let leftIndex = position - (count - left.count)
    let rightIndex = position - (count - right.count)
    switch (leftIndex >= 0 ? left[leftIndex] : nil, rightIndex >= 0 ? right[rightIndex] : nil) {
    case let (leftCapture?, rightCapture?):
      captures.append(mergedSILValue(leftCapture, rightCapture))
    case let (capture?, nil), let (nil, capture?):
      captures.append(capture)
    case (nil, nil):
      captures.append(SILValue(origin: .unknown, noEscape: false))
    }
  }
  return (captures, true)
}

/// Whether dataflow knows anything about a value beyond its type. Scalar
/// non-function values without compile-time exactness deliberately answer
/// false: keeping them in memory would cost compile time without ever helping
/// context or recursion evidence. Exact integer and enum-case facts are the
/// exception — they are compile-time proof rather than type-shaped noise, and
/// losing them at a store would make every memory round trip opaque to the
/// selection and terminator-edge proofs that consume exactness.
func silValueHasProvenance(_ value: SILValue) -> Bool {
  if value.origin != .unknown || value.possibleOrigins != nil || !value.captures.isEmpty {
    return true
  }
  if value.integerValue != nil || value.enumCase != nil { return true }
  return value.elements?.contains(where: silValueHasProvenance) ?? false
}

/// Whether dataflow has a positive body or capture alternative rather than
/// only fail-closed unknown evidence. Shape lifting uses this narrower test:
/// an unknown-only scalar may denote an aggregate whose construction was not
/// understood, while positive scalar provenance cannot be redistributed over
/// aggregate elements without inventing evidence.
func silValueHasPositiveProvenance(_ value: SILValue) -> Bool {
  if value.origin != .unknown || value.indirectOrigin != nil || !value.captures.isEmpty {
    return true
  }
  if let origins = value.possibleOrigins, origins.contains(where: { $0 != .unknown }) {
    return true
  }
  return value.elements?.contains(where: silValueHasPositiveProvenance) ?? false
}

/// An unknown value constrained to the aggregate shape of `value`. Memory
/// locations have a fixed type, so an opaque write through an alias cannot
/// turn a tuple slot into a scalar; representing it as a shapeless scalar
/// would make the merge drop exact positional alternatives that may still be
/// the value on another control-flow path. The unknown value itself carries
/// no positive provenance, but it keeps the positions at which such
/// provenance can be merged.
func opaqueSILValue(matching value: SILValue) -> SILValue {
  var opaque = SILValue(origin: .unknown, noEscape: value.noEscape)
  opaque.isFunctionValue = value.isFunctionValue
  if let elements = value.elements {
    opaque.elements = elements.map { opaqueSILValue(matching: $0) }
  }
  return opaque
}

/// Merge a provenance-bearing store into the facts that may already reach a
/// later load. The memory dataflow does not know whether two instructions in
/// different basic blocks both execute, so replacement would only be exact with
/// dominance information the events do not carry; a bounded union is the sound
/// approximation.
func mergedSILMemoryStore(_ existing: SILMemoryContent, source: SILValue) -> SILMemoryContent {
  switch existing {
  case .uninitialized:
    return silValueHasProvenance(source) ? .value(source) : .unknown
  case .value(let old):
    return .value(mergedSILValue(old, source))
  case .unknown:
    guard silValueHasProvenance(source) else { return .unknown }
    let opaque = opaqueSILValue(matching: source)
    return .value(mergedSILValue(opaque, source))
  }
}

/// The dataflow fact of one local memory slot. Unknown means a store whose
/// value has no provenance, a non-local alias or a write the dataflow cannot
/// see may reach a load. A later provenance-bearing store is merged as another
/// alternative rather than replacing that fact: linear SIL order is not proof
/// that the later store dominates the load on every control-flow path.
enum SILMemoryContent: Equatable {
  case uninitialized
  case value(SILValue)
  case unknown
}

/// One step in a static memory projection. The kind is part of the step's
/// identity: integer arithmetic cannot reserve a numeric range for packs,
/// because every integer is also a valid `index_addr` displacement in
/// contiguous storage.
enum SILMemoryProjection: Equatable, Hashable {
  /// A tuple, struct, enum-payload or box-payload position whose value facts
  /// are seeded from aggregate elements.
  case element(Int)
  /// A statically known displacement in contiguous same-element storage.
  case indexed(Int)
  /// A statically known pack component. Pack component indices have their own
  /// type identity in SIL and never denote numbered aggregate fields.
  case packComponent(Int)
}

/// One exact local-memory location. `root` is the SSA value that created the
/// allocation (or the address-producing operation for a box projection), and
/// `projection` is the static chain of positions within that allocation.
/// Keeping the chain exact is what prevents a store to one stored property
/// from laundering or destroying the provenance of its siblings. A dynamic
/// element projection is not an exact location at all: marking it dynamic
/// keeps the root identity needed for conservative invalidation without
/// pretending that two separately computed indices name the same slot or that
/// one of them names the allocation root.
struct SILMemoryLocation: Equatable, Hashable {
  var root: Int
  var projection: [SILMemoryProjection] = []
  var isDynamic = false

  init(root: Int) { self.root = root }

  func projected(_ element: Int) -> SILMemoryLocation {
    var result = self
    result.projection.append(.element(element))
    return result
  }

  func projectedIndex(_ element: Int) -> SILMemoryLocation {
    var result = self
    result.projection.append(.indexed(element))
    return result
  }

  func projectedPackComponent(_ component: Int) -> SILMemoryLocation {
    var result = self
    result.projection.append(.packComponent(component))
    return result
  }

  func dynamicProjection() -> SILMemoryLocation {
    var result = self
    result.isDynamic = true
    return result
  }

  func contains(_ other: SILMemoryLocation) -> Bool {
    root == other.root && isDynamic == other.isDynamic
      && projection.count <= other.projection.count
      && other.projection.starts(with: projection)
  }
}

/// The exact local-memory location an SSA value denotes, when the dataflow
/// can prove one: either an explicit alias fact or the allocation root the
/// value itself created.
func silMemoryBase(
  of id: Int, memoryBases: [Int: SILMemoryLocation],
  memoryContents: [SILMemoryLocation: SILMemoryContent]
) -> SILMemoryLocation? {
  // Oversized SSA numerals are malformed-input placeholders and do not name
  // memory; treating two such placeholders as one cell would launder facts.
  guard id >= 0 else { return nil }
  if let base = memoryBases[id] { return base }
  let root = SILMemoryLocation(root: id)
  return memoryContents[root] != nil ? root : nil
}

/// Follow one exact static projection chain into an aggregate value. Indexed
/// storage arithmetic is not aggregate structure: even a literal displacement
/// does not identify a tuple or struct element.
func silProjectedValue(_ value: SILValue, projection: [SILMemoryProjection]) -> SILValue? {
  var result = value
  for step in projection {
    let element: Int
    switch step {
    case .element(let position), .packComponent(let position):
      element = position
    case .indexed:
      return nil
    }
    guard let elements = result.elements, element >= 0, element < elements.count else {
      return nil
    }
    result = elements[element]
  }
  return result
}

/// The exact value local memory is known to contain at `base`, following
/// the nearest provenance-bearing aggregate ancestor when the projected
/// field was never stored independently. Explicit unknown or uninitialized
/// evidence at the requested location is newer overwrite evidence and
/// deliberately blocks that reconstruction.
func silStoredValue(
  at base: SILMemoryLocation, memoryContents: [SILMemoryLocation: SILMemoryContent]
) -> SILValue? {
  guard !base.isDynamic else { return nil }
  if case .some(.value(let stored)) = memoryContents[base] { return stored }
  guard memoryContents[base] == nil, !base.projection.isEmpty else { return nil }
  var ancestorLength = base.projection.count - 1
  while ancestorLength >= 0 {
    var ancestor = base
    ancestor.projection = Array(base.projection.prefix(ancestorLength))
    if case .some(.value(let stored)) = memoryContents[ancestor] {
      let suffix = Array(base.projection.suffix(base.projection.count - ancestorLength))
      if let projected = silProjectedValue(stored, projection: suffix) { return projected }
    }
    ancestorLength -= 1
  }
  return nil
}

/// One compile-time literal that can discriminate a selection instruction.
/// Enum-case identity and integer identity are separate because SIL uses the
/// same selection surface for enum tags and scalar tag-like values.
enum SILSelectionLiteral: Equatable {
  case integer(Int)
  case enumCase(String)
}

/// One value that may feed a basic-block parameter. Most operands are SSA
/// values named directly by `br` or `cond_br`; a `switch_enum` payload is the
/// payload carried by the scrutinized enum value when the edge carrying it is
/// a payload case.
enum SILBranchInput: Equatable {
  case value(Int)
  case enumPayload(source: Int, position: Int, count: Int)
}

/// Whether a phi value is still the fixed-point bottom: no edge value has
/// reached it yet. Bottom is neutral for merging, unlike `.unknown`, which is
/// real opaque evidence that must stay in the resulting alternative set.
func isSILProvenanceBottom(_ value: SILValue) -> Bool {
  value.possibleOrigins?.isEmpty == true
}

func mergedSILBranchInput(_ left: SILValue, _ right: SILValue) -> SILValue {
  if isSILProvenanceBottom(left) { return right }
  if isSILProvenanceBottom(right) { return left }
  return mergedSILValue(left, right)
}

enum SILEvent {
  /// A `function_ref`; `closure` is true when nothing but this body can name it.
  case reference(symbol: String, position: SourcePosition?)
  case apply(callee: SILValue, arguments: [SILValue], position: SourcePosition?)
  /// Construction of `KernelAllocationContext.sleepable`.
  case sleepingFlags(position: SourcePosition?)
  /// A mention of a floating-point or vector type. `terminator` marks the
  /// mentions of a `return` or `throw` instruction: handing a result to the
  /// caller is a use the section 8.1 rule counts, but it is not evidence
  /// about where inside the body the section 12.10 bracket's restore may
  /// stand, because a correctly bracketed function restores before it
  /// returns toward its caller.
  case floatingPoint(position: SourcePosition?, terminator: Bool)
}

/// One SIL basic block as control-flow evidence. Events remain in the
/// function's flat event vector; the range is this block's slice of that
/// vector. Successors are the labels named by the block terminator.
/// `exitsFunction` marks `return` and `throw`, the terminators through which
/// control reaches a caller. `stopsWithoutReturn` marks `unreachable`, which
/// ends the path without user execution and therefore cannot owe the restore
/// half of the floating-point contract; a successorless block with neither
/// property is malformed fallthrough and remains fail-closed evidence.
struct SILBasicBlock {
  var label: String
  var eventRange: Range<Int>
  var successors: [String]
  var exitsFunction: Bool
  var stopsWithoutReturn: Bool
}

public struct SILFunction {
  public var symbol: String
  /// The demangled name the compiler prints above the function.
  public var name: String
  public var attributes: [String]
  public var semantics: [String]
  public var position: SourcePosition?
  public var hasBody: Bool
  var genericParameters: [String] = []
  /// SSA identifiers of the entry block's parameters in positional order.
  /// Function values and arguments retain positions from this table through
  /// conversions, so higher-order analysis need not guess which caller input
  /// a later application uses.
  var entryParameters: [Int] = []
  var events: [SILEvent] = []
  var basicBlocks: [SILBasicBlock] = []

  /// A C or assembly symbol: nothing Swift mangled it.
  public var isForeign: Bool { !(symbol.hasPrefix("$s") || symbol.hasPrefix("$e")) }

  /// A declaration of the compiler's Embedded Swift core library. Tarwin
  /// links no other library, but the compiler may leave core declarations
  /// body-less in one module's SIL even when it serializes many others. Such
  /// declarations are the only body-less Swift functions outside the analysed
  /// modules that may be assumed not to block: user-module manglings carry a
  /// decimal module-name length immediately after `$s`/`$e`, while core type
  /// abbreviations and explicit entities in the special `s` module do not.
  /// `Synchronization` is the one compiler-supplied supplementary module
  /// Tarwin admits to freestanding kernel code, and only its atomic symbols
  /// are assumed here: the Embedded Swift form lowers those without a runtime
  /// or a blocking primitive. A sleeping lock living in the same module would
  /// not inherit the assumption merely from the module name.
  public var isEmbeddedCoreLibrarySymbol: Bool {
    guard symbol.hasPrefix("$s") || symbol.hasPrefix("$e"), symbol.utf8.count > 2 else {
      return false
    }
    let utf8 = symbol.utf8
    let thirdIndex = utf8.index(utf8.startIndex, offsetBy: 2)
    let third = utf8[thirdIndex]
    if third == 0x73 || (third >= 0x41 && third <= 0x5A) { return true }
    return symbol.dropFirst(2).hasPrefix("15Synchronization") && symbol.contains("Atomic")
  }
}

public struct SILProgram {
  public private(set) var functions: [String: SILFunction] = [:]
  /// Definition order, so diagnostics are stable.
  public private(set) var order: [String] = []
  /// Requirement key (`Protocol.requirement`) to (conforming type, witness symbol).
  var witnesses: [String: [(type: String, symbol: String)]] = [:]
  /// Class method key (`Class.method`) to every implementation in a vtable.
  var classMethods: [String: [String]] = [:]
  /// Protocols declared in the analysed modules, and for each of their
  /// requirements (`Protocol.requirement`) whether it is `@AnyContext`.
  var protocols: Set<String> = []
  var requirements: [String: Bool] = [:]
  /// Stored-instance-field order of each struct declared in the analysed
  /// modules. SIL `struct` construction is positional in exactly this order;
  /// keeping it is what lets a `struct_extract` select the field it names
  /// rather than treating every multi-field aggregate as opaque.
  var structFields: [String: [String]] = [:]

  public init() {}

  /// Merge one module's SIL. A definition replaces a declaration of the
  /// same symbol seen in another module; attributes of both are kept.
  public mutating func add(sil text: String) {
    var parser = SILParser(text: text)
    parser.run()
    for function in parser.functions {
      if var existing = functions[function.symbol] {
        if function.hasBody && !existing.hasBody {
          var merged = function
          for value in existing.semantics where !merged.semantics.contains(value) {
            merged.semantics.append(value)
          }
          functions[function.symbol] = merged
        } else {
          for value in function.semantics where !existing.semantics.contains(value) {
            existing.semantics.append(value)
          }
          functions[function.symbol] = existing
        }
      } else {
        functions[function.symbol] = function
        order.append(function.symbol)
      }
    }
    for (key, entries) in parser.witnesses { witnesses[key, default: []] += entries }
    for (key, entries) in parser.classMethods { classMethods[key, default: []] += entries }
    protocols.formUnion(parser.protocols)
    // Overloads share a name in a requirement key's base; the name is
    // `@AnyContext` only when each of them is.
    for (key, value) in parser.requirements {
      requirements[key] = (requirements[key] ?? true) && value
    }
    for (type, fields) in parser.structFields {
      if let existing = structFields[type], existing != fields {
        // Duplicate declarations are expected when a module is parsed more
        // than once, but differing field order cannot both be exact. Keep an
        // empty record as fail-closed ambiguity evidence rather than letting
        // the later module silently launder provenance through the wrong
        // field position.
        structFields[type] = []
      } else if structFields[type] == nil {
        structFields[type] = fields
      }
    }
  }
}

/// Byte-level helpers: SIL is ASCII apart from names, and a module's SIL
/// runs to millions of lines, so nothing here builds intermediate strings
/// until a match is certain.
struct Line {
  let bytes: ArraySlice<UInt8>

  var isEmpty: Bool { bytes.isEmpty }

  func hasPrefix(_ prefix: StaticString) -> Bool {
    prefix.withUTF8Buffer { buffer in
      guard bytes.count >= buffer.count else { return false }
      var index = bytes.startIndex
      for byte in buffer {
        if bytes[index] != byte { return false }
        index += 1
      }
      return true
    }
  }

  func hasSuffix(_ suffix: StaticString) -> Bool {
    suffix.withUTF8Buffer { buffer in
      guard bytes.count >= buffer.count else { return false }
      var index = bytes.endIndex - buffer.count
      for byte in buffer {
        if bytes[index] != byte { return false }
        index += 1
      }
      return true
    }
  }

  /// First index at or after `start` where `needle` begins.
  func find(_ needle: StaticString, from start: Int? = nil) -> Int? {
    needle.withUTF8Buffer { buffer in
      let count = buffer.count
      var index = start ?? bytes.startIndex
      guard count > 0 else { return index }
      let first = buffer[0]
      while index + count <= bytes.endIndex {
        if bytes[index] == first {
          var matched = true
          var offset = 1
          while offset < count {
            if bytes[index + offset] != buffer[offset] {
              matched = false
              break
            }
            offset += 1
          }
          if matched { return index }
        }
        index += 1
      }
      return nil
    }
  }

  func string(_ range: Range<Int>) -> String {
    String(decoding: bytes[range], as: UTF8.self)
  }

  func dropping(_ count: Int) -> Line {
    Line(bytes: bytes[(bytes.startIndex + count)...])
  }

  var trimmed: Line {
    var slice = bytes
    while let first = slice.first, first == 0x20 || first == 0x09 { slice = slice.dropFirst() }
    while let last = slice.last, last == 0x20 || last == 0x09 || last == 0x0D {
      slice = slice.dropLast()
    }
    return Line(bytes: slice)
  }
}

func isIdentifierByte(_ byte: UInt8) -> Bool {
  (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
    || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || byte >= 0x80
}

struct SILParser {
  let bytes: [UInt8]
  var functions: [SILFunction] = []
  var witnesses: [String: [(type: String, symbol: String)]] = [:]
  var classMethods: [String: [String]] = [:]
  var protocols: Set<String> = []
  var requirements: [String: Bool] = [:]
  var structFields: [String: [String]] = [:]

  init(text: String) { bytes = Array(text.utf8) }

  mutating func run() {
    var lines: [Line] = []
    var start = 0
    for index in bytes.indices where bytes[index] == 0x0A {
      lines.append(Line(bytes: bytes[start..<index]))
      start = index + 1
    }
    if start < bytes.count { lines.append(Line(bytes: bytes[start...])) }

    collectStructDeclarations(lines)

    var index = 0
    // The demangled name is the `//` line two above a `sil` line (an
    // `// Isolation:` line sits between them).
    var pendingName: Line?
    while index < lines.count {
      let line = lines[index]
      if line.hasPrefix("// ") {
        if !line.hasPrefix("// Isolation:") { pendingName = line.dropping(3) }
        index += 1
      } else if line.hasPrefix("sil ") {
        index = function(lines, at: index, nameLine: pendingName)
        pendingName = nil
      } else if let name = SILParser.protocolName(line) {
        index = protocolDeclaration(lines, at: index, name: name)
      } else if line.hasPrefix("sil_witness_table ") {
        index = witnessTable(lines, at: index)
      } else if line.hasPrefix("sil_vtable ") {
        index = vtable(lines, at: index)
      } else {
        if !line.isEmpty { pendingName = nil }
        index += 1
      }
    }
  }

  /// The decimal numeral at `start`, consuming every digit through `limit`.
  /// A value outside the host `Int` range is malformed input, not evidence:
  /// returning nil lets the caller treat the construct as unknown instead of
  /// trapping in the build tool or wrapping one SSA identity into another.
  static func decimalInteger(in line: Line, from start: Int, to limit: Int) -> (value: Int?, end: Int) {
    var value = 0
    var cursor = start
    var overflow = false
    while cursor < limit, line.bytes[cursor] >= 0x30, line.bytes[cursor] <= 0x39 {
      let digit = Int(line.bytes[cursor] - 0x30)
      let (multiplied, multiplicationOverflow) = value.multipliedReportingOverflow(by: 10)
      let (added, additionOverflow) = multiplied.addingReportingOverflow(digit)
      overflow = overflow || multiplicationOverflow || additionOverflow
      if !overflow { value = added }
      cursor += 1
    }
    return (overflow ? nil : value, cursor)
  }

  /// `loc "file":line:column` anywhere on a line. Compiler-generated
  /// positions (line 0) are not source positions.
  static func position(in line: Line) -> SourcePosition? {
    guard let marker = line.find("loc ") else { return nil }
    guard let open = line.find("\"", from: marker), let close = line.find("\":", from: open + 1)
    else { return nil }
    var cursor = close + 2
    func number() -> Int? {
      let parsed = decimalInteger(in: line, from: cursor, to: line.bytes.endIndex)
      guard parsed.end != cursor, let value = parsed.value else { return nil }
      cursor = parsed.end
      return value
    }
    guard let row = number(), cursor < line.bytes.endIndex, line.bytes[cursor] == 0x3A else {
      return nil
    }
    cursor += 1
    guard let column = number(), row > 0 else { return nil }
    return SourcePosition(file: line.string((open + 1)..<close), line: row, column: column)
  }

  private mutating func function(_ lines: [Line], at start: Int, nameLine: Line?) -> Int {
    let line = lines[start]
    guard let at = line.find(" @") else { return start + 1 }
    var symbolEnd = at + 2
    while symbolEnd < line.bytes.endIndex, line.bytes[symbolEnd] != 0x20 { symbolEnd += 1 }
    let symbol = line.string((at + 2)..<symbolEnd)

    var attributes: [String] = []
    var semantics: [String] = []
    var cursor = line.bytes.startIndex
    while let open = line.find("[", from: cursor), open < at {
      guard let close = line.find("]", from: open), close < at else { break }
      let attribute = line.string((open + 1)..<close)
      if attribute.hasPrefix("_semantics \"") {
        semantics.append(String(attribute.dropFirst(12).dropLast()))
      } else {
        attributes.append(attribute)
      }
      cursor = close + 1
    }

    var name = symbol
    var position: SourcePosition?
    if let nameLine {
      position = SILParser.position(in: nameLine)
      var end = nameLine.bytes.endIndex
      if let cut = nameLine.find(", loc ") {
        end = cut
      } else if let cut = nameLine.find(", scope ") {
        end = cut
      }
      name = nameLine.string(nameLine.bytes.startIndex..<end)
    }

    var result = SILFunction(
      symbol: symbol, name: name, attributes: attributes, semantics: semantics,
      position: position, hasBody: line.hasSuffix("{"))
    // Generic parameter names, to tell an archetype from a concrete type.
    if let colon = line.find(" : $", from: symbolEnd), let open = line.find("<", from: colon),
      let convention = line.find(") ", from: colon), open == convention + 2
    {
      var names: [String] = []
      var nameStart = open + 1
      var cursor = open + 1
      while cursor < line.bytes.endIndex {
        let byte = line.bytes[cursor]
        if byte == 0x2C || byte == 0x3E || byte == 0x20 {
          if cursor > nameStart { names.append(line.string(nameStart..<cursor)) }
          if byte != 0x2C { break }
          nameStart = cursor + 2
          cursor += 1
        }
        cursor += 1
      }
      result.genericParameters = names
    }
    guard result.hasBody else {
      functions.append(result)
      return start + 1
    }

    // SSA block parameters are the phi nodes of SIL. A closure selected on
    // two control-flow edges reaches the consumer as one of these parameters,
    // not as a memory load. Discover the function's labels and explicit
    // branch operands before the emitting pass, then solve those phi facts
    // with the same instruction interpreter used for ordinary SSA values.
    // The emitting pass stays linear; only the small subset of functions that
    // actually has explicit branch operands pays for the bounded fixed-point
    // probe, and that probe is linear for each iteration.
    var bodyEnd = start + 1
    while bodyEnd < lines.count, !lines[bodyEnd].hasPrefix("} // end sil function") {
      bodyEnd += 1
    }

    var entryValues: [Int: SILValue] = [:]
    var blockParameters: [String: [(id: Int, noEscape: Bool)]] = [:]
    var nonEntryParameterNoEscape: [Int: Bool] = [:]
    var seenFirstBlock = false
    for lineIndex in (start + 1)..<bodyEnd {
      let text = lines[lineIndex].trimmed
      guard text.hasPrefix("bb"), let label = SILParser.basicBlockLabel(in: text) else { continue }
      let parameters = SILParser.blockParameters(in: text)
      blockParameters[label] = parameters
      if seenFirstBlock {
        for parameter in parameters where parameter.id >= 0 {
          nonEntryParameterNoEscape[parameter.id] = parameter.noEscape
        }
      } else {
        result.entryParameters = parameters.map(\.id)
        for (position, parameter) in parameters.enumerated() where parameter.id >= 0 {
          var value = SILValue(origin: .parameter, noEscape: parameter.noEscape)
          value.isDeclaredNonEscapingParameter = parameter.noEscape
          value.parameterPositions = [position]
          value.provenanceID = parameter.id
          entryValues[parameter.id] = value
        }
        seenFirstBlock = true
      }
    }

    var branchInputs: [Int: [SILBranchInput]] = [:]
    for lineIndex in (start + 1)..<bodyEnd {
      let text = lines[lineIndex].trimmed
      if text.isEmpty || text.hasPrefix("//") || text.hasPrefix("bb") { continue }
      let opcode = SILParser.opcode(in: text)
      if opcode == "br" || opcode == "cond_br" {
        for destination in SILParser.branchDestinations(in: text) {
          guard let parameters = blockParameters[destination.label] else { continue }
          for (position, argument) in destination.arguments.enumerated() where position < parameters.count {
            branchInputs[parameters[position].id, default: []].append(.value(argument))
          }
        }
      } else if opcode == "switch_enum" {
        let commentStart = text.find(" // ") ?? text.bytes.endIndex
        var opcodeEnd = text.bytes.startIndex
        while opcodeEnd < commentStart, text.bytes[opcodeEnd] != 0x20 { opcodeEnd += 1 }
        let typeStart = text.find(" : $", from: opcodeEnd) ?? commentStart
        guard let source = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first else {
          continue
        }
        for destination in SILParser.enumPayloadDestinations(in: text) {
          guard let parameters = blockParameters[destination], !parameters.isEmpty else { continue }
          for (position, parameter) in parameters.enumerated() {
            branchInputs[parameter.id, default: []].append(
              .enumPayload(source: source, position: position, count: parameters.count))
          }
        }
      }
    }

    var solvedBlockParameters: [Int: SILValue] = [:]
    var solvedBlockMemory: [Int: SILMemoryLocation] = [:]
    if !branchInputs.isEmpty {
      for parameterID in branchInputs.keys {
        var bottom = SILValue(
          origin: .unknown, noEscape: nonEntryParameterNoEscape[parameterID] ?? false)
        bottom.possibleOrigins = []
        solvedBlockParameters[parameterID] = bottom
      }
      var unstable = false
      for _ in 0..<8 {
        var probeValues = entryValues
        for (id, value) in solvedBlockParameters { probeValues[id] = value }
        var probe = SILFunction(
          symbol: symbol, name: name, attributes: attributes, semantics: semantics,
          position: position, hasBody: true)
        var probeMemoryBases = solvedBlockMemory
        var probeMemoryContents: [SILMemoryLocation: SILMemoryContent] = [:]
        var probeBorrowTargets: [SILMemoryLocation: SILMemoryLocation] = [:]
        var probeConflictedBorrowTargets: Set<SILMemoryLocation> = []
        var probeInputMemory: [Int: [SILMemoryLocation?]] = [:]
        for lineIndex in (start + 1)..<bodyEnd {
          let text = lines[lineIndex].trimmed
          if text.isEmpty || text.hasPrefix("//") || text.hasPrefix("bb") { continue }
          let opcode = SILParser.opcode(in: text)
          // Address identity is edge evidence. Capture it where the branch
          // passes the argument: allocation aliases are lifetime state, so the
          // map left over after linearly interpreting later blocks is not
          // evidence about the state at this edge.
          if opcode == "br" || opcode == "cond_br" {
            for destination in SILParser.branchDestinations(in: text) {
              guard let parameters = blockParameters[destination.label] else { continue }
              for (position, argument) in destination.arguments.enumerated()
              where position < parameters.count {
                probeInputMemory[parameters[position].id, default: []].append(
                  probeMemoryBases[argument])
              }
            }
          } else if opcode == "switch_enum" {
            for destination in SILParser.enumPayloadDestinations(in: text) {
              guard let parameters = blockParameters[destination] else { continue }
              for parameter in parameters {
                probeInputMemory[parameter.id, default: []].append(nil)
              }
            }
          }
          instruction(
            text, into: &probe, values: &probeValues, memoryBases: &probeMemoryBases,
            memoryContents: &probeMemoryContents, borrowTargets: &probeBorrowTargets,
            conflictedBorrowTargets: &probeConflictedBorrowTargets, recordEvents: false)
        }

        unstable = false
        var nextMemory: [Int: SILMemoryLocation] = [:]
        for parameterID in branchInputs.keys.sorted() {
          var merged: SILValue?
          var exactMemory: SILMemoryLocation?
          var allInputsSameMemory = true
          let inputs = branchInputs[parameterID] ?? []
          let inputMemory = probeInputMemory[parameterID] ?? []
          for (inputIndex, branchInput) in inputs.enumerated() {
            let input: SILValue
            switch branchInput {
            case .value(let inputID):
              input = probeValues[inputID] ?? SILValue(origin: .unknown, noEscape: false)
            case .enumPayload(let sourceID, let position, let count):
              // An enum payload edge is value handoff, not an address phi.
              if let elements = probeValues[sourceID]?.elements, elements.count == 1 {
                let payload = elements[0]
                if count > 1 {
                  if let payloadElements = payload.elements, payloadElements.count == count {
                    input = payloadElements[position]
                  } else {
                    input = SILValue(origin: .unknown, noEscape: false)
                  }
                } else {
                  input = payload
                }
              } else {
                input = SILValue(origin: .unknown, noEscape: false)
              }
            }
            if inputMemory.count == inputs.count, inputIndex < inputMemory.count,
              let memory = inputMemory[inputIndex],
              exactMemory == nil || exactMemory == memory
            {
              exactMemory = memory
            } else {
              allInputsSameMemory = false
            }
            merged = merged.map { mergedSILBranchInput($0, input) } ?? input
          }
          if allInputsSameMemory, let exactMemory {
            nextMemory[parameterID] = exactMemory
          }
          var next = merged ?? SILValue(origin: .unknown, noEscape: false)
          next.noEscape = next.noEscape || (nonEntryParameterNoEscape[parameterID] ?? false)
          if next != solvedBlockParameters[parameterID] {
            solvedBlockParameters[parameterID] = next
            unstable = true
          }
        }
        if nextMemory != solvedBlockMemory {
          solvedBlockMemory = nextMemory
          unstable = true
        }
        if !unstable { break }
      }
      if unstable {
        // The lattice of possible origins is finite, so reaching the bound
        // means cyclic provenance did not stabilize. Keep every alternative
        // already found beside explicit opaque evidence rather than trusting
        // a partly solved cycle. Address identity is different: joining two
        // distinct cells must not invent aliases, so the memory facts already
        // proven exact remain the only ones used.
        for parameterID in branchInputs.keys.sorted() {
          guard let current = solvedBlockParameters[parameterID] else { continue }
          var opaque = SILValue(origin: .unknown, noEscape: current.noEscape)
          opaque.isFunctionValue = current.isFunctionValue
          solvedBlockParameters[parameterID] = mergedSILValue(opaque, current)
        }
      }
    }

    var values: [Int: SILValue] = [:]
    // Local memory is part of closure provenance. A non-escaping closure is
    // commonly formed once, stored in a stack slot and loaded at the call;
    // losing it there would silently exempt its body from the rule for a
    // closure handed to @AnyContext code. This is deliberately single-slot
    // dataflow: stores that may reach the same load form a bounded set of
    // provenance alternatives, and an address the parser cannot prove local
    // has no fact.
    var memoryBases: [Int: SILMemoryLocation] = [:]
    var memoryContents: [SILMemoryLocation: SILMemoryContent] = [:]
    /// The exact target each memory-resident `Builtin.Borrow` is initialized
    /// with. A conflicting second write is not a union the checker may choose
    /// between for address identity: unlike function-body provenance, taking
    /// the wrong address would be unsound, so the location moves into the
    /// conflict set and later dereference fails closed.
    var borrowTargets: [SILMemoryLocation: SILMemoryLocation] = [:]
    var conflictedBorrowTargets: Set<SILMemoryLocation> = []
    var index = start + 1
    var firstBlock = true
    var blockLabel: String?
    var blockStart = 0
    var blockSuccessors: [String] = []
    var blockExitsFunction = false
    var blockStopsWithoutReturn = false

    func closeBlock(end: Int) {
      guard let label = blockLabel else { return }
      result.basicBlocks.append(
        SILBasicBlock(
          label: label, eventRange: blockStart..<end, successors: blockSuccessors,
          exitsFunction: blockExitsFunction, stopsWithoutReturn: blockStopsWithoutReturn))
      blockLabel = nil
    }

    /// The terminator's successor labels reduced to the edges a compile-time
    /// exact discriminant can actually take. Exactness is SSA-construction
    /// evidence: an integer or enum-case fact reaches the terminator only
    /// because every control-flow alternative the dataflow can see agrees on
    /// it, so the edges the fact contradicts carry no defined execution. An
    /// unknown discriminant, a malformed terminator and a case analysis that
    /// does not account for every referenced label all keep the conservative
    /// successor set rather than dropping control flow the proof cannot
    /// rule out.
    func feasibleSuccessors(of text: Line, opcode: String) -> [String] {
      let ranges = SILParser.basicBlockReferenceRanges(in: text)
      var all: [String] = []
      for reference in ranges where !all.contains(reference.label) { all.append(reference.label) }
      guard ranges.count >= 2 else { return all }

      // The first SSA operand of each of these terminators is its
      // discriminant: it precedes every label and every branch argument.
      func discriminantID() -> Int? {
        let commentStart = text.find(" // ") ?? text.bytes.endIndex
        var cursor = text.bytes.startIndex
        while cursor < commentStart, text.bytes[cursor] != 0x20 { cursor += 1 }
        while cursor < commentStart {
          if text.bytes[cursor] == 0x25 {
            let digitStart = cursor + 1
            let parsed = SILParser.decimalInteger(in: text, from: digitStart, to: commentStart)
            if parsed.end != digitStart { return parsed.value }
            cursor = parsed.end
          } else {
            cursor += 1
          }
        }
        return nil
      }

      switch opcode {
      case "cond_br":
        // The true edge is printed first. Correct SIL conditions are
        // one-bit, so an exact 1 or 0 is the whole truth of the branch; any
        // other exact integer is evidence the spelling was not understood
        // and keeps both edges.
        guard let id = discriminantID(), let integer = values[id]?.integerValue else { return all }
        if integer == 1 { return [ranges[0].label] }
        if integer == 0 { return [ranges[1].label] }
        return all
      case "switch_enum", "switch_enum_addr", "switch_value":
        guard let id = discriminantID() else { return all }
        let scrutinee: SILValue?
        if opcode == "switch_enum_addr" {
          guard let base = silMemoryBase(
            of: id, memoryBases: memoryBases, memoryContents: memoryContents)
          else { return all }
          scrutinee = silStoredValue(at: base, memoryContents: memoryContents)
        } else {
          scrutinee = values[id]
        }
        guard let scrutinee, scrutinee.integerValue != nil || scrutinee.enumCase != nil
        else { return all }
        let edges = SILParser.terminatorCaseEdges(in: text)
        // Trust the case analysis only when it accounts for every label the
        // terminator references: a partially parsed edge list must not drop
        // control flow merely because the exact discriminant names an edge
        // the parser did understand.
        guard !edges.isEmpty,
          ranges.allSatisfy({ reference in edges.contains(where: { $0.label == reference.label }) })
        else { return all }
        var defaultLabel: String?
        var matched: String?
        for edge in edges {
          guard let match = edge.match else {
            defaultLabel = edge.label
            continue
          }
          switch match {
          case .integer(let integer):
            if scrutinee.integerValue == integer { matched = edge.label }
          case .enumCase(let key):
            if scrutinee.enumCase == key { matched = edge.label }
          }
        }
        if let matched { return [matched] }
        // An exact case with no spelled alternative can only branch to the
        // default. Without one the terminator cannot be exhaustive for the
        // value the discriminant is known to carry, which is malformed input
        // rather than proof of anything: keep every edge.
        if let defaultLabel { return [defaultLabel] }
        return all
      default:
        return all
      }
    }

    while index < lines.count {
      let raw = lines[index]
      if raw.hasPrefix("} // end sil function") { break }
      let text = raw.trimmed
      index += 1
      if text.isEmpty || text.hasPrefix("//") { continue }
      if text.hasPrefix("bb") {
        closeBlock(end: result.events.count)
        blockLabel = SILParser.basicBlockLabel(in: text)
        blockStart = result.events.count
        blockSuccessors = []
        blockExitsFunction = false
        blockStopsWithoutReturn = false
        if SILParser.mentionsFloatingPoint(text) {
          result.events.append(.floatingPoint(position: result.position, terminator: false))
        }
        if firstBlock {
          for parameter in SILParser.blockParameters(in: text) where parameter.id >= 0 {
            if let entry = entryValues[parameter.id] {
              values[parameter.id] = entry
            } else {
              var value = SILValue(origin: .parameter, noEscape: parameter.noEscape)
              if let position = result.entryParameters.firstIndex(of: parameter.id) {
                value.parameterPositions = [position]
              }
              values[parameter.id] = value
            }
          }
          firstBlock = false
        } else {
          for parameter in SILParser.blockParameters(in: text) where parameter.id >= 0 {
            var value = solvedBlockParameters[parameter.id]
              ?? SILValue(origin: .unknown, noEscape: parameter.noEscape)
            value.noEscape = value.noEscape || parameter.noEscape
            values[parameter.id] = value
            if let memory = solvedBlockMemory[parameter.id] {
              memoryBases[parameter.id] = memory
            }
          }
        }
        continue
      }
      let opcode = SILParser.opcode(in: text)
      if SILParser.transfersControl(opcode) {
        // The dataflow facts at this point are the terminator's input state:
        // the terminator itself cannot define the discriminant it branches
        // on, so evaluating exactness before interpreting it loses nothing.
        blockSuccessors = feasibleSuccessors(of: text, opcode: opcode)
      }
      if opcode == "return" || opcode == "throw" {
        blockExitsFunction = true
      }
      if opcode == "unreachable" {
        blockStopsWithoutReturn = true
      }
      instruction(
        text, into: &result, values: &values, memoryBases: &memoryBases,
        memoryContents: &memoryContents, borrowTargets: &borrowTargets,
        conflictedBorrowTargets: &conflictedBorrowTargets)
    }
    closeBlock(end: result.events.count)
    functions.append(result)
    return index + 1
  }

  /// The opcode of an instruction, skipping an SSA result assignment.
  static func opcode(in line: Line) -> String {
    var cursor = line.bytes.startIndex
    if let equals = line.find(" = "),
      line.bytes[cursor] == 0x25 || line.bytes[cursor] == 0x28
    {
      cursor = equals + 3
    }
    var end = cursor
    while end < line.bytes.endIndex, line.bytes[end] != 0x20 { end += 1 }
    var opcode = line.string(cursor..<end)
    // Zero-operand terminators carry their debug location after a comma
    // without an intervening operand (`unreachable, loc ...`).
    if opcode.hasSuffix(",") { opcode.removeLast() }
    return opcode
  }

  /// The label of `bbN` or `bbN(parameters):`.
  static func basicBlockLabel(in line: Line) -> String? {
    guard line.hasPrefix("bb") else { return nil }
    var end = line.bytes.startIndex + 2
    while end < line.bytes.endIndex, isIdentifierByte(line.bytes[end]) { end += 1 }
    guard end > line.bytes.startIndex + 2 else { return nil }
    return line.string(line.bytes.startIndex..<end)
  }

  /// Whether the opcode is a terminator whose target labels matter to a
  /// control-flow proof. `try_apply` is both an application and such a
  /// terminator; the context checks consume its apply event while the
  /// control-flow checks consume its normal and error edges.
  static func transfersControl(_ opcode: String) -> Bool {
    switch opcode {
    case "br", "cond_br", "switch_enum", "switch_enum_addr", "switch_value",
      "dynamic_method_br", "checked_cast_br", "checked_cast_addr_br", "try_apply":
      return true
    default:
      return false
    }
  }

  /// Basic-block labels referenced by a terminator, in the order printed,
  /// together with their byte ranges. Labels in SIL are numeric `bbN` tokens;
  /// restricting the scan to that shape keeps type and identifier text from
  /// becoming control flow.
  static func basicBlockReferenceRanges(in line: Line) -> [(label: String, range: Range<Int>)] {
    var result: [(label: String, range: Range<Int>)] = []
    let end = line.find(" // ") ?? line.bytes.endIndex
    var cursor = line.bytes.startIndex
    while cursor + 2 < end {
      guard line.bytes[cursor] == 0x62, line.bytes[cursor + 1] == 0x62,
        line.bytes[cursor + 2] >= 0x30, line.bytes[cursor + 2] <= 0x39
      else {
        cursor += 1
        continue
      }
      if cursor > line.bytes.startIndex {
        let before = line.bytes[cursor - 1]
        if isIdentifierByte(before) || before == 0x25 || before == 0x24 {
          cursor += 1
          continue
        }
      }
      var targetEnd = cursor + 2
      while targetEnd < end, line.bytes[targetEnd] >= 0x30, line.bytes[targetEnd] <= 0x39 {
        targetEnd += 1
      }
      if targetEnd < end, isIdentifierByte(line.bytes[targetEnd]) {
        cursor = targetEnd + 1
        continue
      }
      result.append((label: line.string(cursor..<targetEnd), range: cursor..<targetEnd))
      cursor = targetEnd
    }
    return result
  }

  /// Distinct basic-block labels referenced by a terminator, in the order printed.
  static func basicBlockReferences(in line: Line) -> [String] {
    var result: [String] = []
    for reference in basicBlockReferenceRanges(in: line) where !result.contains(reference.label) {
      result.append(reference.label)
    }
    return result
  }

  /// Explicit destination operands of a `br` or `cond_br`. SIL prints the
  /// operand vector immediately after its destination label, for example
  /// `br bb2(%4 : $T)`. Parentheses inside a parameter type are balanced;
  /// SSA identifiers are the only percent-number tokens in that vector.
  static func branchDestinations(in line: Line) -> [(label: String, arguments: [Int])] {
    basicBlockReferenceRanges(in: line).map { reference in
      var cursor = reference.range.upperBound
      while cursor < line.bytes.endIndex, line.bytes[cursor] == 0x20 { cursor += 1 }
      guard cursor < line.bytes.endIndex, line.bytes[cursor] == 0x28 else {
        return (label: reference.label, arguments: [])
      }
      let argumentsStart = cursor
      var depth = 0
      var end = cursor
      while end < line.bytes.endIndex {
        if line.bytes[end] == 0x28 {
          depth += 1
        } else if line.bytes[end] == 0x29 {
          depth -= 1
          if depth == 0 {
            end += 1
            break
          }
        }
        end += 1
      }
      return (
        label: reference.label,
        arguments: SILParser.valueIDs(in: line, from: argumentsStart, to: end)
      )
    }
  }

  /// Destinations of `switch_enum` cases that can carry the enum payload.
  /// A `default` edge carries no destructured payload; ordinary case edges do.
  /// Whether a particular case has a payload is decided by the destination
  /// block's own parameter list, which the caller knows from the printed SIL.
  static func enumPayloadDestinations(in line: Line) -> [String] {
    var result: [String] = []
    for reference in basicBlockReferenceRanges(in: line) {
      var end = reference.range.lowerBound
      while end > line.bytes.startIndex,
        line.bytes[end - 1] == 0x20 || line.bytes[end - 1] == 0x09
      {
        end -= 1
      }
      var start = end
      while start > line.bytes.startIndex, isIdentifierByte(line.bytes[start - 1]) {
        start -= 1
      }
      guard line.string(start..<end) != "default" else { continue }
      result.append(reference.label)
    }
    return result
  }

  /// Every `%N` on the line from `start`, stopping at the trailing comment.
  static func valueIDs(in line: Line, from start: Int, to end: Int? = nil) -> [Int] {
    var ids: [Int] = []
    var cursor = start
    let limit = end ?? line.bytes.endIndex
    while cursor < limit {
      if line.bytes[cursor] == 0x25 {
        let digitStart = cursor + 1
        let parsed = decimalInteger(in: line, from: digitStart, to: limit)
        if parsed.end != digitStart { ids.append(parsed.value ?? -1) }
        cursor = parsed.end
      } else {
        cursor += 1
      }
    }
    return ids
  }

  /// Entry-block parameters and whether each one's own SIL type says that it
  /// cannot escape. Splitting on every comma would mistake commas inside a
  /// tuple or generic function type for parameter separators, so the scan
  /// carries the nesting depth of the type syntax. The closing parenthesis at
  /// zero depth is the end of the basic block's parameter list.
  static func blockParameters(in line: Line) -> [(id: Int, noEscape: Bool)] {
    guard let open = line.find("(") else { return [] }
    var result: [(id: Int, noEscape: Bool)] = []
    var cursor = open + 1
    while cursor < line.bytes.endIndex {
      while cursor < line.bytes.endIndex, line.bytes[cursor] == 0x20 { cursor += 1 }
      guard cursor < line.bytes.endIndex, line.bytes[cursor] == 0x25 else { break }
      let digitStart = cursor + 1
      let parsedID = decimalInteger(in: line, from: digitStart, to: line.bytes.endIndex)
      let cursorAfterID = parsedID.end
      guard cursorAfterID != digitStart else { break }
      let id = parsedID.value ?? -1

      var end = cursorAfterID
      var parentheses = 0
      var angles = 0
      var squares = 0
      while end < line.bytes.endIndex {
        let byte = line.bytes[end]
        if byte == 0x2C, parentheses == 0, angles == 0, squares == 0 { break }
        if byte == 0x29 {
          if parentheses == 0 { break }
          parentheses -= 1
        } else if byte == 0x28 {
          parentheses += 1
        } else if byte == 0x3C {
          angles += 1
        } else if byte == 0x3E, angles > 0,
          end == line.bytes.startIndex || line.bytes[end - 1] != 0x2D
        {
          angles -= 1
        } else if byte == 0x5B {
          squares += 1
        } else if byte == 0x5D, squares > 0 {
          squares -= 1
        }
        end += 1
      }
      let typeText = line.string(cursorAfterID..<end)
      result.append((id: id, noEscape: typeText.contains("@noescape")))
      cursor = end
      guard cursor < line.bytes.endIndex, line.bytes[cursor] == 0x2C else { break }
      cursor += 1
    }
    return result
  }

  /// Whether the identifier at `start` is either unqualified or qualified by
  /// the standard-library module itself. A member or enum case reached through
  /// any other qualification merely shares the standard type's terminal name.
  static func isStandardTypeReference(in line: Line, at start: Int) -> Bool {
    guard start > line.bytes.startIndex else { return true }
    let preceding = line.bytes[start - 1]
    if preceding == 0x23 { return false }
    guard preceding == 0x2E else { return true }

    return isModuleQualifiedTypeReference(in: line, at: start, module: "Swift")
  }

  /// Whether the identifier at `start` is qualified by `module` at a type
  /// root rather than through a nested type or enum-case spelling.
  static func isModuleQualifiedTypeReference(
    in line: Line, at start: Int, module: String
  ) -> Bool {
    guard start > line.bytes.startIndex, line.bytes[start - 1] == 0x2E else { return false }
    let qualificationLength = module.utf8.count
    let qualificationStart = start - 1 - qualificationLength
    guard qualificationStart >= line.bytes.startIndex,
      line.string(qualificationStart..<(start - 1)) == module
    else { return false }
    guard qualificationStart > line.bytes.startIndex else { return true }
    let beforeQualification = line.bytes[qualificationStart - 1]
    return !isIdentifierByte(beforeQualification) && beforeQualification != 0x2E
      && beforeQualification != 0x23
  }

  /// Floating-point and vector types of Tarwin section 8.1 rule 2.
  static func mentionsFloatingPoint(_ line: Line) -> Bool {
    var cursor = line.bytes.startIndex
    let end = line.find(" // ") ?? line.bytes.endIndex
    while cursor < end {
      if line.bytes[cursor] == 0x22 {
        // Debug locations name source files and `string_literal` carries its
        // payload inline. Neither quotation is SIL type evidence, however much
        // its text resembles `Double` or a vector type.
        cursor += 1
        while cursor < end {
          if line.bytes[cursor] == 0x5C {
            cursor += 2
          } else if line.bytes[cursor] == 0x22 {
            cursor += 1
            break
          } else {
            cursor += 1
          }
        }
        continue
      }
      guard isIdentifierByte(line.bytes[cursor]) else {
        cursor += 1
        continue
      }
      let start = cursor
      while cursor < end, isIdentifierByte(line.bytes[cursor]) { cursor += 1 }
      let length = cursor - start
      guard length >= 4 else { continue }
      let first = line.bytes[start]
      guard first == 0x46 || first == 0x44 || first == 0x56 || first == 0x53 || first == 0x43
      else { continue }
      let word = line.string(start..<cursor)
      switch word {
      case "Float", "Double", "Float16", "Float32", "Float64", "Float80", "CGFloat":
        guard isStandardTypeReference(in: line, at: start) else { continue }
        return true
      default:
        if word.hasPrefix("FPIEEE"),
          isModuleQualifiedTypeReference(in: line, at: start, module: "Builtin")
        {
          return true
        }
        if [
          "SIMD2", "SIMD3", "SIMD4", "SIMD8", "SIMD16", "SIMD32", "SIMD64",
        ].contains(word), isStandardTypeReference(in: line, at: start)
        {
          return true
        }
        if isModuleQualifiedTypeReference(in: line, at: start, module: "Builtin"),
          SILParser.isBuiltinVectorTypeName(word)
        {
          return true
        }
      }
    }
    return false
  }

  /// Whether `word` has the compiler vector type shape `Vec<lanes>x<Type>`.
  /// The lane count is intentionally unbounded: the checker must recognize a
  /// wide vector as vector state rather than treating a multibyte decimal
  /// width as an ordinary scalar type. Malformed input is still SIL text the
  /// profile cannot prove scalar, so shape recognition stays conservative.
  static func isBuiltinVectorTypeName(_ word: String) -> Bool {
    let utf8 = Array(word.utf8)
    guard utf8.count > 5, utf8[0] == 0x56, utf8[1] == 0x65, utf8[2] == 0x63 else {
      return false
    }
    var cursor = 3
    let lanesStart = cursor
    while cursor < utf8.count, utf8[cursor] >= 0x30, utf8[cursor] <= 0x39 { cursor += 1 }
    guard cursor > lanesStart, cursor < utf8.count, utf8[cursor] == 0x78 else { return false }
    cursor += 1
    guard cursor < utf8.count else { return false }
    while cursor < utf8.count {
      guard isIdentifierByte(utf8[cursor]) else { return false }
      cursor += 1
    }
    return true
  }

  /// Parse an integer literal in the bounded source range. SIL uses Swift's
  /// integer literal spelling, including radix prefixes and underscores as
  /// digit separators; both are spelling rather than separate values. Values
  /// outside the host `Int` range and digits outside the spelled radix are
  /// not truncated into smaller layout facts: the instruction simply has no
  /// exact integer evidence.
  static func integerLiteral(in line: Line, range: Range<Int>) -> Int? {
    var cursor = range.lowerBound
    var negative = false
    if cursor < range.upperBound, line.bytes[cursor] == 0x2D {
      negative = true
      cursor += 1
    }
    var base = 10
    if cursor + 1 < range.upperBound, line.bytes[cursor] == 0x30 {
      let marker = line.bytes[cursor + 1]
      if marker == 0x78 || marker == 0x58 {
        base = 16
        cursor += 2
      } else if marker == 0x6F || marker == 0x4F {
        base = 8
        cursor += 2
      } else if marker == 0x62 || marker == 0x42 {
        base = 2
        cursor += 2
      }
    }
    var value = 0
    var any = false
    while cursor < range.upperBound {
      let byte = line.bytes[cursor]
      if byte == 0x5F {
        cursor += 1
        continue
      }
      let digit: Int
      if byte >= 0x30, byte <= 0x39 {
        digit = Int(byte - 0x30)
      } else if byte >= 0x61, byte <= 0x66 {
        digit = Int(byte - 0x61) + 10
      } else if byte >= 0x41, byte <= 0x46 {
        digit = Int(byte - 0x41) + 10
      } else {
        break
      }
      guard digit < base else { break }
      let (multiplied, multiplicationOverflow) = value.multipliedReportingOverflow(by: base)
      let (added, additionOverflow) = negative
        ? multiplied.subtractingReportingOverflow(digit)
        : multiplied.addingReportingOverflow(digit)
      guard !multiplicationOverflow, !additionOverflow else { return nil }
      value = added
      any = true
      cursor += 1
    }
    guard any, cursor == range.upperBound else { return nil }
    return value
  }

  /// The `bb` label spelled at `position` in a terminator line, or nil when
  /// the bytes there are not exactly a numeric block label.
  static func terminatorLabel(in line: Line, at position: Int) -> (label: String, end: Int)? {
    let commentStart = line.find(" // ") ?? line.bytes.endIndex
    guard position + 2 < commentStart, line.bytes[position] == 0x62,
      line.bytes[position + 1] == 0x62,
      line.bytes[position + 2] >= 0x30, line.bytes[position + 2] <= 0x39
    else { return nil }
    var end = position + 2
    while end < commentStart, line.bytes[end] >= 0x30, line.bytes[end] <= 0x39 { end += 1 }
    if end < commentStart, isIdentifierByte(line.bytes[end]) { return nil }
    return (line.string(position..<end), end)
  }

  /// The `case` and `default` edges of a `switch_enum`, `switch_enum_addr`
  /// or `switch_value` terminator, each paired with the basic-block label
  /// the edge branches to. Enum keys and integer literals are distinct
  /// evidence, exactly as in the SSA selection instructions; malformed
  /// alternatives simply do not appear in the result, and callers compare
  /// the coverage against the terminator's referenced labels before
  /// trusting any of it.
  static func terminatorCaseEdges(in line: Line) -> [(match: SILSelectionLiteral?, label: String)] {
    let commentStart = line.find(" // ") ?? line.bytes.endIndex
    var result: [(match: SILSelectionLiteral?, label: String)] = []
    var cursor = line.bytes.startIndex
    while cursor < commentStart, line.bytes[cursor] != 0x20 { cursor += 1 }
    while cursor < commentStart {
      let isCase = cursor + 4 < commentStart
        && line.string(cursor..<cursor + 4) == "case"
        && (cursor + 4 == commentStart || !isIdentifierByte(line.bytes[cursor + 4]))
        && (cursor == line.bytes.startIndex || !isIdentifierByte(line.bytes[cursor - 1]))
      let isDefault = !isCase && cursor + 7 < commentStart
        && line.string(cursor..<cursor + 7) == "default"
        && (cursor + 7 == commentStart || !isIdentifierByte(line.bytes[cursor + 7]))
        && (cursor == line.bytes.startIndex || !isIdentifierByte(line.bytes[cursor - 1]))
      if isCase {
        cursor += 4
        while cursor < commentStart, line.bytes[cursor] == 0x20 { cursor += 1 }
        var match: SILSelectionLiteral?
        var keyEnd = cursor
        if cursor < commentStart, line.bytes[cursor] == 0x23 {
          let start = cursor + 1
          var end = start
          while end < commentStart,
            isIdentifierByte(line.bytes[end]) || line.bytes[end] == 0x2E
          {
            end += 1
          }
          if end > start, end < commentStart, line.bytes[end] == 0x21 {
            match = .enumCase(line.string(start..<end))
          }
          keyEnd = end
        } else {
          var end = cursor
          while end < commentStart, line.bytes[end] != 0x3A, line.bytes[end] != 0x20 {
            end += 1
          }
          if let integer = integerLiteral(in: line, range: cursor..<end) {
            match = .integer(integer)
          }
          keyEnd = end
        }
        guard let match else {
          cursor += 1
          continue
        }
        cursor = keyEnd
        // The label follows the alternative's colon. A comma first means the
        // spelling was not understood; abandoning the alternative keeps the
        // caller's coverage check fail-closed rather than pairing the key
        // with a later edge's label.
        var malformed = false
        while cursor < commentStart, line.bytes[cursor] != 0x3A {
          if line.bytes[cursor] == 0x2C {
            malformed = true
            break
          }
          cursor += 1
        }
        guard !malformed, cursor < commentStart, line.bytes[cursor] == 0x3A else {
          if malformed { continue }
          break
        }
        cursor += 1
        while cursor < commentStart, line.bytes[cursor] == 0x20 { cursor += 1 }
        if let label = terminatorLabel(in: line, at: cursor) {
          result.append((match: match, label: label.label))
          cursor = label.end
        }
      } else if isDefault {
        cursor += 7
        while cursor < commentStart, line.bytes[cursor] == 0x20 { cursor += 1 }
        if let label = terminatorLabel(in: line, at: cursor) {
          result.append((match: nil, label: label.label))
          cursor = label.end
        }
      } else {
        cursor += 1
      }
    }
    return result
  }

  /// Opcodes whose use of a memory operand is either the local access the
  /// dataflow understands, control-flow handoff inside the same body or a
  /// non-escaping projection/debug use. Every other use of a local address
  /// invalidates the slot's provenance: the parser can no longer prove that
  /// nothing writes through the escaped address.
  static func isLocalMemoryAccessOpcode(_ opcode: String) -> Bool {
    switch opcode {
    case "alloc_stack", "alloc_box", "project_box", "store", "store_borrow", "assign", "load",
      "load_borrow", "copy_addr", "explicit_copy_addr", "br", "cond_br", "begin_access", "end_access",
      "begin_unpaired_access",
      "end_unpaired_access", "destroy_addr", "dealloc_stack", "unchecked_addr_cast",
      "copy_value", "begin_borrow", "end_borrow", "move_value", "mark_dependence",
      "explicit_copy_value", "borrowed", "debug_value", "debug_value_addr",
      "struct_element_addr", "tuple_element_addr", "index_addr", "tail_addr",
      "tuple_pack_element_addr", "vector_base_addr",
      "init_enum_data_addr", "inject_enum_addr", "unchecked_take_enum_data_addr",
      "unchecked_borrow_enum_data_addr", "unchecked_inplace_enum_data_addr",
      "select_enum", "select_enum_addr", "select_value", "switch_enum", "switch_enum_addr",
      "init_existential_addr", "open_existential_addr", "deinit_existential_addr",
      "init_existential_value", "open_existential_value", "deinit_existential_value",
      "init_existential_ref", "open_existential_ref",
      "alloc_existential_box", "project_existential_box", "open_existential_box",
      "open_existential_box_value", "dealloc_existential_box",
      "make_borrow", "dereference_borrow", "make_addr_borrow", "dereference_addr_borrow",
      "init_borrow_addr", "dereference_borrow_addr", "tuple_addr_constructor",
      "alloc_pack", "dealloc_pack", "pack_element_get", "pack_element_set",
      "scalar_pack_index", "pack_pack_index", "dynamic_pack_index",
      "mark_uninitialized", "extend_lifetime", "end_lifetime", "mark_dependence_addr",
      "is_unique", "begin_cow_mutation", "end_cow_mutation", "end_cow_mutation_addr",
      "bind_memory", "rebind_memory", "destroy_not_escaped_closure", "debug_step",
      "fix_lifetime", "ignored_use", "mark_unresolved_non_copyable_value",
      "copyable_to_moveonlywrapper", "copyable_to_moveonlywrapper_addr",
      "moveonlywrapper_to_copyable_addr", "moveonlywrapper_to_copyable",
      "drop_deinit", "dealloc_box":
      return true
    default:
      return false
    }
  }

  private func instruction(
    _ text: Line, into function: inout SILFunction, values: inout [Int: SILValue],
    memoryBases: inout [Int: SILMemoryLocation],
    memoryContents: inout [SILMemoryLocation: SILMemoryContent],
    borrowTargets: inout [SILMemoryLocation: SILMemoryLocation],
    conflictedBorrowTargets: inout Set<SILMemoryLocation>,
    recordEvents: Bool = true
  ) {
    // Result ids, then the opcode.
    var cursor = text.bytes.startIndex
    var results: [Int] = []
    if let equals = text.find(" = "),
      text.bytes[cursor] == 0x25 || text.bytes[cursor] == 0x28
    {
      results = SILParser.valueIDs(in: text, from: cursor, to: equals)
      cursor = equals + 3
    }
    var opcodeEnd = cursor
    while opcodeEnd < text.bytes.endIndex, text.bytes[opcodeEnd] != 0x20 { opcodeEnd += 1 }
    let opcode = text.string(cursor..<opcodeEnd)
    let isLiteral = opcode == "string_literal"
    let position = SILParser.position(in: text)
    if recordEvents, !isLiteral, SILParser.mentionsFloatingPoint(text) {
      function.events.append(
        .floatingPoint(
          position: position ?? function.position,
          terminator: opcode == "return" || opcode == "throw"))
    }
    let commentStart = isLiteral ? text.bytes.endIndex : (text.find(" // ") ?? text.bytes.endIndex)
    let typeStart = text.find(" : $", from: opcodeEnd) ?? commentStart

    func define(_ input: SILValue, for result: Int) {
      // Negative identities are overflow placeholders from malformed textual
      // input. They are deliberately never defined, so every use remains an
      // opaque unknown rather than aliasing another oversized numeral.
      guard result >= 0 else { return }
      var value = input
      value.provenanceID = result
      values[result] = value
    }
    func define(_ input: SILValue) {
      for id in results { define(input, for: id) }
    }
    /// The decimal positional index after the last comma of an extract
    /// instruction, or nil when the spelling is not the exact positional form.
    func trailingPositionalIndex() -> Int? {
      // `, loc` is debug information rather than another operand. Stop there:
      // tuple element types can themselves contain commas, but the last comma
      // before `loc` is the exact positional index separator.
      let end = text.find(", loc ", from: opcodeEnd) ?? commentStart
      var comma: Int?
      var cursor = opcodeEnd
      while cursor < end {
        if text.bytes[cursor] == 0x2C { comma = cursor }
        cursor += 1
      }
      guard let mark = comma else { return nil }
      cursor = mark + 1
      while cursor < end, text.bytes[cursor] == 0x20 { cursor += 1 }
      var value = 0
      var any = false
      while cursor < end, text.bytes[cursor] >= 0x30, text.bytes[cursor] <= 0x39 {
        let (multiplied, multiplicationOverflow) = value.multipliedReportingOverflow(by: 10)
        let (added, additionOverflow) = multiplied.addingReportingOverflow(
          Int(text.bytes[cursor] - 0x30))
        guard !multiplicationOverflow, !additionOverflow else { return nil }
        value = added
        cursor += 1
        any = true
      }
      guard any, cursor == end else { return nil }
      return value
    }
    /// Parse an integer literal in the bounded source range of this
    /// instruction; the shared byte-level parser carries the spelling rules.
    func integerLiteral(in range: Range<Int>) -> Int? {
      SILParser.integerLiteral(in: text, range: range)
    }

    /// The positive limit whose bit pattern means the same integer under the
    /// signed and unsigned reading of a builtin machine integer of `width`
    /// bits. Exactness deliberately stays inside this shared positive range:
    /// SIL integer types are signless at the builtin layer, while selection
    /// literals are written as mathematical integers, so admitting a value
    /// with the sign bit set could make one correct unsigned fact an incorrect
    /// signed fact elsewhere in the proof.
    func unambiguousPositiveLimit(width: Int) -> Int? {
      guard width > 0, width <= 64 else { return nil }
      if width >= 64 { return Int.max }
      return (1 << (width - 1)) - 1
    }

    /// The integer width suffix of a builtin named `<operation>_Int<N>`, or
    /// nil when the spelling is not exactly that operation and nothing else.
    func builtinWidth(_ name: String, operation: String) -> Int? {
      let prefix = operation + "_Int"
      guard name.hasPrefix(prefix) else { return nil }
      let digits = name.dropFirst(prefix.count)
      guard !digits.isEmpty, digits.allSatisfy(\.isNumber) else { return nil }
      return Int(digits)
    }

    /// Interpret the fixed-width integer builtins whose exact result is
    /// evidence for layout and selection. Unknown widths, overflow, division
    /// by zero and sign-bit ambiguity all produce no fact rather than a value
    /// that only one reading of the machine integer would justify.
    func exactBuiltinIntegerValue() -> SILValue? {
      guard opcode == "builtin" else { return nil }
      var cursor = opcodeEnd
      while cursor < commentStart, text.bytes[cursor] == 0x20 { cursor += 1 }
      guard cursor < commentStart, text.bytes[cursor] == 0x22 else { return nil }
      cursor += 1
      let nameStart = cursor
      while cursor < commentStart, text.bytes[cursor] != 0x22 { cursor += 1 }
      guard cursor < commentStart else { return nil }
      let name = text.string(nameStart..<cursor)

      cursor += 1
      while cursor < commentStart, text.bytes[cursor] == 0x20 { cursor += 1 }
      // Integer arithmetic builtins are not generic. A substitution list can
      // contain function-type parentheses, so treating its first parenthesis
      // as the operand list could parse type structure as dataflow; leave all
      // substituted builtins opaque instead.
      guard cursor < commentStart, text.bytes[cursor] == 0x28 else { return nil }
      var depth = 0
      var close = cursor
      while close < commentStart {
        if text.bytes[close] == 0x28 { depth += 1 }
        if text.bytes[close] == 0x29 {
          depth -= 1
          if depth == 0 { break }
        }
        close += 1
      }
      guard close < commentStart else { return nil }
      let operandIDs = SILParser.valueIDs(in: text, from: cursor, to: close)
      let operands = operandIDs.map { values[$0] ?? SILValue(origin: .unknown, noEscape: false) }

      func exactSmall(_ value: Int, width: Int) -> Int? {
        guard value >= 0, let limit = unambiguousPositiveLimit(width: width), value <= limit
        else { return nil }
        return value
      }
      func smallOperands(_ width: Int, count: Int) -> [Int]? {
        guard operands.count == count else { return nil }
        var result: [Int] = []
        for operand in operands {
          guard let integer = operand.integerValue, exactSmall(integer, width: width) != nil
          else { return nil }
          result.append(integer)
        }
        return result
      }
      func scalar(_ integer: Int) -> SILValue {
        var value = SILValue(origin: .unknown, noEscape: false)
        value.integerValue = integer
        return value
      }
      func binaryResult(
        operation: String, evaluate: (Int, Int, Int) -> Int?
      ) -> SILValue? {
        guard let width = builtinWidth(name, operation: operation),
          let operands = smallOperands(width, count: 2)
        else { return nil }
        guard let result = evaluate(operands[0], operands[1], width),
          let exact = exactSmall(result, width: width)
        else { return nil }
        return scalar(exact)
      }

      for arithmetic in ["add", "sub", "mul", "and", "or", "xor", "udiv", "urem", "sdiv", "srem", "shl", "lshr", "ashr"] {
        guard name.hasPrefix(arithmetic + "_Int") else { continue }
        return binaryResult(operation: arithmetic) { left, right, width in
          switch arithmetic {
          case "add":
            let (value, overflow) = left.addingReportingOverflow(right)
            return overflow ? nil : value
          case "sub":
            let (value, overflow) = left.subtractingReportingOverflow(right)
            return overflow ? nil : value
          case "mul":
            let (value, overflow) = left.multipliedReportingOverflow(by: right)
            return overflow ? nil : value
          case "and": return left & right
          case "or": return left | right
          case "xor": return left ^ right
          case "udiv", "sdiv": return right == 0 ? nil : left / right
          case "urem", "srem": return right == 0 ? nil : left % right
          case "shl":
            guard right >= 0, right < width, right < 63 else { return nil }
            let (value, overflow) = left.multipliedReportingOverflow(by: 1 << right)
            return overflow ? nil : value
          case "lshr", "ashr":
            guard right >= 0, right < width, right < 64 else { return nil }
            return right == 0 ? left : left >> right
          default: return nil
          }
        }
      }

      for comparison in ["cmp_eq", "cmp_ne", "cmp_slt", "cmp_sle", "cmp_sgt", "cmp_sge"] {
        guard let width = builtinWidth(name, operation: comparison) else { continue }
        guard operands.count == 2, let left = operands[0].integerValue,
          let right = operands[1].integerValue
        else { return nil }
        // Signed comparisons are exact for every value representable with the
        // mathematical spelling the parser preserved: negative literals are
        // already negative and positive literals must not use the sign bit.
        guard let limit = unambiguousPositiveLimit(width: width),
          left <= limit, right <= limit
        else { return nil }
        let signedMinimum = width == 64 ? Int.min : -(1 << (width - 1))
        guard left >= signedMinimum, right >= signedMinimum else { return nil }
        let answer: Bool
        switch comparison {
        case "cmp_eq": answer = left == right
        case "cmp_ne": answer = left != right
        case "cmp_slt": answer = left < right
        case "cmp_sle": answer = left <= right
        case "cmp_sgt": answer = left > right
        case "cmp_sge": answer = left >= right
        default: answer = false
        }
        return scalar(answer ? 1 : 0)
      }
      for comparison in ["cmp_ult", "cmp_ule", "cmp_ugt", "cmp_uge"] {
        guard let width = builtinWidth(name, operation: comparison) else { continue }
        guard width > 0, width <= 64, operands.count == 2, let left = operands[0].integerValue,
          let right = operands[1].integerValue, left >= 0, right >= 0
        else { return nil }
        let unsignedLimit = width >= 63 ? Int.max : (1 << width) - 1
        guard left <= unsignedLimit, right <= unsignedLimit else { return nil }
        let answer: Bool
        switch comparison {
        case "cmp_ult": answer = left < right
        case "cmp_ule": answer = left <= right
        case "cmp_ugt": answer = left > right
        case "cmp_uge": answer = left >= right
        default: answer = false
        }
        return scalar(answer ? 1 : 0)
      }

      for overflowing in [
        "sadd_with_overflow", "ssub_with_overflow", "smul_with_overflow",
        "uadd_with_overflow", "usub_with_overflow", "umul_with_overflow",
      ] {
        guard let width = builtinWidth(name, operation: overflowing),
          operands.count == 3, let leftOperand = operands[0].integerValue,
          let rightOperand = operands[1].integerValue,
          exactSmall(leftOperand, width: width) != nil,
          exactSmall(rightOperand, width: width) != nil
        else { continue }
        // The third operand is the builtin's overflow-checking control, not
        // another arithmetic input. The result tuple is a function of the
        // first two machine integers alone.
        let arithmeticOperands = [leftOperand, rightOperand]
        let operation = String(overflowing.dropFirst().prefix(3))
        let mathematical: Int?
        switch operation {
        case "add":
          let (value, overflow) = arithmeticOperands[0].addingReportingOverflow(arithmeticOperands[1])
          mathematical = overflow ? nil : value
        case "sub":
          let (value, overflow) = arithmeticOperands[0].subtractingReportingOverflow(arithmeticOperands[1])
          mathematical = overflow ? nil : value
        case "mul":
          let (value, overflow) = arithmeticOperands[0].multipliedReportingOverflow(by: arithmeticOperands[1])
          mathematical = overflow ? nil : value
        default: mathematical = nil
        }
        // The shared positive range is deliberately narrower than the unsigned
        // machine range. It is therefore proof of no overflow for either the
        // signed or unsigned spelling; outside it the checker keeps no fact
        // rather than reporting a width-dependent overflow bit incorrectly.
        guard let mathematical, exactSmall(mathematical, width: width) != nil else { return nil }
        var tuple = SILValue(origin: .unknown, noEscape: false)
        tuple.elements = [scalar(mathematical), scalar(0)]
        return tuple
      }

      for conversion in ["zext", "sext", "trunc", "zextOrBitCast", "sextOrBitCast", "truncOrBitCast"] {
        guard name.hasPrefix(conversion + "_Int") else { continue }
        let parts = name.split(separator: "_", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[1].hasPrefix("Int"), parts[2].hasPrefix("Int"),
          let sourceWidth = Int(parts[1].dropFirst(3)), let destinationWidth = Int(parts[2].dropFirst(3)),
          operands.count == 1, let input = operands[0].integerValue,
          exactSmall(input, width: sourceWidth) != nil
        else { return nil }
        guard destinationWidth > 0, destinationWidth <= 64 else { return nil }
        var result = input
        if conversion.hasPrefix("trunc") {
          let mask = destinationWidth >= 63 ? Int.max : (1 << destinationWidth) - 1
          result = input & mask
        }
        guard let exact = exactSmall(result, width: destinationWidth) else { return nil }
        return scalar(exact)
      }

      if let width = builtinWidth(name, operation: "assumeNonNegative"),
        operands.count == 1, let input = operands[0].integerValue,
        exactSmall(input, width: width) != nil
      {
        return scalar(input)
      }
      return nil
    }

    /// The mathematical integer carried by either a builtin scalar or the
    /// one stored `_value` element of a fixed-width core integer or `Bool`.
    /// High-level SIL applies core operators to the structs rather than to
    /// their representation scalars, so exactness has to look through that
    /// one representation layer without treating a multi-element aggregate
    /// as an integer.
    func exactMachineInteger(_ value: SILValue) -> Int? {
      if let integer = value.integerValue { return integer }
      guard let elements = value.elements, elements.count == 1 else { return nil }
      return exactMachineInteger(elements[0])
    }

    /// The exact truth value of a typed core `Bool`. `typedBoolValue` uses
    /// zero and one as the checker's mathematical boolean facts; noncanonical
    /// representation integers remain opaque instead of being coerced.
    func exactBooleanTruth(_ value: SILValue) -> Bool? {
      guard let integer = exactMachineInteger(value) else { return nil }
      switch integer {
      case 0: return false
      case 1: return true
      default: return nil
      }
    }

    /// Whether `integer` is a mathematical value of the fixed-width core
    /// type. Unlike the signless builtin facts above, a typed operator knows
    /// whether negative values are part of its input domain.
    func integerIsRepresentable(_ integer: Int, width: Int, signed: Bool) -> Bool {
      guard width > 0, width <= 64 else { return false }
      if signed {
        let minimum = width == 64 ? Int.min : -(1 << (width - 1))
        let maximum = width == 64 ? Int.max : (1 << (width - 1)) - 1
        return integer >= minimum && integer <= maximum
      }
      guard integer >= 0 else { return false }
      if width >= 63 { return true }
      return integer < (1 << width)
    }

    /// The low `width` bits set in one machine word. Every core integer
    /// width the checker recognizes is eight, sixteen, thirty-two or
    /// sixty-four bits, so the shift population of a masking shift is always
    /// `width - 1`.
    func fixedWidthMask(_ width: Int) -> UInt64 {
      width == 64 ? UInt64.max : (UInt64(1) << UInt64(width)) - 1
    }

    /// The two's-complement bit pattern of a representable fixed-width value.
    func integerBits(_ integer: Int, width: Int) -> UInt64 {
      UInt64(bitPattern: Int64(integer)) & fixedWidthMask(width)
    }

    /// The mathematical value of a fixed-width bit pattern, or nil when the
    /// positive unsigned integer is outside the host integer the checker uses
    /// as its exact arithmetic representation.
    func integerFromBits(_ bits: UInt64, width: Int, signed: Bool) -> Int? {
      if signed {
        if width == 64 { return Int(bitPattern: UInt(truncatingIfNeeded: bits)) }
        let sign = UInt64(1) << UInt64(width - 1)
        if bits & sign != 0 { return Int(bits) - (1 << width) }
        return Int(bits)
      }
      guard bits <= UInt64(Int.max) else { return nil }
      return Int(bits)
    }

    /// A high-level core integer whose one representation field carries the
    /// exact mathematical value. Keeping the value inside a one-element
    /// aggregate mirrors the compiler's `struct_extract` spelling of the
    /// stored property and preserves the distinction between the high-level
    /// type and a raw builtin machine integer.
    func typedIntegerValue(_ integer: Int) -> SILValue {
      var scalar = SILValue(origin: .unknown, noEscape: false)
      scalar.integerValue = integer
      var result = SILValue(origin: .unknown, noEscape: false)
      result.elements = [scalar]
      return result
    }

    /// A high-level `Bool` whose `_value` bit is exact.
    func typedBoolValue(_ answer: Bool) -> SILValue {
      var bit = SILValue(origin: .unknown, noEscape: false)
      bit.integerValue = answer ? 1 : 0
      var result = SILValue(origin: .unknown, noEscape: false)
      result.elements = [bit]
      return result
    }

    /// One fixed-width core integer type in either a concrete mangled symbol
    /// or the substituted type of a core protocol operation.
    struct CoreIntegerType {
      var name: String
      var initializer: String
      var prefix: String
      var arithmeticSuffix: String
      var comparisonSuffix: String
      var width: Int
      var signed: Bool
    }
    let coreIntegerTypes = [
      CoreIntegerType(
        name: "Int", initializer: "$sSi22_builtinIntegerLiteralSiBI_tcfC", prefix: "$sSi",
        arithmeticSuffix: "S2i_SitFZ", comparisonSuffix: "Si_SitFZ", width: 64, signed: true),
      CoreIntegerType(
        name: "UInt", initializer: "$sSu22_builtinIntegerLiteralSuBI_tcfC", prefix: "$sSu",
        arithmeticSuffix: "S2u_SutFZ", comparisonSuffix: "Su_SutFZ", width: 64, signed: false),
      CoreIntegerType(
        name: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC", prefix: "$ss4Int8V",
        arithmeticSuffix: "A2B_ABtFZ", comparisonSuffix: "AB_ABtFZ", width: 8, signed: true),
      CoreIntegerType(
        name: "Int16", initializer: "$ss5Int16V22_builtinIntegerLiteralABBI_tcfC", prefix: "$ss5Int16V",
        arithmeticSuffix: "A2B_ABtFZ", comparisonSuffix: "AB_ABtFZ", width: 16, signed: true),
      CoreIntegerType(
        name: "Int32", initializer: "$ss5Int32V22_builtinIntegerLiteralABBI_tcfC", prefix: "$ss5Int32V",
        arithmeticSuffix: "A2B_ABtFZ", comparisonSuffix: "AB_ABtFZ", width: 32, signed: true),
      CoreIntegerType(
        name: "Int64", initializer: "$ss5Int64V22_builtinIntegerLiteralABBI_tcfC", prefix: "$ss5Int64V",
        arithmeticSuffix: "A2B_ABtFZ", comparisonSuffix: "AB_ABtFZ", width: 64, signed: true),
      CoreIntegerType(
        name: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC", prefix: "$ss5UInt8V",
        arithmeticSuffix: "A2B_ABtFZ", comparisonSuffix: "AB_ABtFZ", width: 8, signed: false),
      CoreIntegerType(
        name: "UInt16", initializer: "$ss6UInt16V22_builtinIntegerLiteralABBI_tcfC", prefix: "$ss6UInt16V",
        arithmeticSuffix: "A2B_ABtFZ", comparisonSuffix: "AB_ABtFZ", width: 16, signed: false),
      CoreIntegerType(
        name: "UInt32", initializer: "$ss6UInt32V22_builtinIntegerLiteralABBI_tcfC", prefix: "$ss6UInt32V",
        arithmeticSuffix: "A2B_ABtFZ", comparisonSuffix: "AB_ABtFZ", width: 32, signed: false),
      CoreIntegerType(
        name: "UInt64", initializer: "$ss6UInt64V22_builtinIntegerLiteralABBI_tcfC", prefix: "$ss6UInt64V",
        arithmeticSuffix: "A2B_ABtFZ", comparisonSuffix: "AB_ABtFZ", width: 64, signed: false),
    ]

    /// The type description for a simple substituted core integer type name.
    func coreIntegerType(named name: String) -> CoreIntegerType? {
      for type in coreIntegerTypes where type.name == name { return type }
      return nil
    }

    /// The bit pattern of a fixed-width left shift. A nonnegative regular
    /// shift at or beyond the type width shifts every bit out; a masking
    /// shift never reaches this helper with such an amount because its amount
    /// was already reduced modulo the width.
    func leftShiftedBits(_ bits: UInt64, width: Int, amount: Int) -> UInt64 {
      guard amount < width else { return 0 }
      return (bits << UInt64(amount)) & fixedWidthMask(width)
    }

    /// The bit pattern of a fixed-width right shift. Signed shifts replicate
    /// the sign bit, including when the shift is wider than the type;
    /// unsigned shifts bring in zero bits.
    func rightShiftedBits(
      _ bits: UInt64, left: Int, width: Int, signed: Bool, amount: Int
    ) -> UInt64 {
      let sign = UInt64(1) << UInt64(width - 1)
      guard amount < width else {
        return signed && bits & sign != 0 ? fixedWidthMask(width) : 0
      }
      if signed { return integerBits(left >> amount, width: width) }
      return bits >> UInt64(amount)
    }

    /// The exact result of a core integer shift. Regular shifts reverse
    /// direction for a negative amount and saturate to the shifted-out value
    /// beyond the type width; masking shifts reduce the low bits of the
    /// amount modulo the width instead. Results whose positive unsigned value
    /// cannot be represented by the checker's host integer remain opaque.
    func exactShiftedInteger(
      left: Int, right: Int, width: Int, signed: Bool, shiftingLeft: Bool, masking: Bool,
      rightHasLeftType: Bool
    ) -> Int? {
      guard integerIsRepresentable(left, width: width, signed: signed),
        !rightHasLeftType || integerIsRepresentable(right, width: width, signed: signed)
      else { return nil }
      let amount: Int
      var directionIsLeft = shiftingLeft
      if masking {
        amount = Int(integerBits(right, width: width) & UInt64(width - 1))
      } else {
        if right < 0 {
          directionIsLeft.toggle()
          amount = right <= -width ? width : -right
        } else {
          amount = right
        }
      }
      let bits = integerBits(left, width: width)
      let resultBits = directionIsLeft
        ? leftShiftedBits(bits, width: width, amount: amount)
        : rightShiftedBits(bits, left: left, width: width, signed: signed, amount: amount)
      return integerFromBits(resultBits, width: width, signed: signed)
    }

    /// The exact modulo-width result of a core wrapping binary operation.
    func exactWrappingInteger(
      operation: String, left: Int, right: Int, width: Int, signed: Bool
    ) -> Int? {
      guard integerIsRepresentable(left, width: width, signed: signed),
        integerIsRepresentable(right, width: width, signed: signed)
      else { return nil }
      let leftBits = integerBits(left, width: width)
      let rightBits = integerBits(right, width: width)
      let mask = fixedWidthMask(width)
      let resultBits: UInt64
      switch operation {
      case "add": resultBits = (leftBits &+ rightBits) & mask
      case "subtract": resultBits = (leftBits &- rightBits) & mask
      case "multiply": resultBits = (leftBits &* rightBits) & mask
      default: return nil
      }
      return integerFromBits(resultBits, width: width, signed: signed)
    }

    /// The exact result of an ordinary core fixed-width arithmetic or bitwise
    /// operation on the normal, non-trapping control-flow edge. Arithmetic
    /// overflow, division by zero and the signed minimum divided by negative
    /// one are traps rather than normal results, so they carry no exact value;
    /// an unsigned result whose positive value the host integer cannot hold is
    /// likewise left opaque instead of being coerced through a sign bit.
    func exactOrdinaryInteger(
      operation: String, left: Int, right: Int, width: Int, signed: Bool
    ) -> Int? {
      guard integerIsRepresentable(left, width: width, signed: signed),
        integerIsRepresentable(right, width: width, signed: signed)
      else { return nil }
      let result: Int?
      switch operation {
      case "add":
        let (value, overflow) = left.addingReportingOverflow(right)
        result = overflow ? nil : value
      case "subtract":
        let (value, overflow) = left.subtractingReportingOverflow(right)
        result = overflow ? nil : value
      case "multiply":
        let (value, overflow) = left.multipliedReportingOverflow(by: right)
        result = overflow ? nil : value
      case "divide", "remainder":
        let signedMinimum = width == 64 ? Int.min : -(1 << (width - 1))
        guard right != 0, !(signed && left == signedMinimum && right == -1) else { return nil }
        result = operation == "divide" ? left / right : left % right
      case "and":
        result = integerFromBits(
          integerBits(left, width: width) & integerBits(right, width: width),
          width: width, signed: signed)
      case "or":
        result = integerFromBits(
          integerBits(left, width: width) | integerBits(right, width: width),
          width: width, signed: signed)
      case "xor":
        result = integerFromBits(
          integerBits(left, width: width) ^ integerBits(right, width: width),
          width: width, signed: signed)
      default:
        result = nil
      }
      guard let result, integerIsRepresentable(result, width: width, signed: signed)
      else { return nil }
      return result
    }

    /// The exact partial result and overflow flag of a core fixed-width
    /// reporting-overflow operation. Unlike the ordinary operators, these
    /// operations complete on overflow and division by zero: the partial value
    /// wraps or is the dividend in the undefined cases, while the Boolean edge
    /// is always exact when both inputs are exact. A partial unsigned value
    /// beyond the host integer remains opaque without making the flag opaque.
    func exactReportingOverflowInteger(
      operation: String, left: Int, right: Int, width: Int, signed: Bool
    ) -> (partial: Int?, overflow: Bool)? {
      guard width == 8 || width == 16 || width == 32 || width == 64,
        integerIsRepresentable(left, width: width, signed: signed),
        integerIsRepresentable(right, width: width, signed: signed)
      else { return nil }

      let mask = fixedWidthMask(width)
      let leftBits = integerBits(left, width: width)
      let rightBits = integerBits(right, width: width)
      let resultBits: UInt64
      let overflow: Bool
      switch operation {
      case "add", "subtract":
        resultBits = operation == "add"
          ? (leftBits &+ rightBits) & mask
          : (leftBits &- rightBits) & mask
        let sign = UInt64(1) << UInt64(width - 1)
        if signed {
          let leftNegative = leftBits & sign != 0
          let rightNegative = rightBits & sign != 0
          let resultNegative = resultBits & sign != 0
          overflow = operation == "add"
            ? leftNegative == rightNegative && resultNegative != leftNegative
            : leftNegative != rightNegative && resultNegative != leftNegative
        } else {
          overflow = operation == "add" ? resultBits < leftBits : leftBits < rightBits
        }
      case "multiply":
        resultBits = (leftBits &* rightBits) & mask
        if signed {
          if width == 64 {
            let product = Int64(left).multipliedFullWidth(by: Int64(right))
            let sign = UInt64(1) << 63
            let signExtension: Int64 = (product.low & sign) == 0 ? 0 : -1
            overflow = product.high != signExtension
          } else {
            // At most thirty-two input bits on each side keep the mathematical
            // product inside the host integer, so the target-width test below
            // is exact rather than itself wrapped.
            let product = left * right
            overflow = !integerIsRepresentable(product, width: width, signed: true)
          }
        } else if width == 64 {
          overflow = leftBits.multipliedFullWidth(by: rightBits).high != 0
        } else {
          // The narrower unsigned product likewise fits in one host word.
          overflow = leftBits * rightBits > mask
        }
      case "divide", "remainder":
        let minimum = width == 64 ? Int.min : -(1 << (width - 1))
        if right == 0 {
          // Both division and remainder report overflow for a zero divisor
          // and use the dividend as the undefined partial value.
          resultBits = leftBits
          overflow = true
        } else {
          let divisionOverflow = signed && left == minimum && right == -1
          overflow = divisionOverflow
          let partial: Int
          if operation == "divide" {
            partial = divisionOverflow ? left : left / right
          } else {
            partial = divisionOverflow ? 0 : left % right
          }
          resultBits = integerBits(partial, width: width)
        }
      default:
        return nil
      }
      return (integerFromBits(resultBits, width: width, signed: signed), overflow)
    }

    /// Interpret the direct, non-generic applications the compiler emits for
    /// literals, arithmetic and comparisons of the concrete fixed-width core
    /// integer types and for `Bool`. The mangled spellings are part of the
    /// core library ABI represented in textual SIL. Only results whose
    /// operands and result are representable mathematical integers become
    /// facts: a trapping overflow, division by zero, an out-of-domain
    /// unsigned subtraction, or a positive unsigned result beyond this
    /// checker's host representation remains opaque rather than silently
    /// choosing the wrong machine value.
    func exactCoreLibraryApplicationValue(calleeID: Int, arguments: [SILValue]) -> SILValue? {
      guard let directCallee = values[calleeID], case .function(let symbol) = directCallee.origin,
        symbol.contains("_builtinIntegerLiteral") || symbol.contains("_builtinBooleanLiteral")
          || symbol == "$sSb1nopyS2bFZ" || symbol.contains("oiy")
      else { return nil }

      // The Boolean literal initializer's one-bit input uses the all-ones
      // representation of true in compiler output. Other integers are not
      // canonical Boolean literal evidence and remain opaque malformed input.
      if symbol == "$sSb22_builtinBooleanLiteralSbBi1__tcfC" {
        guard arguments.count >= 1, let literal = exactMachineInteger(arguments[0])
        else { return nil }
        switch literal {
        case 0: return typedBoolValue(false)
        case -1: return typedBoolValue(true)
        default: return nil
        }
      }

      // Prefix Boolean negation and equality are concrete core operations.
      // Their operands are the checker's mathematical Boolean facts, not the
      // all-ones representation accepted by the literal initializer above.
      if symbol == "$sSb1nopyS2bFZ" {
        guard arguments.count >= 1, let input = exactBooleanTruth(arguments[0])
        else { return nil }
        return typedBoolValue(!input)
      }
      if symbol == "$sSb2eeoiyS2b_SbtFZ" {
        guard arguments.count >= 2, let left = exactBooleanTruth(arguments[0]),
          let right = exactBooleanTruth(arguments[1])
        else { return nil }
        return typedBoolValue(left == right)
      }

      for type in coreIntegerTypes {
        if symbol == type.initializer {
          guard arguments.count >= 1, let literal = exactMachineInteger(arguments[0]),
            integerIsRepresentable(literal, width: type.width, signed: type.signed)
          else { return nil }
          return typedIntegerValue(literal)
        }

        if symbol.hasPrefix(type.prefix), symbol.hasSuffix(type.comparisonSuffix),
          arguments.count >= 2, let left = exactMachineInteger(arguments[0]),
          let right = exactMachineInteger(arguments[1]),
          integerIsRepresentable(left, width: type.width, signed: type.signed),
          integerIsRepresentable(right, width: type.width, signed: type.signed)
        {
          let operation = symbol.dropFirst(type.prefix.count).dropLast(type.comparisonSuffix.count)
          let answer: Bool?
          switch operation {
          case "1loiySb": answer = left < right
          case "1goiySb": answer = left > right
          case "2leoiySb": answer = left <= right
          case "2geoiySb": answer = left >= right
          case "2eeoiySb": answer = left == right
          case "2neoiySb": answer = left != right
          default: answer = nil
          }
          if let answer { return typedBoolValue(answer) }
        }

        if symbol.hasPrefix(type.prefix), symbol.hasSuffix(type.arithmeticSuffix),
          arguments.count >= 2, let left = exactMachineInteger(arguments[0]),
          let right = exactMachineInteger(arguments[1]),
          integerIsRepresentable(left, width: type.width, signed: type.signed),
          integerIsRepresentable(right, width: type.width, signed: type.signed)
        {
          let operation = symbol.dropFirst(type.prefix.count).dropLast(type.arithmeticSuffix.count)
          let result: Int?
          switch operation {
          case "1poiy":
            let (value, overflow) = left.addingReportingOverflow(right)
            result = overflow ? nil : value
          case "1soiy":
            let (value, overflow) = left.subtractingReportingOverflow(right)
            result = overflow ? nil : value
          case "1moiy":
            let (value, overflow) = left.multipliedReportingOverflow(by: right)
            result = overflow ? nil : value
          case "1doiy", "1roiy":
            let signedMinimum = type.width == 64 ? Int.min : -(1 << (type.width - 1))
            guard right != 0, !(type.signed && left == signedMinimum && right == -1) else { return nil }
            result = operation == "1doiy" ? left / right : left % right
          case "1aoiy":
            result = integerFromBits(
              integerBits(left, width: type.width) & integerBits(right, width: type.width),
              width: type.width, signed: type.signed)
          case "1ooiy":
            result = integerFromBits(
              integerBits(left, width: type.width) | integerBits(right, width: type.width),
              width: type.width, signed: type.signed)
          case "1xoiy":
            result = integerFromBits(
              integerBits(left, width: type.width) ^ integerBits(right, width: type.width),
              width: type.width, signed: type.signed)
          case "3alloiy":
            result = exactShiftedInteger(
              left: left, right: right, width: type.width, signed: type.signed,
              shiftingLeft: true, masking: true, rightHasLeftType: true)
          case "3aggoiy":
            result = exactShiftedInteger(
              left: left, right: right, width: type.width, signed: type.signed,
              shiftingLeft: false, masking: true, rightHasLeftType: true)
          default:
            result = nil
          }
          guard let result,
            integerIsRepresentable(result, width: type.width, signed: type.signed)
          else { return nil }
          return typedIntegerValue(result)
        }
      }
      return nil
    }

    /// Whether the byte at `position` begins `word` inside this instruction.
    func spells(_ word: StaticString, at position: Int) -> Bool {
      word.withUTF8Buffer { buffer in
        guard position + buffer.count <= text.bytes.endIndex else { return false }
        for offset in 0..<buffer.count where text.bytes[position + offset] != buffer[offset] {
          return false
        }
        return true
      }
    }

    /// One SSA identifier at exactly `position`, not merely the next percent
    /// token somewhere later in the instruction.
    func percentID(at position: Int) -> (id: Int, end: Int)? {
      guard position < text.bytes.endIndex, text.bytes[position] == 0x25 else { return nil }
      var cursor = position + 1
      var value = 0
      var any = false
      while cursor < text.bytes.endIndex,
        text.bytes[cursor] >= 0x30, text.bytes[cursor] <= 0x39
      {
        let (multiplied, multiplicationOverflow) = value.multipliedReportingOverflow(by: 10)
        let (added, additionOverflow) = multiplied.addingReportingOverflow(
          Int(text.bytes[cursor] - 0x30))
        guard !multiplicationOverflow, !additionOverflow else { return nil }
        value = added
        any = true
        cursor += 1
      }
      return any ? (value, cursor) : nil
    }

    /// The `#Type.case` key of an enum construction or tag injection. The
    /// `!enumelt` suffix is implementation spelling rather than part of the
    /// identity used to correlate selection alternatives.
    func enumCaseKey() -> String? {
      guard let hash = text.find("#", from: opcodeEnd), hash < commentStart else { return nil }
      let start = hash + 1
      var end = start
      while end < commentStart,
        isIdentifierByte(text.bytes[end]) || text.bytes[end] == 0x2E
      {
        end += 1
      }
      guard end > start, end < commentStart, text.bytes[end] == 0x21 else { return nil }
      return text.string(start..<end)
    }

    /// The case and default alternatives of a selection instruction, with the
    /// SSA value each one selects. Enum keys and integer case literals are
    /// distinct evidence even where their spellings never overlap in correct
    /// SIL; keeping both lets exact Boolean/select-value input use the same
    /// proof path as a compiler-emitted enum selection.
    func selectionAlternatives() -> [(match: SILSelectionLiteral?, value: Int)] {
      var result: [(match: SILSelectionLiteral?, value: Int)] = []
      var cursor = opcodeEnd
      while cursor < commentStart {
        if spells("case", at: cursor), cursor + 4 < commentStart,
          text.bytes[cursor + 4] == 0x20
        {
          cursor += 4
          while cursor < commentStart, text.bytes[cursor] == 0x20 { cursor += 1 }
          var match: SILSelectionLiteral?
          if cursor < commentStart, text.bytes[cursor] == 0x23 {
            let start = cursor + 1
            var end = start
            while end < commentStart,
              isIdentifierByte(text.bytes[end]) || text.bytes[end] == 0x2E
            {
              end += 1
            }
            if end > start, end < commentStart, text.bytes[end] == 0x21 {
              match = .enumCase(text.string(start..<end))
            }
            cursor = end
          } else {
            var end = cursor
            while end < commentStart, text.bytes[end] != 0x3A { end += 1 }
            var literalStart = cursor
            var literalEnd = end
            while literalStart < literalEnd, text.bytes[literalStart] == 0x20 { literalStart += 1 }
            while literalEnd > literalStart, text.bytes[literalEnd - 1] == 0x20 { literalEnd -= 1 }
            if let integer = integerLiteral(in: literalStart..<literalEnd) {
              match = .integer(integer)
            }
            cursor = end
          }
          while cursor < commentStart, text.bytes[cursor] != 0x3A { cursor += 1 }
          guard cursor < commentStart else { break }
          cursor += 1
          while cursor < commentStart, text.bytes[cursor] == 0x20 { cursor += 1 }
          if let operand = percentID(at: cursor), let match {
            result.append((match: match, value: operand.id))
            cursor = operand.end
          }
        } else if spells("default", at: cursor), cursor + 7 < commentStart,
          text.bytes[cursor + 7] == 0x20
        {
          cursor += 7
          while cursor < commentStart, text.bytes[cursor] == 0x20 { cursor += 1 }
          if let operand = percentID(at: cursor) {
            result.append((match: nil, value: operand.id))
            cursor = operand.end
          }
        } else {
          cursor += 1
        }
      }
      return result
    }

    /// The alternative a selection must take when the scrutinee's compile-time
    /// enum case or integer value is exact. A covered exact case selects its
    /// case operand; otherwise a present default is the only edge. Unknown or
    /// malformed selection evidence returns nil and the caller keeps the
    /// conservative union of every alternative.
    func exactSelectionAlternative(
      scrutinee: SILValue?,
      alternatives: [(match: SILSelectionLiteral?, value: Int)]
    ) -> Int? {
      guard let scrutinee, !alternatives.isEmpty,
        scrutinee.integerValue != nil || scrutinee.enumCase != nil
      else { return nil }
      var defaultValue: Int?
      for alternative in alternatives {
        guard let match = alternative.match else {
          defaultValue = alternative.value
          continue
        }
        switch match {
        case .integer(let integer):
          if scrutinee.integerValue == integer { return alternative.value }
        case .enumCase(let key):
          if scrutinee.enumCase == key { return alternative.value }
        }
      }
      return defaultValue
    }

    /// Whether the pointee type spelled by a `load` is itself a noescape
    /// function type. The attribute may occur inside a tuple or struct pointee
    /// type without making the aggregate a function value, so this deliberately
    /// recognizes it only at the root immediately after `$*`.
    func loadedPointeeIsNoEscapeFunction() -> Bool {
      guard let marker = text.find(" : $*", from: opcodeEnd) else { return false }
      let typeStart = marker + 5
      return text.find("@noescape", from: typeStart) == typeStart
    }

    func operand() -> SILValue {
      guard let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first else {
        return SILValue(origin: .unknown, noEscape: false)
      }
      return values[id] ?? SILValue(origin: .unknown, noEscape: false)
    }
    /// The callee evidence one call-like instruction may execute. Applying a
    /// formed function value erases its direct origin for context discipline,
    /// while retaining that origin as indirect evidence for the closed-world
    /// recursion graph and keeping captures visible to the proof.
    func applicationCallee(_ calleeID: Int) -> SILValue {
      let callee = values[calleeID] ?? SILValue(origin: .unknown, noEscape: false)
      guard callee.isFunctionValue else { return callee }
      var indirect = SILValue(origin: .unknown, noEscape: callee.noEscape)
      indirect.isDeclaredNonEscapingParameter = callee.isDeclaredNonEscapingParameter
      indirect.indirectOrigin = callee.origin
      indirect.possibleOrigins = callee.possibleOrigins ?? [callee.origin]
      indirect.captures = callee.captures
      indirect.captureSuffixIsAmbiguous = callee.captureSuffixIsAmbiguous
      indirect.elements = callee.elements
      indirect.parameterPositions = callee.parameterPositions
      return indirect
    }

    func memoryBase(of id: Int) -> SILMemoryLocation? {
      silMemoryBase(of: id, memoryBases: memoryBases, memoryContents: memoryContents)
    }
    /// If this instruction's first operand is a local address, make every
    /// result an alias of the same slot. Access operations and address-carrying
    /// ownership operations share this path; value-carrying operations simply
    /// find no memory base and only use the ordinary SSA alias above.
    func propagateMemoryAlias() {
      guard let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      else { return }
      for result in results where result >= 0 { memoryBases[result] = base }
    }

    func storedValue(at base: SILMemoryLocation) -> SILValue? {
      silStoredValue(at: base, memoryContents: memoryContents)
    }

    func opaqueMemoryContent(_ existing: SILMemoryContent) -> SILMemoryContent {
      switch existing {
      case .uninitialized, .unknown:
        return .unknown
      case .value(let value):
        return .value(mergedSILValue(value, opaqueSILValue(matching: value)))
      }
    }

    func mergeOpaqueMemory(at location: SILMemoryLocation) {
      memoryContents[location] = opaqueMemoryContent(memoryContents[location] ?? .uninitialized)
    }

    /// Invalidate every exact fact in an allocation whose address escaped or
    /// whose storage can be written through a dynamic projection. The opaque
    /// write is always a possibility, but it is not proof that the old exact
    /// value is gone: control flow may bypass the write, or the write may
    /// choose a different element of the indexed storage. Positive origins
    /// therefore remain bounded alternatives beside the unknown one.
    func invalidateMemory(root: Int) {
      for location in Array(memoryContents.keys) where location.root == root {
        if let content = memoryContents[location] {
          memoryContents[location] = opaqueMemoryContent(content)
        }
      }
      // An escaped borrow cell may be reinitialized through the escape. Its
      // old target is never evidence again; because the dataflow does not
      // know whether a later explicit initialization dominates the opaque
      // one, the cell stays conflicted rather than choosing either side.
      for location in Array(borrowTargets.keys) where location.root == root {
        borrowTargets.removeValue(forKey: location)
        conflictedBorrowTargets.insert(location)
      }
    }

    /// Prepare a payload cell for an in-place enum or existential
    /// initialization. On the control-flow path that executes the instruction
    /// the cell becomes uninitialized; on a path that bypasses it an older
    /// payload may still be present. Preserve that older payload as an opaque
    /// alternative rather than overwriting it with unconditional
    /// uninitialized evidence. Truly fresh storage remains uninitialized, so
    /// the first exact payload store still reconstructs cleanly.
    func prepareUninitializedMemory(at location: SILMemoryLocation) {
      if let content = memoryContents[location] {
        if case .uninitialized = content {
          memoryContents[location] = .uninitialized
        } else {
          memoryContents[location] = opaqueMemoryContent(content)
        }
      } else if let stored = storedValue(at: location) {
        memoryContents[location] = opaqueMemoryContent(.value(stored))
      } else {
        memoryContents[location] = .uninitialized
      }
    }

    /// Remove borrow state whose storage was destroyed or deallocated. A
    /// later initialization of the same storage is a new borrow, so unlike an
    /// escape this does not leave permanent conflict evidence.
    func removeBorrowState(root: Int) {
      for location in Array(borrowTargets.keys) where location.root == root {
        borrowTargets.removeValue(forKey: location)
      }
      conflictedBorrowTargets = conflictedBorrowTargets.filter { $0.root != root }
    }

    /// Remove exactly the borrow cells overlapped by a destruction. Unlike
    /// deallocation of the whole allocation this keeps state for sibling
    /// projections of the same aggregate.
    func removeBorrowState(inside location: SILMemoryLocation) {
      for borrow in Array(borrowTargets.keys)
      where borrow.root == location.root && (location.contains(borrow) || borrow.contains(location))
      {
        borrowTargets.removeValue(forKey: borrow)
      }
      conflictedBorrowTargets = conflictedBorrowTargets.filter {
        $0.root != location.root || !(location.contains($0) || $0.contains(location))
      }
    }

    /// Mark borrow cells overwritten by a write the interpreter cannot copy
    /// exactly. The write may not dominate a later dereference, so even a
    /// known old target becomes conflict rather than being silently dropped.
    func conflictBorrowState(inside location: SILMemoryLocation) {
      for borrow in Array(borrowTargets.keys)
      where borrow.root == location.root && (location.contains(borrow) || borrow.contains(location))
      {
        borrowTargets.removeValue(forKey: borrow)
        conflictedBorrowTargets.insert(borrow)
      }
    }

    /// Record one initialization of a memory-resident borrow. Two different
    /// targets that may reach a dereference are not alternatives the checker
    /// may choose between: choosing the wrong address would invent aliasing
    /// evidence, so the cell becomes conflicted and fails closed.
    func writeBorrowTarget(_ target: SILMemoryLocation, to borrow: SILMemoryLocation) {
      if conflictedBorrowTargets.contains(borrow) { return }
      if let existing = borrowTargets[borrow], existing != target {
        borrowTargets.removeValue(forKey: borrow)
        conflictedBorrowTargets.insert(borrow)
      } else {
        borrowTargets[borrow] = target
      }
    }

    func projectedValue(_ value: SILValue, projection: [SILMemoryProjection]) -> SILValue? {
      silProjectedValue(value, projection: projection)
    }

    /// Merge a stored value and every exact aggregate element it carries into
    /// the corresponding memory locations. Element facts are stored eagerly so
    /// a later overwrite of the aggregate root cannot leave stale child
    /// provenance behind; the overwrite path below invalidates or replaces
    /// every overlapping child before this seeding runs.
    func seedMemory(at location: SILMemoryLocation, source: SILValue) {
      guard !location.isDynamic else { return }
      memoryContents[location] = mergedSILMemoryStore(
        memoryContents[location] ?? .uninitialized, source: source)
      if let elements = source.elements {
        for (index, element) in elements.enumerated() {
          seedMemory(at: location.projected(index), source: element)
        }
      }
    }

    /// Whether the exact value at `location` is supplied by the aggregate
    /// `source` stored at `root`. Such a child does not need separate opaque
    /// overwrite evidence: seeding merges the exact new value with any value
    /// that may reach the join from another control-flow path.
    func suppliedByAggregate(
      _ location: SILMemoryLocation, root: SILMemoryLocation, source: SILValue
    ) -> Bool {
      guard location.root == root.root, root.contains(location),
        location.projection.count > root.projection.count
      else { return false }
      let relative = Array(location.projection[root.projection.count...])
      return projectedValue(source, projection: relative) != nil
    }

    /// Merge one store into an exact location. Overlapping ancestors become
    /// conservative alternatives because their old whole-aggregate value is no
    /// longer necessarily the value in memory. Overlapping descendants are
    /// overwritten too; scalar stores make them opaque, while aggregate stores
    /// replace the exact positions their elements name.
    func storeMemory(_ source: SILValue, to destination: SILMemoryLocation) {
      // A store through a dynamically computed element address may overlap
      // any element of the allocation. It cannot seed the allocation root as
      // exact provenance: a different dynamic index may denote disjoint
      // storage, while the same textual root is only the base of the indexed
      // storage. Conservatively invalidate every exact slot and seed nothing.
      guard !destination.isDynamic else {
        invalidateMemory(root: destination.root)
        return
      }
      conflictBorrowState(inside: destination)
      for location in Array(memoryContents.keys)
      where location.root == destination.root && location != destination
        && (destination.contains(location) || location.contains(destination))
      {
        if destination.contains(location),
          suppliedByAggregate(location, root: destination, source: source)
        {
          continue
        }
        // A partial store into uninitialized aggregate storage does not give
        // the aggregate a defined unknown value: the unwritten parts are still
        // uninitialized. Keeping that fact distinct is what lets the later
        // completing store or enum-tag injection seed the aggregate exactly.
        // Once any value may be present, the overwrite is an opaque
        // alternative beside it because this store may not dominate the use.
        if memoryContents[location] != .uninitialized {
          mergeOpaqueMemory(at: location)
        }
      }
      seedMemory(at: destination, source: source)
    }

    /// Destroy only the addressed object. Exact projections keep sibling
    /// fields live; ancestors are overlapped by the destruction and therefore
    /// lose exact whole-aggregate provenance.
    ///
    /// The event stream does not prove that a destruction dominates a later
    /// reinitialization on every control-flow path. Positive provenance is
    /// therefore never retired by destruction: it becomes an opaque
    /// alternative, so a bypassing control-flow edge cannot launder the old
    /// value behind the exact value stored after the destroy. Uninitialized
    /// memory has no value that can survive on such an edge and remains
    /// uninitialized, keeping first construction of enums and existentials
    /// exact.
    func destroyMemory(at location: SILMemoryLocation) {
      // Destruction through a dynamic element projection may overlap any
      // element. It is not destruction of the allocation root, but no exact
      // fact anywhere in that indexed storage may survive unexamined.
      guard !location.isDynamic else {
        invalidateMemory(root: location.root)
        return
      }
      func destroyedContent(_ content: SILMemoryContent) -> SILMemoryContent {
        switch content {
        case .uninitialized:
          return .uninitialized
        case .value, .unknown:
          return opaqueMemoryContent(content)
        }
      }
      removeBorrowState(inside: location)
      for child in Array(memoryContents.keys)
      where child.root == location.root && child != location && location.contains(child)
      {
        if let content = memoryContents[child] {
          memoryContents[child] = destroyedContent(content)
        }
      }
      if let content = memoryContents[location] {
        memoryContents[location] = destroyedContent(content)
      }
      for ancestor in Array(memoryContents.keys)
      where ancestor.root == location.root && ancestor != location && ancestor.contains(location)
      {
        mergeOpaqueMemory(at: ancestor)
      }
    }

    /// Interpret the indirect core integer operations silgen emits for
    /// concrete fixed-width values. Protocol witnesses and protocol-extension
    /// operators use the generic indirect calling convention even when their
    /// substitution is concrete: the result is written to the first local
    /// address and the operands are read through the following addresses.
    /// Recognizing only the pure integer operations is important for memory
    /// soundness as well as exactness. These operations cannot capture or
    /// write through their input addresses, so the ordinary escape rule would
    /// be unnecessary conservative impairment; every other application keeps
    /// that fail-closed rule.
    func exactCoreIntegerMemoryApplication() -> (output: SILMemoryLocation, value: SILValue, result: SILValue?)? {
      guard opcode == "apply" || opcode == "try_apply" || opcode == "begin_apply" else { return nil }
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      guard let calleeID = ids.first, let callee = values[calleeID] else { return nil }

      // The argument list is the last parenthesized group before the type,
      // exactly as in the ordinary `apply` interpretation below.
      var open = typeStart
      while open > opcodeEnd, text.bytes[open - 1] != 0x28 { open -= 1 }
      let argumentIDs = SILParser.valueIDs(in: text, from: open, to: typeStart)
      guard argumentIDs.count >= 3, let output = memoryBase(of: argumentIDs[0]) else { return nil }

      func firstSubstitutionType() -> String? {
        guard let less = text.find("<", from: opcodeEnd), less < open else { return nil }
        let start = less + 1
        var end = start
        while end < open, isIdentifierByte(text.bytes[end]) || text.bytes[end] == 0x2E { end += 1 }
        guard end > start, end < open, text.bytes[end] == 0x2C || text.bytes[end] == 0x3E
        else { return nil }
        return text.string(start..<end)
      }

      func exactInput(_ position: Int) -> Int? {
        guard argumentIDs.count > position, let base = memoryBase(of: argumentIDs[position]),
          let stored = storedValue(at: base)
        else { return nil }
        return exactMachineInteger(stored)
      }

      var type: CoreIntegerType?
      var operation: String?
      if case .witness(let key, let typeName) = callee.origin,
        let witnessType = coreIntegerType(named: typeName)
      {
        type = witnessType
        switch key {
        case "AdditiveArithmetic.\"+\"": operation = "add"
        case "AdditiveArithmetic.\"-\"": operation = "subtract"
        case "Numeric.\"*\"": operation = "multiply"
        case "BinaryInteger.\"/\"": operation = "divide"
        case "BinaryInteger.\"%\"": operation = "remainder"
        case "BinaryInteger.\"&\"": operation = "and"
        case "BinaryInteger.\"|\"": operation = "or"
        case "BinaryInteger.\"^\"": operation = "xor"
        case "BinaryInteger.\"<<\"": operation = "shiftLeft"
        case "BinaryInteger.\">>\"": operation = "shiftRight"
        case "BinaryInteger.\"~\"": operation = "complement"
        case "SignedNumeric.\"-\"": operation = "negate"
        case "FixedWidthInteger.\"&*\"": operation = "wrappingMultiply"
        case "FixedWidthInteger.addingReportingOverflow": operation = "reportingAdd"
        case "FixedWidthInteger.subtractingReportingOverflow": operation = "reportingSubtract"
        case "FixedWidthInteger.multipliedReportingOverflow": operation = "reportingMultiply"
        case "FixedWidthInteger.dividedReportingOverflow": operation = "reportingDivide"
        case "FixedWidthInteger.remainderReportingOverflow": operation = "reportingRemainder"
        default: operation = nil
        }
      } else if case .function(let symbol) = callee.origin {
        let wrappingOperation: String?
        switch symbol {
        case "$ss17FixedWidthIntegerPsE2apoiyxx_xtFZ": wrappingOperation = "wrappingAdd"
        case "$ss17FixedWidthIntegerPsE2asoiyxx_xtFZ": wrappingOperation = "wrappingSubtract"
        case "$ss17FixedWidthIntegerPsE2amoiyxx_xtFZ": wrappingOperation = "wrappingMultiply"
        default: wrappingOperation = nil
        }
        if let wrappingOperation, let typeName = firstSubstitutionType(),
          let substitutedType = coreIntegerType(named: typeName)
        {
          type = substitutedType
          operation = wrappingOperation
        }
      }
      guard let type, let operation else { return nil }

      if operation.hasPrefix("reporting") {
        // Reporting-overflow methods are instance witnesses rather than static
        // operators: the indirect arguments are output, right operand and self,
        // with no trailing metatype. Their direct SSA result is the overflow
        // Boolean while the partial integer is written through the output
        // address.
        let arithmetic = String(operation.dropFirst("reporting".count)).lowercased()
        guard argumentIDs.count == 3, let right = exactInput(1), let left = exactInput(2),
          let report = exactReportingOverflowInteger(
            operation: arithmetic, left: left, right: right,
            width: type.width, signed: type.signed)
        else { return nil }
        let partial = report.partial.map { typedIntegerValue($0) }
          ?? SILValue(origin: .unknown, noEscape: false)
        return (output, partial, typedBoolValue(report.overflow))
      }

      let result: Int?
      switch operation {
      case "add", "subtract", "multiply", "divide", "remainder", "and", "or", "xor",
        "shiftLeft", "shiftRight", "wrappingAdd", "wrappingSubtract", "wrappingMultiply":
        guard argumentIDs.count == 4, let left = exactInput(1), let right = exactInput(2)
        else { return nil }
        switch operation {
        case "add", "subtract", "multiply", "divide", "remainder", "and", "or", "xor":
          result = exactOrdinaryInteger(
            operation: operation, left: left, right: right, width: type.width, signed: type.signed)
        case "shiftLeft":
          result = exactShiftedInteger(
            left: left, right: right, width: type.width, signed: type.signed,
            shiftingLeft: true, masking: false, rightHasLeftType: false)
        case "shiftRight":
          result = exactShiftedInteger(
            left: left, right: right, width: type.width, signed: type.signed,
            shiftingLeft: false, masking: false, rightHasLeftType: false)
        case "wrappingAdd":
          result = exactWrappingInteger(
            operation: "add", left: left, right: right, width: type.width, signed: type.signed)
        case "wrappingSubtract":
          result = exactWrappingInteger(
            operation: "subtract", left: left, right: right, width: type.width, signed: type.signed)
        default:
          result = exactWrappingInteger(
            operation: "multiply", left: left, right: right, width: type.width, signed: type.signed)
        }
      case "complement", "negate":
        guard argumentIDs.count == 3, let input = exactInput(1) else { return nil }
        if operation == "complement" {
          guard integerIsRepresentable(input, width: type.width, signed: type.signed)
          else { return nil }
          result = integerFromBits(
            ~integerBits(input, width: type.width) & fixedWidthMask(type.width),
            width: type.width, signed: type.signed)
        } else {
          guard type.signed, integerIsRepresentable(input, width: type.width, signed: true)
          else { return nil }
          let minimum = type.width == 64 ? Int.min : -(1 << (type.width - 1))
          guard input != minimum else { return nil }
          result = -input
        }
      default:
        result = nil
      }
      guard let result, integerIsRepresentable(result, width: type.width, signed: type.signed)
      else { return nil }
      return (output, typedIntegerValue(result), nil)
    }

    /// Interpret `Equatable` and `Comparable` operations for the core scalar
    /// types. Silgen passes the two operands by indirect guaranteed memory
    /// even though the Boolean result is returned directly. The concrete
    /// equality witness spelling is equality itself; the generic default `!=`
    /// extension is exactly its negation. Ordering witnesses are the ordinary
    /// strict or inclusive mathematical order of the fixed-width integer.
    /// These pure operations cannot write through or capture either input
    /// address. Recognition therefore has two parts: the recognized shape
    /// always preserves operand memory, while exact operands additionally
    /// produce an exact Boolean result.
    func exactCoreComparisonApplication() -> (recognized: Bool, value: SILValue?) {
      guard opcode == "apply" || opcode == "try_apply" || opcode == "begin_apply" else {
        return (false, nil)
      }
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      guard let calleeID = ids.first, let callee = values[calleeID] else { return (false, nil) }

      // The argument list is the last parenthesized group before the type,
      // exactly as in the ordinary `apply` interpretation below.
      var open = typeStart
      while open > opcodeEnd, text.bytes[open - 1] != 0x28 { open -= 1 }
      let argumentIDs = SILParser.valueIDs(in: text, from: open, to: typeStart)
      guard argumentIDs.count == 3 else { return (false, nil) }

      let typeName: String
      let operation: String
      let negated: Bool
      switch callee.origin {
      case .function(let symbol):
        guard symbol == "$sSQsE2neoiySbx_xtFZ" else { return (false, nil) }
        operation = "equal"
        negated = true
        guard let less = text.find("<", from: opcodeEnd), less < open else { return (false, nil) }
        let substitutionStart = less + 1
        var substitutionEnd = substitutionStart
        while substitutionEnd < open,
          isIdentifierByte(text.bytes[substitutionEnd]) || text.bytes[substitutionEnd] == 0x2E
        { substitutionEnd += 1 }
        guard substitutionEnd > substitutionStart, substitutionEnd < open,
          text.bytes[substitutionEnd] == 0x2C || text.bytes[substitutionEnd] == 0x3E
        else { return (false, nil) }
        typeName = text.string(substitutionStart..<substitutionEnd)
      case .witness(let key, let witnessType):
        negated = false
        switch key {
        case "Equatable.\"==\"": operation = "equal"
        case "Comparable.\"<\"": operation = "less"
        case "Comparable.\"<=\"": operation = "lessEqual"
        case "Comparable.\">\"": operation = "greater"
        case "Comparable.\">=\"": operation = "greaterEqual"
        default: return (false, nil)
        }
        typeName = witnessType
      default:
        return (false, nil)
      }
      let isBoolean = typeName == "Bool"
      guard (isBoolean && operation == "equal") || coreIntegerType(named: typeName) != nil
      else { return (false, nil) }

      func exactInput(_ position: Int) -> Int? {
        guard argumentIDs.count > position else { return nil }
        if let direct = values[argumentIDs[position]], let integer = exactMachineInteger(direct) {
          return integer
        }
        guard let base = memoryBase(of: argumentIDs[position]), let stored = storedValue(at: base)
        else { return nil }
        return exactMachineInteger(stored)
      }

      guard let leftInteger = exactInput(0), let rightInteger = exactInput(1)
      else { return (true, nil) }
      let answer: Bool
      if isBoolean {
        guard leftInteger == 0 || leftInteger == 1, rightInteger == 0 || rightInteger == 1
        else { return (true, nil) }
        answer = leftInteger == rightInteger
      } else {
        guard let type = coreIntegerType(named: typeName),
          integerIsRepresentable(leftInteger, width: type.width, signed: type.signed),
          integerIsRepresentable(rightInteger, width: type.width, signed: type.signed)
        else { return (true, nil) }
        switch operation {
        case "equal": answer = leftInteger == rightInteger
        case "less": answer = leftInteger < rightInteger
        case "lessEqual": answer = leftInteger <= rightInteger
        case "greater": answer = leftInteger > rightInteger
        default: answer = leftInteger >= rightInteger
        }
      }
      return (true, typedBoolValue(negated ? !answer : answer))
    }

    let exactIntegerMemoryApplication = exactCoreIntegerMemoryApplication()
    let exactComparisonApplication = exactCoreComparisonApplication()
    let preservesExactScalarMemoryApplication =
      exactIntegerMemoryApplication != nil || exactComparisonApplication.recognized

    // A local address passed anywhere the dataflow does not understand may be
    // stored elsewhere and written later. Conservatively forget every slot in
    // that allocation before interpreting this instruction. Reads and
    // projections in the whitelist cannot perform such a write by themselves.
    if !SILParser.isLocalMemoryAccessOpcode(opcode), !preservesExactScalarMemoryApplication {
      for id in SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart) {
        if let base = memoryBase(of: id) { invalidateMemory(root: base.root) }
      }
    }

    switch opcode {
    case "builtin":
      // Fixed-width integer builtins are the compiler's arithmetic spelling.
      // Preserving only results that are unambiguous as mathematical integers
      // lets exact layout indices and selection tags survive ordinary SIL
      // without pretending to know which later use is signed or unsigned.
      define(
        exactBuiltinIntegerValue() ?? SILValue(origin: .unknown, noEscape: false))
    case "integer_literal":
      var value = SILValue(origin: .unknown, noEscape: false)
      if let comma = text.find(",", from: opcodeEnd) {
        let end = text.find(", loc", from: comma + 1) ?? commentStart
        var start = comma + 1
        while start < end, text.bytes[start] == 0x20 { start += 1 }
        var literalEnd = end
        while literalEnd > start, text.bytes[literalEnd - 1] == 0x20 { literalEnd -= 1 }
        value.integerValue = integerLiteral(in: start..<literalEnd)
      }
      define(value)
    case "scalar_pack_index":
      // A scalar pack index is not an SSA operand: the component number is
      // spelled in the instruction itself. Preserving it is what makes the
      // pack projection below positional rather than dynamically opaque.
      var value = SILValue(origin: .unknown, noEscape: false)
      var start = opcodeEnd
      while start < commentStart, text.bytes[start] == 0x20 { start += 1 }
      var end = start
      while end < commentStart, text.bytes[end] != 0x20 { end += 1 }
      value.integerValue = integerLiteral(in: start..<end)
      define(value)
    case "pack_pack_index":
      // The first integer is the start of the pack slice and its SSA operand
      // is the index within that slice. When both are exact their sum is the
      // one structural component the projection denotes; dynamic input stays
      // opaque because unioning it with a static component would invent an
      // address identity.
      var value = SILValue(origin: .unknown, noEscape: false)
      var start = opcodeEnd
      while start < commentStart, text.bytes[start] == 0x20 { start += 1 }
      var end = start
      while end < commentStart, text.bytes[end] != 0x2C { end += 1 }
      var literalEnd = end
      while literalEnd > start, text.bytes[literalEnd - 1] == 0x20 { literalEnd -= 1 }
      let ids = SILParser.valueIDs(in: text, from: end, to: commentStart)
      if end < commentStart, let componentStart = integerLiteral(in: start..<literalEnd),
        componentStart >= 0, let sliceID = ids.first,
        let withinSlice = values[sliceID]?.integerValue, withinSlice >= 0
      {
        let (sum, overflow) = componentStart.addingReportingOverflow(withinSlice)
        if !overflow { value.integerValue = sum }
      }
      define(value)
    case "dynamic_pack_index":
      // The result denotes the pack component at the operand's runtime
      // position. When that position is compile-time exact the component is
      // exactly as static as a spelled scalar index; an out-of-range operand
      // is undefined rather than a different component, so the exact fact
      // needs no pack-width bound to be sound.
      var value = SILValue(origin: .unknown, noEscape: false)
      let operandEnd = text.find(", loc", from: opcodeEnd) ?? commentStart
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: operandEnd).first,
        let index = values[id]?.integerValue, index >= 0
      {
        value.integerValue = index
      }
      define(value)
    case "function_ref", "dynamic_function_ref", "prev_dynamic_function_ref":
      guard let at = text.find("@", from: opcodeEnd) else { return }
      var end = at + 1
      while end < text.bytes.endIndex, text.bytes[end] != 0x20 { end += 1 }
      let symbol = text.string((at + 1)..<end)
      define(SILValue(origin: .function(symbol), noEscape: false))
      if recordEvents {
        function.events.append(.reference(symbol: symbol, position: position))
      }
    case "witness_method":
      guard let dollar = text.find("$", from: opcodeEnd), let hash = text.find(", #", from: dollar),
        let keyEnd = text.find(" : ", from: hash)
      else { return }
      define(
        SILValue(
          origin: .witness(
            key: text.string((hash + 3)..<keyEnd), type: text.string((dollar + 1)..<hash)),
          noEscape: false))
    case "class_method", "super_method":
      guard let hash = text.find(", #", from: opcodeEnd), let keyEnd = text.find(" : ", from: hash)
      else { return }
      define(SILValue(origin: .classMethod(key: text.string((hash + 3)..<keyEnd)), noEscape: false))
    case "alloc_stack", "alloc_box", "alloc_existential_box", "alloc_pack":
      // A local cell starts uninitialized. Its key being present is what
      // makes the storage local; its unknown value is what keeps an early
      // load from acquiring provenance. For `alloc_box` and a boxed
      // existential the first result is the box reference rather than the
      // stored-value address, but treating it as an alias is deliberate: if
      // the reference escapes, the cell can be projected and written
      // elsewhere, so the escape rule must apply.
      for result in results where result >= 0 {
        let location = SILMemoryLocation(root: result)
        memoryBases[result] = location
        memoryContents[location] = .uninitialized
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "project_box":
      // A local box reference and the address projected from it denote the
      // same mutable cell. Uses of either one therefore participate in the
      // same escape invalidation and store/load provenance as a stack slot.
      propagateMemoryAlias()
      define(SILValue(origin: .unknown, noEscape: false))
    case "project_existential_box", "open_existential_box":
      // A boxed existential's payload is one exact child cell of the box.
      // The projection is dependent on the box reference, so it participates
      // in the same escape invalidation as the allocation itself.
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        let payload = base.projected(0)
        for result in results where result >= 0 { memoryBases[result] = payload }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "store", "store_borrow", "assign":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      if ids.count >= 2, let destination = memoryBase(of: ids[1]) {
        if let escaped = memoryBase(of: ids[0]) { invalidateMemory(root: escaped.root) }
        let source = values[ids[0]] ?? SILValue(origin: .unknown, noEscape: false)
        // A second store through another control-flow path may reach the same
        // later load. Merge the bounded provenance alternatives; an unknown in
        // either input remains fail-closed evidence rather than being forgotten.
        storeMemory(source, to: destination)
        if opcode == "store_borrow" {
          // `store_borrow` yields the borrowed destination address as its
          // result, and correct uses of the storage go through that result
          // rather than the allocation's original address.
          for result in results where result >= 0 { memoryBases[result] = destination }
        }
      }
    case "load", "load_borrow":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      var value = SILValue(origin: .unknown, noEscape: false)
      if let address = ids.first, let base = memoryBase(of: address),
        let stored = storedValue(at: base)
      {
        value = stored
      }
      if opcode == "load_borrow" {
        // A `value_hint` is not a heuristic: SIL states that the loaded value
        // is exactly that operand even when ownership or memory dataflow can
        // no longer prove the fact from the address. It therefore restores
        // exact provenance rather than forming another alternatives merge.
        let operandEnd = text.find(", loc", from: opcodeEnd) ?? commentStart
        let operands = SILParser.valueIDs(in: text, from: opcodeEnd, to: operandEnd)
        if operands.count >= 2, let hintID = operands.last,
          let hint = values[hintID], silValueHasProvenance(hint)
        {
          value = hint
        }
      }
      // Even when provenance is unknown, the loaded type still says whether
      // the value is non-escaping. Keeping that fact separate is what lets the
      // context check refuse a closure it cannot name instead of losing it.
      value.noEscape = value.noEscape || loadedPointeeIsNoEscapeFunction()
      define(value)
    case "copy_addr", "explicit_copy_addr":
      // `explicit_copy_addr` is the ownership-checking spelling of the same
      // memory copy; the move-only distinction does not change provenance.
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      if ids.count >= 2 {
        let source = memoryBase(of: ids[0])
        let destination = memoryBase(of: ids[1])
        if let destination {
          // Copying memory copies the whole addressed object, including exact
          // child slots. Snapshot the source facts first because overlapping
          // source and destination roots must not turn the copy into a mutation
          // of the array being copied. A source outside the local model or a
          // dynamic element projection is opaque memory and therefore
          // contributes an unknown alternative. A dynamic destination may
          // overlap any element of its allocation, so it is invalidation
          // evidence rather than exact copied provenance.
          let exactSource = source.flatMap { $0.isDynamic ? nil : $0 }
          if destination.isDynamic {
            invalidateMemory(root: destination.root)
          } else {
            let sourceFacts = exactSource.map { root in
              Array(memoryContents).filter { root.contains($0.key) }
            } ?? []
            switch exactSource.map({ memoryContents[$0] ?? .unknown }) ?? .unknown {
            case .value(let sourceValue):
              storeMemory(sourceValue, to: destination)
            case .uninitialized, .unknown:
              // A copy on one control-flow path does not erase a provenance-bearing
              // value that reaches the same join on another path. Keep that value
              // as an alternative beside the opaque copied bytes.
              mergeOpaqueMemory(at: destination)
            }
            if let exactSource {
              for (sourceLocation, content) in sourceFacts where sourceLocation != exactSource {
                var target = destination
                target.projection.append(
                  contentsOf: sourceLocation.projection.dropFirst(exactSource.projection.count))
                switch content {
                case .value(let copied):
                  seedMemory(at: target, source: copied)
                case .uninitialized, .unknown:
                  mergeOpaqueMemory(at: target)
                }
              }
            }
          }
        }
        // `[take]` is a move out of the source address. Even when the copy's
        // destination is outside the local model, the source no longer carries
        // its old exact contents after this instruction.
        if text.find("[take]", from: opcodeEnd) != nil, let source {
          destroyMemory(at: source)
        }
      }
    case "tuple_addr_constructor":
      // The memory form of positional tuple construction. Its operand vector
      // is the leaf explosion of the tuple type, so it is exact only when the
      // printed pointee type has the same number of top-level elements and no
      // element is itself tuple-shaped; otherwise operand positions cannot be
      // correlated without reimplementing tuple layout and the write remains
      // fail-closed evidence.
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      if let destinationID = ids.first, let destination = memoryBase(of: destinationID) {
        func tupleElementRanges() -> [Range<Int>]? {
          guard let marker = text.find("$*(", from: typeStart) else { return nil }
          let open = marker + 2
          var parentheses = 0
          var brackets = 0
          var angles = 0
          var elementStart = open + 1
          var ranges: [Range<Int>] = []
          var cursor = open
          var close: Int?
          while cursor < text.bytes.endIndex {
            let byte = text.bytes[cursor]
            if byte == 0x28 {
              parentheses += 1
            } else if byte == 0x29 {
              parentheses -= 1
              if parentheses == 0 {
                close = cursor
                break
              }
            } else if byte == 0x5B {
              brackets += 1
            } else if byte == 0x5D {
              brackets = max(0, brackets - 1)
            } else if byte == 0x3C {
              angles += 1
            } else if byte == 0x3E, cursor == 0 || text.bytes[cursor - 1] != 0x2D {
              angles = max(0, angles - 1)
            } else if byte == 0x2C, parentheses == 1, brackets == 0, angles == 0 {
              ranges.append(elementStart..<cursor)
              elementStart = cursor + 1
            }
            cursor += 1
          }
          guard let close else { return nil }
          var last = elementStart
          while last < close, text.bytes[last] == 0x20 { last += 1 }
          if last < close { ranges.append(elementStart..<close) }
          return ranges
        }
        func operandsInConstructor() -> [Int]? {
          guard let with = text.find(" with", from: typeStart),
            let open = text.find("(", from: with)
          else { return nil }
          var depth = 0
          var close = open
          while close < text.bytes.endIndex {
            if text.bytes[close] == 0x28 { depth += 1 }
            if text.bytes[close] == 0x29 {
              depth -= 1
              if depth == 0 { break }
            }
            close += 1
          }
          guard close < text.bytes.endIndex else { return nil }
          return SILParser.valueIDs(in: text, from: open, to: close)
        }
        var constructed: SILValue?
        if let ranges = tupleElementRanges(), let operands = operandsInConstructor(),
          ranges.count == operands.count
        {
          var flat = true
          for range in ranges {
            var start = range.lowerBound
            while start < range.upperBound, text.bytes[start] == 0x20 { start += 1 }
            // A tuple element label precedes its type. Other uses of `:` are
            // inside nested type punctuation, which this scan skips.
            var cursor = start
            var brackets = 0
            var angles = 0
            while cursor < range.upperBound {
              let byte = text.bytes[cursor]
              if byte == 0x5B { brackets += 1 }
              if byte == 0x5D { brackets = max(0, brackets - 1) }
              if byte == 0x3C { angles += 1 }
              if byte == 0x3E, cursor == 0 || text.bytes[cursor - 1] != 0x2D {
                angles = max(0, angles - 1)
              }
              if byte == 0x3A, brackets == 0, angles == 0 {
                start = cursor + 1
                while start < range.upperBound, text.bytes[start] == 0x20 { start += 1 }
                break
              }
              cursor += 1
            }
            if start < range.upperBound, text.bytes[start] == 0x28 { flat = false }
          }
          if flat {
            var aggregate = SILValue(origin: .unknown, noEscape: false)
            aggregate.elements = operands.map { operand in
              if let base = memoryBase(of: operand), let stored = storedValue(at: base) {
                return stored
              }
              return values[operand] ?? SILValue(origin: .unknown, noEscape: false)
            }
            constructed = aggregate
          }
        }
        storeMemory(
          constructed ?? SILValue(origin: .unknown, noEscape: false), to: destination)
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "tuple", "struct":
      // Positional aggregate construction. Scalar fields carry unknown
      // provenance; function-typed fields keep the exact SSA value written
      // there. The aggregate itself is deliberately not a function origin.
      var value = SILValue(origin: .unknown, noEscape: false)
      value.elements = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).map {
        values[$0] ?? SILValue(origin: .unknown, noEscape: false)
      }
      define(value)
    case "destructure_tuple", "destructure_struct":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      guard let sourceID = ids.first,
        let elements = values[sourceID]?.elements, elements.count == results.count
      else {
        define(SILValue(origin: .unknown, noEscape: false))
        return
      }
      for (result, element) in zip(results, elements) { define(element, for: result) }
    case "tuple_extract":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      var value = SILValue(origin: .unknown, noEscape: false)
      if let sourceID = ids.first, let index = trailingPositionalIndex(),
        let elements = values[sourceID]?.elements, index >= 0, index < elements.count
      {
        value = elements[index]
      }
      value.noEscape = value.noEscape || text.find("@noescape", from: opcodeEnd) != nil
      define(value)
    case "tuple_pack_extract":
      // The value form of a pack projection. Its index operand is exact when
      // it is a scalar pack index preserved by the dataflow. The extraction is
      // positional only for a flat tuple: in a nested tuple the pack index is
      // a leaf-explosion position rather than an immediate `elements` index,
      // and guessing that layout would invent provenance.
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      var value = SILValue(origin: .unknown, noEscape: false)
      if ids.count >= 2, let component = values[ids[0]]?.integerValue,
        let elements = values[ids[1]]?.elements, component >= 0, component < elements.count,
        elements.allSatisfy({ $0.elements == nil })
      {
        value = elements[component]
      }
      define(value)
    case "unchecked_enum_data":
      // The payload of an exactly constructed enum is already positional
      // provenance. A case-checked extraction selects that payload; it does
      // not union it with any other case or field.
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      var value = SILValue(origin: .unknown, noEscape: false)
      if let sourceID = ids.first, let elements = values[sourceID]?.elements,
        elements.count == 1
      {
        value = elements[0]
      }
      define(value)
    case "struct_extract":
      // `struct` construction operands are in stored-instance-field order.
      // The declaration prepass records that order, so a named extraction can
      // select exactly the element it denotes. Unknown or ambiguous nominal
      // layout remains opaque rather than guessing by operand order.
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      var value = SILValue(origin: .unknown, noEscape: false)
      if let sourceID = ids.first, let elements = values[sourceID]?.elements {
        if let field = structFieldIndex(in: text), field < elements.count {
          value = elements[field]
        } else if elements.count == 1 {
          // A one-field struct has only one value a field extraction can
          // denote even when the fragment omits the nominal declaration.
          value = elements[0]
        }
      }
      define(value)
    case "begin_access", "begin_unpaired_access", "unchecked_addr_cast", "struct_element_addr",
      "tuple_element_addr", "index_addr", "tail_addr", "tuple_pack_element_addr",
      "vector_base_addr":
      // Static element projections name exact child slots. A dynamically
      // computed index is not the allocation root and cannot be unioned with
      // it: two different dynamic indices may either alias or denote disjoint
      // elements. Such a projection carries only root identity, so a write
      // through it invalidates the allocation conservatively while a read
      // through it has no exact stored value.
      // `index_addr` interposes the base type before its index operand, so
      // the ordinary first-type boundary would hide the index. The other
      // projections place all SSA operands before that boundary.
      let operandScanEnd = opcode == "index_addr"
        ? (text.find(", loc", from: opcodeEnd) ?? commentStart) : typeStart
      let operands = SILParser.valueIDs(in: text, from: opcodeEnd, to: operandScanEnd)
      let operandPosition = opcode == "tuple_pack_element_addr" ? 1 : 0
      if operands.count > operandPosition, let base = memoryBase(of: operands[operandPosition]) {
        var target = base
        if opcode == "struct_element_addr" {
          if let field = structFieldIndex(in: text) {
            target = base.projected(field)
          } else {
            target = base.dynamicProjection()
          }
        } else if opcode == "tuple_element_addr" {
          if let field = trailingPositionalIndex() {
            target = base.projected(field)
          } else {
            target = base.dynamicProjection()
          }
        } else if opcode == "index_addr" {
          if operands.count >= 2, let element = values[operands[1]]?.integerValue {
            // `index_addr` is defined only for contiguous same-element storage,
            // so a literal builtin index is an exact positional child projection.
            target = base.projectedIndex(element)
          } else {
            target = base.dynamicProjection()
          }
        } else if opcode == "tuple_pack_element_addr" {
          if let index = operands.first, let component = values[index]?.integerValue {
            target = base.projectedPackComponent(component)
          } else {
            target = base.dynamicProjection()
          }
        } else if opcode == "tail_addr" || opcode == "vector_base_addr" {
          target = base.dynamicProjection()
        }
        for result in results where result >= 0 { memoryBases[result] = target }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "pack_element_get":
      // A scalar pack index names exactly one component. The projection kind
      // keeps that component distinct from indexed contiguous storage even
      // when their integer positions happen to compare equal. A dynamic index
      // cannot be unioned as an address identity; it carries only the root
      // invalidation identity and no exact contents.
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      if ids.count >= 2, let base = memoryBase(of: ids[1]) {
        var target = base.dynamicProjection()
        if let component = values[ids[0]]?.integerValue {
          target = base.projectedPackComponent(component)
        }
        for result in results where result >= 0 { memoryBases[result] = target }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "pack_element_set":
      // The operand order is value, pack index, pack. The first type begins
      // immediately after the value operand, so the ordinary type boundary
      // would hide the two later operands; scan to the debug location just as
      // the other multi-operand memory instructions do.
      let operandEnd = text.find(", loc", from: opcodeEnd) ?? commentStart
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: operandEnd)
      if ids.count >= 3, let base = memoryBase(of: ids[2]) {
        // SIL's first operand is the address of the value being placed in
        // the pack, not the value SSA node itself. Read through that address
        // when it is local; the instruction copies the pointed-to value and
        // does not make the source address itself escape. Foreign memory is
        // opaque and therefore contributes no provenance.
        var source = SILValue(origin: .unknown, noEscape: false)
        if let sourceAddress = memoryBase(of: ids[0]), let stored = storedValue(at: sourceAddress) {
          source = stored
        }
        if let component = values[ids[1]]?.integerValue {
          storeMemory(source, to: base.projectedPackComponent(component))
        } else {
          // A dynamic index writes one component the fragment cannot name.
          // That write may overlap any exact component but is not a write of
          // the pack root as one scalar value, so it invalidates the pack
          // without transferring the written value to the root.
          storeMemory(source, to: base.dynamicProjection())
        }
      }
    case "destroy_addr":
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        destroyMemory(at: base)
      }
    case "dealloc_stack", "dealloc_box", "dealloc_existential_box", "dealloc_pack":
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        removeBorrowState(root: base.root)
        for location in Array(memoryContents.keys) where location.root == base.root {
          memoryContents.removeValue(forKey: location)
        }
        for ssa in Array(memoryBases.keys)
        where memoryBases[ssa]?.root == base.root
        {
          memoryBases.removeValue(forKey: ssa)
        }
      }
    case "init_borrow_addr":
      // The indirect form of borrow formation stores a borrow of the target
      // address in the borrow cell. The target itself is only borrowed, not
      // written or escaped; the cell gets the exact target identity until a
      // conflicting write or an escape makes it unknowable.
      let operandEnd = text.find(", loc", from: opcodeEnd) ?? commentStart
      let operands = SILParser.valueIDs(in: text, from: opcodeEnd, to: operandEnd)
      if operands.count >= 2, let borrow = memoryBase(of: operands[0]) {
        if borrow.isDynamic {
          // The borrow cell itself is behind an indexed projection. Writing
          // it may overlap any element of its allocation, so no exact borrow
          // or value fact in that allocation survives.
          invalidateMemory(root: borrow.root)
        } else {
          // The borrow object itself carries no function-body provenance the
          // context proof can use; only its exact target identity matters.
          memoryContents[borrow] = .unknown
          if let target = memoryBase(of: operands[1]), !target.isDynamic {
            writeBorrowTarget(target, to: borrow)
          } else {
            // A foreign or dynamically computed target is an address the
            // checker cannot name exactly. Do not leave an older target in
            // place: this initialization may replace it on the paths that
            // reach a later dereference.
            borrowTargets.removeValue(forKey: borrow)
            conflictedBorrowTargets.insert(borrow)
          }
        }
      }
    case "dereference_borrow_addr":
      // This form reads the borrow indirectly from memory. Only one exact
      // target may be used: merging two possibilities as if either address
      // were provenance of the same slot would invent writes that neither
      // target necessarily receives.
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let borrow = memoryBase(of: id), !conflictedBorrowTargets.contains(borrow),
        let target = borrowTargets[borrow]
      {
        for result in results where result >= 0 { memoryBases[result] = target }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    // Ownership and borrow operations do not change what an SSA value is.
    // They are aliases, so a direct callee remains direct through them. When
    // they carry an address, they alias its local slot as well.
    // `mark_uninitialized` joins this family deliberately: it is how SIL
    // names the self storage of an initializer or a captured variable's box
    // before definite initialization, never a write through it. Treating the
    // use as an escape would destroy member provenance inside every
    // initializer the proof reads. The noncopyable-ownership markers and the
    // move-only wrapper conversions are the same kind of annotation: they
    // rename the value or the address for the ownership checker without
    // moving, copying or writing anything, and they appear around nearly
    // every noncopyable kernel primitive in compiled output.
    case "copy_value", "begin_borrow", "move_value", "mark_dependence", "explicit_copy_value",
      "borrowed", "mark_uninitialized", "mark_unresolved_non_copyable_value",
      "copyable_to_moveonlywrapper", "copyable_to_moveonlywrapper_addr",
      "moveonlywrapper_to_copyable_addr", "moveonlywrapper_to_copyable", "drop_deinit",
      "begin_cow_mutation", "end_cow_mutation",
      "make_borrow", "dereference_borrow", "make_addr_borrow", "dereference_addr_borrow":
      // The borrow forms are lifetime names of their target rather than a
      // transformation of the target. Keeping their SSA/memory provenance is
      // what lets the matching dereference recover the same exact value or
      // address; a borrow object is never itself interpreted as a callable
      // function value.
      propagateMemoryAlias()
      define(operand())
    // These operations create or convert a function value. Its origin remains
    // useful for checking a non-escaping closure where it is written, but an
    // apply of the value itself is no longer a direct call under KC-021.
    case "thin_to_thick_function", "thick_to_thin_function", "convert_function",
      "convert_escape_to_noescape", "copy_block", "copy_block_without_escaping",
      "differentiable_function", "linear_function", "differentiable_function_extract",
      "linear_function_extract":
      var value = operand()
      value.isFunctionValue = true
      // Conversion instructions print their destination type after `to`.
      // Only that type's `@noescape` is a fact about the result: scanning the
      // whole instruction would confuse a non-escaping input or capture type
      // with an escaping result. Other conversions preserve the operand's bit.
      if opcode == "convert_escape_to_noescape" || text.find("[on_stack]", from: opcodeEnd) != nil {
        value.noEscape = true
      } else if let marker = text.find(" to $", from: opcodeEnd) {
        let typeEnd = text.find(", loc", from: marker) ?? commentStart
        if let noEscape = text.find("@noescape", from: marker), noEscape < typeEnd {
          value.noEscape = true
        }
      }
      define(value)
    case "partial_apply":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      guard let calleeID = ids.first else { return }
      var value = values[calleeID] ?? SILValue(origin: .unknown, noEscape: false)
      // The captures are the parenthesized operands after the callee. They
      // are semantic inputs of the function value: in particular a
      // reabstraction thunk captures the closure it will reinvoke.
      var open = typeStart
      while open > opcodeEnd, text.bytes[open - 1] != 0x28 { open -= 1 }
      let priorCaptures = value.captures
      let newCaptures = SILParser.valueIDs(in: text, from: open, to: typeStart).map {
        values[$0] ?? SILValue(origin: .unknown, noEscape: false)
      }
      // A partial application of an already partial object saturates the
      // next trailing parameters before the ones the object already carried:
      // binding `f(a,b,c)` at `c` and then at `b` leaves the root captures
      // `(b,c)`. Keeping only the second instruction's operand would lose
      // the first capture's body provenance entirely.
      value.captures = newCaptures + priorCaptures
      value.isFunctionValue = true
      // The partial application is a new compiler-formed function object,
      // not representationally the parameter itself. Even when it captures a
      // declared non-escaping parameter, applying it first enters a thunk
      // whose treatment of that capture is outside the caller-side proof.
      value.isDeclaredNonEscapingParameter = false
      if text.find("@noescape", from: opcodeEnd) != nil || text.find("[on_stack]", from: opcodeEnd) != nil
      {
        value.noEscape = true
      }
      define(value)
    case "assign_or_init":
      // This raw-SIL instruction is call evidence even though it has no
      // `apply` opcode: DI later chooses the init accessor or the setter, and
      // either choice passes the same value operand. Before DI chooses, both
      // partially applied accessors are bounded alternatives; after it does,
      // only the spelled one can execute. The instance or local is already a
      // capture of that partial application, so it is not repeated as an
      // argument here.
      let operandEnd = text.find(", loc", from: opcodeEnd) ?? commentStart
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: operandEnd)
      if recordEvents, ids.count >= 4 {
        let input = values[ids[1]] ?? SILValue(origin: .unknown, noEscape: false)
        var accessors: [Int] = []
        if text.find("[init]", from: opcodeEnd) != nil {
          accessors = [ids[2]]
        } else if text.find("[assign]", from: opcodeEnd) != nil {
          accessors = [ids[3]]
        } else {
          accessors = [ids[2], ids[3]]
        }
        for accessor in accessors {
          function.events.append(
            .apply(callee: applicationCallee(accessor), arguments: [input], position: position))
        }
      }
    case "select_enum", "select_enum_addr", "select_value":
      // The first SSA operand is the scrutinized value; every later SSA
      // operand is an alternative the instruction may select. Unlike the
      // instructions above, the first ` : $` is the scrutinee's type rather
      // than the end of the operand list, so scan to the debug location (or
      // trailing comment) instead. An exact enum construction or integer
      // literal proves the one arm the select can take. When the scrutinee is
      // unknown, exactly as at a branch phi, the result is the bounded union
      // of the alternatives because any selected arm may execute. An
      // alternative whose provenance is opaque contributes that unknown
      // alternative to the merge; it is not dropped merely because another
      // alternative is exact.
      let operandEnd = text.find(", loc", from: opcodeEnd) ?? commentStart
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: operandEnd)
      var scrutinee: SILValue?
      if let scrutineeID = ids.first {
        if opcode == "select_enum_addr", let base = memoryBase(of: scrutineeID) {
          scrutinee = storedValue(at: base)
        } else {
          scrutinee = values[scrutineeID]
        }
      }
      let alternatives = selectionAlternatives()
      let selectedAlternativeIDs: [Int]
      if alternatives.count == ids.dropFirst().count,
        let exactID = exactSelectionAlternative(
          scrutinee: scrutinee, alternatives: alternatives)
      {
        selectedAlternativeIDs = [exactID]
      } else {
        selectedAlternativeIDs = Array(ids.dropFirst())
      }
      var selected: SILValue?
      for id in selectedAlternativeIDs {
        let alternative = values[id] ?? SILValue(origin: .unknown, noEscape: false)
        selected = selected.map { mergedSILValue($0, alternative) } ?? alternative
      }
      if var value = selected {
        value.noEscape = value.noEscape || text.find("@noescape", from: opcodeEnd) != nil
        define(value)
      } else {
        define(SILValue(origin: .unknown, noEscape: false))
      }
      // A select whose alternatives are addresses is itself an address
      // projection. The memory model has no union of distinct address
      // identities: two different cells cannot be represented as one exact
      // slot without making later writes ambiguous. When every alternative is
      // nevertheless the same local slot — commonly two access spellings of
      // one allocation — the result remains exact. Distinct or unknown
      // alternatives simply carry no memory fact and later uses fail closed.
      // Exact selection first reduces the address alternatives to the one arm
      // the scrutinee proves, so two arms may use distinct storage without
      // laundering the selected one into an unknown address.
      var selectedMemory: SILMemoryLocation?
      var exactMemory = !selectedAlternativeIDs.isEmpty
      for id in selectedAlternativeIDs {
        guard let base = memoryBase(of: id) else {
          exactMemory = false
          break
        }
        if let existing = selectedMemory, existing != base {
          exactMemory = false
          break
        }
        selectedMemory = base
      }
      if exactMemory, let selectedMemory {
        for result in results where result >= 0 { memoryBases[result] = selectedMemory }
      }
    case "apply", "try_apply", "begin_apply":
      let ids = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart)
      guard let calleeID = ids.first else { return }
      // The argument list is the last parenthesized group before the type.
      var open = typeStart
      while open > opcodeEnd, text.bytes[open - 1] != 0x28 { open -= 1 }
      let arguments = SILParser.valueIDs(in: text, from: open, to: typeStart).map {
        values[$0] ?? SILValue(origin: .unknown, noEscape: false)
      }
      let callee = applicationCallee(calleeID)
      if recordEvents {
        function.events.append(
          .apply(
            callee: callee,
            arguments: arguments, position: position))
      }
      if let exactIntegerMemoryApplication {
        storeMemory(exactIntegerMemoryApplication.value, to: exactIntegerMemoryApplication.output)
      }
      define(
        exactCoreLibraryApplicationValue(calleeID: calleeID, arguments: arguments)
          ?? exactComparisonApplication.value
          ?? exactIntegerMemoryApplication?.result
          ?? SILValue(origin: .unknown, noEscape: false))
    case "init_existential_addr":
      // The concrete value of an opaque existential is one exact child cell
      // of the container. Preparation destroys the value on paths that execute
      // it, while preserving any payload that can bypass the preparation as an
      // alternative; the store or copy that completes the container then writes
      // through the returned projection.
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        destroyMemory(at: base)
        let payload = base.projected(0)
        prepareUninitializedMemory(at: payload)
        for result in results where result >= 0 { memoryBases[result] = payload }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "open_existential_addr":
      // Opening the container projects the same concrete payload cell; the
      // opened archetype changes only the type algebra, not which memory the
      // address denotes.
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        let payload = base.projected(0)
        for result in results where result >= 0 { memoryBases[result] = payload }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "deinit_existential_addr":
      // The container shell may remain while its partially initialized value
      // is removed. Destroying only the payload keeps any sibling container
      // facts conservatively intact through the ancestor invalidation in
      // `destroyMemory`.
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        destroyMemory(at: base.projected(0))
      }
    case "init_existential_value", "init_existential_ref":
      // A loadable existential is an aggregate whose one relevant element for
      // provenance is the concrete value or reference it carries.
      var container = SILValue(origin: .unknown, noEscape: false)
      container.elements = [operand()]
      define(container)
    case "open_existential_value", "open_existential_ref":
      var opened = SILValue(origin: .unknown, noEscape: false)
      if let elements = operand().elements, elements.count == 1 { opened = elements[0] }
      define(opened)
    case "open_existential_box_value":
      // The value form of a boxed-existential open reads the payload cell
      // rather than projecting its address. If the cell is exact, the opened
      // value is exactly what was stored there.
      var opened = SILValue(origin: .unknown, noEscape: false)
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id), let stored = storedValue(at: base.projected(0))
      {
        opened = stored
      }
      define(opened)
    case "init_enum_data_addr":
      // The result is the exact address of the payload storage inside the
      // enum allocation: a static child projection, exactly as a stored
      // struct field is. Initializing payload storage destroys the previous
      // enum contents on paths that execute it. Because the event stream does
      // not prove that this preparation dominates a later use, the payload
      // preparation preserves a bypassed older payload as an alternative; the
      // store that necessarily follows writes through the projected address.
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        destroyMemory(at: base)
        let payload = base.projected(0)
        prepareUninitializedMemory(at: payload)
        for result in results where result >= 0 { memoryBases[result] = payload }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "unchecked_inplace_enum_data_addr", "unchecked_take_enum_data_addr",
      "unchecked_borrow_enum_data_addr":
      // These reads project the same payload child slot; the take form is
      // destructive but the taken payload remains readable through the result
      // address — that read is the move — so the child facts are deliberately
      // preserved either way. The borrow form may bitwise-copy the enum into
      // scratch storage, but a bitwise copy is the same payload value, so its
      // provenance remains exact. The whole-enum fact needs no invalidation
      // for the take: a whole-enum load after it is undefined rather than a
      // defined read of stale provenance, so every defined execution that
      // still reads the root took a path where the take did not happen.
      if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
        let base = memoryBase(of: id)
      {
        let payload = base.projected(0)
        for result in results where result >= 0 { memoryBases[result] = payload }
      }
      define(SILValue(origin: .unknown, noEscape: false))
    case "enum", "inject_enum_addr":
      if recordEvents,
        text.find("#KernelAllocationContext.sleepable!enumelt", from: opcodeEnd) != nil
      {
        function.events.append(.sleepingFlags(position: position))
      }
      var value = SILValue(origin: .unknown, noEscape: false)
      value.enumCase = enumCaseKey()
      if opcode == "enum",
        let payloadID = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first
      {
        // A payload enum is a sum container. The one positional payload is
        // retained so a `switch_enum` edge can hand exactly that value to the
        // destination block parameter; the enum itself remains no function
        // origin. No-payload cases carry an empty container shape.
        value.elements = [values[payloadID] ?? SILValue(origin: .unknown, noEscape: false)]
      } else if opcode == "enum" {
        value.elements = []
      } else {
        // `inject_enum_addr` writes the tag of an enum built in place: the
        // payload was already stored through the address `init_enum_data_addr`
        // projected, and the injection is what makes the whole enum a value.
        // Seeding the root with exactly that payload is what lets a later
        // whole-enum load or a destructive take hand the closure written
        // there to the context proof instead of losing it inside memory the
        // SSA graph never names. A case without payload storage leaves the
        // slot without facts; an opaque single element is the fail-closed
        // shape because the fragment does not state which cases carry one.
        if let id = SILParser.valueIDs(in: text, from: opcodeEnd, to: typeStart).first,
          let base = memoryBase(of: id)
        {
          var injected = SILValue(origin: .unknown, noEscape: false)
          injected.enumCase = enumCaseKey()
          if case .some(.value(let payload)) = memoryContents[base.projected(0)] {
            injected.elements = [payload]
          } else {
            injected.elements = [SILValue(origin: .unknown, noEscape: false)]
          }
          storeMemory(injected, to: base)
        }
      }
      define(value)
    default:
      define(SILValue(origin: .unknown, noEscape: false))
    }
  }

  /// Collect the stored-instance-field order of every struct declaration in
  /// the module before interpreting functions. Textual SIL prints nominal
  /// declarations ahead of uses in compiler output, but declarations in test
  /// fragments and concatenated modules are not required to be ordered; the
  /// declarations are small compared with the function stream, so an explicit
  /// prepass keeps the interpretation independent of that accident.
  private mutating func collectStructDeclarations(_ lines: [Line]) {
    var index = 0
    while index < lines.count {
      guard let name = SILParser.structName(lines[index]) else {
        index += 1
        continue
      }
      var fields: [String] = []
      index += 1
      while index < lines.count, !lines[index].hasPrefix("}") {
        if let field = SILParser.storedInstanceFieldName(lines[index].trimmed) {
          fields.append(field)
        }
        index += 1
      }
      if let existing = structFields[name], existing != fields {
        structFields[name] = []
      } else if structFields[name] == nil {
        structFields[name] = fields
      }
      index += 1
    }
  }

  /// The name in `[access] struct Name[…] {` at top level. Nested type names
  /// keep their dot-separated spelling because that is also how SIL field keys
  /// (`#Outer.Inner.field`) name the owner.
  static func structName(_ line: Line) -> String? {
    guard line.hasSuffix("{"), let first = line.bytes.first, first != 0x20, first != 0x09 else {
      return nil
    }
    guard let keyword = line.hasPrefix("struct ")
      ? line.bytes.startIndex
      : line.find(" struct ").map({ $0 + 1 })
    else { return nil }
    let start = keyword + 7
    var end = start
    while end < line.bytes.endIndex,
      isIdentifierByte(line.bytes[end]) || line.bytes[end] == 0x2E
    {
      end += 1
    }
    guard end > start else { return nil }
    return line.string(start..<end)
  }

  /// The member name of a stored instance field declaration. Computed
  /// properties do not occupy a positional operand in a SIL `struct`
  /// construction, and static properties are not instance fields, so only the
  /// compiler's explicit `@_hasStorage` instance declarations participate.
  static func storedInstanceFieldName(_ line: Line) -> String? {
    guard line.find("@_hasStorage") != nil, line.find(" static ") == nil,
      !line.hasPrefix("static ")
    else { return nil }
    guard let keyword = line.find(" var ") ?? line.find(" let ") else { return nil }
    let start = keyword + 5
    var end = start
    while end < line.bytes.endIndex, isIdentifierByte(line.bytes[end]) { end += 1 }
    return end > start ? line.string(start..<end) : nil
  }

  /// The owner type and member named by a `#Type.member` key in an aggregate
  /// projection instruction.
  static func memberKey(in line: Line) -> (type: String, member: String)? {
    guard let marker = line.find(", #") else { return nil }
    let start = marker + 3
    var end = start
    while end < line.bytes.endIndex,
      isIdentifierByte(line.bytes[end]) || line.bytes[end] == 0x2E
    {
      end += 1
    }
    guard end > start else { return nil }
    var split = end
    while split > start, line.bytes[split - 1] != 0x2E { split -= 1 }
    guard split > start, split < end else { return nil }
    return (line.string(start..<(split - 1)), line.string(split..<end))
  }

  /// The positional stored-field index named by a `#Type.member` key, when
  /// the type declaration is available and unambiguous.
  func structFieldIndex(in line: Line) -> Int? {
    guard let key = SILParser.memberKey(in: line),
      let fields = structFields[key.type], !fields.isEmpty
    else { return nil }
    return fields.firstIndex(of: key.member)
  }

  /// The name in `[access] protocol Name [: Parents] [where …] {`, a line
  /// of the declarations the compiler prints ahead of a module's functions.
  static func protocolName(_ line: Line) -> String? {
    guard line.hasSuffix("{"), let first = line.bytes.first, first >= 0x61, first <= 0x7A,
      let keyword = line.hasPrefix("protocol ")
        ? line.bytes.startIndex
        : line.find(" protocol ")
          .map({ $0 + 1 })
    else { return nil }
    let start = keyword + 9
    var end = start
    while end < line.bytes.endIndex, isIdentifierByte(line.bytes[end]) { end += 1 }
    return end > start ? line.string(start..<end) : nil
  }

  private mutating func protocolDeclaration(_ lines: [Line], at start: Int, name: String) -> Int {
    protocols.insert(name)
    var index = start + 1
    while index < lines.count, !lines[index].hasPrefix("}") {
      let line = lines[index].trimmed
      index += 1
      var member: String?
      if let keyword = line.find("func ") {
        var end = keyword + 5
        while end < line.bytes.endIndex, line.bytes[end] != 0x28, line.bytes[end] != 0x3C,
          line.bytes[end] != 0x20
        {
          end += 1
        }
        member = line.string((keyword + 5)..<end)
      } else if let keyword = line.find("var ") {
        var end = keyword + 4
        while end < line.bytes.endIndex, isIdentifierByte(line.bytes[end]) { end += 1 }
        member = line.string((keyword + 4)..<end)
      } else if line.find("subscript(") != nil || line.find("subscript<") != nil {
        member = "subscript"
      } else if line.find("init(") != nil || line.find("init?(") != nil
        || line.find("init<") != nil
      {
        member = "init"
      }
      guard let member else { continue }
      let any =
        line.find("@_semantics(\"tarwin.context.any\")") != nil
        || line.find("@_semantics(\"tarwin.context.any.asserted\")") != nil
      let key = "\(name).\(member)"
      requirements[key] = (requirements[key] ?? true) && any
    }
    return index + 1
  }

  private mutating func witnessTable(_ lines: [Line], at start: Int) -> Int {
    let header = lines[start]
    guard header.hasSuffix("{"), let module = header.find(" module ") else { return start + 1 }
    // `sil_witness_table [linkage] [attributes] Type: Protocol module M {`
    var typeStart = header.bytes.startIndex + 18
    while true {
      let rest = Line(bytes: header.bytes[typeStart...])
      if rest.hasPrefix("[") {
        guard let close = rest.find("] ") else { break }
        typeStart = close + 2
      } else if let space = rest.find(" "), space < module,
        [
          "shared", "hidden", "private", "public_external", "hidden_external", "shared_external",
          "non_abi", "package", "package_external", "public",
        ].contains(
          rest.string(typeStart..<space))
      {
        typeStart = space + 1
      } else {
        break
      }
    }
    var colon = module
    while colon > typeStart, !(header.bytes[colon] == 0x3A && header.bytes[colon + 1] == 0x20) {
      colon -= 1
    }
    let type = header.string(typeStart..<max(colon, typeStart))
    var index = start + 1
    while index < lines.count, !lines[index].hasPrefix("}") {
      let entry = lines[index].trimmed
      index += 1
      guard entry.hasPrefix("method #"), let keyEnd = entry.find(": "),
        let at = entry.find(" : @", from: keyEnd)
      else { continue }
      var end = at + 4
      while end < entry.bytes.endIndex, entry.bytes[end] != 0x20, entry.bytes[end] != 0x09 {
        end += 1
      }
      let key = entry.string((entry.bytes.startIndex + 8)..<keyEnd)
      witnesses[key, default: []].append((type: type, symbol: entry.string((at + 4)..<end)))
    }
    return index + 1
  }

  private mutating func vtable(_ lines: [Line], at start: Int) -> Int {
    var index = start + 1
    guard lines[start].hasSuffix("{") else { return index }
    while index < lines.count, !lines[index].hasPrefix("}") {
      let entry = lines[index].trimmed
      index += 1
      guard entry.hasPrefix("#"), let keyEnd = entry.find(": "),
        let at = entry.find(" : @", from: keyEnd) ?? entry.find(": @", from: keyEnd)
      else { continue }
      var symbolStart = at
      while entry.bytes[symbolStart] != 0x40 { symbolStart += 1 }
      var end = symbolStart + 1
      while end < entry.bytes.endIndex, entry.bytes[end] != 0x20, entry.bytes[end] != 0x09 {
        end += 1
      }
      let key = entry.string((entry.bytes.startIndex + 1)..<keyEnd)
      classMethods[key, default: []].append(entry.string((symbolStart + 1)..<end))
    }
    return index + 1
  }
}
