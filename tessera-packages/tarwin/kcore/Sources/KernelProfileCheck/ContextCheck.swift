// Tarwin section 8.1 rules 2, 3 and 5 over a program's SIL.
//
// A function states its context with a `@_semantics` attribute, the one
// attribute Swift lets a program define without a compiler plugin and that
// the compiler carries into SIL (decision KC-020):
//
//     @_semantics("tarwin.context.any")           @AnyContext
//     @_semantics("tarwin.context.any.asserted")  @AnyContext, body not checked
//     @_semantics("tarwin.context.sleepable")     @Sleepable (also the default)
//     @_semantics("tarwin.floatingpoint")         @KernelFloatingPoint
//     @_semantics("tarwin.floatingpoint.save")    the bracket's lazy save of
//                                                 the current user state
//     @_semantics("tarwin.floatingpoint.restore") the bracket's restore
//     @_semantics("tarwin.recursion.bound.<N>")   recursion at most N deep

public enum KernelSemantics {
  public static let anyContext = "tarwin.context.any"
  public static let anyContextAsserted = "tarwin.context.any.asserted"
  public static let sleepable = "tarwin.context.sleepable"
  public static let floatingPoint = "tarwin.floatingpoint"
  /// Section 12.10 rule 2: a function marked `@KernelFloatingPoint` must
  /// bracket its floating-point or vector use with the lazy save of the
  /// current user state and restore that state before any return. The two
  /// entry points of that bracket are declared by these attributes (or, for
  /// an assembly routine, by `fpsave`/`fprestore` annotation lines), which
  /// is what lets the check hold a marked function to the bracket instead
  /// of accepting the marking alone.
  public static let floatingPointSave = "tarwin.floatingpoint.save"
  public static let floatingPointRestore = "tarwin.floatingpoint.restore"
  public static let recursionBoundPrefix = "tarwin.recursion.bound."
}

private struct ParameterUseKey: Hashable {
  var function: String
  var position: Int
}

private struct ParameterForwardEdge: Hashable {
  var caller: String
  var callerPosition: Int
  var callee: String
  var calleePosition: Int
}

public struct KernelDiagnostic: Equatable, Hashable, Sendable {
  public var code: String
  public var position: SourcePosition?
  public var message: String

  public init(code: String, position: SourcePosition?, message: String) {
    self.code = code
    self.position = position
    self.message = message
  }

  /// `file:line:column: error: TARWIN-K0001: message`, the compiler's form.
  public var rendered: String {
    let place = position.map { "\($0.file):\($0.line):\($0.column): " } ?? ""
    // Rule 2 of section 8.1 has no code in the section 35 catalogue.
    return code.isEmpty ? "\(place)error: \(message)" : "\(place)error: \(code): \(message)"
  }
}

/// Facts about C and assembly symbols, which carry no Swift attribute. One
/// fact per line, `#` starts a comment:
///
///     anycontext <symbol>     the routine never blocks
///     entry <symbol>          assembly gives control to the Swift function
///                             exported under this C name where nothing may
///                             block (an exception or interrupt vector, a
///                             path that runs with interrupts masked)
///     fpsave <symbol>         the routine performs the section 12.10
///                             bracket's lazy save of the current user
///                             floating-point and vector state
///     fprestore <symbol>      the routine restores that saved state
public struct ContextAnnotations: Sendable {
  public private(set) var anyContext: Set<String> = []
  /// In the order stated, so diagnostics are stable.
  public private(set) var entries: [String] = []
  /// Assembly entry points of the section 12.10 floating-point bracket.
  /// Swift implementations declare the same fact with
  /// `@_semantics("tarwin.floatingpoint.save")` and
  /// `@_semantics("tarwin.floatingpoint.restore")`; a program whose whole
  /// bracket is assembled states it here so the check can hold
  /// `@KernelFloatingPoint` functions to it.
  public private(set) var floatingPointSaves: Set<String> = []
  public private(set) var floatingPointRestores: Set<String> = []

  public init() {}

  public init?(text: String) {
    var seenEntries: Set<String> = []
    for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
      let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
      let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" })
      if words.isEmpty { continue }
      guard words.count == 2 else { return nil }
      switch words[0] {
      case "anycontext": anyContext.insert(String(words[1]))
      case "entry":
        let symbol = String(words[1])
        if seenEntries.insert(symbol).inserted { entries.append(symbol) }
      case "fpsave": floatingPointSaves.insert(String(words[1]))
      case "fprestore": floatingPointRestores.insert(String(words[1]))
      default: return nil
      }
    }
  }

  public mutating func formUnion(_ other: ContextAnnotations) {
    anyContext.formUnion(other.anyContext)
    floatingPointSaves.formUnion(other.floatingPointSaves)
    floatingPointRestores.formUnion(other.floatingPointRestores)
    // Duplicate removal keeps statement order, but an annotation file or a
    // composition may name many entries; membership must not make reading
    // them quadratic in their count.
    var seenEntries = Set(entries)
    for entry in other.entries {
      if seenEntries.insert(entry).inserted { entries.append(entry) }
    }
  }
}

/// A persistent ordered concatenation of kernel-profile diagnostics.
///
/// The context walk accounts the violations of an inherited-context body to
/// every frame that reaches it. Concatenating plain arrays copies the whole
/// downstream list into every frame, so a chain of nested frames costs the
/// square of its depth in time and memory; the real module shapes — deep
/// reabstraction-thunk and accessor chains — made the check exhaust memory or
/// the thread stack on exactly that pattern. Concatenation here is one node
/// allocation, the memoized violation structure of a shared body is reused by
/// reference, and flattening performs one in-order traversal that emits every
/// shared node once, which is exactly the deduplicated order the copying walk
/// produced.
private final class DiagnosticConcatenation {
  enum Kind {
    case empty
    case items([KernelDiagnostic])
    case concat(DiagnosticConcatenation, DiagnosticConcatenation)
  }

  let kind: Kind
  /// The first diagnostic in concatenation order, memoized at construction
  /// so a dispatch that needs only the first violation of an implementation
  /// never walks the structure.
  let first: KernelDiagnostic?

  init(kind: Kind) {
    self.kind = kind
    switch kind {
    case .empty:
      first = nil
    case .items(let items):
      first = items.first
    case .concat(let left, let right):
      first = left.first ?? right.first
    }
  }

  static func join(
    _ left: DiagnosticConcatenation, _ right: DiagnosticConcatenation
  ) -> DiagnosticConcatenation {
    if case .empty = left.kind { return right }
    if case .empty = right.kind { return left }
    return DiagnosticConcatenation(kind: .concat(left, right))
  }

  static func item(_ diagnostic: KernelDiagnostic) -> DiagnosticConcatenation {
    DiagnosticConcatenation(kind: .items([diagnostic]))
  }
}

/// Control-flow state of the section 12.10 floating-point bracket. A path
/// is inside the bracket after a save until the matching restore; restoring
/// first or using vector state outside that interval is a violation.
private enum FloatingPointBracketState: Hashable {
  case beforeSave
  case inside
  case afterRestore
}

private struct FloatingPointBracketObservation {
  var sawSave = false
  var sawRestore = false
  var useBeforeSave = false
  var useAfterRestore = false
  var exitWithoutRestore = false
}

enum FunctionContext {
  case anyContext
  case asserted
  case sleepable
  /// Code the compiler made or a closure: it has the context of whoever
  /// reaches it, so its body is checked as part of each such function.
  case inherited
}

public struct KernelContextChecker {
  let program: SILProgram
  let annotations: ContextAnnotations
  /// Names of the analysed modules, as they appear in mangled symbols.
  let moduleTokens: [String]
  /// The source text at a position, to tell `init` the programmer wrote
  /// from the memberwise one; nil when the source is not available.
  let source: (SourcePosition) -> String?

  private var contexts: [String: FunctionContext] = [:]
  /// Memoized violation concatenation of each analysed symbol. The values
  /// are persistent shared DAG nodes: a deep chain of inherited-context
  /// frames shares one structure instead of copying the downstream list
  /// into every frame of the walk.
  private var violationBags: [String: DiagnosticConcatenation] = [:]

  /// One iteration of the violation walk over `symbol`'s events, so the
  /// explicit machine can resume it after computing a dependency.
  private struct ViolationFrame {
    let symbol: String
    let events: [SILEvent]
    var index = 0
    var accumulated = DiagnosticConcatenation(kind: .empty)
    /// The dependency a pause was taken for. Its concatenation is joined when
    /// the frame resumes, exactly where the recursive walk concatenated it.
    var pendingJoin: String?
    /// When the frame paused inside a witness or class dispatch, the
    /// dispatch's remaining work. See the event loop in `computeViolations`.
    var dynamic: (targets: [String], targetIndex: Int, what: String, subject: String, place: SourcePosition?)?
  }

  public init(
    program: SILProgram, modules: [String], annotations: ContextAnnotations = .init(),
    source: @escaping (SourcePosition) -> String? = { _ in nil }
  ) {
    self.program = program
    self.annotations = annotations
    self.moduleTokens = modules.map { "\($0.utf8.count)\($0)" }
    self.source = source
  }

  static func isClosure(_ function: SILFunction) -> Bool {
    function.name.hasPrefix("closure #") || function.name.hasPrefix("implicit closure #")
      || function.name.hasPrefix("$defer")
  }

