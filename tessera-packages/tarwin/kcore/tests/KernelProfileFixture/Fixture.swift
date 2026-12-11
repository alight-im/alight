// Fixture for check-kernel-profile.sh: one module that keeps the Tarwin
// section 8.1 profile, and, behind one compilation condition each, the
// smallest program that breaks each rule.

public enum KernelAllocationContext: UInt8 {
  case sleepable = 0
  case anyContext = 1
}

public protocol Lock {
  @_semantics("tarwin.context.any")
  mutating func lock()
  @_semantics("tarwin.context.sleepable")
  mutating func lockSleeping()
}

public struct Spin: Lock {
  var word: UInt64 = 0

  @_semantics("tarwin.context.any")
  public init() {}

  @_semantics("tarwin.context.any")
  public mutating func lock() { word &+= 1 }

  #if WITNESS_SLEEPS
    @_semantics("tarwin.context.any")
    public mutating func lockSleeping() { sleeps() }
  #else
    public mutating func lockSleeping() { sleeps() }
  #endif

  @_semantics("tarwin.context.any")
  public mutating func withLock<R>(_ body: (inout UInt64) -> R) -> R {
    lock()
    return body(&word)
  }
}

@_silgen_name("fixture_c_routine")
func cRoutine(_ value: UInt64) -> UInt64

@_semantics("tarwin.context.sleepable")
public func sleeps() {}

@_semantics("tarwin.context.any")
public func leaf(_ value: Int) -> Int { value &+ 1 }

/// Everything `@AnyContext` code may do.
@_semantics("tarwin.context.any")
public func keepsTheProfile<L: Lock>(_ spin: inout Spin, _ lock: inout L, _ body: () -> Void) -> Int
{
  spin.lock()
  lock.lock()
  body()
  defer { _ = leaf(1) }
  let flags = KernelAllocationContext.anyContext
  return spin.withLock { word in
    word &+= UInt64(flags.rawValue)
    return leaf(3)
  }
}

/// `@Sleepable` code may do all of it and block as well.
public func sleepableCaller(_ spin: inout Spin, _ flags: KernelAllocationContext) -> Bool {
  sleeps()
  spin.lockSleeping()
  var other = Spin()
  _ = keepsTheProfile(&spin, &other) { _ = leaf(2) }
  switch flags {
  case .sleepable: return true
  case .anyContext: return KernelAllocationContext.sleepable == flags
  }
}

@_semantics("tarwin.context.any")
@_semantics("tarwin.recursion.bound.8")
public func bounded(_ depth: Int) -> Int { depth >= 7 ? 0 : bounded(depth &+ 1) }

// The section 12.10 bracket entry points. In a kernel these are the
// architecture port's lazy save and restore of the current user state; the
// fixture only needs the declarations the checker reads.
#if !FP_BRACKETLESS
  @_semantics("tarwin.floatingpoint.save")
  public func fixtureSaveFloatingPoint() {}

  @_semantics("tarwin.floatingpoint.restore")
  public func fixtureRestoreFloatingPoint() {}
#endif

#if FP_BRACKETLESS
  // No program entry point declares the bracket, so the marking cannot be
  // honoured at all.
  @_semantics("tarwin.floatingpoint")
  public func scaled(_ value: Int) -> Double { Double(value) * 0.5 }
#elseif FP_NO_SAVE
  @_semantics("tarwin.floatingpoint")
  public func scaled(_ value: Int) -> Double {
    let result = Double(value) * 0.5
    fixtureRestoreFloatingPoint()
    return result
  }
#elseif FP_NO_RESTORE
  @_semantics("tarwin.floatingpoint")
  public func scaled(_ value: Int) -> Double {
    fixtureSaveFloatingPoint()
    return Double(value) * 0.5
  }
#elseif FP_NO_BRACKET
  @_semantics("tarwin.floatingpoint")
  public func scaled(_ value: Int) -> Double { Double(value) * 0.5 }
#else
  @_semantics("tarwin.floatingpoint")
  public func scaled(_ value: Int) -> Double {
    fixtureSaveFloatingPoint()
    let result = Double(value) * 0.5
    fixtureRestoreFloatingPoint()
    return result
  }
#endif

#if FP_CONDITIONAL
  #if !FP_BRACKETLESS
    // The bracket follows control flow, not flat instruction order: the
    // integer-only path may omit it entirely, while the vector-using path
    // saves first and must restore before control rejoins the return.
    @_semantics("tarwin.floatingpoint")
    public func conditionallyScaled(_ value: Int, useFloatingPoint: Bool) -> Int {
      var result = value
      if useFloatingPoint {
        fixtureSaveFloatingPoint()
        result = Int(Double(value) * 0.5)
        #if FP_CONDITIONAL_NO_RESTORE
          if value != 0 { fixtureRestoreFloatingPoint() }
        #else
          fixtureRestoreFloatingPoint()
        #endif
      }
      return result
    }
  #endif
#endif

#if DIRECT_CALL
  @_semantics("tarwin.context.any")
  public func breaksDirect() { sleeps() }
#endif

#if CLOSURE_CALL
  @_semantics("tarwin.context.any")
  public func breaksInClosure(_ spin: inout Spin) { spin.withLock { _ in sleeps() } }
#endif

#if PASSED_CLOSURE
  // The caller may block; the closure it hands to `@AnyContext` code may not.
  public func breaksPassedClosure(_ spin: inout Spin) { spin.withLock { _ in sleeps() } }
#endif

#if STORED_CLOSURE
  // Keeping the closure in a local variable does not change the context it
  // runs in when the same value reaches `@AnyContext` code.
  public func breaksStoredClosure(_ spin: inout Spin) {
    let body: (inout UInt64) -> Void = { _ in sleeps() }
    spin.withLock(body)
  }