  private mutating func context(of function: SILFunction) -> FunctionContext {
    if let known = contexts[function.symbol] { return known }
    let result: FunctionContext
    let name = function.name
    if function.semantics.contains(KernelSemantics.anyContextAsserted) {
      result = .asserted
    } else if function.semantics.contains(KernelSemantics.anyContext) {
      result = .anyContext
    } else if function.semantics.contains(KernelSemantics.sleepable) {
      result = .sleepable
    } else if function.isForeign {
      result = annotations.anyContext.contains(function.symbol) ? .asserted : .sleepable
    } else if !function.hasBody && !moduleTokens.contains(where: { function.symbol.contains($0) })
      && function.isEmbeddedCoreLibrarySymbol
    {
      // The Embedded Swift core library, the only other code linked into
      // the kernel (section 8.2). Nothing in it blocks. A body-less symbol
      // from any other Swift module is not evidence: either that module's SIL
      // must be part of this check, or the call remains sleeping.
      result = .asserted
    } else if !function.hasBody {
      // Declared by an analysed module whose SIL was not given: nothing
      // shows it does not block.
      result = .sleepable
    } else if KernelContextChecker.isClosure(function) || function.position == nil
      || function.attributes.contains("thunk") || function.attributes.contains("reabstraction_thunk")
      || function.attributes.contains("global_init")
      || function.attributes.contains("global_init_once_fn")
      || name.hasPrefix("default argument ") || name.hasPrefix("protocol witness for ")
      || name.hasPrefix("variable initialization expression of ")
      || name.hasPrefix("one-time initialization function for ")
      || name.hasPrefix("reabstraction thunk") || name.hasPrefix("thunk for ")
      || name.hasPrefix("key path ") || name.hasSuffix(".unsafeMutableAddressor")
    {
      result = .inherited
    } else if [".getter", ".setter", ".modify", ".read"].contains(where: { name.hasSuffix($0) }) {
      // Accessors of a property. They are not independent context roots:
      // whether transparent or not, their bodies are checked in the context
      // of every function that reaches them unless the programmer explicitly
      // annotated the accessor itself (handled above).
      result = .inherited
    } else if name.contains(".init("), let position = function.position,
      let text = source(position), !text.hasPrefix("init")
    {
      // The memberwise or default initializer: its position is the type's.
      result = .inherited
    } else {
      result = .sleepable
    }
    contexts[function.symbol] = result
    return result
  }

  /// Everything wrong with running `symbol`'s body where nothing may block,
  /// as a persistent concatenation shared by every frame that reaches it.
  private mutating func violationBag(for symbol: String) -> DiagnosticConcatenation {
    if let known = violationBags[symbol] { return known }
    computeViolations(root: symbol)
    return violationBags[symbol] ?? DiagnosticConcatenation(kind: .empty)
  }

  /// Compute the violation concatenations of `symbol` and every inherited
  /// body it reaches, iteratively. A recursive spelling of this walk exhausts
  /// the thread stack on the deep reabstraction-thunk and accessor chains real
  /// modules produce, because one recursion frame per chain link is large in
  /// an unoptimized build and the check runs on whatever stack the build
  /// system gives it. The machine below keeps one small frame per link on the
  /// heap instead, and its memoized results are shared persistent
  /// concatenations rather than copies, so a chain's cost is its length, not
  /// its length copied into every link.
  private mutating func computeViolations(root symbol: String) {
    guard violationBags[symbol] == nil, let rootFunction = program.functions[symbol],
      rootFunction.hasBody
    else { return }
    var inProgress: Set<String> = [symbol]
    var frames: [ViolationFrame] = [
      ViolationFrame(symbol: symbol, events: rootFunction.events)
    ]
    while let top = frames.last {
      var frame = top
      frames.removeLast()
      var paused = false
      if let pending = frame.pendingJoin {
        frame.pendingJoin = nil
        if let bag = violationBags[pending] {
          frame.accumulated = DiagnosticConcatenation.join(frame.accumulated, bag)
        }
      }
      if frame.dynamic != nil {
        // Resumed inside a witness or class dispatch. A pause re-queues the
        // frame below its dependency inside `dynamicStep` itself. A finished
        // dispatch is cleared so a later pause of this frame cannot re-enter
        // it: the rewritten emission path leaves the state in place.
        if dynamicStep(&frame, frames: &frames, inProgress: &inProgress) { continue }
        frame.dynamic = nil
      }
      eventLoop: while frame.index < frame.events.count {
        let event = frame.events[frame.index]
        frame.index += 1
        guard let function = program.functions[frame.symbol] else { break }
        let subject = "'\(function.name)'"
        switch event {
        case .sleepingFlags(let position):
          frame.accumulated = DiagnosticConcatenation.join(
            frame.accumulated,
            .item(
              KernelDiagnostic(
                code: "TARWIN-K0001", position: position ?? function.position,
                message: "\(subject) runs in @AnyContext but allocates with sleeping flags")))
        case .reference(let target, _):
          // A closure written in this body runs where this body runs.
          if let callee = program.functions[target], KernelContextChecker.isClosure(callee) {
            if let bag = violationBags[target] {
              frame.accumulated = DiagnosticConcatenation.join(frame.accumulated, bag)
            } else if !inProgress.contains(target), callee.hasBody {
              // Pause this frame until the dependency is computed; the
              // dependency frame sits above it and finishes first, and the
              // join happens where this event stood when the frame resumes.
              frame.pendingJoin = target
              frames.append(frame)
              frames.append(ViolationFrame(symbol: target, events: callee.events))
              inProgress.insert(target)
              paused = true
              break eventLoop
            }
          }
        case .apply(let callee, _, let position):
          let place = position ?? function.position
          if let origins = callee.possibleOrigins, origins.count > 1 {
            // A merged value is not one direct callee. The indirect
            // application is the undeclared-context case rule 3 refuses;
            // keeping the first origin here would undercount the state
            // machine by picking only one edge that may execute.
            frame.accumulated = DiagnosticConcatenation.join(
              frame.accumulated,
              .item(
                KernelDiagnostic(
                  code: "TARWIN-K0001", position: place,
                  message:
                    "\(subject) runs in @AnyContext but calls a function value whose context is not declared"
                )))
            continue eventLoop
          }
          switch callee.origin {
          case .function(let target):
            switch directCallEvaluation(target, from: subject, at: place) {
            case .clean:
              break
            case .diagnostic(let diagnostic):
              frame.accumulated = DiagnosticConcatenation.join(
                frame.accumulated, .item(diagnostic))
            case .inheritedBody:
              if let bag = violationBags[target] {
                frame.accumulated = DiagnosticConcatenation.join(frame.accumulated, bag)
              } else if !inProgress.contains(target),
                let body = program.functions[target], body.hasBody
              {
                frame.pendingJoin = target
                frames.append(frame)
                frames.append(ViolationFrame(symbol: target, events: body.events))
                inProgress.insert(target)
                paused = true
                break eventLoop
              }
            }
          case .witness(let key, let type):
            let requirement = KernelContextChecker.requirement(key)
            if program.protocols.contains(requirement.protocol) {
              // The requirement's own declaration decides; each conformance
              // is held to it in `contextDiagnostics`.
              if program.requirements[requirement.key] != true {
                frame.accumulated = DiagnosticConcatenation.join(
                  frame.accumulated,
                  .item(
                    KernelDiagnostic(
                      code: "TARWIN-K0001", position: place,
                      message:
                        "\(subject) runs in @AnyContext but calls requirement '\(requirement.key)', which is @Sleepable"
                    )))
              }
            } else {
              frame.dynamic = (
                targets: witnessTargets(key: key, type: type, in: function), targetIndex: 0,
                what: "requirement '\(key)'", subject: subject, place: place
              )
              if dynamicStep(&frame, frames: &frames, inProgress: &inProgress) {
                paused = true
                break eventLoop
              }
              frame.dynamic = nil
            }
          case .classMethod(let key):
            frame.dynamic = (
              targets: program.classMethods[key] ?? [], targetIndex: 0,
              what: "class method '\(key)'", subject: subject, place: place
            )
            if dynamicStep(&frame, frames: &frames, inProgress: &inProgress) {
              paused = true
              break eventLoop
            }
            frame.dynamic = nil
          case .parameter:
            // Only a parameter declared non-escaping at this function's own
            // boundary has its body checked where the caller hands it over. A
            // local conversion of an escaping parameter to a non-escaping type
            // does not create that caller-side obligation.
            if !callee.isDeclaredNonEscapingParameter {
              frame.accumulated = DiagnosticConcatenation.join(
                frame.accumulated,
                .item(
                  KernelDiagnostic(
                    code: "TARWIN-K0001", position: place,
                    message:
                      "\(subject) runs in @AnyContext but calls a function value whose context is not declared"
                  )))
            }
          case .unknown:
            // Representation conversions erase the parameter origin for the
            // indirect-call proof. They do not erase the fact that the object
            // is still exactly a declared non-escaping parameter; that one
            // provenance case remains admissible under KC-021. A conversion
            // that merely makes an escaping parameter non-escaping in this body
            // does not carry the fact and is refused here.
            let exactDeclaredParameter =
              callee.indirectOrigin == .parameter && callee.isDeclaredNonEscapingParameter
            if !exactDeclaredParameter {
              frame.accumulated = DiagnosticConcatenation.join(
                frame.accumulated,
                .item(
                  KernelDiagnostic(
                    code: "TARWIN-K0001", position: place,
                    message:
                      "\(subject) runs in @AnyContext but calls a function value whose context is not declared"
                  )))
            }
          }
        case .floatingPoint:
          break
        }
      }
      if paused {
        // The frame was appended below its dependency already.
        continue
      }
      // An unpaused frame left the event loop only by finishing every event;
      // a dispatch it entered either paused it or was cleared in place.
      violationBags[frame.symbol] = frame.accumulated
      inProgress.remove(frame.symbol)
    }
  }

  /// One step of a witness or class dispatch inside the violation machine.
  /// Returns true when the frame paused for a dependency and must be
  /// resumed; false when the dispatch is fully evaluated. Exactly the old
  /// recursive `dynamicCall` semantics: implementations are tried in order,
  /// the first one that may block is reported once as a rewrite of its own
  /// first violation, and nothing else the implementation would have
  /// produced is accounted here.
  private mutating func dynamicStep(
    _ frame: inout ViolationFrame,
    frames: inout [ViolationFrame],
    inProgress: inout Set<String>
  ) -> Bool {
    guard var dynamic = frame.dynamic else { return false }
    while dynamic.targetIndex < dynamic.targets.count {
      let target = dynamic.targets[dynamic.targetIndex]
      guard let callee = program.functions[target] else {
        dynamic.targetIndex += 1
        frame.dynamic = dynamic
        continue
      }
      let first: KernelDiagnostic?
      switch context(of: callee) {
      case .anyContext, .asserted:
        dynamic.targetIndex += 1
        frame.dynamic = dynamic
        continue
      case .sleepable:
        let what =
          callee.isForeign
          ? "'\(callee.symbol)', which no annotation declares `anycontext`"
          : "'\(callee.name)', which is @Sleepable"
        first = KernelDiagnostic(
          code: "TARWIN-K0001", position: dynamic.place,
          message:
            "\(dynamic.subject) \(dynamic.subject.hasPrefix("the conformance") ? "" : "runs in @AnyContext but ")calls \(what)"
        )
      case .inherited:
        if let bag = violationBags[target] {
          guard let firstViolation = bag.first else {
            dynamic.targetIndex += 1
            frame.dynamic = dynamic
            continue
          }
          first = firstViolation
        } else if !inProgress.contains(target), callee.hasBody {
          // Pause the frame until this implementation is computed. The target
          // index deliberately does not advance: resuming re-evaluates the
          // same target, whose concatenation is then memoized.
          frame.dynamic = dynamic
          frames.append(frame)
          frames.append(ViolationFrame(symbol: target, events: callee.events))
          inProgress.insert(target)
          return true
        } else {
          dynamic.targetIndex += 1
          frame.dynamic = dynamic
          continue
        }
      }
      guard let first else { continue }
      // The part of the message after "… runs in @AnyContext but ".
      let words = first.message.split(separator: " ", omittingEmptySubsequences: false)
      let cut = words.firstIndex(of: "but").map { $0 + 1 } ?? 0
      let reason = words[cut...].joined(separator: " ")
      let implementation = program.functions[target]?.name ?? target
      frame.accumulated = DiagnosticConcatenation.join(
        frame.accumulated,
        .item(
          KernelDiagnostic(
            code: "TARWIN-K0001", position: dynamic.place,
            message:
              "\(dynamic.subject) runs in @AnyContext but calls \(dynamic.what), whose implementation '\(implementation)' \(reason)"
          )))
      return false
    }
    frame.dynamic = nil
    return false
  }

  /// What a direct call of `target` means for the body being checked.
  private enum DirectCallEvaluation {
    /// Nothing to account: `@AnyContext` or asserted code, or a body the
    /// walk cannot reach because it is already being computed above.
    case clean
    /// One diagnostic, as the recursive walk produced it in place.
    case diagnostic(KernelDiagnostic)
    /// The callee inherits its callers' contexts; its own violation
    /// concatenation belongs here.
    case inheritedBody
  }

  private mutating func directCallEvaluation(
    _ target: String, from subject: String, at place: SourcePosition?
  ) -> DirectCallEvaluation {
    guard let callee = program.functions[target] else { return .clean }
    switch context(of: callee) {
    case .anyContext, .asserted:
      return .clean
    case .inherited:
      return .inheritedBody
    case .sleepable:
      let what =
        callee.isForeign
        ? "'\(callee.symbol)', which no annotation declares `anycontext`"
        : "'\(callee.name)', which is @Sleepable"
      return .diagnostic(
        KernelDiagnostic(
          code: "TARWIN-K0001", position: place,
          message:
            "\(subject) \(subject.hasPrefix("the conformance") ? "" : "runs in @AnyContext but ")calls \(what)"
        ))
    }
  }

  /// The violations a direct call of `target` accounts to its caller, in
  /// the persistent concatenation form. Used where the walk has no machine
  /// running: the closure pass-site rule and the witness conformance rule.
  private mutating func call(
    _ target: String, from subject: String, at place: SourcePosition?
  ) -> DiagnosticConcatenation {
    switch directCallEvaluation(target, from: subject, at: place) {
    case .clean:
      return DiagnosticConcatenation(kind: .empty)
    case .diagnostic(let diagnostic):
      return .item(diagnostic)
    case .inheritedBody:
      return violationBag(for: target)
    }
  }


  /// `Protocol.requirement` of a witness key such as `P.value!getter`.
  static func requirement(_ key: String) -> (protocol: String, key: String) {
    let base = key.split(separator: "!", maxSplits: 1, omittingEmptySubsequences: false)[0]
    guard let dot = base.firstIndex(of: ".") else { return ("", String(base)) }
    // A nested protocol is declared, and so recorded, by its last name.
    var name = base[..<dot]
    var rest = base[base.index(after: dot)...]
    while let next = rest.firstIndex(of: "."), let first = rest.first, first.isUppercase,
      rest[rest.index(after: next)...].first?.isLetter == true
    {
      name = rest[..<next]
      rest = rest[rest.index(after: next)...]
    }
    return (String(name), "\(name).\(rest)")
  }

  /// The witnesses a `witness_method` can reach. For a concrete type that
  /// is its conformance; for a type parameter, every conformance of the
  /// program, which is closed: Embedded Swift links no code at run time.
  private func witnessTargets(key: String, type: String, in function: SILFunction) -> [String] {
    guard let entries = program.witnesses[key] else { return [] }
    let head = type.split(separator: ".", maxSplits: 1)[0]
    let isParameter =
      function.genericParameters.contains(String(head)) || head == "Self" || head.hasPrefix("τ")
      || head.hasPrefix("@")
    if !isParameter {
      return entries.filter { $0.type == type }.map(\.symbol)
    }
    return entries.map(\.symbol)
  }

  /// Whether the callee of one apply is known to run in `@AnyContext`, for
  /// the rule that also checks a non-escaping closure handed to it. A direct
  /// function is known by its semantics or foreign annotation. A protocol or
  /// class dispatch is known either because the requirement itself declares
  /// the context, or because the closed program lets the checker see that
  /// every implementation it can reach is `@AnyContext`.
  private mutating func calleeIsAnyContextForClosureArgument(
    _ callee: SILValue, in function: SILFunction
  ) -> Bool {
    func targetIsAnyContext(_ symbol: String) -> Bool {
      guard let target = program.functions[symbol] else { return false }
      if target.semantics.contains(KernelSemantics.anyContext)
        || target.semantics.contains(KernelSemantics.anyContextAsserted)
      {
        return true
      }
      return target.isForeign && annotations.anyContext.contains(target.symbol)
    }

    // Applying a function value erases its direct origin for the indirect
    // call itself, but not the closed-world fact of which consumer it names.
    // The pass-site closure rule is about the consumer's declared context,
    // so an indirect spelling of an @AnyContext higher-order function still
    // holds the non-escaping body written here to @AnyContext. When memory or
    // control flow leaves several possible consumers, one @AnyContext
    // possibility is enough to require the closure proof: execution may take
    // that edge.
    func evaluate(_ origin: SILOrigin) -> Bool {
      switch origin {
      case .function(let target):
        return targetIsAnyContext(target)
      case .witness(let key, let type):
        let requirement = KernelContextChecker.requirement(key)
        if program.protocols.contains(requirement.protocol) {
          return program.requirements[requirement.key] == true
        }
        let targets = witnessTargets(key: key, type: type, in: function)
        return !targets.isEmpty && targets.allSatisfy(targetIsAnyContext)
      case .classMethod(let key):
        let targets = program.classMethods[key] ?? []
        return !targets.isEmpty && targets.allSatisfy(targetIsAnyContext)
      case .parameter, .unknown:
        return false
      }
    }
    if let origins = callee.possibleOrigins {
      return origins.contains(where: evaluate)
    }
    return evaluate(callee.indirectOrigin ?? callee.origin)
  }