#endif

// An optional-carried closure is built in memory in compiled code: the
// payload is written through the address `init_enum_data_addr` projects and
// the tag follows in `inject_enum_addr`, then the `if let` reads it back
// through the destructive take. None of that memory construction changes the
// context the body runs in, so the clean build keeping the profile here is
// what proves the handoff exact rather than merely fail-closed.
public func optionalCarriedCleanClosure(_ spin: inout Spin) {
  let body: ((inout UInt64) -> Void)? = { word in word &+= 1 }
  if let body { spin.withLock(body) }
}

#if ENUM_MEMORY_CLOSURE
  // The same memory construction carrying a sleeping body is the violation
  // the exactness exists to name.
  public func breaksEnumMemoryClosure(_ spin: inout Spin) {
    let body: ((inout UInt64) -> Void)? = { _ in sleeps() }
    if let body { spin.withLock(body) }
  }
#endif

#if SLEEPING_FLAGS
  @_semantics("tarwin.context.any")
  public func breaksFlags() -> KernelAllocationContext { .sleepable }
#endif

#if REQUIREMENT
  @_semantics("tarwin.context.any")
  public func breaksRequirement<L: Lock>(_ lock: inout L) { lock.lockSleeping() }
#endif

#if FUNCTION_VALUE
  public struct Hook {
    public var run: () -> Void
  }
  @_semantics("tarwin.context.any")
  public func breaksFunctionValue(_ hook: Hook) { hook.run() }
#endif

#if ESCAPING_PARAMETER
  // A non-escaping parameter is checked where the caller supplies it. An
  // escaping parameter has no such caller-side obligation: the body may run
  // after that call, so nonblocking code cannot invoke it as declared context.
  @_semantics("tarwin.context.any")
  public func breaksEscapingParameter(_ body: @escaping () -> Void) { body() }
#endif

#if ACCESSOR
  public struct Trap {
    public var value: Int {
      sleeps()
      return 0
    }
  }
  @_semantics("tarwin.context.any")
  public func breaksAccessor(_ trap: Trap) { _ = trap.value }
#endif

#if C_SYMBOL
  @_semantics("tarwin.context.any")
  public func callsC() -> UInt64 { cRoutine(1) }
#endif

#if FLOATING_POINT
  @_semantics("tarwin.context.any")
  public func breaksFloatingPoint(_ value: Int) -> Double { Double(value) }
#endif

#if RECURSION
  public func unbounded(_ depth: Int) -> Int { depth == 0 ? 0 : unbounded(depth &- 1) }
#endif

#if RECURSION_LIMIT_ONE
  @_semantics("tarwin.recursion.bound.1")
  public func limitedToOne(_ depth: Int) -> Int { depth == 0 ? 0 : limitedToOne(depth &- 1) }
#endif

#if INDIRECT_RECURSION
  // The local function value is indirect for context purposes, but its
  // provenance still denotes this function in the closed-world recursion graph.
  public func indirectUnbounded() {
    let body: () -> Void = indirectUnbounded
    body()
  }
#endif

#if MUTUAL_RECURSION
  #if MUTUAL_UNBOUNDED
    public func ping(_ depth: Int) -> Int { depth == 0 ? 0 : pong(depth &- 1) }
    @_semantics("tarwin.recursion.bound.4")
    public func pong(_ depth: Int) -> Int { depth == 0 ? 0 : ping(depth &- 1) }
  #else
    @_semantics("tarwin.recursion.bound.4")
    public func ping(_ depth: Int) -> Int { depth == 0 ? 0 : pong(depth &- 1) }
    @_semantics("tarwin.recursion.bound.1")
    public func pong(_ depth: Int) -> Int { depth == 0 ? 0 : ping(depth &- 1) }
  #endif
#endif

#if HIGHER_ORDER_RECURSION
  public func higherOrderInvoke(_ body: () -> Void) { body() }
  public func higherOrderUnbounded() { higherOrderInvoke(higherOrderUnbounded) }
#endif

#if HIGHER_ORDER_RECURSION_BOUNDED
  @_semantics("tarwin.recursion.bound.1")
  public func boundedHigherOrderInvoke(_ body: () -> Void) { body() }
  @_semantics("tarwin.recursion.bound.1")
  public func boundedHigherOrderRecursive() { boundedHigherOrderInvoke(boundedHigherOrderRecursive) }
#endif

// What the entry assembly calls by C name. The vector's handler declares
// the context it is entered in; the routine entered on a thread's own stack
// does not have to.
#if ENTRY_UNDECLARED
  @_cdecl("fixture_vector_entry")
  public func vectorEntry(_ frame: UInt64) { _ = leaf(Int(truncatingIfNeeded: frame)) }
#elseif ENTRY_SLEEPS
  @_cdecl("fixture_vector_entry")
  @_semantics("tarwin.context.any")
  public func vectorEntry(_ frame: UInt64) { sleeps() }
#else
  @_cdecl("fixture_vector_entry")
  @_semantics("tarwin.context.any")
  public func vectorEntry(_ frame: UInt64) { _ = leaf(Int(truncatingIfNeeded: frame)) }
#endif

@_cdecl("fixture_thread_entry")
public func threadEntry() { sleeps() }

// Invariant: `pointer` is the caller's to vouch for, as this `@unsafe`
// function's contract says.
@unsafe public func stated(_ pointer: UnsafePointer<UInt8>) -> UInt8 {
  unsafe pointer.pointee
}

#if ASSERTED_CONTEXT
  // The escape hatch: context stated, body unproven. It is evidence debt the
  // composition inventories rather than a profile violation.
  @_semantics("tarwin.context.any.asserted")
  public func assertedLeaf(_ value: Int) -> Int { value &+ 1 }
#endif