  /// Diagnostics for function values captured by a partial application.
  /// Reabstraction thunks commonly hide the closure the compiler has already
  /// formed behind a compiler-generated parameter; the capture is the exact
  /// body whose context has to be proved. Scalar captures carry no function
  /// provenance and are ignored.
  private mutating func capturedClosureDiagnostics(
    of value: SILValue, calleeName: String, at position: SourcePosition?
  ) -> DiagnosticConcatenation {
    var result = DiagnosticConcatenation(kind: .empty)
    var pending = value.captures
    var seen: Set<Int> = []
    while let capture = pending.popLast() {
      // Captures refer backwards through SIL's SSA graph, so this walk is
      // finite. The identity guard keeps a heavily shared partial application
      // DAG linear in the instructions that formed it rather than exponential
      // in repeated captures; -1 is only an opaque leaf with no children.
      if capture.provenanceID >= 0, !seen.insert(capture.provenanceID).inserted { continue }
      var unknownCapture = false
      for origin in capture.provenanceOrigins {
        if case .function(let target) = origin {
          result = DiagnosticConcatenation.join(
            result,
            call(target, from: "'\(calleeName)'", at: program.functions[target]?.position))
        } else if origin == .unknown {
          unknownCapture = true
        }
      }
      if capture.noEscape, unknownCapture {
        result = DiagnosticConcatenation.join(
          result,
          .item(
            KernelDiagnostic(
              code: "TARWIN-K0001", position: position,
              message:
                "a function value passed to @AnyContext '\(calleeName)' captures a non-escaping function value whose context is not declared"
            )))
      }
      // Exact aggregate construction is part of the capture graph too. A
      // reabstraction context can carry the closure as a tuple or struct
      // element rather than as the capture SSA value itself; treating that
      // container as a scalar would make packing a sleeping closure into an
      // aggregate a way out of the context proof.
      if let elements = capture.elements { pending.append(contentsOf: elements) }
      pending.append(contentsOf: capture.captures)
    }
    return result
  }

  /// Every non-escaping function value exactly embedded in a handoff argument.
  /// The top-level SSA value is the common case, but SIL can carry one or more
  /// noescape closures as positional elements of a tuple or struct. Such an
  /// aggregate is not itself callable; its elements are nevertheless part of
  /// the same non-escaping handoff and the section 8.1 proof applies to the
  /// bodies written there. SSA provenance is acyclic and exact construction is
  /// already bounded, while the identity guard keeps shared capture DAGs from
  /// being rewalked exponentially through a large aggregate.
  private func nonEscapingFunctionValues(in argument: SILValue) -> [SILValue] {
    var result: [SILValue] = []
    var pending = [argument]
    var seen: Set<Int> = []
    while let value = pending.popLast() {
      if value.provenanceID >= 0, !seen.insert(value.provenanceID).inserted { continue }
      if value.noEscape { result.append(value) }
      if let elements = value.elements { pending.append(contentsOf: elements.reversed()) }
    }
    return result
  }

  /// Rule 3 (`TARWIN-K0001`): every `@AnyContext` function, and every
  /// non-escaping closure handed to one, calls only `@AnyContext` code and
  /// never builds sleeping allocation flags.
  public mutating func contextDiagnostics() -> [KernelDiagnostic] {
    var result = DiagnosticConcatenation(kind: .empty)
    for symbol in program.order {
      guard let function = program.functions[symbol], function.hasBody else { continue }
      if context(of: function) == .anyContext {
        result = DiagnosticConcatenation.join(result, violationBag(for: symbol))
      }
      for case .apply(let callee, let arguments, let position) in function.events {
        guard calleeIsAnyContextForClosureArgument(callee, in: function) else { continue }
        let calleeName =
          switch callee.origin {
          case .function(let target): program.functions[target]?.name ?? target
          case .witness(let key, _): "requirement '\(key)'"
          case .classMethod(let key): "class method '\(key)'"
          case .parameter, .unknown: "a function value"
          }
        for argument in arguments.flatMap({ nonEscapingFunctionValues(in: $0) }) {
          // A declared non-escaping parameter of an @AnyContext function is
          // not a new opaque body at a forwarding call: its caller-side proof
          // was already required where the parameter entered this boundary,
          // and representation conversions that preserve that exact object
          // keep the proof. This is what lets a locking primitive forward
          // `pause` through another non-sleeping locking primitive without
          // making every wrapper a diagnostic cascade. The boundary fact is
          // essential: in a sleepable forwarding function the same parameter
          // is still opaque because its callers owe no @AnyContext proof.
          let boundaryAlreadyChecked = switch context(of: function) {
          case .anyContext, .asserted: true
          case .sleepable, .inherited: false
          }
          if boundaryAlreadyChecked, argument.isDeclaredNonEscapingParameter { continue }
          var passedTargets: [String] = []
          var opaque = false
          for origin in argument.provenanceOrigins {
            switch origin {
            case .function(let passed):
              if !passedTargets.contains(passed) { passedTargets.append(passed) }
            case .witness, .classMethod, .parameter, .unknown:
              opaque = true
            }
          }
          if opaque || passedTargets.isEmpty {
            // The callee will run the value in @AnyContext. If dataflow cannot
            // name every function written here, there is at least one body the
            // check cannot hold to that context; accepting it would make
            // memory or control-flow merging a launder. Known alternatives are
            // still checked below: the opaque possibility is not a licence to
            // forget a body that may be the one executed.
            result = DiagnosticConcatenation.join(
              result,
              .item(
                KernelDiagnostic(
                  code: "TARWIN-K0001", position: position ?? function.position,
                  message:
                    "'\(function.name)' passes a non-escaping function value whose context is not declared to @AnyContext '\(calleeName)'"
                )))
          }
          for passed in passedTargets {
            result = DiagnosticConcatenation.join(
              result,
              call(passed, from: "'\(calleeName)'", at: program.functions[passed]?.position))
          }
          result = DiagnosticConcatenation.join(
            result,
            capturedClosureDiagnostics(
              of: argument, calleeName: calleeName, at: position ?? function.position))
        }
      }
    }
    // A witness of an `@AnyContext` requirement is reached from code that
    // may not block.
    for key in program.witnesses.keys.sorted() {
      let requirement = KernelContextChecker.requirement(key)
      guard program.requirements[requirement.key] == true else { continue }
      for entry in program.witnesses[key] ?? [] {
        result = DiagnosticConcatenation.join(
          result,
          call(
            entry.symbol,
            from:
              "the conformance of '\(entry.type)' to @AnyContext requirement '\(requirement.key)'",
            at: program.functions[entry.symbol]?.position))
      }
    }
    for diagnostic in entryDiagnostics() {
      result = DiagnosticConcatenation.join(result, .item(diagnostic))
    }
    return flatten(result)
  }

  /// The deduplicated diagnostics of a concatenation in order. One in-order
  /// traversal emits every node once: because the concatenation is a DAG of
  /// shared memoized bodies rather than a tree of copies, a node already
  /// traversed contributes nothing new wherever it is reached again, which is
  /// exactly what the copying walk's final deduplication produced without the
  /// copies. The check's recursion depth follows the DAG's depth here only in
  /// the iterative stack's size, never in machine frames.
  private func flatten(_ root: DiagnosticConcatenation) -> [KernelDiagnostic] {
    var result: [KernelDiagnostic] = []
    var seen: Set<KernelDiagnostic> = []
    var expanded: Set<ObjectIdentifier> = []
    var stack: [DiagnosticConcatenation] = []
    var current: DiagnosticConcatenation? = root
    while current != nil || !stack.isEmpty {
      while let node = current {
        let identity = ObjectIdentifier(node)
        if !expanded.insert(identity).inserted {
          current = nil
          break
        }
        switch node.kind {
        case .empty:
          current = nil
        case .items(let items):
          for diagnostic in items where seen.insert(diagnostic).inserted {
            result.append(diagnostic)
          }
          current = nil
        case .concat(let left, _):
          stack.append(node)
          current = left
        }
      }
      if let node = stack.popLast(), case .concat(_, let right) = node.kind {
        current = right
      }
    }
    return result
  }

  /// An `entry` annotation names a C symbol the entry assembly calls where
  /// nothing may block. The Swift function exported under that name is the
  /// root of such a path, with no Swift caller the rule could be checked
  /// at: it has to declare `@AnyContext` itself, which holds its body to
  /// the rule like any other. An entry no analysed module defines cannot
  /// be shown to keep it.
  private mutating func entryDiagnostics() -> [KernelDiagnostic] {
    guard !annotations.entries.isEmpty else { return [] }
    var exported: [String: [String]] = [:]
    for symbol in program.order {
      guard let function = program.functions[symbol], function.hasBody else { continue }
      for attribute in function.attributes where attribute.hasPrefix("asmname \"") {
        exported[String(attribute.dropFirst(9).dropLast()), default: []].append(symbol)
      }
    }
    var result: [KernelDiagnostic] = []
    for entry in annotations.entries {
      guard let symbols = exported[entry] else {
        result.append(
          KernelDiagnostic(
            code: "TARWIN-K0001", position: nil,
            message:
              "entry '\(entry)' is entered in @AnyContext but no analysed module defines it"))
        continue
      }
      for symbol in symbols {
        guard let function = program.functions[symbol] else { continue }
        // The exported symbol is either the function itself or the
        // C-convention thunk the compiler made for it, whose body is one
        // call of the function the programmer wrote.
        var roots: [SILFunction] = []
        if function.attributes.contains("thunk") {
          for case .apply(let callee, _, _) in function.events {
            if case .function(let target) = callee.origin, let target = program.functions[target] {
              roots.append(target)
            }
          }
        } else {
          roots.append(function)
        }
        for root in roots {
          switch context(of: root) {
          case .anyContext, .asserted:
            break
          case .sleepable, .inherited:
            result.append(
              KernelDiagnostic(
                code: "TARWIN-K0001", position: root.position ?? function.position,
                message:
                  "'\(root.name)' is entered from assembly as '\(entry)', where nothing may block, but does not declare @AnyContext"
              ))
          }
        }
      }
    }
    return result
  }

  /// Every function target an application may statically denote. Merged SSA
  /// and memory provenance keeps each control-flow alternative; using only
  /// the first would let a vector-using closure hide behind another branch's
  /// callee.
  private static func invokedFunctionTargets(of callee: SILValue) -> [String] {
    var result: [String] = []
    var origins = callee.provenanceOrigins
    if let indirect = callee.indirectOrigin { origins.append(indirect) }
    for origin in origins {
      guard case .function(let target) = origin, !result.contains(target) else { continue }
      result.append(target)
    }
    return result
  }

  /// The one function target an application statically denotes, when exactly
  /// one is known. Context discipline still treats a converted or partially
  /// applied value as indirect; this provenance is only for proofs that must
  /// know which body control reaches. A bracket entry point may not be
  /// recognized through a union: invoking either `save` or an unrelated body
  /// is not proof that the lazy save happened on the edge actually taken.
  private static func invokedFunctionTarget(of callee: SILValue) -> String? {
    let targets = invokedFunctionTargets(of: callee)
    return targets.count == 1 ? targets[0] : nil
  }

  /// Function bodies an application may reach either as its callee or through
  /// captures of the function value it invokes. A reabstraction thunk is the
  /// important second case: the thunk symbol is the callee, but the closure
  /// carried in its partial application is the body that can contain vector
  /// use. SSA captures are acyclic; the identity guard keeps shared capture
  /// DAGs linear. Exact aggregate captures are part of the same handoff.
  private static func applicationFunctionTargets(of callee: SILValue) -> [String] {
    var result: [String] = []
    var pending = [callee]
    var seen: Set<Int> = []
    while let value = pending.popLast() {
      if value.provenanceID >= 0, !seen.insert(value.provenanceID).inserted { continue }
      for target in invokedFunctionTargets(of: value) where !result.contains(target) {
        result.append(target)
      }
      pending.append(contentsOf: value.captures)
      if let elements = value.elements { pending.append(contentsOf: elements) }
    }
    return result
  }

  /// Entry-parameter positions carried anywhere in a value's capture or
  /// aggregate provenance. The graph is acyclic; the identity guard keeps a
  /// shared capture DAG linear rather than exponential.
  private static func transitiveParameterPositions(of value: SILValue) -> Set<Int> {
    var result = value.parameterPositions
    var pending = value.captures + (value.elements ?? [])
    var seen: Set<Int> = []
    while let current = pending.popLast() {
      if current.provenanceID >= 0, !seen.insert(current.provenanceID).inserted { continue }
      result.formUnion(current.parameterPositions)
      pending.append(contentsOf: current.captures)
      if let elements = current.elements { pending.append(contentsOf: elements) }
    }
    return result
  }

  /// Function bodies an application may reach, including the closed-world
  /// implementations of witness and class dispatches. Indirect erasure still
  /// matters to context discipline; here the question is only which body the
  /// edge can execute, so every static alternative contributes.
  private func applicationTargetSymbols(of callee: SILValue, in function: SILFunction) -> [String] {
    var result = Self.applicationFunctionTargets(of: callee)
    var pending = [callee]
    var seen: Set<Int> = []
    while let value = pending.popLast() {
      if value.provenanceID >= 0, !seen.insert(value.provenanceID).inserted { continue }
      var origins = value.provenanceOrigins
      if let indirect = value.indirectOrigin { origins.append(indirect) }
      for origin in origins {
        let targets: [String]
        switch origin {
        case .function:
          targets = []
        case .witness(let key, let type):
          targets = witnessTargets(key: key, type: type, in: function)
        case .classMethod(let key):
          targets = program.classMethods[key] ?? []
        case .parameter, .unknown:
          targets = []
        }
        for target in targets where !result.contains(target) { result.append(target) }
      }
      pending.append(contentsOf: value.captures)
      if let elements = value.elements { pending.append(contentsOf: elements) }
    }
    return result
  }

  /// Function bodies named by the root provenance of `value` itself. Unlike
  /// `applicationTargetSymbols`, captures and aggregate elements are not
  /// alternatives of the value being applied. They are inputs to the body the
  /// root names, a distinction parameter binding needs when a partial
  /// application carries a closure into a helper or reabstraction thunk.
  private func rootApplicationTargetSymbols(of value: SILValue, in function: SILFunction) -> [String] {
    var result: [String] = []
    var origins = value.provenanceOrigins
    if let indirect = value.indirectOrigin, !origins.contains(indirect) {
      origins.append(indirect)
    }
    for origin in origins {
      let targets: [String]
      switch origin {
      case .function(let target):
        targets = [target]
      case .witness(let key, let type):
        targets = witnessTargets(key: key, type: type, in: function)
      case .classMethod(let key):
        targets = program.classMethods[key] ?? []
      case .parameter, .unknown:
        targets = []
      }
      for target in targets where !result.contains(target) { result.append(target) }
    }
    return result
  }

  /// Exact positional inputs an application of `callee` gives one resolved
  /// root body. Explicit operands fill the remaining leading positions while
  /// the flattened capture suffix fills trailing positions. Correct SIL
  /// saturates every entry parameter exactly once; anything else is no shape
  /// the checker may guess about, so the caller treats nil as unanalyzed
  /// evidence rather than dropping part of the input list.
  private func positionalApplicationInputs(
    callee: SILValue,
    arguments: [SILValue],
    entryParameterCount: Int
  ) -> [(position: Int, value: SILValue)]? {
    guard !callee.captureSuffixIsAmbiguous,
      callee.captures.count <= entryParameterCount,
      arguments.count + callee.captures.count == entryParameterCount
    else { return nil }
    var inputs: [(position: Int, value: SILValue)] = []
    for (position, argument) in arguments.enumerated() {
      inputs.append((position: position, value: argument))
    }
    let firstCapturePosition = entryParameterCount - callee.captures.count
    for (index, capture) in callee.captures.enumerated() {
      inputs.append((position: firstCapturePosition + index, value: capture))
    }
    return inputs
  }

  /// Least fixed point of the function bodies each entry parameter may
  /// representationally be. Ordinary call edges bind arguments exactly by
  /// position. Captures of a partial application are seeded against the root
  /// body's trailing entry parameters: SIL partial application saturates the
  /// parameter list from its end, and the eventual application of the partial
  /// object enters that body with those captures rather than passing them
  /// through the later call site. Reverse forwarding edges and applications
  /// whose callee is itself a parameter then propagate bindings through
  /// higher-order adapters in one positional lattice.
  private func parameterFunctionBindings() -> [ParameterUseKey: Set<String>] {
    var bindings: [ParameterUseKey: Set<String>] = [:]
    var edges: Set<ParameterForwardEdge> = []
    var dependents: [ParameterUseKey: [ParameterForwardEdge]] = [:]
    var parameterCallees: [ParameterUseKey: [(source: String, callee: SILValue, arguments: [SILValue])]] = [:]
    var work: [ParameterUseKey] = []

    func addBindings(_ targets: Set<String>, to key: ParameterUseKey) {
      guard !targets.isEmpty else { return }
      var inherited = bindings[key] ?? []
      let count = inherited.count
      inherited.formUnion(targets)
      guard inherited.count != count else { return }
      bindings[key] = inherited
      work.append(key)
    }

    func bind(
      _ argument: SILValue,
      from source: SILFunction,
      to target: String,
      position: Int
    ) {
      let key = ParameterUseKey(function: target, position: position)
      // Binding is about every body this value can make reachable after the
      // callee destructures or reinvokes it, not only the root object. Exact
      // aggregate and capture provenance therefore contributes its nested
      // function alternatives here; the root-only resolver remains what names
      // the body entered by the application instruction itself.
      addBindings(Set(applicationTargetSymbols(of: argument, in: source)), to: key)
      for callerPosition in Self.transitiveParameterPositions(of: argument) {
        let edge = ParameterForwardEdge(
          caller: source.symbol, callerPosition: callerPosition,
          callee: target, calleePosition: position)
        guard edges.insert(edge).inserted else { continue }
        dependents[ParameterUseKey(function: edge.caller, position: edge.callerPosition), default: []]
          .append(edge)
        let callerKey = ParameterUseKey(function: edge.caller, position: edge.callerPosition)
        if bindings[callerKey]?.isEmpty == false { work.append(callerKey) }
      }
    }

    func seedCaptures(of value: SILValue, in source: SILFunction) {
      var pending = [value]
      var seen: Set<Int> = []
      while let current = pending.popLast() {
        if current.provenanceID >= 0, !seen.insert(current.provenanceID).inserted {
          continue
        }
        if !current.captures.isEmpty {
          for target in rootApplicationTargetSymbols(of: current, in: source) {
            guard let targetFunction = program.functions[target],
              targetFunction.entryParameters.count >= current.captures.count
            else { continue }
            let firstCapturePosition = targetFunction.entryParameters.count - current.captures.count
            for (index, capture) in current.captures.enumerated() {
              bind(capture, from: source, to: target, position: firstCapturePosition + index)
            }
          }
        }
        pending.append(contentsOf: current.captures)
        if let elements = current.elements { pending.append(contentsOf: elements) }
      }
    }

    for (_, function) in program.functions where function.hasBody {
      for case .apply(let callee, let arguments, _) in function.events {
        seedCaptures(of: callee, in: function)
        for argument in arguments { seedCaptures(of: argument, in: function) }
        for position in Self.transitiveParameterPositions(of: callee) {
          let key = ParameterUseKey(function: function.symbol, position: position)
          parameterCallees[key, default: []].append((source: function.symbol, callee: callee, arguments: arguments))
        }
        for target in rootApplicationTargetSymbols(of: callee, in: function) {
          guard let targetFunction = program.functions[target] else { continue }
          for (position, argument) in arguments.enumerated()
          where position < targetFunction.entryParameters.count {
            bind(argument, from: function, to: target, position: position)
          }
        }
      }
    }

    while let key = work.popLast() {
      guard let targets = bindings[key], !targets.isEmpty else { continue }
      for edge in dependents[key] ?? [] {
        addBindings(targets, to: ParameterUseKey(function: edge.callee, position: edge.calleePosition))
      }
      // A parameter may itself be the applied value. Once a body is bound at
      // that position, the application instruction is an ordinary positional
      // call into that body. This is the same least fixed point rather than a
      // second approximation: routing a function through a parameter callee
      // can expose further forwarding edges, which in turn bind further
      // concrete bodies.
      for use in parameterCallees[key] ?? [] {
        guard let source = program.functions[use.source] else { continue }
        for target in targets {
          guard let targetFunction = program.functions[target] else { continue }
          for (position, argument) in use.arguments.enumerated()
          where position < targetFunction.entryParameters.count {
            bind(argument, from: source, to: target, position: position)
          }
        }
      }
    }
    return bindings
  }

  /// Least fixed point of the entry parameters each function may invoke in
  /// its dynamic extent. A direct use is an application whose callee carries
  /// the parameter's positional provenance. Forwarding edges are exact by
  /// input position: when caller parameter `q` is passed as callee parameter
  /// `i`, every use of `i` in the callee is a use of `q` in the caller. The
  /// inputs of a partial application are its remaining explicit operands plus
  /// its flattened trailing capture suffix; a capture merely carried into a
  /// known inactive callee is not use, while an unknown callee remains
  /// fail-closed evidence because nothing proves which input it invokes.
  /// Reverse edges keep propagation proportional to the printed higher-order
  /// call graph rather than quadratic in module size.
  private func invokedParameterPositions() -> [String: Set<Int>] {
    var used: [String: Set<Int>] = [:]
    var edges: Set<ParameterForwardEdge> = []

    func markTransitiveInputsAsUsed(
      _ values: [SILValue],
      ofSymbol symbol: String,
      into used: inout [String: Set<Int>]
    ) {
      for value in values {
        for position in Self.transitiveParameterPositions(of: value) {
          used[symbol, default: []].insert(position)
        }
      }
    }

    for (symbol, function) in program.functions where function.hasBody {
      for case .apply(let callee, let arguments, _) in function.events {
        let targets = rootApplicationTargetSymbols(of: callee, in: function)
        if targets.isEmpty {
          // The object being applied may itself be an entry parameter. Even
          // when it is not, an opaque callee may invoke any function value it
          // carries or receives; nothing narrower is proven.
          markTransitiveInputsAsUsed([callee] + arguments, ofSymbol: symbol, into: &used)
          continue
        }

        for position in callee.parameterPositions {
          used[symbol, default: []].insert(position)
        }
        var unanalyzedInputs: [SILValue] = []
        for target in targets {
          guard let targetFunction = program.functions[target], targetFunction.hasBody,
            let inputs = positionalApplicationInputs(
              callee: callee, arguments: arguments,
              entryParameterCount: targetFunction.entryParameters.count)
          else {
            unanalyzedInputs = arguments + callee.captures
            continue
          }
          for input in inputs {
            for callerPosition in Self.transitiveParameterPositions(of: input.value) {
              edges.insert(
                ParameterForwardEdge(
                  caller: symbol, callerPosition: callerPosition,
                  callee: target, calleePosition: input.position))
            }
          }
        }
        markTransitiveInputsAsUsed(unanalyzedInputs, ofSymbol: symbol, into: &used)
      }
    }

    var dependents: [ParameterUseKey: [ParameterForwardEdge]] = [:]
    for edge in edges {
      dependents[ParameterUseKey(function: edge.callee, position: edge.calleePosition), default: []]
        .append(edge)
    }
    var work: [ParameterUseKey] = []
    for (symbol, positions) in used {
      for position in positions { work.append(ParameterUseKey(function: symbol, position: position)) }
    }
    while let key = work.popLast() {
      for edge in dependents[key] ?? [] {
        guard used[edge.caller, default: []].insert(edge.callerPosition).inserted else { continue }
        work.append(ParameterUseKey(function: edge.caller, position: edge.callerPosition))
      }
    }
    return used
  }

  /// Whether this application can execute one of `closures` because that
  /// closure is passed at a parameter position the callee may invoke. The
  /// caller-edge test is intentionally positional: passing a vector closure
  /// to a different, unused function parameter is not itself vector use. A
  /// callee whose body or parameter shape is not statically available is
  /// fail-closed evidence, because nothing proves that it does not invoke the
  /// function value it receives.
  private func applicationPassesFloatingPointClosure(
    callee: SILValue,
    arguments: [SILValue],
    in function: SILFunction,
    closures: Set<String>,
    invokedParameters: [String: Set<Int>]
  ) -> Bool {
    func carriesVectorClosure(_ value: SILValue) -> Bool {
      Self.applicationFunctionTargets(of: value).contains(where: { closures.contains($0) })
    }
    let targets = rootApplicationTargetSymbols(of: callee, in: function)
    let unpositionedInputs = arguments + callee.captures
    if targets.isEmpty { return unpositionedInputs.contains(where: carriesVectorClosure) }
    var unanalyzedTarget = false
    for target in targets {
      guard let targetFunction = program.functions[target], targetFunction.hasBody,
        let inputs = positionalApplicationInputs(
          callee: callee, arguments: arguments,
          entryParameterCount: targetFunction.entryParameters.count)
      else {
        unanalyzedTarget = true
        continue
      }
      let invoked = invokedParameters[target] ?? []
      for input in inputs where invoked.contains(input.position) {
        if carriesVectorClosure(input.value) { return true }
      }
    }
    return unanalyzedTarget && unpositionedInputs.contains(where: carriesVectorClosure)
  }

  /// Closures whose execution can use floating-point or vector state. The
  /// source-level rule lets a closure written inside `@KernelFloatingPoint`
  /// mention those types, so execution of that closure is part of the outer
  /// function's bracketed use. Direct floating-point events count whether
  /// they are ordinary instructions or a floating-point return terminator.
  /// Uses propagate through statically denoted closure applications and
  /// through exact positional forwarding into helpers that invoke the
  /// parameter receiving the closure; neither a forwarding closure nor a
  /// small non-escaping helper can move vector execution outside the proof.
  private func floatingPointClosures(invokedParameters: [String: Set<Int>]) -> Set<String> {
    var result: Set<String> = []
    var dependents: [String: Set<String>] = [:]
    for (symbol, function) in program.functions where KernelContextChecker.isClosure(function) {
      var direct = false
      for event in function.events {
        switch event {
        case .floatingPoint:
          direct = true
        case .apply(let callee, let arguments, _):
          let targets = rootApplicationTargetSymbols(of: callee, in: function)
          for target in targets {
            dependents[target, default: []].insert(symbol)
          }
          var unanalyzedTarget = targets.isEmpty
          for target in targets {
            guard let targetFunction = program.functions[target], targetFunction.hasBody,
              let inputs = positionalApplicationInputs(
                callee: callee, arguments: arguments,
                entryParameterCount: targetFunction.entryParameters.count)
            else {
              unanalyzedTarget = true
              continue
            }
            let invoked = invokedParameters[target] ?? []
            for input in inputs where invoked.contains(input.position) {
              for dependency in Self.applicationFunctionTargets(of: input.value)
              where dependency != symbol {
                dependents[dependency, default: []].insert(symbol)
              }
            }
          }
          if unanalyzedTarget {
            for input in arguments + callee.captures {
              for dependency in Self.applicationFunctionTargets(of: input)
              where dependency != symbol {
                dependents[dependency, default: []].insert(symbol)
              }
            }
          }
        case .reference, .sleepingFlags:
          break
        }
      }
      if direct { result.insert(symbol) }
    }

    var work = Array(result)
    while let target = work.popLast() {
      for dependent in dependents[target] ?? [] where result.insert(dependent).inserted {
        work.append(dependent)
      }
    }
    return result
  }

  /// Observe the floating-point bracket over the function's control-flow
  /// graph. The lattice has only the three bracket states, so the forward
  /// fixed point is small and exact for the questions the rule asks: whether
  /// some path reaches vector use before a save, some path reaches vector use
  /// after a restore, or some path returns while a save remains unrestored.
  /// Merges keep every reaching state rather than choosing one; a violation
  /// on any feasible control-flow path is a violation of the function.
  private func floatingPointBracketObservation(
    of function: SILFunction,
    saves: Set<String>,
    restores: Set<String>,
    floatingPointClosures: Set<String>,
    invokedParameters: [String: Set<Int>]
  ) -> FloatingPointBracketObservation {
    func invokedBracketTarget(of callee: SILValue) -> String? {
      Self.invokedFunctionTarget(of: callee)
    }

    var observation = FloatingPointBracketObservation()
    for event in function.events {
      if case .apply(let callee, _, _) = event, let target = invokedBracketTarget(of: callee) {
        if saves.contains(target) { observation.sawSave = true }
        if restores.contains(target) { observation.sawRestore = true }
      }
    }

    var blocks = function.basicBlocks
    if blocks.isEmpty, !function.events.isEmpty {
      // Compiler SIL always has basic blocks. This fallback keeps malformed
      // or minimized textual input fail-closed instead of silently exempting
      // it from the bracket rule.
      blocks = [
        SILBasicBlock(
          label: "bb0", eventRange: 0..<function.events.count, successors: [],
          exitsFunction: true, stopsWithoutReturn: false)
      ]
    }
    guard let entry = blocks.indices.first else { return observation }
    var indexes: [String: Int] = [:]
    for index in blocks.indices where indexes[blocks[index].label] == nil {
      indexes[blocks[index].label] = index
    }

    func advance(_ state: FloatingPointBracketState, event: SILEvent) -> FloatingPointBracketState {
      switch event {
      case .reference:
        return state
      case .apply(let callee, let arguments, _):
        if rootApplicationTargetSymbols(of: callee, in: function).contains(where: {
          floatingPointClosures.contains($0)
        })
          || applicationPassesFloatingPointClosure(
            callee: callee, arguments: arguments, in: function,
            closures: floatingPointClosures, invokedParameters: invokedParameters)
        {
          switch state {
          case .beforeSave:
            observation.useBeforeSave = true
          case .inside:
            break
          case .afterRestore:
            observation.useAfterRestore = true
          }
        }
        guard let target = invokedBracketTarget(of: callee) else { return state }
        var result = state
        if saves.contains(target) { result = .inside }
        if restores.contains(target) { result = .afterRestore }
        return result
      case .floatingPoint(_, let terminator):
        guard !terminator else { return state }
        switch state {
        case .beforeSave:
          observation.useBeforeSave = true
        case .inside:
          break
        case .afterRestore:
          observation.useAfterRestore = true
        }
        return state
      case .sleepingFlags:
        return state
      }
    }

    // A block is revisited only when its input gains a state it did not
    // have. With three states total, every block is therefore interpreted at
    // most three times: cyclic graphs still converge exactly, and the check's
    // cost follows the printed CFG rather than its dynamic loop trip count.
    var inputs: [Int: Set<FloatingPointBracketState>] = [entry: [.beforeSave]]
    var worklist = [entry]
    var inWorklist: Set<Int> = [entry]
    while let blockIndex = worklist.popLast() {
      inWorklist.remove(blockIndex)
      guard let entering = inputs[blockIndex], !entering.isEmpty else { continue }
      let block = blocks[blockIndex]
      var outputs: Set<FloatingPointBracketState> = []
      for initial in entering {
        var state = initial
        for event in function.events[block.eventRange] {
          state = advance(state, event: event)
        }
        outputs.insert(state)
      }

      let malformedFallthrough = block.successors.isEmpty && !block.exitsFunction
        && !block.stopsWithoutReturn
      if (block.exitsFunction || malformedFallthrough), outputs.contains(.inside) {
        observation.exitWithoutRestore = true
      }

      var targets: [Int] = []
      var unknownSuccessor = false
      for label in block.successors {
        if let target = indexes[label] {
          targets.append(target)
        } else {
          unknownSuccessor = true
        }
      }
      if unknownSuccessor {
        // A terminator the parser cannot resolve is not permission to assume
        // anything about control flow. Propagate conservatively to every
        // block; the fixed point remains tiny and malformed input is checked
        // rather than exempted.
        targets = Array(blocks.indices)
      }
      for target in targets {
        let existing = inputs[target] ?? []
        let added = outputs.subtracting(existing)
        guard !added.isEmpty else { continue }
        inputs[target] = existing.union(added)
        if inWorklist.insert(target).inserted { worklist.append(target) }
      }
    }
    return observation
  }

  /// Rule 2: floating-point and vector types appear only in functions
  /// marked `@KernelFloatingPoint` and the closures written in them, and
  /// section 12.10 rule 2: such a function brackets its use with the lazy
  /// save of the current user state and restores that state before any
  /// return. The bracket's entry points are the functions carrying the
  /// `tarwin.floatingpoint.save`/`tarwin.floatingpoint.restore` semantics
  /// and the symbols an annotation file states as `fpsave`/`fprestore`.
  ///
  /// The bracket half is the checkable core of the rule, not a proof of it:
  /// the marked function must itself invoke a save before vector state is
  /// used and a restore after that use on every control-flow path through its
  /// own body. Applying a statically denoted closure whose body uses vector
  /// state counts as use at the application edge, because the source-level
  /// rule admits that closure only as part of the marked function's bracket.
  /// That refuses the cases the rule exists for — no bracket at
  /// all, a save or restore never performed, use outside the bracket, a
  /// conditional path around either half and a return with a save still
  /// unrestored — while what it cannot see (a bracketing helper reached
  /// through an opaque function value) stays with the composition, whose
  /// bracket contract must additionally be safe under nesting and interrupted
  /// execution. A program that declares no save or no restore entry point
  /// cannot satisfy the rule at all, so every marked function in it is
  /// refused rather than the marking being accepted as decoration.
  public func floatingPointDiagnostics() -> [KernelDiagnostic] {
    var saves = annotations.floatingPointSaves
    var restores = annotations.floatingPointRestores
    for (symbol, function) in program.functions {
      if function.semantics.contains(KernelSemantics.floatingPointSave) { saves.insert(symbol) }
      if function.semantics.contains(KernelSemantics.floatingPointRestore) { restores.insert(symbol) }
    }
    var allowed: Set<String> = []
    var work: [String] = []
    for (symbol, function) in program.functions
    where function.semantics.contains(KernelSemantics.floatingPoint) {
      allowed.insert(symbol)
      work.append(symbol)
    }
    while let symbol = work.popLast() {
      for case .reference(let target, _) in program.functions[symbol]?.events ?? [] {
        guard let callee = program.functions[target], KernelContextChecker.isClosure(callee),
          allowed.insert(target).inserted
        else { continue }
        work.append(target)
      }
    }
    let invokedParameters = invokedParameterPositions()
    let closuresUsingFloatingPoint = floatingPointClosures(invokedParameters: invokedParameters)
    var result: [KernelDiagnostic] = []
    for symbol in program.order {
      guard let function = program.functions[symbol], function.hasBody else { continue }
      if !allowed.contains(symbol) {
        for case .floatingPoint(let position, _) in function.events {
          result.append(
            KernelDiagnostic(
              code: "", position: position ?? function.position,
              message:
                "'\(function.name)' uses a floating-point or vector type outside @KernelFloatingPoint"
            ))
        }
      }
      guard function.semantics.contains(KernelSemantics.floatingPoint) else { continue }
      guard !(saves.isEmpty || restores.isEmpty) else {
        result.append(
          KernelDiagnostic(
            code: "", position: function.position,
            message:
              "'\(function.name)' is @KernelFloatingPoint in a program that declares no complete floating-point bracket, so its use cannot be bracketed with the section 12.10 lazy save and restore"
          ))
        continue
      }
      let bracket = floatingPointBracketObservation(
        of: function, saves: saves, restores: restores,
        floatingPointClosures: closuresUsingFloatingPoint,
        invokedParameters: invokedParameters)
      if !bracket.sawSave {
        result.append(
          KernelDiagnostic(
            code: "", position: function.position,
            message:
              "'\(function.name)' is @KernelFloatingPoint but never performs the bracketing lazy save of the current user floating-point and vector state"
          ))
      }
      if !bracket.sawRestore {
        result.append(
          KernelDiagnostic(
            code: "", position: function.position,
            message:
              "'\(function.name)' is @KernelFloatingPoint but never restores the saved user floating-point and vector state before returning"
          ))
      }
      if bracket.sawSave, bracket.useBeforeSave {
        result.append(
          KernelDiagnostic(
            code: "", position: function.position,
            message:
              "'\(function.name)' uses floating-point or vector state before the bracketing lazy save"
          ))
      }
      if bracket.useAfterRestore {
        result.append(
          KernelDiagnostic(
            code: "", position: function.position,
            message:
              "'\(function.name)' uses floating-point or vector state after the final restore of the user state it saved"
          ))
      }
      if bracket.sawRestore, bracket.exitWithoutRestore {
        result.append(
          KernelDiagnostic(
            code: "", position: function.position,
            message:
              "'\(function.name)' has a control-flow path that returns without restoring the saved user floating-point and vector state"
          ))
      }
    }
    return unique(result)
  }

  /// The activation bound a function states, or nil when it states none.
  /// Zero and malformed values state nothing. For a direct self-recursive
  /// function the usable bound must additionally be greater than one; a
  /// stated bound of one is meaningful only to a member of a cycle through
  /// other functions, where it says that member appears once in the cycle's
  /// worst activation charge.
  static func statedActivationLimit(of function: SILFunction) -> Int? {
    for value in function.semantics where value.hasPrefix(KernelSemantics.recursionBoundPrefix) {
      if let bound = Int(value.dropFirst(KernelSemantics.recursionBoundPrefix.count)), bound > 0 {
        return bound
      }
    }
    return nil
  }

  /// Rule 5 (`TARWIN-K0002`): a function on a call cycle states its depth.
  /// Direct recursion needs a bound above one; a cycle through several
  /// functions is accepted when every member states a bound, matching the
  /// charge kcore's stack analysis gives the cycle (KC-026).
  public func recursionDiagnostics() -> [KernelDiagnostic] {
    // Tarjan's strongly connected components, iteratively: kernel call
    // chains are far deeper than a host stack should be trusted with.
    var indexOf: [String: Int] = [:]
    var low: [String: Int] = [:]
    var onStack: Set<String> = []
    var stack: [String] = []
    var selfRecursive: Set<String> = []
    var next = 0
    var result: [KernelDiagnostic] = []
    let parameterBindings = parameterFunctionBindings()

    // A closure is part of the function it is written in: what it calls,
    // that function calls.
    func edges(_ symbol: String) -> [String] {
      var out: [String] = []
      var bodies = [symbol]
      var seen: Set<String> = [symbol]
      while let body = bodies.popLast() {
        guard let bodyFunction = program.functions[body] else { continue }
        for event in bodyFunction.events {
          switch event {
          case .reference(let target, _):
            if let callee = program.functions[target], callee.hasBody,
              KernelContextChecker.isClosure(callee), seen.insert(target).inserted
            {
              bodies.append(target)
            }
          case .apply(let callee, let arguments, _):
            // A closed Embedded Swift program names every witness-table and
            // vtable implementation a dynamic dispatch can reach. Those edges
            // are as real for recursion as a direct function_ref; omitting
            // them would make dispatch a way to hide an unbounded cycle from
            // TARWIN-K0002. A locally formed or partially applied value names
            // the root body its application enters. Captured function values
            // are not additional targets of this instruction; the positional
            // binding fixed point gives them to the body that receives them.
            let calleeTargets = rootApplicationTargetSymbols(of: callee, in: bodyFunction)
            var targets: [String] = []
            var targetSeen: Set<String> = []
            for target in calleeTargets where targetSeen.insert(target).inserted {
              targets.append(target)
            }

            // An application of an entry parameter is an edge to every body
            // the closed program can have bound at that exact position. The
            // edge belongs to this body, not to the call site that supplied
            // the value: the callee's frame is active while the body runs,
            // so shortcutting it would understate both cycle membership and
            // the activations a stated bound has to cover.
            var hasResolvedTarget = !calleeTargets.isEmpty
            var unanalyzedTarget = false
            for position in Self.transitiveParameterPositions(of: callee) {
              let key = ParameterUseKey(function: body, position: position)
              if let bound = parameterBindings[key], !bound.isEmpty {
                hasResolvedTarget = true
                for target in bound.sorted() where targetSeen.insert(target).inserted {
                  targets.append(target)
                }
              } else {
                unanalyzedTarget = true
              }
            }
            if !hasResolvedTarget { unanalyzedTarget = true }

            // A target whose body or parameter shape cannot be read may still
            // invoke a function value handed to it. In that case keep the
            // positive targets carried by explicit operands and captures as
            // fail-closed edges of this body. When the target can be read, no
            // shortcut is needed: the exact edge appears inside that target
            // through the positional binding fixed point above.
            for target in targets {
              guard let targetFunction = program.functions[target], targetFunction.hasBody,
                positionalApplicationInputs(
                  callee: callee, arguments: arguments,
                  entryParameterCount: targetFunction.entryParameters.count) != nil
              else {
                unanalyzedTarget = true
                continue
              }
            }
            if unanalyzedTarget {
              for input in arguments + callee.captures {
                for dependency in applicationTargetSymbols(of: input, in: bodyFunction)
                where targetSeen.insert(dependency).inserted {
                  targets.append(dependency)
                }
              }
            }

            for target in targets {
              guard let callee = program.functions[target], callee.hasBody,
                !KernelContextChecker.isClosure(callee)
              else { continue }
              out.append(target)
            }
          default:
            break
          }
        }
      }
      return out
    }

    for root in program.order where indexOf[root] == nil {
      guard let function = program.functions[root], function.hasBody,
        !KernelContextChecker.isClosure(function)
      else { continue }
      var frames: [(symbol: String, edges: [String], next: Int)] = []
      func open(_ symbol: String) {
        indexOf[symbol] = next
        low[symbol] = next
        next += 1
        stack.append(symbol)
        onStack.insert(symbol)
        let adjacent = edges(symbol)
        if adjacent.contains(symbol) { selfRecursive.insert(symbol) }
        frames.append((symbol, adjacent, 0))
      }
      open(root)
      while !frames.isEmpty {
        let top = frames.count - 1
        let symbol = frames[top].symbol
        if frames[top].next < frames[top].edges.count {
          let target = frames[top].edges[frames[top].next]
          frames[top].next += 1
          if indexOf[target] == nil {
            open(target)
          } else if onStack.contains(target) {
            low[symbol] = min(low[symbol]!, indexOf[target]!)
          }
          continue
        }
        frames.removeLast()
        if let parent = frames.last?.symbol { low[parent] = min(low[parent]!, low[symbol]!) }
        guard low[symbol] == indexOf[symbol] else { continue }
        var component: [String] = []
        while let member = stack.popLast() {
          onStack.remove(member)
          component.append(member)
          if member == symbol { break }
        }
        let recursive = component.count > 1 || selfRecursive.contains(symbol)
        guard recursive else { continue }
        for member in component.reversed() {
          guard let function = program.functions[member] else { continue }
          let bound = KernelContextChecker.statedActivationLimit(of: function)
          if selfRecursive.contains(member) {
            if bound == nil {
              result.append(
                KernelDiagnostic(
                  code: "TARWIN-K0002", position: function.position,
                  message: "'\(function.name)' is recursive without a stated depth bound"))
            } else if bound == 1 {
              result.append(
                KernelDiagnostic(
                  code: "TARWIN-K0002", position: function.position,
                  message:
                    "'\(function.name)' is directly recursive with a stated depth bound of one; direct recursion needs a bound above one"
                ))
            }
          } else if component.count > 1, bound == nil {
            result.append(
              KernelDiagnostic(
                code: "TARWIN-K0002", position: function.position,
                message:
                  "'\(function.name)' is on a call cycle through \(component.count) functions without a stated depth bound"
              ))
          }
        }
      }
    }
    return unique(result)
  }

  /// The stated recursion bounds, by symbol, for the stack-depth analysis.
  public func recursionBounds() -> [(symbol: String, activations: Int)] {
    var result: [(symbol: String, activations: Int)] = []
    for symbol in program.order {
      if let function = program.functions[symbol],
        let bound = KernelContextChecker.statedActivationLimit(of: function)
      {
        result.append((symbol, bound))
      }
    }
    return result
  }

  /// The program's asserted-context evidence debt, in a stable order.
  ///
  /// `@_semantics("tarwin.context.any.asserted")` states a context the check
  /// does not prove from the body, and an `anycontext` annotation states the
  /// same for a foreign routine whose machine code the check cannot read.
  /// Both are deliberate escape hatches a composition must justify, so the
  /// composition needs the exact inventory of what it is trusting: grepping
  /// one package's sources cannot produce it, because the debt may sit in a
  /// dependency module the composition only reads as SIL. The report
  /// distinguishes the two forms because their justification differs: a
  /// semantics assertion is discharged by reading the Swift body it hides,
  /// while an annotation assertion is discharged by the foreign routine's
  /// own evidence. The Embedded Swift core library's assumed context is not
  /// debt and is not listed: it is the compiler's contract under section
  /// 8.2, not a claim the kernel makes about itself.
  ///
  /// Each row is `(symbol, assertedBy)` where `assertedBy` is `semantics`
  /// for the attribute form and `annotation` for the foreign-routine form.
  /// Rows are ordered as the program's symbols are, with the annotated
  /// foreign routines that no analysed module defines sorted after them, so
  /// the inventory is byte-identical for an unchanged program.
  public func contextDebt() -> [(symbol: String, assertedBy: String)] {
    var result: [(symbol: String, assertedBy: String)] = []
    var definedAnnotations: Set<String> = []
    for symbol in program.order {
      guard let function = program.functions[symbol] else { continue }
      if annotations.anyContext.contains(symbol) { definedAnnotations.insert(symbol) }
      if function.semantics.contains(KernelSemantics.anyContextAsserted) {
        result.append((symbol, "semantics"))
      } else if function.isForeign, annotations.anyContext.contains(symbol) {
        result.append((symbol, "annotation"))
      }
    }
    for symbol in annotations.anyContext.sorted()
    where !definedAnnotations.contains(symbol) && program.functions[symbol] == nil {
      result.append((symbol, "annotation"))
    }
    return result
  }

  private func unique(_ diagnostics: [KernelDiagnostic]) -> [KernelDiagnostic] {
    var seen: Set<KernelDiagnostic> = []
    return diagnostics.filter { seen.insert($0).inserted }
  }
}
