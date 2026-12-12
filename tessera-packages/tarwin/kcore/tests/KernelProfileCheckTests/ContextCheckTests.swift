import KernelProfileCheck
import Testing

// SIL in the form `swiftc -emit-silgen -Xllvm -sil-print-debuginfo` prints
// it, cut down to the lines the checker reads. `tests/check-kernel-profile.sh`
// runs the same rules on what the compiler really emits.
private let module = """
  sil_stage raw

  import Swift

  public protocol Lock {
    @_semantics("tarwin.context.any") mutating func lock()
    mutating func lockSleeping()
    @_semantics("tarwin.context.any") var held: Bool { get }
  }

  // sleeps(), loc "m.swift":3:13, scope 1
  // Isolation: unspecified
  sil [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "m.swift":3:22, scope 1
    return %0, loc "m.swift":3:22, scope 1
  } // end sil function '$s1M6sleepsyyF'

  // leaf(), loc "m.swift":5:13, scope 2
  // Isolation: unspecified
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M4leafyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "m.swift":5:22, scope 2
    return %0, loc "m.swift":5:22, scope 2
  } // end sil function '$s1M4leafyyF'

  // good(_:), loc "m.swift":7:13, scope 3
  // Isolation: unspecified
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M4goodyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
  bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
    %1 = function_ref @$s1M4leafyyF : $@convention(thin) () -> (), loc "m.swift":8:3, scope 3 // user: %2
    %2 = apply %1() : $@convention(thin) () -> (), loc "m.swift":8:3, scope 3
    %3 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "m.swift":9:3, scope 3
    %4 = function_ref @swift_core_routine : $@convention(thin) () -> (), loc "m.swift":10:3, scope 3
    %5 = apply %4() : $@convention(thin) () -> (), loc "m.swift":10:3, scope 3
    %6 = tuple (), loc "m.swift":11:1, scope 3
    return %6, loc "m.swift":11:1, scope 3
  } // end sil function '$s1M4goodyyyyXEF'

  // bad(), loc "m.swift":13:13, scope 4
  // Isolation: unspecified
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M3badyyF : $@convention(thin) () -> () {
  bb0:
    %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "m.swift":14:3, scope 4 // user: %1
    %1 = apply %0() : $@convention(thin) () -> (), loc "m.swift":14:3, scope 4
    %2 = enum $KernelAllocationContext, #KernelAllocationContext.sleepable!enumelt, loc "m.swift":15:12, scope 4
    %3 = tuple (), loc "m.swift":16:1, scope 4
    return %3, loc "m.swift":16:1, scope 4
  } // end sil function '$s1M3badyyF'

  // caller(), loc "m.swift":18:13, scope 5
  // Isolation: unspecified
  sil [ossa] @$s1M6calleryyF : $@convention(thin) () -> () {
  bb0:
    %0 = function_ref @$s1M6calleryyFyyXEfU_ : $@convention(thin) () -> (), loc "m.swift":19:8, scope 5
    %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "m.swift":19:8, scope 5
    %2 = function_ref @$s1M4goodyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "m.swift":19:3, scope 5
    %3 = apply %2(%1) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "m.swift":19:3, scope 5
    %4 = enum $KernelAllocationContext, #KernelAllocationContext.sleepable!enumelt, loc "m.swift":20:12, scope 5
    %5 = tuple (), loc "m.swift":21:1, scope 5
    return %5, loc "m.swift":21:1, scope 5
  } // end sil function '$s1M6calleryyF'

  // closure #1 in caller(), loc "m.swift":19:8, scope 6
  // Isolation: unspecified
  sil private [ossa] @$s1M6calleryyFyyXEfU_ : $@convention(thin) () -> () {
  bb0:
    %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "m.swift":19:10, scope 6
    %1 = apply %0() : $@convention(thin) () -> (), loc "m.swift":19:10, scope 6
    return %1, loc "m.swift":19:19, scope 6
  } // end sil function '$s1M6calleryyFyyXEfU_'

  // generic<A>(_:), loc "m.swift":23:13, scope 7
  // Isolation: unspecified
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M7genericyyxzAA4LockRzlF : $@convention(thin) <L where L : Lock> (@inout L) -> () {
  bb0(%0 : $*L):
    %1 = witness_method $L, #Lock.lock : <Self where Self : Lock> (inout Self) -> () -> () : $@convention(witness_method: Lock) <τ_0_0 where τ_0_0 : Lock> (@inout τ_0_0) -> (), loc "m.swift":24:8, scope 7
    %2 = apply %1<L>(%0) : $@convention(witness_method: Lock) <τ_0_0 where τ_0_0 : Lock> (@inout τ_0_0) -> (), loc "m.swift":24:8, scope 7
    %3 = witness_method $L, #Lock.held!getter : <Self where Self : Lock> (Self) -> () -> Bool : $@convention(witness_method: Lock) <τ_0_0 where τ_0_0 : Lock> (@in_guaranteed τ_0_0) -> Bool, loc "m.swift":25:12, scope 7
    %4 = apply %3<L>(%0) : $@convention(witness_method: Lock) <τ_0_0 where τ_0_0 : Lock> (@in_guaranteed τ_0_0) -> Bool, loc "m.swift":25:12, scope 7
    %5 = witness_method $L, #Lock.lockSleeping : <Self where Self : Lock> (inout Self) -> () -> () : $@convention(witness_method: Lock) <τ_0_0 where τ_0_0 : Lock> (@inout τ_0_0) -> (), loc "m.swift":26:8, scope 7
    %6 = apply %5<L>(%0) : $@convention(witness_method: Lock) <τ_0_0 where τ_0_0 : Lock> (@inout τ_0_0) -> (), loc "m.swift":26:8, scope 7
    %7 = tuple (), loc "m.swift":27:1, scope 7
    return %7, loc "m.swift":27:1, scope 7
  } // end sil function '$s1M7genericyyxzAA4LockRzlF'

  // Spin.lock(), loc "m.swift":30:24, scope 8
  // Isolation: unspecified
  sil [ossa] @$s1M4SpinV4lockyyF : $@convention(method) (@inout Spin) -> () {
  bb0(%0 : $*Spin):
    %1 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "m.swift":30:33, scope 8
    %2 = apply %1() : $@convention(thin) () -> (), loc "m.swift":30:33, scope 8
    return %2, loc "m.swift":30:42, scope 8
  } // end sil function '$s1M4SpinV4lockyyF'

  // protocol witness for Lock.lock() in conformance Spin, loc "m.swift":30:24, scope 9
  // Isolation: unspecified
  sil private [transparent] [thunk] [ossa] @$s1M4SpinVAA4LockA2aDP4lockyyFTW : $@convention(witness_method: Lock) (@inout Spin) -> () {
  bb0(%0 : $*Spin):
    %1 = function_ref @$s1M4SpinV4lockyyF : $@convention(method) (@inout Spin) -> (), loc "m.swift":30:24, scope 9
    %2 = apply %1(%0) : $@convention(method) (@inout Spin) -> (), loc "m.swift":30:24, scope 9
    return %2, loc "m.swift":30:24, scope 9
  } // end sil function '$s1M4SpinVAA4LockA2aDP4lockyyFTW'

  // swift_core_routine
  sil [serialized] @swift_core_routine : $@convention(thin) () -> ()

  sil_witness_table Spin: Lock module M {
    method #Lock.lock: <Self where Self : Lock> (inout Self) -> () -> () : @$s1M4SpinVAA4LockA2aDP4lockyyFTW	// protocol witness for Lock.lock() in conformance Spin
  }
  """

private func check(_ sil: String, annotations: String = "") -> [String] {
  var program = SILProgram()
  program.add(sil: sil)
  var checker = KernelContextChecker(
    program: program, modules: ["M"], annotations: ContextAnnotations(text: annotations)!)
  return checker.contextDiagnostics().map(\.rendered)
}

@Test func contextDisciplineOverAModule() {
  #expect(
    check(module, annotations: "anycontext swift_core_routine\n") == [
      "m.swift:14:3: error: TARWIN-K0001: 'bad()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable",
      "m.swift:15:12: error: TARWIN-K0001: 'bad()' runs in @AnyContext but allocates with sleeping flags",
      "m.swift:19:10: error: TARWIN-K0001: 'closure #1 in caller()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable",
      "m.swift:26:8: error: TARWIN-K0001: 'generic<A>(_:)' runs in @AnyContext but calls requirement 'Lock.lockSleeping', which is @Sleepable",
      "m.swift:30:24: error: TARWIN-K0001: 'protocol witness for Lock.lock() in conformance Spin' runs in @AnyContext but calls 'Spin.lock()', which is @Sleepable",
    ])
}

@Test func foreignSymbolsNeedAnAnnotation() {
  let diagnostics = check(module)
  #expect(
    diagnostics.contains(
      "m.swift:10:3: error: TARWIN-K0001: 'good(_:)' runs in @AnyContext but calls 'swift_core_routine', which no annotation declares `anycontext`"
    ))
}

private func parameterApplicationModule(noEscape: Bool) -> String {
  let marker = noEscape ? "@noescape " : ""
  return """
    sil_stage raw

    // applyParameter(_:), loc "p.swift":2:6, scope 1
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M14applyParameteryyyXEF : $@convention(thin) (@guaranteed \(marker)@callee_guaranteed (Int, Int) -> (), Int) -> () {
    bb0(%0 : @guaranteed $\(marker)@callee_guaranteed (Int, Int) -> (), %1 : $Int):
      %2 = apply %0(%1, %1) : $\(marker)@callee_guaranteed (Int, Int) -> (), loc "p.swift":3:3, scope 1
      %3 = tuple (), loc "p.swift":4:1, scope 1
      return %3, loc "p.swift":4:1, scope 1
    } // end sil function '$s1M14applyParameteryyyXEF'
    """
}

@Test func onlyNonEscapingFunctionParametersMayRunInAnyContext() {
  let escaping = check(parameterApplicationModule(noEscape: false))
  #expect(escaping.count == 1)
  #expect(
    escaping.first
      == "p.swift:3:3: error: TARWIN-K0001: 'applyParameter(_:)' runs in @AnyContext but calls a function value whose context is not declared")
  #expect(check(parameterApplicationModule(noEscape: true)).isEmpty)
}

@Test func parameterIdentitySurvivesOnlyRepresentationConversions() {
  let sil = """
    sil_stage raw

    // convertedDeclared(_:), loc "p.swift":2:6, scope 1
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M17convertedDeclaredyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = convert_function %0 to $@noescape @callee_guaranteed () -> (), loc "p.swift":3:3, scope 1
      %2 = apply %1() : $@noescape @callee_guaranteed () -> (), loc "p.swift":3:3, scope 1
      %3 = tuple (), loc "p.swift":4:1, scope 1
      return %3, loc "p.swift":4:1, scope 1
    } // end sil function '$s1M17convertedDeclaredyyyXEF'

    // convertedEscaping(_:), loc "p.swift":6:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M17convertedEscapingyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@callee_guaranteed () -> ()):
      %1 = convert_escape_to_noescape [not_guaranteed] %0 to $@noescape @callee_guaranteed () -> (), loc "p.swift":7:3, scope 2
      %2 = apply %1() : $@noescape @callee_guaranteed () -> (), loc "p.swift":7:3, scope 2
      %3 = tuple (), loc "p.swift":8:1, scope 2
      return %3, loc "p.swift":8:1, scope 2
    } // end sil function '$s1M17convertedEscapingyyyXEF'

    // partialDeclared(_:), loc "p.swift":10:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M15partialDeclaredyyyXE_SitF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed (Int) -> (), Int) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed (Int) -> (), %1 : $Int):
      %2 = partial_apply [on_stack] %0(%1) : $@noescape @callee_guaranteed (Int) -> (), loc "p.swift":11:8, scope 3
      %3 = apply %2() : $@noescape @callee_guaranteed () -> (), loc "p.swift":12:3, scope 3
      %4 = tuple (), loc "p.swift":13:1, scope 3
      return %4, loc "p.swift":13:1, scope 3
    } // end sil function '$s1M15partialDeclaredyyyXE_SitF'
    """
  #expect(
    check(sil) == [
      "p.swift:7:3: error: TARWIN-K0001: 'convertedEscaping(_:)' runs in @AnyContext but calls a function value whose context is not declared",
      "p.swift:12:3: error: TARWIN-K0001: 'partialDeclared(_:)' runs in @AnyContext but calls a function value whose context is not declared",
    ])
}

/// Forwarding a caller-supplied non-escaping parameter through one
/// non-sleeping primitive into another is not a fresh opaque function value:
/// every caller of the forwarding @AnyContext boundary already owes the body
/// proof. A sleepable forwarder has no such boundary proof and remains a
/// laundering point, so only it is refused.
@Test func declaredNonEscapingParametersCanForwardOnlyThroughAnyContextBoundaries() {
  let sil = """
    sil_stage raw

    // consume(_:), loc "f.swift":2:6, scope 1
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M7consumeyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = tuple (), loc "f.swift":3:1, scope 1
      return %1, loc "f.swift":3:1, scope 1
    } // end sil function '$s1M7consumeyyyXEF'

    // forwardAny(_:), loc "f.swift":5:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M10forwardAnyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = function_ref @$s1M7consumeyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "f.swift":6:3, scope 2
      %2 = apply %1(%0) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "f.swift":6:3, scope 2
      %3 = tuple (), loc "f.swift":7:1, scope 2
      return %3, loc "f.swift":7:1, scope 2
    } // end sil function '$s1M10forwardAnyyyyXEF'

    // forwardSleepable(_:), loc "f.swift":9:6, scope 3
    sil [ossa] @$s1M16forwardSleepableyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = function_ref @$s1M7consumeyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "f.swift":10:3, scope 3
      %2 = apply %1(%0) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "f.swift":10:3, scope 3
      %3 = tuple (), loc "f.swift":11:1, scope 3
      return %3, loc "f.swift":11:1, scope 3
    } // end sil function '$s1M16forwardSleepableyyyXEF'
    """
  #expect(
    check(sil) == [
      "f.swift:10:3: error: TARWIN-K0001: 'forwardSleepable(_:)' passes a non-escaping function value whose context is not declared to @AnyContext 'consume(_:)'"
    ])
}

@Test func indirectAnyContextConsumerStillChecksTheClosureItReceives() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "i.swift":1:6, scope 1
    sil hidden [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "i.swift":1:16, scope 1
      return %0, loc "i.swift":1:16, scope 1
    } // end sil function '$s1M6sleepsyyF'

    // consume(_:), loc "i.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M7consumeyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "i.swift":4:3, scope 2
      %2 = tuple (), loc "i.swift":5:1, scope 2
      return %2, loc "i.swift":5:1, scope 2
    } // end sil function '$s1M7consumeyyyXEF'

    // caller(), loc "i.swift":7:6, scope 3
    sil hidden [ossa] @$s1M6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M7consumeyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "i.swift":8:8, scope 3
      %1 = thin_to_thick_function %0 to $@callee_guaranteed (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "i.swift":8:8, scope 3
      %2 = function_ref @$s1M6calleryyFyyXEfU_ : $@convention(thin) () -> (), loc "i.swift":9:12, scope 3
      %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "i.swift":9:12, scope 3
      %4 = apply %1(%3) : $@callee_guaranteed (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "i.swift":9:3, scope 3
      %5 = tuple (), loc "i.swift":10:1, scope 3
      return %5, loc "i.swift":10:1, scope 3
    } // end sil function '$s1M6calleryyF'

    // closure #1 in caller(), loc "i.swift":9:12, scope 4
    sil private [ossa] @$s1M6calleryyFyyXEfU_ : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "i.swift":9:14, scope 4
      %1 = apply %0() : $@convention(thin) () -> (), loc "i.swift":9:14, scope 4
      return %1, loc "i.swift":9:23, scope 4
    } // end sil function '$s1M6calleryyFyyXEfU_'
    """
  #expect(
    check(sil) == [
      "i.swift:9:14: error: TARWIN-K0001: 'closure #1 in caller()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func bodyLessSwiftModulesAreNotTheCoreLibrary() {
  let sil = """
    sil_stage raw

    // missing(), loc "x.swift":1:6, scope 1
    sil hidden_external [ossa] @$s7Missing6sleepsyyF : $@convention(thin) () -> ()

    // coreAbbreviation(), loc "x.swift":2:6, scope 2
    sil hidden_external [ossa] @$sSPsRi_zrlE7pointeexvlu : $@convention(thin) () -> ()

    // coreEntity(), loc "x.swift":3:6, scope 3
    sil hidden_external [ossa] @$ss17coreCompilerEntityyyF : $@convention(thin) () -> ()

    // atomicOrdering(), loc "x.swift":4:6, scope 4
    sil hidden_external [ossa] @$s15Synchronization20AtomicUpdateOrderingV7relaxedACvgZ : $@convention(thin) () -> ()

    // blockingLock(), loc "x.swift":5:6, scope 5
    sil hidden_external [ossa] @$s15Synchronization5MutexV4lockyyF : $@convention(thin) () -> ()

    // root(), loc "x.swift":6:6, scope 6
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M4rootyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s7Missing6sleepsyyF : $@convention(thin) () -> (), loc "x.swift":6:3, scope 4
      %1 = apply %0() : $@convention(thin) () -> (), loc "x.swift":6:3, scope 4
      %2 = function_ref @$sSPsRi_zrlE7pointeexvlu : $@convention(thin) () -> (), loc "x.swift":7:3, scope 4
      %3 = apply %2() : $@convention(thin) () -> (), loc "x.swift":7:3, scope 4
      %4 = function_ref @$ss17coreCompilerEntityyyF : $@convention(thin) () -> (), loc "x.swift":8:3, scope 4
      %5 = apply %4() : $@convention(thin) () -> (), loc "x.swift":8:3, scope 4
      %6 = function_ref @$s15Synchronization20AtomicUpdateOrderingV7relaxedACvgZ : $@convention(thin) () -> (), loc "x.swift":9:3, scope 4
      %7 = apply %6() : $@convention(thin) () -> (), loc "x.swift":9:3, scope 4
      %8 = function_ref @$s15Synchronization5MutexV4lockyyF : $@convention(thin) () -> (), loc "x.swift":10:3, scope 4
      %9 = apply %8() : $@convention(thin) () -> (), loc "x.swift":10:3, scope 4
      %10 = tuple (), loc "x.swift":11:1, scope 4
      return %10, loc "x.swift":11:1, scope 4
    } // end sil function '$s1M4rootyyF'
    """
  #expect(
    check(sil) == [
      "x.swift:6:3: error: TARWIN-K0001: 'root()' runs in @AnyContext but calls 'missing()', which is @Sleepable",
      "x.swift:10:3: error: TARWIN-K0001: 'root()' runs in @AnyContext but calls 'blockingLock()', which is @Sleepable",
    ])
}

@Test func conversionChainsKeepNonEscapingClosureProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "c.swift":1:6, scope 1
    sil hidden [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "c.swift":1:16, scope 1
      return %0, loc "c.swift":1:16, scope 1
    } // end sil function '$s1M6sleepsyyF'

    // consume(_:), loc "c.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M7consumeyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = tuple (), loc "c.swift":4:1, scope 2
      return %1, loc "c.swift":4:1, scope 2
    } // end sil function '$s1M7consumeyyyXEF'

    // make(), loc "c.swift":6:6, scope 3
    sil hidden [ossa] @$s1M4makeyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M4makeyyFyyXEfU_ : $@convention(thin) () -> (), loc "c.swift":7:10, scope 3
      %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "c.swift":7:10, scope 3
      %2 = thick_to_thin_function %1 to $@convention(thin) () -> (), loc "c.swift":7:10, scope 3
      %3 = function_ref @$s1M7consumeyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "c.swift":7:3, scope 3
      %4 = apply %3(%2) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "c.swift":7:3, scope 3
      %5 = tuple (), loc "c.swift":8:1, scope 3
      return %5, loc "c.swift":8:1, scope 3
    } // end sil function '$s1M4makeyyF'

    // closure #1 in make(), loc "c.swift":7:10, scope 4
    sil private [ossa] @$s1M4makeyyFyyXEfU_ : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "c.swift":7:12, scope 4
      %1 = apply %0() : $@convention(thin) () -> (), loc "c.swift":7:12, scope 4
      return %1, loc "c.swift":7:20, scope 4
    } // end sil function '$s1M4makeyyFyyXEfU_'
    """
  let diagnostics = check(sil)
  #expect(diagnostics.count == 1)
  #expect(
    diagnostics.first
      == "c.swift:7:12: error: TARWIN-K0001: 'closure #1 in make()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable")
}

@Test func annotationsRejectUnknownFacts() {
  #expect(
    ContextAnnotations(text: "# only a comment\n\nanycontext a  # why\nanycontext b\n") != nil)
  #expect(
    ContextAnnotations(text: "anycontext a\nanycontext b")!.anyContext == ["a", "b"])
  #expect(ContextAnnotations(text: "sleepable a\n") == nil)
  #expect(ContextAnnotations(text: "anycontext\n") == nil)
  #expect(ContextAnnotations(text: "anycontext a b\n") == nil)
  #expect(ContextAnnotations(text: "entry\n") == nil)
  #expect(ContextAnnotations(text: "entry a\nanycontext b\nentry a\n")!.entries == ["a"])
  var first = ContextAnnotations(text: "entry a\nentry b\nentry a\n")!
  let second = ContextAnnotations(text: "entry c\nentry a\nentry c\n")!
  first.formUnion(second)
  #expect(first.entries == ["a", "b", "c"])
}

// What the compiler prints for `@_cdecl("vector_entry") func entry()`: the
// C-convention thunk carries the exported name and calls the function.
private func exportedEntry(semantics: String, body: String) -> String {
  """
  sil_stage raw

  // sleeps(), loc "e.swift":1:6, scope 1
  sil hidden [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "e.swift":1:16, scope 1
    return %0, loc "e.swift":1:16, scope 1
  } // end sil function '$s1M6sleepsyyF'

  // @objc entry(), loc * "e.swift":3:6, scope 2
  sil hidden [thunk] [asmname "vector_entry"] [ossa] @$s1M5entryyyFTo : $@convention(c) () -> () {
  bb0:
    %0 = function_ref @$s1M5entryyyF : $@convention(thin) () -> (), loc * "e.swift":3:6, scope 2
    %1 = apply %0() : $@convention(thin) () -> (), loc * "e.swift":3:6, scope 2
    return %1, loc * "e.swift":3:6, scope 2
  } // end sil function '$s1M5entryyyFTo'

  // entry(), loc "e.swift":3:6, scope 3
  sil hidden \(semantics)[ossa] @$s1M5entryyyF : $@convention(thin) () -> () {
  bb0:
  \(body)
    %2 = tuple (), loc "e.swift":5:1, scope 3
    return %2, loc "e.swift":5:1, scope 3
  } // end sil function '$s1M5entryyyF'
  """
}

private let sleepingCall = """
    %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "e.swift":4:3, scope 3
    %1 = apply %0() : $@convention(thin) () -> (), loc "e.swift":4:3, scope 3
  """

@Test func anAssemblyEntryIsHeldToAnyContext() {
  let declared = "[_semantics \"tarwin.context.any\"] "
  // Without the annotation the function is ordinary sleepable code.
  #expect(check(exportedEntry(semantics: "", body: sleepingCall)).isEmpty)
  // Named as an entry it must declare the context it is entered in...
  let undeclared = check(
    exportedEntry(semantics: "", body: sleepingCall), annotations: "entry vector_entry\n")
  #expect(undeclared.count == 1)
  #expect(undeclared.first?.hasPrefix("e.swift:3:6: error: TARWIN-K0001: 'entry()'") == true)
  // ...and declaring it holds its body to the rule.
  let sleeping = check(
    exportedEntry(semantics: declared, body: sleepingCall), annotations: "entry vector_entry\n")
  #expect(sleeping.count == 1)
  #expect(sleeping.first?.hasPrefix("e.swift:4:3: error: TARWIN-K0001: 'entry()'") == true)
  #expect(
    check(exportedEntry(semantics: declared, body: ""), annotations: "entry vector_entry\n")
      .isEmpty)
  // An entry nothing defines cannot be shown to keep the rule.
  let missing = check(
    exportedEntry(semantics: declared, body: ""),
    annotations: "entry vector_entry\nentry other_entry # the second vector\n")
  #expect(missing.count == 1)
  #expect(missing.first?.contains("'other_entry'") == true)
}

@Test func aDeclarationInAnotherModuleKeepsItsContext() {
  // Module N sees `leaf` and `sleeps` of M only as declarations.
  let client = """
    // leaf()
    sil [_semantics "tarwin.context.any"] @$s1M4leafyyF : $@convention(thin) () -> ()

    // sleeps()
    sil @$s1M6sleepsyyF : $@convention(thin) () -> ()

    // user(), loc "n.swift":2:13, scope 1
    sil [_semantics "tarwin.context.any"] [ossa] @$s1N4useryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M4leafyyF : $@convention(thin) () -> (), loc "n.swift":3:3, scope 1
      %1 = apply %0() : $@convention(thin) () -> (), loc "n.swift":3:3, scope 1
      %2 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "n.swift":4:3, scope 1
      %3 = apply %2() : $@convention(thin) () -> (), loc "n.swift":4:3, scope 1
      return %3, loc "n.swift":5:1, scope 1
    } // end sil function '$s1N4useryyF'
    """
  var program = SILProgram()
  program.add(sil: client)
  var alone = KernelContextChecker(program: program, modules: ["M", "N"])
  #expect(
    alone.contextDiagnostics().map(\.rendered) == [
      "n.swift:4:3: error: TARWIN-K0001: 'user()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
  // With M's own SIL added, the definitions replace the declarations and
  // the answer is the same.
  program.add(sil: module)
  var together = KernelContextChecker(
    program: program, modules: ["M", "N"],
    annotations: ContextAnnotations(text: "anycontext swift_core_routine")!)
  #expect(
    together.contextDiagnostics().map(\.rendered).contains(
      "n.swift:4:3: error: TARWIN-K0001: 'user()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ))
}

private func function(
  _ index: Int, calls target: Int?, and secondTarget: Int? = nil, semantics: String = ""
) -> String {
  let attribute = semantics.isEmpty ? "" : "[_semantics \"\(semantics)\"] "
  var text = """
    // f\(index)(), loc "s.swift":\(index + 1):1, scope \(index)
    sil \(attribute)[ossa] @$s1S1f\(index)yyF : $@convention(thin) () -> () {
    bb0:

    """
  if let target {
    text += """
        %0 = function_ref @$s1S1f\(target)yyF : $@convention(thin) () -> (), loc "s.swift":\(index + 1):9, scope \(index)
        %1 = apply %0() : $@convention(thin) () -> (), loc "s.swift":\(index + 1):9, scope \(index)

      """
  }
  if let secondTarget {
    text += """
        %3 = function_ref @$s1S1f\(secondTarget)yyF : $@convention(thin) () -> (), loc "s.swift":\(index + 1):10, scope \(index)
        %4 = apply %3() : $@convention(thin) () -> (), loc "s.swift":\(index + 1):10, scope \(index)

      """
  }
  return text + """
      %2 = tuple (), loc "s.swift":\(index + 1):20, scope \(index)
      return %2, loc "s.swift":\(index + 1):20, scope \(index)
    } // end sil function '$s1S1f\(index)yyF'


    """
}

@Test func recursionNeedsAStatedBound() {
  var program = SILProgram()
  program.add(
    sil: function(0, calls: 0) + function(1, calls: 1, semantics: "tarwin.recursion.bound.6")
      + function(2, calls: 3) + function(3, calls: 2, semantics: "tarwin.recursion.bound.2")
      + function(4, calls: 0) + function(5, calls: 5, semantics: "tarwin.recursion.bound.0")
      + function(6, calls: 7, semantics: "tarwin.recursion.bound.2")
      + function(7, calls: 6, semantics: "tarwin.recursion.bound.1")
      + function(8, calls: 8, semantics: "tarwin.recursion.bound.1")
      + function(9, calls: 9, and: 10, semantics: "tarwin.recursion.bound.1")
      + function(10, calls: 9, semantics: "tarwin.recursion.bound.1"))
  let checker = KernelContextChecker(program: program, modules: ["S"])
  #expect(
    checker.recursionDiagnostics().map(\.rendered) == [
      "s.swift:1:1: error: TARWIN-K0002: 'f0()' is recursive without a stated depth bound",
      "s.swift:3:1: error: TARWIN-K0002: 'f2()' is on a call cycle through 2 functions without a stated depth bound",
      "s.swift:6:1: error: TARWIN-K0002: 'f5()' is recursive without a stated depth bound",
      "s.swift:9:1: error: TARWIN-K0002: 'f8()' is directly recursive with a stated depth bound of one; direct recursion needs a bound above one",
      "s.swift:10:1: error: TARWIN-K0002: 'f9()' is directly recursive with a stated depth bound of one; direct recursion needs a bound above one",
    ])
  #expect(
    checker.recursionBounds().map(\.symbol) == [
      "$s1S1f1yyF", "$s1S1f3yyF", "$s1S1f6yyF", "$s1S1f7yyF", "$s1S1f8yyF", "$s1S1f9yyF",
      "$s1S1f10yyF",
    ])
  #expect(checker.recursionBounds().map(\.activations) == [6, 2, 2, 1, 1, 1, 1])
}

private func recursionDiagnostics(in sil: String, module: String) -> [String] {
  var program = SILProgram()
  program.add(sil: sil)
  return KernelContextChecker(program: program, modules: [module]).recursionDiagnostics()
    .map(\.rendered)
}

@Test func witnessAndClassDispatchContributeRecursionEdges() {
  func witnessModule(semantics: String) -> String {
    """
    sil_stage raw

    // Concrete.spin(), loc "d.swift":1:8, scope 1
    sil \(semantics)[ossa] @$s1D8ConcreteV4spinyyF : $@convention(method) (@inout Concrete) -> () {
    bb0(%0 : $*Concrete):
      %1 = witness_method $Concrete, #Recurring.spin : <Self where Self : Recurring> (inout Self) -> () -> () : $@convention(witness_method: Recurring) <τ_0_0 where τ_0_0 : Recurring> (@inout τ_0_0) -> (), loc "d.swift":2:5, scope 1
      %2 = apply %1<Concrete>(%0) : $@convention(witness_method: Recurring) <τ_0_0 where τ_0_0 : Recurring> (@inout τ_0_0) -> (), loc "d.swift":2:5, scope 1
      %3 = tuple (), loc "d.swift":3:1, scope 1
      return %3, loc "d.swift":3:1, scope 1
    } // end sil function '$s1D8ConcreteV4spinyyF'

    sil_witness_table Concrete: Recurring module D {
      method #Recurring.spin: <Self where Self : Recurring> (inout Self) -> () -> () : @$s1D8ConcreteV4spinyyF
    }
    """
  }
  #expect(
    recursionDiagnostics(in: witnessModule(semantics: ""), module: "D") == [
      "d.swift:1:8: error: TARWIN-K0002: 'Concrete.spin()' is recursive without a stated depth bound"
    ])
  #expect(
    recursionDiagnostics(
      in: witnessModule(semantics: "[_semantics \"tarwin.recursion.bound.2\"] "), module: "D")
      .isEmpty)

  func classModule(semantics: String) -> String {
    """
    sil_stage raw

    // C.spin(), loc "v.swift":1:8, scope 1
    sil \(semantics)[ossa] @$s1D1C4spinyyF : $@convention(method) (@guaranteed C) -> () {
    bb0(%0 : @guaranteed $C):
      %1 = class_method %0, #C.spin : (C) -> () -> (), $@convention(method) (@guaranteed C) -> (), loc "v.swift":2:5, scope 1
      %2 = apply %1(%0) : $@convention(method) (@guaranteed C) -> (), loc "v.swift":2:5, scope 1
      %3 = tuple (), loc "v.swift":3:1, scope 1
      return %3, loc "v.swift":3:1, scope 1
    } // end sil function '$s1D1C4spinyyF'

    sil_vtable C {
      #C.spin: (C) -> () -> () : @$s1D1C4spinyyF
    }
    """
  }
  #expect(
    recursionDiagnostics(in: classModule(semantics: ""), module: "D") == [
      "v.swift:1:8: error: TARWIN-K0002: 'C.spin()' is recursive without a stated depth bound"
    ])
  #expect(
    recursionDiagnostics(
      in: classModule(semantics: "[_semantics \"tarwin.recursion.bound.2\"] "), module: "D")
      .isEmpty)
}

@Test func locallyFormedFunctionValuesContributeRecursionEdges() {
  func module(semantics: String) -> String {
    """
    sil_stage raw

    // f(), loc "i.swift":1:6, scope 1
    sil \(semantics)[ossa] @$s1I1fyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1I1fyyF : $@convention(thin) () -> (), loc "i.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "i.swift":2:9, scope 1
      %2 = apply %1() : $@callee_guaranteed () -> (), loc "i.swift":2:11, scope 1
      %3 = tuple (), loc "i.swift":3:1, scope 1
      return %3, loc "i.swift":3:1, scope 1
    } // end sil function '$s1I1fyyF'
    """
  }
  #expect(
    recursionDiagnostics(in: module(semantics: ""), module: "I") == [
      "i.swift:1:6: error: TARWIN-K0002: 'f()' is recursive without a stated depth bound"
    ])
  #expect(
    recursionDiagnostics(
      in: module(semantics: "[_semantics \"tarwin.recursion.bound.2\"] "), module: "I")
      .isEmpty)
}

/// The recursion graph follows the same capture provenance as the context
/// rule. If a reabstraction context is an aggregate, the recursive closure in
/// one of its fields is still an edge of the closed-world call graph; the
/// container must not make the cycle invisible merely because it is not itself
/// a function value.
@Test func aggregateCapturesContributeRecursionEdges() {
  func module(recurseSemantics: String, helperSemantics: String) -> String {
    """
    sil_stage raw

    // recurse(), loc "a.swift":1:6, scope 1
    sil \(recurseSemantics)[ossa] @$s1A8recursetyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1A8recursetyyF : $@convention(thin) () -> (), loc "a.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "a.swift":2:9, scope 1
      %2 = tuple (%1) : ($@callee_guaranteed () -> ()), loc "a.swift":2:9, scope 1
      %3 = function_ref @$s1A6helperyyF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "a.swift":3:9, scope 1
      %4 = partial_apply [callee_guaranteed] %3(%2) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "a.swift":3:9, scope 1
      %5 = apply %4() : $@callee_guaranteed () -> (), loc "a.swift":3:11, scope 1
      %6 = tuple (), loc "a.swift":4:1, scope 1
      return %6, loc "a.swift":4:1, scope 1
    } // end sil function '$s1A8recursetyyF'

    // helper(_:), loc "a.swift":6:6, scope 2
    sil hidden \(helperSemantics)[ossa] @$s1A6helperyyF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@callee_guaranteed () -> ()):
      %1 = apply %0() : $@callee_guaranteed () -> (), loc "a.swift":7:3, scope 2
      %2 = tuple (), loc "a.swift":8:1, scope 2
      return %2, loc "a.swift":8:1, scope 2
    } // end sil function '$s1A6helperyyF'
    """
  }
  #expect(
    recursionDiagnostics(in: module(recurseSemantics: "", helperSemantics: ""), module: "A") == [
      "a.swift:1:6: error: TARWIN-K0002: 'recurse()' is on a call cycle through 2 functions without a stated depth bound",
      "a.swift:6:6: error: TARWIN-K0002: 'helper(_:)' is on a call cycle through 2 functions without a stated depth bound",
    ])
  #expect(
    recursionDiagnostics(
      in: module(recurseSemantics: "[_semantics \"tarwin.recursion.bound.1\"] ", helperSemantics: "[_semantics \"tarwin.recursion.bound.1\"] "), module: "A")
      .isEmpty)
}

/// SIL partial application saturates trailing parameters. A capture of the
/// second parameter is therefore bound at position one even when the partially
/// applied object is later invoked with only its leading parameter.
@Test func trailingPartialApplicationCapturesBindAtTrailingPositions() {
  let sil = """
    sil_stage raw

    // recurse(), loc "t.swift":1:6, scope 1
    sil [ossa] @$s1T8recursetyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1T8recursetyyF : $@convention(thin) () -> (), loc "t.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "t.swift":2:9, scope 1
      %2 = function_ref @$s1T7adapteryySi_yycXEtF : $@convention(thin) (Int, @guaranteed @callee_guaranteed () -> ()) -> (), loc "t.swift":3:9, scope 1
      %3 = partial_apply [callee_guaranteed] %2(%1) : $@convention(thin) (Int, @guaranteed @callee_guaranteed () -> ()) -> (), loc "t.swift":3:9, scope 1
      %4 = integer_literal $Builtin.Int64, 7, loc "t.swift":3:24, scope 1
      %5 = apply %3(%4) : $@callee_guaranteed (Int) -> (), loc "t.swift":3:26, scope 1
      %6 = tuple (), loc "t.swift":4:1, scope 1
      return %6, loc "t.swift":4:1, scope 1
    } // end sil function '$s1T8recursetyyF'

    // adapter(_:_:), loc "t.swift":6:6, scope 2
    sil hidden [ossa] @$s1T7adapteryySi_yycXEtF : $@convention(thin) (Int, @guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : Int, %1 : @guaranteed $@callee_guaranteed () -> ()):
      %2 = apply %1() : $@callee_guaranteed () -> (), loc "t.swift":7:3, scope 2
      %3 = tuple (), loc "t.swift":8:1, scope 2
      return %3, loc "t.swift":8:1, scope 2
    } // end sil function '$s1T7adapteryySi_yycXEtF'
    """
  #expect(
    recursionDiagnostics(in: sil, module: "T") == [
      "t.swift:1:6: error: TARWIN-K0002: 'recurse()' is on a call cycle through 2 functions without a stated depth bound",
      "t.swift:6:6: error: TARWIN-K0002: 'adapter(_:_:)' is on a call cycle through 2 functions without a stated depth bound",
    ])
}

/// Partially applying an already partial object prepends the new trailing
/// binding instead of replacing the older capture suffix. The recursion
/// graph must still bind the closure captured by the first instruction at
/// the root callee's trailing parameter; dropping it when the second
/// `partial_apply` forms would hide the cycle.
@Test func nestedPartialApplicationsPreserveTheCaptureSuffix() {
  let sil = """
    sil_stage raw

    // recurse(), loc "n.swift":1:6, scope 1
    sil [ossa] @$s1N8recursetyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1N8recursetyyF : $@convention(thin) () -> (), loc "n.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "n.swift":2:9, scope 1
      %2 = function_ref @$s1N7adapteryySi_SiyycXEtF : $@convention(thin) (Int, Int, @guaranteed @callee_guaranteed () -> ()) -> (), loc "n.swift":3:9, scope 1
      %3 = partial_apply [callee_guaranteed] %2(%1) : $@convention(thin) (Int, Int, @guaranteed @callee_guaranteed () -> ()) -> (), loc "n.swift":3:9, scope 1
      %4 = integer_literal $Builtin.Int64, 7, loc "n.swift":3:24, scope 1
      %5 = partial_apply [callee_guaranteed] %3(%4) : $@convention(thin) (Int, Int) -> (), loc "n.swift":3:26, scope 1
      %6 = integer_literal $Builtin.Int64, 8, loc "n.swift":3:31, scope 1
      %7 = apply %5(%6) : $@callee_guaranteed (Int) -> (), loc "n.swift":3:33, scope 1
      %8 = tuple (), loc "n.swift":4:1, scope 1
      return %8, loc "n.swift":4:1, scope 1
    } // end sil function '$s1N8recursetyyF'

    // adapter(_:_:_:), loc "n.swift":6:6, scope 2
    sil hidden [ossa] @$s1N7adapteryySi_SiyycXEtF : $@convention(thin) (Int, Int, @guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : Int, %1 : Int, %2 : @guaranteed $@callee_guaranteed () -> ()):
      %3 = apply %2() : $@callee_guaranteed () -> (), loc "n.swift":7:3, scope 2
      %4 = tuple (), loc "n.swift":8:1, scope 2
      return %4, loc "n.swift":8:1, scope 2
    } // end sil function '$s1N7adapteryySi_SiyycXEtF'
    """
  #expect(
    recursionDiagnostics(in: sil, module: "N") == [
      "n.swift:1:6: error: TARWIN-K0002: 'recurse()' is on a call cycle through 2 functions without a stated depth bound",
      "n.swift:6:6: error: TARWIN-K0002: 'adapter(_:_:_:)' is on a call cycle through 2 functions without a stated depth bound",
    ])
}

/// A parameter can itself be the routing callee. Once the closed-world
/// binding proves which body that parameter is, the arguments of its
/// application bind into that body and continue through the same fixed point.
@Test func parameterCalleesForwardBindingsIntoTheirResolvedBodies() {
  let sil = """
    sil_stage raw

    // recurse(), loc "r.swift":1:6, scope 1
    sil [ossa] @$s1R8recursetyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1R8recursetyyF : $@convention(thin) () -> (), loc "r.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "r.swift":2:9, scope 1
      %2 = function_ref @$s1R6invokeyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "r.swift":3:9, scope 1
      %3 = thin_to_thick_function %2 to $@callee_guaranteed (@callee_guaranteed () -> ()) -> (), loc "r.swift":3:9, scope 1
      %4 = function_ref @$s1R6routeryyyyycXE_yycXEtF : $@convention(thin) (@guaranteed @callee_guaranteed () -> (), @guaranteed @callee_guaranteed (@callee_guaranteed () -> ()) -> ()) -> (), loc "r.swift":4:9, scope 1
      %5 = apply %4(%1, %3) : $@convention(thin) (@guaranteed @callee_guaranteed () -> (), @guaranteed @callee_guaranteed (@callee_guaranteed () -> ()) -> ()) -> (), loc "r.swift":4:9, scope 1
      %6 = tuple (), loc "r.swift":5:1, scope 1
      return %6, loc "r.swift":5:1, scope 1
    } // end sil function '$s1R8recursetyyF'

    // router(_:_:), loc "r.swift":7:6, scope 2
    sil hidden [ossa] @$s1R6routeryyyyycXE_yycXEtF : $@convention(thin) (@guaranteed @callee_guaranteed () -> (), @guaranteed @callee_guaranteed (@callee_guaranteed () -> ()) -> ()) -> () {
    bb0(%0 : @guaranteed $@callee_guaranteed () -> (), %1 : @guaranteed $@callee_guaranteed (@callee_guaranteed () -> ()) -> ()):
      %2 = apply %1(%0) : $@callee_guaranteed (@callee_guaranteed () -> ()) -> (), loc "r.swift":8:3, scope 2
      %3 = tuple (), loc "r.swift":9:1, scope 2
      return %3, loc "r.swift":9:1, scope 2
    } // end sil function '$s1R6routeryyyyycXE_yycXEtF'

    // invoke(_:), loc "r.swift":11:6, scope 3
    sil hidden [ossa] @$s1R6invokeyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@callee_guaranteed () -> ()):
      %1 = apply %0() : $@callee_guaranteed () -> (), loc "r.swift":12:3, scope 3
      %2 = tuple (), loc "r.swift":13:1, scope 3
      return %2, loc "r.swift":13:1, scope 3
    } // end sil function '$s1R6invokeyyyycXEF'
    """
  #expect(
    recursionDiagnostics(in: sil, module: "R") == [
      "r.swift:1:6: error: TARWIN-K0002: 'recurse()' is on a call cycle through 3 functions without a stated depth bound",
      "r.swift:7:6: error: TARWIN-K0002: 'router(_:_:)' is on a call cycle through 3 functions without a stated depth bound",
      "r.swift:11:6: error: TARWIN-K0002: 'invoke(_:)' is on a call cycle through 3 functions without a stated depth bound",
    ])
}

/// A function passed to a parameter the callee invokes is a real edge of the
/// closed-world recursion graph. The forwarding fixed point is positional:
/// an adapter can pass the edge onward, but storing an uninvoked value does
/// not create one.
@Test func invokedParametersContributeRecursionEdges() {
  func higherOrderModule(recurseSemantics: String, helperSemantics: String) -> String {
    """
    sil_stage raw

    // recurse(), loc "h.swift":1:6, scope 1
    sil \(recurseSemantics)[ossa] @$s1H8recursetyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1H8recursetyyF : $@convention(thin) () -> (), loc "h.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "h.swift":2:9, scope 1
      %2 = function_ref @$s1H6helperyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":3:9, scope 1
      %3 = apply %2(%1) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":3:9, scope 1
      %4 = tuple (), loc "h.swift":4:1, scope 1
      return %4, loc "h.swift":4:1, scope 1
    } // end sil function '$s1H8recursetyyF'

    // helper(_:), loc "h.swift":6:6, scope 2
    sil hidden \(helperSemantics)[ossa] @$s1H6helperyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@callee_guaranteed () -> ()):
      %1 = convert_function %0 to $@callee_guaranteed () -> (), loc "h.swift":7:3, scope 2
      %2 = apply %1() : $@callee_guaranteed () -> (), loc "h.swift":7:3, scope 2
      %3 = tuple (), loc "h.swift":8:1, scope 2
      return %3, loc "h.swift":8:1, scope 2
    } // end sil function '$s1H6helperyyyycXEF'
    """
  }
  #expect(
    recursionDiagnostics(in: higherOrderModule(recurseSemantics: "", helperSemantics: ""), module: "H") == [
      "h.swift:1:6: error: TARWIN-K0002: 'recurse()' is on a call cycle through 2 functions without a stated depth bound",
      "h.swift:6:6: error: TARWIN-K0002: 'helper(_:)' is on a call cycle through 2 functions without a stated depth bound",
    ])
  #expect(
    recursionDiagnostics(
      in: higherOrderModule(recurseSemantics: "[_semantics \"tarwin.recursion.bound.1\"] ", helperSemantics: "[_semantics \"tarwin.recursion.bound.1\"] "), module: "H")
      .isEmpty)

  let forwarded = """
    sil_stage raw

    // recurse(), loc "h.swift":1:6, scope 1
    sil [ossa] @$s1H8recursetyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1H8recursetyyF : $@convention(thin) () -> (), loc "h.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "h.swift":2:9, scope 1
      %2 = function_ref @$s1H7forwardyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":3:9, scope 1
      %3 = apply %2(%1) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":3:9, scope 1
      %4 = tuple (), loc "h.swift":4:1, scope 1
      return %4, loc "h.swift":4:1, scope 1
    } // end sil function '$s1H8recursetyyF'

    // forward(_:), loc "h.swift":6:6, scope 2
    sil hidden [ossa] @$s1H7forwardyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@callee_guaranteed () -> ()):
      %1 = function_ref @$s1H6invokeyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":7:3, scope 2
      %2 = apply %1(%0) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":7:3, scope 2
      %3 = tuple (), loc "h.swift":8:1, scope 2
      return %3, loc "h.swift":8:1, scope 2
    } // end sil function '$s1H7forwardyyyycXEF'

    // invoke(_:), loc "h.swift":10:6, scope 3
    sil hidden [ossa] @$s1H6invokeyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@callee_guaranteed () -> ()):
      %1 = apply %0() : $@callee_guaranteed () -> (), loc "h.swift":11:3, scope 3
      %2 = tuple (), loc "h.swift":12:1, scope 3
      return %2, loc "h.swift":12:1, scope 3
    } // end sil function '$s1H6invokeyyyycXEF'
    """
  #expect(
    recursionDiagnostics(in: forwarded, module: "H") == [
      "h.swift:1:6: error: TARWIN-K0002: 'recurse()' is on a call cycle through 3 functions without a stated depth bound",
      "h.swift:6:6: error: TARWIN-K0002: 'forward(_:)' is on a call cycle through 3 functions without a stated depth bound",
      "h.swift:10:6: error: TARWIN-K0002: 'invoke(_:)' is on a call cycle through 3 functions without a stated depth bound",
    ])

  let uninvoked = """
    sil_stage raw

    // leaf(), loc "h.swift":1:6, scope 1
    sil [ossa] @$s1H4leafyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1H4leafyyF : $@convention(thin) () -> (), loc "h.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "h.swift":2:9, scope 1
      %2 = function_ref @$s1H4holdyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":3:9, scope 1
      %3 = apply %2(%1) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":3:9, scope 1
      %4 = tuple (), loc "h.swift":4:1, scope 1
      return %4, loc "h.swift":4:1, scope 1
    } // end sil function '$s1H4leafyyF'

    // hold(_:), loc "h.swift":6:6, scope 2
    sil hidden [ossa] @$s1H4holdyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@callee_guaranteed () -> ()):
      %1 = tuple (), loc "h.swift":7:1, scope 2
      return %1, loc "h.swift":7:1, scope 2
    } // end sil function '$s1H4holdyyyycXEF'
    """
  #expect(recursionDiagnostics(in: uninvoked, module: "H").isEmpty)

  // A body the closed program cannot inspect is not proof that the passed
  // function is never invoked. The same edge therefore remains fail-closed
  // when the higher-order callee is only a declaration.
  let opaque = """
    sil_stage raw

    // recurse(), loc "h.swift":1:6, scope 1
    sil [ossa] @$s1H8recursetyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1H8recursetyyF : $@convention(thin) () -> (), loc "h.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "h.swift":2:9, scope 1
      %2 = function_ref @$s1O6opaquelyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":3:9, scope 1
      %3 = apply %2(%1) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":3:9, scope 1
      %4 = tuple (), loc "h.swift":4:1, scope 1
      return %4, loc "h.swift":4:1, scope 1
    } // end sil function '$s1H8recursetyyF'

    sil hidden_external [ossa] @$s1O6opaquelyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> ()
    """
  #expect(
    recursionDiagnostics(in: opaque, module: "H") == [
      "h.swift:1:6: error: TARWIN-K0002: 'recurse()' is recursive without a stated depth bound"
    ])

  // A capture is an input of the same opaque application. The declaration
  // may invoke it exactly as it may invoke an explicit operand, so the
  // fail-closed edge survives formation as a partial application.
  let opaqueCapture = """
    sil_stage raw

    // recurse(), loc "h.swift":1:6, scope 1
    sil [ossa] @$s1H8recursetyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1H8recursetyyF : $@convention(thin) () -> (), loc "h.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "h.swift":2:9, scope 1
      %2 = function_ref @$s1O6opaquelyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":3:9, scope 1
      %3 = partial_apply [callee_guaranteed] %2(%1) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":3:9, scope 1
      %4 = apply %3() : $@callee_guaranteed () -> (), loc "h.swift":3:9, scope 1
      %5 = tuple (), loc "h.swift":4:1, scope 1
      return %5, loc "h.swift":4:1, scope 1
    } // end sil function '$s1H8recursetyyF'

    sil hidden_external [ossa] @$s1O6opaquelyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> ()
    """
  #expect(
    recursionDiagnostics(in: opaqueCapture, module: "H") == [
      "h.swift:1:6: error: TARWIN-K0002: 'recurse()' is recursive without a stated depth bound"
    ])
}

/// The same positional edge is part of the strongly connected component
/// graph, not a special self-recursion case: two functions that pass each
/// other into an invoking helper form one cycle with that helper, and every
/// member states the one activation it contributes to it.
@Test func invokedParametersContributeIndirectCycleEdges() {
  func module(semanticsA: String, semanticsB: String, semanticsInvoke: String) -> String {
    """
    sil_stage raw

    // a(), loc "c.swift":1:6, scope 1
    sil \(semanticsA)[ossa] @$s1C1ayyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1C1byyF : $@convention(thin) () -> (), loc "c.swift":2:9, scope 1
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "c.swift":2:9, scope 1
      %2 = function_ref @$s1C6invokeyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "c.swift":3:9, scope 1
      %3 = apply %2(%1) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "c.swift":3:9, scope 1
      %4 = tuple (), loc "c.swift":4:1, scope 1
      return %4, loc "c.swift":4:1, scope 1
    } // end sil function '$s1C1ayyF'

    // b(), loc "c.swift":6:6, scope 2
    sil \(semanticsB)[ossa] @$s1C1byyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1C1ayyF : $@convention(thin) () -> (), loc "c.swift":7:9, scope 2
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "c.swift":7:9, scope 2
      %2 = function_ref @$s1C6invokeyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "c.swift":8:9, scope 2
      %3 = apply %2(%1) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "c.swift":8:9, scope 2
      %4 = tuple (), loc "c.swift":9:1, scope 2
      return %4, loc "c.swift":9:1, scope 2
    } // end sil function '$s1C1byyF'

    // invoke(_:), loc "c.swift":11:6, scope 3
    sil hidden \(semanticsInvoke)[ossa] @$s1C6invokeyyyycXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@callee_guaranteed () -> ()):
      %1 = apply %0() : $@callee_guaranteed () -> (), loc "c.swift":12:3, scope 3
      %2 = tuple (), loc "c.swift":13:1, scope 3
      return %2, loc "c.swift":13:1, scope 3
    } // end sil function '$s1C6invokeyyyycXEF'
    """
  }
  #expect(
    recursionDiagnostics(in: module(semanticsA: "", semanticsB: "", semanticsInvoke: ""), module: "C") == [
      "c.swift:1:6: error: TARWIN-K0002: 'a()' is on a call cycle through 3 functions without a stated depth bound",
      "c.swift:11:6: error: TARWIN-K0002: 'invoke(_:)' is on a call cycle through 3 functions without a stated depth bound",
      "c.swift:6:6: error: TARWIN-K0002: 'b()' is on a call cycle through 3 functions without a stated depth bound",
    ])
  #expect(
    recursionDiagnostics(
      in: module(semanticsA: "[_semantics \"tarwin.recursion.bound.1\"] ", semanticsB: "", semanticsInvoke: ""),
      module: "C") == [
        "c.swift:11:6: error: TARWIN-K0002: 'invoke(_:)' is on a call cycle through 3 functions without a stated depth bound",
        "c.swift:6:6: error: TARWIN-K0002: 'b()' is on a call cycle through 3 functions without a stated depth bound",
      ])
  #expect(
    recursionDiagnostics(
      in: module(
        semanticsA: "[_semantics \"tarwin.recursion.bound.1\"] ",
        semanticsB: "[_semantics \"tarwin.recursion.bound.1\"] ",
        semanticsInvoke: "[_semantics \"tarwin.recursion.bound.1\"] "),
      module: "C").isEmpty)
}

@Test func floatingPointOnlyWhereDeclared() {
  let body = """
    bb0(%0 : $Int):
      %1 = alloc_stack $Double, loc "f.swift":2:3, scope 1
      %2 = float_literal $Builtin.FPIEEE64, 0x3FE0000000000000, loc "f.swift":2:9, scope 1
      %3 = string_literal utf8 "Double trouble", loc "f.swift":3:9, scope 1
      %4 = enum $Precision, #Precision.Double!enumelt, loc "f.swift":4:9, scope 1
      return %0, loc "f.swift":5:1, scope 1
    """
  let sil = """
    // plain(_:), loc "f.swift":1:6, scope 1
    sil [ossa] @$s1F5plainyS2iF : $@convention(thin) (Int) -> Int {
    \(body)
    } // end sil function '$s1F5plainyS2iF'

    // declared(_:), loc "f.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint"] [ossa] @$s1F8declaredyS2iF : $@convention(thin) (Int) -> Int {
    \(body)
    } // end sil function '$s1F8declaredyS2iF'
    """
  var program = SILProgram()
  program.add(sil: sil)
  let checker = KernelContextChecker(program: program, modules: ["F"])
  #expect(
    checker.floatingPointDiagnostics().map(\.rendered) == [
      "f.swift:2:3: error: 'plain(_:)' uses a floating-point or vector type outside @KernelFloatingPoint",
      "f.swift:2:9: error: 'plain(_:)' uses a floating-point or vector type outside @KernelFloatingPoint",
      "f.swift:1:6: error: 'declared(_:)' is @KernelFloatingPoint in a program that declares no complete floating-point bracket, so its use cannot be bracketed with the section 12.10 lazy save and restore",
    ])
}

/// Standard-library qualification does not make a floating-point type a
/// member type, and compiler vector type widths are not bounded by the number
/// of digits in their decimal lane count. Nested or enum members with the
/// same terminal name remain outside the scan.
@Test func floatingPointScanSeesQualifiedStandardAndWideVectorTypes() {
  let sil = """
    sil_stage raw

    // plain(_:), loc "fq.swift":1:6, scope 1
    sil [ossa] @$s1F5plainyS2iF : $@convention(thin) (Int) -> Int {
    bb0(%0 : $Int):
      %1 = alloc_stack $Swift.Double, loc "fq.swift":2:3, scope 1
      %2 = alloc_stack $Builtin.Vec4xInt32, loc "fq.swift":3:3, scope 1
      %3 = alloc_stack $Builtin.Vec128xFPIEEE64, loc "fq.swift":4:3, scope 1
      %4 = alloc_stack $Swift.SIMD4, loc "fq.swift":5:3, scope 1
      %5 = alloc_stack $Outer.Double, loc "fq.swift":6:3, scope 1
      %6 = enum $Precision, #Precision.Double!enumelt, loc "fq.swift":7:3, scope 1
      %7 = alloc_stack $NotSwift.Double, loc "fq.swift":8:3, scope 1
      %8 = alloc_stack $Outer.Swift.Double, loc "fq.swift":9:3, scope 1
      %9 = enum $Precision, #Swift.Double!enumelt, loc "fq.swift":10:3, scope 1
      %10 = alloc_stack $Outer.SIMD4, loc "fq.swift":11:3, scope 1
      %11 = enum $Precision, #Precision.SIMD4!enumelt, loc "fq.swift":12:3, scope 1
      %12 = alloc_stack $Builtin.Vector, loc "fq.swift":13:3, scope 1
      %13 = alloc_stack $Builtin.VecxInt32, loc "fq.swift":14:3, scope 1
      %14 = alloc_stack $Outer.FPIEEE64, loc "fq.swift":15:3, scope 1
      %15 = alloc_stack $Outer.Builtin.FPIEEE64, loc "fq.swift":16:3, scope 1
      %16 = enum $Precision, #Precision.FPIEEE64!enumelt, loc "fq.swift":17:3, scope 1
      %17 = alloc_stack $Outer.Builtin.Vec4xInt32, loc "fq.swift":18:3, scope 1
      return %0, loc "fq.swift":19:1, scope 1
    } // end sil function '$s1F5plainyS2iF'
    """
  var program = SILProgram()
  program.add(sil: sil)
  let checker = KernelContextChecker(program: program, modules: ["F"])
  #expect(
    checker.floatingPointDiagnostics().map(\.rendered) == [
      "fq.swift:2:3: error: 'plain(_:)' uses a floating-point or vector type outside @KernelFloatingPoint",
      "fq.swift:3:3: error: 'plain(_:)' uses a floating-point or vector type outside @KernelFloatingPoint",
      "fq.swift:4:3: error: 'plain(_:)' uses a floating-point or vector type outside @KernelFloatingPoint",
      "fq.swift:5:3: error: 'plain(_:)' uses a floating-point or vector type outside @KernelFloatingPoint",
    ])
}

/// Quoted source locations and string payloads are not type spellings. A
/// scalar instruction in a file named after a floating-point type, or a
/// string whose bytes happen to spell one, must not manufacture a diagnostic.
@Test func floatingPointScanIgnoresQuotedNonTypeText() {
  let sil = """
    sil_stage raw

    // plain(_:), loc "Double.swift":1:6, scope 1
    sil [ossa] @$s1Q5plainyS2iF : $@convention(thin) (Int) -> Int {
    bb0(%0 : $Int):
      %1 = string_literal utf8 "Double SIMD4 Builtin.Vec4xFPIEEE64", loc "Float.swift":2:3, scope 1
      return %0, loc "Double.swift":3:1, scope 1
    } // end sil function '$s1Q5plainyS2iF'
    """
  var program = SILProgram()
  program.add(sil: sil)
  let checker = KernelContextChecker(program: program, modules: ["Q"])
  #expect(checker.floatingPointDiagnostics().isEmpty)
}

/// Oversized decimal numerals are malformed textual input, not SSA facts.
/// They must neither trap decimal parsing nor wrap two distinct large
/// numerals onto one provenance identity; the parser leaves their uses
/// opaque and continues with the conservative result.
@Test func oversizedSILNumeralsRemainOpaqueMalformedInput() {
  let huge = "9223372036854775808"
  // Numerically this is `huge + 2^64`: unchecked host arithmetic would wrap
  // both spellings to the same negative SSA identity.
  let wrappedAlias = "27670116110564327424"
  let symbol = "$s1H4hugeyyF"
  let sil = """
    sil_stage raw

    // huge(), loc "huge.swift":\(huge):1, scope 1
    sil [ossa] @\(symbol) : $@convention(thin) (Int) -> () {
    bb0(%\(huge) : $Int):
      %\(huge) = alloc_stack $Int, loc "huge.swift":1:\(huge), scope 1
      return %\(huge) : $Int, loc "huge.swift":2:1, scope 1
    } // end sil function '\(symbol)'

    // sleeps(), loc "huge.swift":3:6, scope 2
    sil [ossa] @$s1H6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "huge.swift":3:20, scope 2
      return %0, loc "huge.swift":3:20, scope 2
    } // end sil function '$s1H6sleepsyyF'

    // opaque(), loc "huge.swift":4:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1H6opaqueyyF : $@convention(thin) () -> () {
    bb0:
      %\(huge) = function_ref @$s1H6sleepsyyF : $@convention(thin) () -> (), loc "huge.swift":5:3, scope 3
      %1 = apply %\(wrappedAlias)() : $@convention(thin) () -> (), loc "huge.swift":6:3, scope 3
      return %1 : $(), loc "huge.swift":7:1, scope 3
    } // end sil function '$s1H6opaqueyyF'
    """
  var program = SILProgram()
  program.add(sil: sil)
  #expect(program.functions[symbol]?.position == nil)
  var checker = KernelContextChecker(program: program, modules: ["H"])
  #expect(
    checker.contextDiagnostics().map(\.rendered) == [
      "huge.swift:6:3: error: TARWIN-K0001: 'opaque()' runs in @AnyContext but calls a function value whose context is not declared"
    ])
  #expect(checker.recursionDiagnostics().isEmpty)
  #expect(checker.floatingPointDiagnostics().isEmpty)
}

/// Section 12.10 rule 2 over hand-written SIL: a correctly bracketed marked
/// function is clean; a missing save, a missing restore, use before the save
/// and use after the final restore are each refused, whether the bracket's
/// entry points are Swift functions carrying the semantics attribute or
/// assembly routines an annotation file states.
@Test func floatingPointUseMustBeBracketed() {
  // One program shape, mutated per case: `save`/`restore` are the bracket,
  // `bracketed` uses floating point between them, in the order the cases
  // name. `%2` is the use; `%1` and `%3` are the save and restore calls.
  func program(saveFirst: Bool, restorePresent: Bool, savePresent: Bool = true) -> String {
    var lines: [String] = []
    if savePresent {
      lines.append(
        "%1 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc \"b.swift\":2:3, scope 2\n    %9 = apply %1() : $@convention(thin) () -> (), loc \"b.swift\":2:3, scope 2")
    }
    lines.append(
      "%2 = float_literal $Builtin.FPIEEE64, 0x3FE0000000000000, loc \"b.swift\":3:9, scope 2")
    if restorePresent {
      lines.append(
        "%3 = function_ref @$s1F7restoreyyF : $@convention(thin) () -> (), loc \"b.swift\":4:3, scope 2\n    %8 = apply %3() : $@convention(thin) () -> (), loc \"b.swift\":4:3, scope 2")
    }
    if !saveFirst, savePresent {
      // Move the save reference after the use: same instructions, wrong order.
      lines = [lines[1], lines[0]] + Array(lines.dropFirst(2))
    }
    let body = lines.joined(separator: "\n    ")
    return """
      sil_stage raw

      // save(), loc "b.swift":1:6, scope 1
      sil [_semantics "tarwin.floatingpoint.save"] [ossa] @$s1F4saveyyF : $@convention(thin) () -> () {
      bb0:
        %0 = tuple (), loc "b.swift":1:20, scope 1
        return %0, loc "b.swift":1:20, scope 1
      } // end sil function '$s1F4saveyyF'

      // restore(), loc "b.swift":1:6, scope 1
      sil [_semantics "tarwin.floatingpoint.restore"] [ossa] @$s1F7restoreyyF : $@convention(thin) () -> () {
      bb0:
        %0 = tuple (), loc "b.swift":1:20, scope 1
        return %0, loc "b.swift":1:20, scope 1
      } // end sil function '$s1F7restoreyyF'

      // bracketed(), loc "b.swift":1:6, scope 2
      sil [_semantics "tarwin.floatingpoint"] [ossa] @$s1F9bracketedyyF : $@convention(thin) () -> () {
      bb0:
        \(body)
        %7 = tuple (), loc "b.swift":5:1, scope 2
        return %7, loc "b.swift":5:1, scope 2
      } // end sil function '$s1F9bracketedyyF'
      """
  }

  func diagnostics(of sil: String, annotations: String = "") -> [String] {
    var program = SILProgram()
    program.add(sil: sil)
    let checker = KernelContextChecker(
      program: program, modules: ["F"], annotations: ContextAnnotations(text: annotations)!)
    return checker.floatingPointDiagnostics().map(\.rendered)
  }

  #expect(diagnostics(of: program(saveFirst: true, restorePresent: true)).isEmpty)
  #expect(
    diagnostics(of: program(saveFirst: true, restorePresent: false, savePresent: false)) == [
      "b.swift:1:6: error: 'bracketed()' is @KernelFloatingPoint but never performs the bracketing lazy save of the current user floating-point and vector state",
      "b.swift:1:6: error: 'bracketed()' is @KernelFloatingPoint but never restores the saved user floating-point and vector state before returning",
    ])
  #expect(
    diagnostics(of: program(saveFirst: true, restorePresent: false)) == [
      "b.swift:1:6: error: 'bracketed()' is @KernelFloatingPoint but never restores the saved user floating-point and vector state before returning"
    ])
  #expect(
    diagnostics(of: program(saveFirst: false, restorePresent: true)) == [
      "b.swift:1:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])
}

/// The bracket is a property of every control-flow path, not of the flat
/// instruction order. A conditional path may omit the whole bracket when it
/// performs no vector use, but it may not use vector state before the save,
/// after the restore or return while a save is still unrestored.
@Test func floatingPointBracketFollowsControlFlowPaths() {
  func program(body: String) -> String {
    """
    sil_stage raw

    // save(), loc "cf.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint.save"] [ossa] @$s1F4saveyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "cf.swift":1:20, scope 1
      return %0, loc "cf.swift":1:20, scope 1
    } // end sil function '$s1F4saveyyF'

    // restore(), loc "cf.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint.restore"] [ossa] @$s1F7restoreyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "cf.swift":1:20, scope 1
      return %0, loc "cf.swift":1:20, scope 1
    } // end sil function '$s1F7restoreyyF'

    // bracketed(), loc "cf.swift":2:6, scope 2
    sil [_semantics "tarwin.floatingpoint"] [ossa] @$s1F9bracketedyyF : $@convention(thin) () -> () {
    \(body)
    } // end sil function '$s1F9bracketedyyF'
    """
  }

  func diagnostics(of sil: String) -> [String] {
    var program = SILProgram()
    program.add(sil: sil)
    return KernelContextChecker(program: program, modules: ["F"])
      .floatingPointDiagnostics().map(\.rendered)
  }

  func indented(_ text: String) -> String {
    var result = ""
    for character in text {
      result.append(character)
      if character == "\n" { result += "  " }
    }
    return result
  }

  let save = """
    %10 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "cf.swift":3:3, scope 2
    %11 = apply %10() : $@convention(thin) () -> (), loc "cf.swift":3:3, scope 2
    """
  let use = """
    %20 = float_literal $Builtin.FPIEEE64, 0x3FE0000000000000, loc "cf.swift":4:9, scope 2
    """
  let restore = """
    %30 = function_ref @$s1F7restoreyyF : $@convention(thin) () -> (), loc "cf.swift":5:3, scope 2
    %31 = apply %30() : $@convention(thin) () -> (), loc "cf.swift":5:3, scope 2
    """
  let epilogue = """
    bb3:
      %90 = tuple (), loc "cf.swift":8:1, scope 2
      return %90, loc "cf.swift":8:1, scope 2
    """

  // The no-use path never enters the bracket at all. That still brackets
  // every use: the used path saves before the use and restores before join.
  let exactConditional = program(body: """
    bb0:
      cond_br %1, bb1, bb2, loc "cf.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "cf.swift":6:3, scope 2
    bb2:
      br bb3, loc "cf.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactConditional).isEmpty)

  // The save dominates both paths, but only one restores before the join.
  let missingRestorePath = program(body: """
    bb0:
      \(indented(save))
      cond_br %1, bb1, bb2, loc "cf.swift":2:5, scope 2
    bb1:
      \(indented(use))
      \(indented(restore))
      br bb3, loc "cf.swift":6:3, scope 2
    bb2:
      br bb3, loc "cf.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(
    diagnostics(of: missingRestorePath) == [
      "cf.swift:2:6: error: 'bracketed()' has a control-flow path that returns without restoring the saved user floating-point and vector state"
    ])

  // Only one incoming edge of the merge passes through the save, so the use
  // after the merge is before the bracket on the other edge.
  let useBeforeSavePath = program(body: """
    bb0:
      cond_br %1, bb1, bb2, loc "cf.swift":2:5, scope 2
    bb1:
      \(indented(save))
      br bb3, loc "cf.swift":6:3, scope 2
    bb2:
      br bb3, loc "cf.swift":7:3, scope 2
    bb3:
      \(indented(use))
      \(indented(restore))
      %90 = tuple (), loc "cf.swift":8:1, scope 2
      return %90, loc "cf.swift":8:1, scope 2
    """)
  #expect(
    diagnostics(of: useBeforeSavePath) == [
      "cf.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // A loop carries the post-restore state back to the use. This both refuses
  // the cyclic path and proves the fixed point cannot hide it behind the
  // first correctly bracketed iteration.
  let cyclicUseAfterRestore = program(body: """
    bb0:
      \(indented(save))
      br bb1, loc "cf.swift":2:5, scope 2
    bb1:
      \(indented(use))
      br bb2, loc "cf.swift":6:3, scope 2
    bb2:
      \(indented(restore))
      cond_br %1, bb1, bb3, loc "cf.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(
    diagnostics(of: cyclicUseAfterRestore) == [
      "cf.swift:2:6: error: 'bracketed()' uses floating-point or vector state after the final restore of the user state it saved"
    ])

  // `unreachable` is not a return toward user execution. The path owes no
  // restore after it, while the ordinary path still restores before return.
  let unreachablePath = program(body: """
    bb0:
      \(indented(save))
      \(indented(use))
      cond_br %1, bb1, bb2, loc "cf.swift":2:5, scope 2
    bb1:
      unreachable
    bb2:
      \(indented(restore))
      %90 = tuple (), loc "cf.swift":8:1, scope 2
      return %90, loc "cf.swift":8:1, scope 2
    """)
  #expect(diagnostics(of: unreachablePath).isEmpty)

  // Forming a function value does not perform the bracket. Only applying it
  // invokes the lazy save or restore on that control-flow path.
  let unappliedSaveReference = program(body: """
    bb0:
      %10 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "cf.swift":3:3, scope 2
      \(indented(use))
      \(indented(restore))
      %90 = tuple (), loc "cf.swift":8:1, scope 2
      return %90, loc "cf.swift":8:1, scope 2
    """)
  #expect(
    diagnostics(of: unappliedSaveReference) == [
      "cf.swift:2:6: error: 'bracketed()' is @KernelFloatingPoint but never performs the bracketing lazy save of the current user floating-point and vector state"
    ])

  // A representation conversion does not change which body an application
  // invokes. The bracket proof follows that static provenance even though
  // context discipline separately treats the call as indirect.
  let indirectSaveApplication = program(body: """
    bb0:
      %10 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "cf.swift":3:3, scope 2
      %11 = thin_to_thick_function %10 : $@convention(thin) () -> () to $@convention(thick) () -> (), loc "cf.swift":3:4, scope 2
      %12 = apply %11() : $@convention(thick) () -> (), loc "cf.swift":3:5, scope 2
      \(indented(use))
      \(indented(restore))
      %90 = tuple (), loc "cf.swift":8:1, scope 2
      return %90, loc "cf.swift":8:1, scope 2
    """)
  #expect(diagnostics(of: indirectSaveApplication).isEmpty)
}

/// A terminator whose discriminant is compile-time exact has only the edges
/// that value can take: the control-flow proof must not charge the bracket
/// for what an infeasible edge would do, and must stop charging it the
/// moment the same shape loses the exact evidence.
@Test func floatingPointBracketFollowsExactTerminatorEdges() {
  func program(body: String) -> String {
    """
    sil_stage raw

    // save(), loc "ex.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint.save"] [ossa] @$s1F4saveyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "ex.swift":1:20, scope 1
      return %0, loc "ex.swift":1:20, scope 1
    } // end sil function '$s1F4saveyyF'

    // restore(), loc "ex.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint.restore"] [ossa] @$s1F7restoreyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "ex.swift":1:20, scope 1
      return %0, loc "ex.swift":1:20, scope 1
    } // end sil function '$s1F7restoreyyF'

    // bracketed(), loc "ex.swift":2:6, scope 2
    sil [_semantics "tarwin.floatingpoint"] [ossa] @$s1F9bracketedyyF : $@convention(thin) () -> () {
    \(body)
    } // end sil function '$s1F9bracketedyyF'
    """
  }

  func diagnostics(of sil: String) -> [String] {
    var program = SILProgram()
    program.add(sil: sil)
    return KernelContextChecker(program: program, modules: ["F"])
      .floatingPointDiagnostics().map(\.rendered)
  }

  func indented(_ text: String) -> String {
    var result = ""
    for character in text {
      result.append(character)
      if character == "\n" { result += "  " }
    }
    return result
  }

  let save = """
    %10 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "ex.swift":3:3, scope 2
    %11 = apply %10() : $@convention(thin) () -> (), loc "ex.swift":3:3, scope 2
    """
  let use = """
    %20 = float_literal $Builtin.FPIEEE64, 0x3FE0000000000000, loc "ex.swift":4:9, scope 2
    """
  let restore = """
    %30 = function_ref @$s1F7restoreyyF : $@convention(thin) () -> (), loc "ex.swift":5:3, scope 2
    %31 = apply %30() : $@convention(thin) () -> (), loc "ex.swift":5:3, scope 2
    """
  let epilogue = """
    bb3:
      %90 = tuple (), loc "ex.swift":8:1, scope 2
      return %90, loc "ex.swift":8:1, scope 2
    """

  // The comparison of two equal literals is exact, so only the true edge of
  // the conditional branch exists: the unbracketed use spelling on the
  // false edge is not a control-flow path of this function at all.
  let exactComparison = program(body: """
    bb0:
      %1 = integer_literal $Builtin.Int64, 4, loc "ex.swift":2:9, scope 2
      %2 = integer_literal $Builtin.Int64, 4, loc "ex.swift":2:12, scope 2
      %3 = builtin "cmp_eq_Int64"(%1 : $Builtin.Int64, %2 : $Builtin.Int64) : $Builtin.Int1, loc "ex.swift":2:5, scope 2
      cond_br %3, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactComparison).isEmpty)

  // The compiler's ordinary high-level spelling does not contain a raw
  // comparison builtin: integer literals are constructed through core
  // `Int.init(_builtinIntegerLiteral:)`, equality is the concrete core
  // `static Int.==`, and the branch consumes `Bool._value`. Those direct
  // core operations preserve the same exact edge.
  let exactHighLevelComparison = program(body: """
    bb0:
      %40 = metatype $@thin Int.Type
      %41 = integer_literal $Builtin.IntLiteral, 4, loc "ex.swift":2:9, scope 2
      %42 = function_ref @$sSi22_builtinIntegerLiteralSiBI_tcfC : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:9, scope 2
      %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:9, scope 2
      %44 = integer_literal $Builtin.IntLiteral, 4, loc "ex.swift":2:14, scope 2
      %45 = apply %42(%44, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:14, scope 2
      %46 = function_ref @$sSi2eeoiySbSi_SitFZ : $@convention(method) (Int, Int, @thin Int.Type) -> Bool, loc "ex.swift":2:11, scope 2
      %47 = apply %46(%43, %45, %40) : $@convention(method) (Int, Int, @thin Int.Type) -> Bool, loc "ex.swift":2:11, scope 2
      %48 = struct_extract %47, #Bool._value, loc "ex.swift":2:11, scope 2
      cond_br %48, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactHighLevelComparison).isEmpty)

  // A literal `true` has the same exact edge when it reaches the branch
  // through the core `Bool.init(_builtinBooleanLiteral:)` spelling silgen
  // emits. The all-ones `Builtin.Int1` value is the true literal.
  let exactTrueBooleanLiteral = program(body: """
    bb0:
      %40 = integer_literal $Builtin.Int1, -1, loc "ex.swift":2:6, scope 2
      %41 = metatype $@thin Bool.Type, loc "ex.swift":2:6, scope 2
      %42 = function_ref @$sSb22_builtinBooleanLiteralSbBi1__tcfC : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:6, scope 2
      %43 = apply %42(%40, %41) : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:6, scope 2
      %44 = struct_extract %43, #Bool._value, loc "ex.swift":2:6, scope 2
      cond_br %44, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactTrueBooleanLiteral).isEmpty)

  // Zero is the exact false Boolean literal, so the branch's second edge is
  // the only control-flow successor. The unbracketed use on the first edge
  // is unreachable evidence rather than a violation.
  let exactFalseBooleanLiteral = program(body: """
    bb0:
      %40 = integer_literal $Builtin.Int1, 0, loc "ex.swift":2:7, scope 2
      %41 = metatype $@thin Bool.Type, loc "ex.swift":2:7, scope 2
      %42 = function_ref @$sSb22_builtinBooleanLiteralSbBi1__tcfC : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:7, scope 2
      %43 = apply %42(%40, %41) : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:7, scope 2
      %44 = struct_extract %43, #Bool._value, loc "ex.swift":2:7, scope 2
      cond_br %44, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(use))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactFalseBooleanLiteral).isEmpty)

  // Concrete `Bool` equality is also a core operation. Two exact true
  // literals compare equal, so only the correctly bracketed edge exists.
  let exactBooleanEquality = program(body: """
    bb0:
      %40 = integer_literal $Builtin.Int1, -1, loc "ex.swift":2:6, scope 2
      %41 = metatype $@thin Bool.Type, loc "ex.swift":2:6, scope 2
      %42 = function_ref @$sSb22_builtinBooleanLiteralSbBi1__tcfC : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:6, scope 2
      %43 = apply %42(%40, %41) : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:6, scope 2
      %44 = function_ref @$sSb2eeoiyS2b_SbtFZ : $@convention(method) (Bool, Bool, @thin Bool.Type) -> Bool, loc "ex.swift":2:11, scope 2
      %45 = apply %44(%43, %43, %41) : $@convention(method) (Bool, Bool, @thin Bool.Type) -> Bool, loc "ex.swift":2:11, scope 2
      %46 = struct_extract %45, #Bool._value, loc "ex.swift":2:11, scope 2
      cond_br %46, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactBooleanEquality).isEmpty)

  // Prefix `!` is the direct concrete Bool operator silgen emits. Negating
  // exact true is exact false, so only the branch's second edge exists.
  let exactBooleanNegation = program(body: """
    bb0:
      %40 = integer_literal $Builtin.Int1, -1, loc "ex.swift":2:6, scope 2
      %41 = metatype $@thin Bool.Type, loc "ex.swift":2:6, scope 2
      %42 = function_ref @$sSb22_builtinBooleanLiteralSbBi1__tcfC : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:6, scope 2
      %43 = apply %42(%40, %41) : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:6, scope 2
      %44 = function_ref @$sSb1nopyS2bFZ : $@convention(method) (Bool, @thin Bool.Type) -> Bool, loc "ex.swift":2:8, scope 2
      %45 = apply %44(%43, %41) : $@convention(method) (Bool, @thin Bool.Type) -> Bool, loc "ex.swift":2:8, scope 2
      %46 = struct_extract %45, #Bool._value, loc "ex.swift":2:8, scope 2
      cond_br %46, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(use))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactBooleanNegation).isEmpty)

  // The generic `Equatable.!=` default implementation uses indirect
  // guaranteed operand memory but returns `Bool` directly. For exact Boolean
  // operands it proves inequality exactly, and because the operation is pure
  // the input slot can still be read exactly after the call. Both facts are
  // needed for the following equality to select only the bracketed edge.
  let exactIndirectBooleanInequality = program(body: """
    bb0:
      %40 = metatype $@thin Bool.Type, loc "ex.swift":2:9, scope 2
      %41 = integer_literal $Builtin.Int1, -1, loc "ex.swift":2:9, scope 2
      %42 = function_ref @$sSb22_builtinBooleanLiteralSbBi1__tcfC : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:9, scope 2
      %43 = apply %42(%41, %40) : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:9, scope 2
      %44 = integer_literal $Builtin.Int1, 0, loc "ex.swift":2:13, scope 2
      %45 = apply %42(%44, %40) : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:13, scope 2
      %46 = alloc_stack $Bool, loc "ex.swift":2:9, scope 2
      store %43 to [trivial] %46, loc "ex.swift":2:9, scope 2
      %47 = alloc_stack $Bool, loc "ex.swift":2:13, scope 2
      store %45 to [trivial] %47, loc "ex.swift":2:13, scope 2
      %48 = metatype $@thick Bool.Type, loc "ex.swift":2:11, scope 2
      %49 = function_ref @$sSQsE2neoiySbx_xtFZ : $@convention(method) <τ_0_0 where τ_0_0 : Equatable, τ_0_0 : ~Copyable, τ_0_0 : ~Escapable> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> Bool, loc "ex.swift":2:11, scope 2
      %50 = apply %49<Bool>(%46, %47, %48) : $@convention(method) <τ_0_0 where τ_0_0 : Equatable, τ_0_0 : ~Copyable, τ_0_0 : ~Escapable> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> Bool, loc "ex.swift":2:11, scope 2
      %51 = load [trivial] %46 : $*Bool, loc "ex.swift":2:15, scope 2
      %52 = function_ref @$sSb2eeoiyS2b_SbtFZ : $@convention(method) (Bool, Bool, @thin Bool.Type) -> Bool, loc "ex.swift":2:15, scope 2
      %53 = apply %52(%50, %51, %40) : $@convention(method) (Bool, Bool, @thin Bool.Type) -> Bool, loc "ex.swift":2:15, scope 2
      %54 = struct_extract %53, #Bool._value, loc "ex.swift":2:15, scope 2
      cond_br %54, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactIndirectBooleanInequality).isEmpty)

  // The same generic inequality shape applies to fixed-width integers:
  // `4 != 5` in `Int` is exact even though both operands arrive indirectly.
  let exactIndirectIntegerInequality = program(body: """
    bb0:
      %40 = metatype $@thin Int.Type, loc "ex.swift":2:9, scope 2
      %41 = integer_literal $Builtin.IntLiteral, 4, loc "ex.swift":2:9, scope 2
      %42 = function_ref @$sSi22_builtinIntegerLiteralSiBI_tcfC : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:9, scope 2
      %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:9, scope 2
      %44 = integer_literal $Builtin.IntLiteral, 5, loc "ex.swift":2:13, scope 2
      %45 = apply %42(%44, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:13, scope 2
      %46 = alloc_stack $Int, loc "ex.swift":2:9, scope 2
      store %43 to [trivial] %46, loc "ex.swift":2:9, scope 2
      %47 = alloc_stack $Int, loc "ex.swift":2:13, scope 2
      store %45 to [trivial] %47, loc "ex.swift":2:13, scope 2
      %48 = metatype $@thick Int.Type, loc "ex.swift":2:11, scope 2
      %49 = function_ref @$sSQsE2neoiySbx_xtFZ : $@convention(method) <τ_0_0 where τ_0_0 : Equatable, τ_0_0 : ~Copyable, τ_0_0 : ~Escapable> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> Bool, loc "ex.swift":2:11, scope 2
      %50 = apply %49<Int>(%46, %47, %48) : $@convention(method) <τ_0_0 where τ_0_0 : Equatable, τ_0_0 : ~Copyable, τ_0_0 : ~Escapable> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> Bool, loc "ex.swift":2:11, scope 2
      %51 = struct_extract %50, #Bool._value, loc "ex.swift":2:11, scope 2
      cond_br %51, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactIndirectIntegerInequality).isEmpty)

  // Equality reached as a concrete `Equatable` witness uses the same
  // indirect-input/direct-Boolean-result calling convention. Two exact equal
  // `Int` operands prove only the branch's true edge.
  let exactWitnessIntegerEquality = program(body: """
    bb0:
      %40 = metatype $@thin Int.Type, loc "ex.swift":2:9, scope 2
      %41 = integer_literal $Builtin.IntLiteral, 4, loc "ex.swift":2:9, scope 2
      %42 = function_ref @$sSi22_builtinIntegerLiteralSiBI_tcfC : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:9, scope 2
      %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:9, scope 2
      %46 = alloc_stack $Int, loc "ex.swift":2:9, scope 2
      store %43 to [trivial] %46, loc "ex.swift":2:9, scope 2
      %47 = alloc_stack $Int, loc "ex.swift":2:13, scope 2
      store %43 to [trivial] %47, loc "ex.swift":2:13, scope 2
      %48 = metatype $@thick Int.Type, loc "ex.swift":2:11, scope 2
      %49 = witness_method $Int, #Equatable.\"==\" : <Self where Self : Equatable, Self : ~Copyable, Self : ~Escapable> (Self.Type) -> (borrowing Self, borrowing Self) -> Bool : $@convention(witness_method: Equatable) <τ_0_0 where τ_0_0 : Equatable, τ_0_0 : ~Copyable, τ_0_0 : ~Escapable> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> Bool, loc "ex.swift":2:11, scope 2
      %50 = apply %49(%46, %47, %48) : $@convention(witness_method: Equatable) <τ_0_0 where τ_0_0 : Equatable, τ_0_0 : ~Copyable, τ_0_0 : ~Escapable> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> Bool, loc "ex.swift":2:11, scope 2
      %51 = struct_extract %50, #Bool._value, loc "ex.swift":2:11, scope 2
      cond_br %51, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactWitnessIntegerEquality).isEmpty)

  // Comparable witnesses share the calling convention of the equality
  // witness. Each case uses operands for which the mathematical comparison
  // is true, so exactness selects only the bracketed edge.
  func exactWitnessIntegerComparison(operation: String, left: Int, right: Int) -> String {
    program(body: """
      bb0:
        %40 = metatype $@thin Int.Type, loc "ex.swift":2:9, scope 2
        %41 = integer_literal $Builtin.IntLiteral, \(left), loc "ex.swift":2:9, scope 2
        %42 = function_ref @$sSi22_builtinIntegerLiteralSiBI_tcfC : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:9, scope 2
        %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:9, scope 2
        %44 = integer_literal $Builtin.IntLiteral, \(right), loc "ex.swift":2:13, scope 2
        %45 = apply %42(%44, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:13, scope 2
        %46 = alloc_stack $Int, loc "ex.swift":2:9, scope 2
        store %43 to [trivial] %46, loc "ex.swift":2:9, scope 2
        %47 = alloc_stack $Int, loc "ex.swift":2:13, scope 2
        store %45 to [trivial] %47, loc "ex.swift":2:13, scope 2
        %48 = metatype $@thick Int.Type, loc "ex.swift":2:11, scope 2
        %49 = witness_method $Int, #Comparable.\"\(operation)\" : <Self where Self : Comparable, Self : ~Copyable, Self : ~Escapable> (Self.Type) -> (borrowing Self, borrowing Self) -> Bool : $@convention(witness_method: Comparable) <τ_0_0 where τ_0_0 : Comparable, τ_0_0 : ~Copyable, τ_0_0 : ~Escapable> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> Bool, loc "ex.swift":2:11, scope 2
        %50 = apply %49(%46, %47, %48) : $@convention(witness_method: Comparable) <τ_0_0 where τ_0_0 : Comparable, τ_0_0 : ~Copyable, τ_0_0 : ~Escapable> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> Bool, loc "ex.swift":2:11, scope 2
        %51 = struct_extract %50, #Bool._value, loc "ex.swift":2:11, scope 2
        cond_br %51, bb1, bb2, loc "ex.swift":2:5, scope 2
      bb1:
        \(indented(save))
        \(indented(use))
        \(indented(restore))
        br bb3, loc "ex.swift":6:3, scope 2
      bb2:
        \(indented(use))
        br bb3, loc "ex.swift":7:3, scope 2
      \(epilogue)
      """)
  }
  #expect(diagnostics(of: exactWitnessIntegerComparison(operation: "<", left: 4, right: 5)).isEmpty)
  #expect(diagnostics(of: exactWitnessIntegerComparison(operation: "<=", left: 4, right: 4)).isEmpty)
  #expect(diagnostics(of: exactWitnessIntegerComparison(operation: ">", left: 5, right: 4)).isEmpty)
  #expect(diagnostics(of: exactWitnessIntegerComparison(operation: ">=", left: 4, right: 4)).isEmpty)

  // One is not the canonical all-ones true spelling of a one-bit Boolean
  // literal. Treating it as true would invent an edge for malformed input;
  // the conservative result retains the unbracketed alternative.
  let noncanonicalBooleanLiteral = program(body: """
    bb0:
      %40 = integer_literal $Builtin.Int1, 1, loc "ex.swift":2:6, scope 2
      %41 = metatype $@thin Bool.Type, loc "ex.swift":2:6, scope 2
      %42 = function_ref @$sSb22_builtinBooleanLiteralSbBi1__tcfC : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:6, scope 2
      %43 = apply %42(%40, %41) : $@convention(method) (Builtin.Int1, @thin Bool.Type) -> Bool, loc "ex.swift":2:6, scope 2
      %44 = struct_extract %43, #Bool._value, loc "ex.swift":2:6, scope 2
      cond_br %44, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(
    diagnostics(of: noncanonicalBooleanLiteral) == [
      "ex.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // Concrete high-level arithmetic is exact in the same proof: `4 + 5 == 9`
  // selects only the correctly bracketed edge even though every operation is
  // a core-library application rather than a raw builtin instruction.
  let exactHighLevelArithmeticComparison = program(body: """
    bb0:
      %40 = metatype $@thin Int.Type
      %41 = integer_literal $Builtin.IntLiteral, 4, loc "ex.swift":2:9, scope 2
      %42 = function_ref @$sSi22_builtinIntegerLiteralSiBI_tcfC : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:9, scope 2
      %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:9, scope 2
      %44 = integer_literal $Builtin.IntLiteral, 5, loc "ex.swift":2:13, scope 2
      %45 = apply %42(%44, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:13, scope 2
      %46 = function_ref @$sSi1poiyS2i_SitFZ : $@convention(method) (Int, Int, @thin Int.Type) -> Int, loc "ex.swift":2:11, scope 2
      %47 = apply %46(%43, %45, %40) : $@convention(method) (Int, Int, @thin Int.Type) -> Int, loc "ex.swift":2:11, scope 2
      %48 = integer_literal $Builtin.IntLiteral, 9, loc "ex.swift":2:18, scope 2
      %49 = apply %42(%48, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int.Type) -> Int, loc "ex.swift":2:18, scope 2
      %50 = function_ref @$sSi2eeoiySbSi_SitFZ : $@convention(method) (Int, Int, @thin Int.Type) -> Bool, loc "ex.swift":2:15, scope 2
      %51 = apply %50(%47, %49, %40) : $@convention(method) (Int, Int, @thin Int.Type) -> Bool, loc "ex.swift":2:15, scope 2
      %52 = struct_extract %51, #Bool._value, loc "ex.swift":2:15, scope 2
      cond_br %52, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactHighLevelArithmeticComparison).isEmpty)

  // A trapping high-level overflow has no proven normal result. The branch
  // therefore remains opaque and the use on the unbracketed alternative is
  // still a violation rather than being hidden by arithmetic modulo width.
  let overflowingHighLevelArithmetic = program(body: """
    bb0:
      %40 = metatype $@thin Int8.Type
      %41 = integer_literal $Builtin.IntLiteral, 100, loc "ex.swift":2:9, scope 2
      %42 = function_ref @$ss4Int8V22_builtinIntegerLiteralABBI_tcfC : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:9, scope 2
      %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:9, scope 2
      %44 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:13, scope 2
      %45 = function_ref @$ss4Int8V1poiyA2B_ABtFZ : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Int8, loc "ex.swift":2:11, scope 2
      %46 = apply %45(%43, %44, %40) : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Int8, loc "ex.swift":2:11, scope 2
      %47 = integer_literal $Builtin.IntLiteral, -56, loc "ex.swift":2:18, scope 2
      %48 = apply %42(%47, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:18, scope 2
      %49 = function_ref @$ss4Int8V2eeoiySbAB_ABtFZ : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Bool, loc "ex.swift":2:15, scope 2
      %50 = apply %49(%46, %48, %40) : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Bool, loc "ex.swift":2:15, scope 2
      %51 = struct_extract %50, #Bool._value, loc "ex.swift":2:15, scope 2
      cond_br %51, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(
    diagnostics(of: overflowingHighLevelArithmetic) == [
      "ex.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // Signed remainder has the same minimum-over-negative-one trap as
  // division even though the mathematical remainder would be zero. That
  // trapping application must not become an exact true comparison.
  let overflowingHighLevelRemainder = program(body: """
    bb0:
      %40 = metatype $@thin Int8.Type
      %41 = integer_literal $Builtin.IntLiteral, -128, loc "ex.swift":2:9, scope 2
      %42 = function_ref @$ss4Int8V22_builtinIntegerLiteralABBI_tcfC : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:9, scope 2
      %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:9, scope 2
      %44 = integer_literal $Builtin.IntLiteral, -1, loc "ex.swift":2:20, scope 2
      %45 = apply %42(%44, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:20, scope 2
      %46 = function_ref @$ss4Int8V1roiyA2B_ABtFZ : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Int8, loc "ex.swift":2:17, scope 2
      %47 = apply %46(%43, %45, %40) : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Int8, loc "ex.swift":2:17, scope 2
      %48 = integer_literal $Builtin.IntLiteral, 0, loc "ex.swift":2:26, scope 2
      %49 = apply %42(%48, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:26, scope 2
      %50 = function_ref @$ss4Int8V2eeoiySbAB_ABtFZ : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Bool, loc "ex.swift":2:23, scope 2
      %51 = apply %50(%47, %49, %40) : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Bool, loc "ex.swift":2:23, scope 2
      %52 = struct_extract %51, #Bool._value, loc "ex.swift":2:23, scope 2
      cond_br %52, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(
    diagnostics(of: overflowingHighLevelRemainder) == [
      "ex.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // The indirect memory shape of a concrete binary core operation. This is
  // the calling convention silgen uses for a protocol witness or a generic
  // protocol-extension operator: exact input values are stored in local
  // operand slots, the pure core operation writes its result slot, and the
  // later load must recover that exact result rather than treating the
  // operand addresses as escaped memory.
  func exactIndirectBinaryCoreOperation(
    type: String, initializer: String, comparison: String,
    left: Int, right: Int, expected: Int,
    callee: String, substitution: String, applicationType: String
  ) -> String {
    program(body: """
      bb0:
        %40 = metatype $@thin \(type).Type
        %41 = integer_literal $Builtin.IntLiteral, \(left), loc "ex.swift":2:9, scope 2
        %42 = function_ref @\(initializer) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:9, scope 2
        %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:9, scope 2
        %44 = integer_literal $Builtin.IntLiteral, \(right), loc "ex.swift":2:13, scope 2
        %45 = apply %42(%44, %40) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:13, scope 2
        %46 = alloc_stack $\(type), loc "ex.swift":2:10, scope 2
        %47 = alloc_stack $\(type), loc "ex.swift":2:10, scope 2
        store %43 to [trivial] %47, loc "ex.swift":2:10, scope 2
        %48 = alloc_stack $\(type), loc "ex.swift":2:14, scope 2
        store %45 to [trivial] %48, loc "ex.swift":2:14, scope 2
        %49 = metatype $@thick \(type).Type
        %50 = \(callee)
        %51 = apply %50<\(substitution)>(%46, %47, %48, %49) : \(applicationType), loc "ex.swift":2:11, scope 2
        %52 = load [trivial] %46 : $*\(type), loc "ex.swift":2:11, scope 2
        %53 = integer_literal $Builtin.IntLiteral, \(expected), loc "ex.swift":2:18, scope 2
        %54 = apply %42(%53, %40) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:18, scope 2
        %55 = function_ref @\(comparison) : $@convention(method) (\(type), \(type), @thin \(type).Type) -> Bool, loc "ex.swift":2:15, scope 2
        %56 = apply %55(%52, %54, %40) : $@convention(method) (\(type), \(type), @thin \(type).Type) -> Bool, loc "ex.swift":2:15, scope 2
        %57 = struct_extract %56, #Bool._value, loc "ex.swift":2:15, scope 2
        cond_br %57, bb1, bb2, loc "ex.swift":2:5, scope 2
      bb1:
        \(indented(save))
        \(indented(use))
        \(indented(restore))
        br bb3, loc "ex.swift":6:3, scope 2
      bb2:
        \(indented(use))
        br bb3, loc "ex.swift":7:3, scope 2
      \(epilogue)
      """)
  }

  // The corresponding unary indirect core operation shape.
  func exactIndirectUnaryCoreOperation(
    type: String, initializer: String, comparison: String,
    input: Int, expected: Int,
    callee: String, substitution: String, applicationType: String
  ) -> String {
    program(body: """
      bb0:
        %40 = metatype $@thin \(type).Type
        %41 = integer_literal $Builtin.IntLiteral, \(input), loc "ex.swift":2:10, scope 2
        %42 = function_ref @\(initializer) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:10, scope 2
        %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:10, scope 2
        %44 = alloc_stack $\(type), loc "ex.swift":2:9, scope 2
        %45 = alloc_stack $\(type), loc "ex.swift":2:10, scope 2
        store %43 to [trivial] %45, loc "ex.swift":2:10, scope 2
        %46 = metatype $@thick \(type).Type
        %47 = \(callee)
        %48 = apply %47<\(substitution)>(%44, %45, %46) : \(applicationType), loc "ex.swift":2:9, scope 2
        %49 = load [trivial] %44 : $*\(type), loc "ex.swift":2:9, scope 2
        %50 = integer_literal $Builtin.IntLiteral, \(expected), loc "ex.swift":2:16, scope 2
        %51 = apply %42(%50, %40) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:16, scope 2
        %52 = function_ref @\(comparison) : $@convention(method) (\(type), \(type), @thin \(type).Type) -> Bool, loc "ex.swift":2:13, scope 2
        %53 = apply %52(%49, %51, %40) : $@convention(method) (\(type), \(type), @thin \(type).Type) -> Bool, loc "ex.swift":2:13, scope 2
        %54 = struct_extract %53, #Bool._value, loc "ex.swift":2:13, scope 2
        cond_br %54, bb1, bb2, loc "ex.swift":2:5, scope 2
      bb1:
        \(indented(save))
        \(indented(use))
        \(indented(restore))
        br bb3, loc "ex.swift":6:3, scope 2
      bb2:
        \(indented(use))
        br bb3, loc "ex.swift":7:3, scope 2
      \(epilogue)
      """)
  }

  // A reporting-overflow instance witness has a different indirect shape
  // from the static operators: output, right operand, then self, and no
  // trailing metatype. The operation writes the partial integer through the
  // output cell; this shape checks that memory result exactly.
  func exactIndirectReportingOverflowPartial(
    type: String, initializer: String, comparison: String,
    left: Int, right: Int, expectedPartial: Int,
    callee: String, substitution: String, applicationType: String
  ) -> String {
    program(body: """
      bb0:
        %40 = metatype $@thin \(type).Type
        %41 = integer_literal $Builtin.IntLiteral, \(left), loc "ex.swift":2:9, scope 2
        %42 = function_ref @\(initializer) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:9, scope 2
        %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:9, scope 2
        %44 = integer_literal $Builtin.IntLiteral, \(right), loc "ex.swift":2:13, scope 2
        %45 = apply %42(%44, %40) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:13, scope 2
        %46 = alloc_stack $\(type), loc "ex.swift":2:10, scope 2
        %47 = alloc_stack $\(type), loc "ex.swift":2:10, scope 2
        store %43 to [trivial] %47, loc "ex.swift":2:10, scope 2
        %48 = alloc_stack $\(type), loc "ex.swift":2:14, scope 2
        store %45 to [trivial] %48, loc "ex.swift":2:14, scope 2
        %49 = \(callee)
        %50 = apply %49<\(substitution)>(%46, %48, %47) : \(applicationType), loc "ex.swift":2:11, scope 2
        %51 = load [trivial] %46 : $*\(type), loc "ex.swift":2:11, scope 2
        %52 = integer_literal $Builtin.IntLiteral, \(expectedPartial), loc "ex.swift":2:18, scope 2
        %53 = apply %42(%52, %40) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:18, scope 2
        %54 = function_ref @\(comparison) : $@convention(method) (\(type), \(type), @thin \(type).Type) -> Bool, loc "ex.swift":2:15, scope 2
        %55 = apply %54(%51, %53, %40) : $@convention(method) (\(type), \(type), @thin \(type).Type) -> Bool, loc "ex.swift":2:15, scope 2
        %56 = struct_extract %55, #Bool._value, loc "ex.swift":2:15, scope 2
        cond_br %56, bb1, bb2, loc "ex.swift":2:5, scope 2
      bb1:
        \(indented(save))
        \(indented(use))
        \(indented(restore))
        br bb3, loc "ex.swift":6:3, scope 2
      bb2:
        \(indented(use))
        br bb3, loc "ex.swift":7:3, scope 2
      \(epilogue)
      """)
  }

  // The direct SSA result of the same witness is the overflow Boolean. The
  // edge corresponding to `expectedOverflow` is bracketed and the other edge
  // is poisoned, so the fixture is clean only when that Boolean is exact.
  func exactIndirectReportingOverflowFlag(
    type: String, initializer: String,
    left: Int, right: Int, expectedOverflow: Bool,
    callee: String, substitution: String, applicationType: String
  ) -> String {
    let bracketed = indented(save) + "\n" + indented(use) + "\n" + indented(restore)
    let unbracketed = indented(use)
    let overflowBody = expectedOverflow ? bracketed : unbracketed
    let normalBody = expectedOverflow ? unbracketed : bracketed
    return program(body: """
      bb0:
        %40 = metatype $@thin \(type).Type
        %41 = integer_literal $Builtin.IntLiteral, \(left), loc "ex.swift":2:9, scope 2
        %42 = function_ref @\(initializer) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:9, scope 2
        %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:9, scope 2
        %44 = integer_literal $Builtin.IntLiteral, \(right), loc "ex.swift":2:13, scope 2
        %45 = apply %42(%44, %40) : $@convention(method) (Builtin.IntLiteral, @thin \(type).Type) -> \(type), loc "ex.swift":2:13, scope 2
        %46 = alloc_stack $\(type), loc "ex.swift":2:10, scope 2
        %47 = alloc_stack $\(type), loc "ex.swift":2:10, scope 2
        store %43 to [trivial] %47, loc "ex.swift":2:10, scope 2
        %48 = alloc_stack $\(type), loc "ex.swift":2:14, scope 2
        store %45 to [trivial] %48, loc "ex.swift":2:14, scope 2
        %49 = \(callee)
        %50 = apply %49<\(substitution)>(%46, %48, %47) : \(applicationType), loc "ex.swift":2:11, scope 2
        %51 = struct_extract %50, #Bool._value, loc "ex.swift":2:11, scope 2
        cond_br %51, bb1, bb2, loc "ex.swift":2:5, scope 2
      bb1:
        \(overflowBody)
        br bb3, loc "ex.swift":6:3, scope 2
      bb2:
        \(normalBody)
        br bb3, loc "ex.swift":7:3, scope 2
      \(epilogue)
      """)
  }

  let binaryIntegerWitnessType = "$@convention(witness_method: BinaryInteger) <τ_0_0 where τ_0_0 : BinaryInteger><τ_1_0 where τ_1_0 : BinaryInteger> (@in_guaranteed τ_0_0, @in_guaranteed τ_1_0, @thick τ_0_0.Type) -> @out τ_0_0"
  let binaryIntegerSameTypeWitnessType = "$@convention(witness_method: BinaryInteger) <τ_0_0 where τ_0_0 : BinaryInteger> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> @out τ_0_0"
  let additiveArithmeticWitnessType = "$@convention(witness_method: AdditiveArithmetic) <τ_0_0 where τ_0_0 : AdditiveArithmetic> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> @out τ_0_0"
  let numericWitnessType = "$@convention(witness_method: Numeric) <τ_0_0 where τ_0_0 : Numeric> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> @out τ_0_0"
  let unaryBinaryIntegerWitnessType = "$@convention(witness_method: BinaryInteger) <τ_0_0 where τ_0_0 : BinaryInteger> (@in_guaranteed τ_0_0, @thick τ_0_0.Type) -> @out τ_0_0"
  let unarySignedNumericWitnessType = "$@convention(witness_method: SignedNumeric) <τ_0_0 where τ_0_0 : SignedNumeric> (@in_guaranteed τ_0_0, @thick τ_0_0.Type) -> @out τ_0_0"
  let fixedWidthIntegerWitnessType = "$@convention(witness_method: FixedWidthInteger) <τ_0_0 where τ_0_0 : FixedWidthInteger> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> @out τ_0_0"
  let fixedWidthIntegerExtensionType = "$@convention(method) <τ_0_0 where τ_0_0 : FixedWidthInteger> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0, @thick τ_0_0.Type) -> @out τ_0_0"
  let reportingOverflowWitnessType = "$@convention(witness_method: FixedWidthInteger) <τ_0_0 where τ_0_0 : FixedWidthInteger> (@in_guaranteed τ_0_0, @in_guaranteed τ_0_0) -> (@out τ_0_0, Bool)"

  // Ordinary arithmetic witnesses write their result through indirect memory
  // just as shifts do. Exact non-trapping operands therefore select the exact
  // control-flow edge: `100 + 20 == 120` in eight signed bits.
  let exactWitnessAddition = exactIndirectBinaryCoreOperation(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    left: 100, right: 20, expected: 120,
    callee: "witness_method $Int8, #AdditiveArithmetic.\"+\" : <Self where Self : AdditiveArithmetic> (Self.Type) -> (Self, Self) -> Self : \(additiveArithmeticWitnessType)",
    substitution: "Int8", applicationType: additiveArithmeticWitnessType)
  #expect(diagnostics(of: exactWitnessAddition).isEmpty)

  // Unsigned subtraction is exact only on its non-trapping edge:
  // `100 - 20 == 80` in `UInt8`.
  let exactWitnessSubtraction = exactIndirectBinaryCoreOperation(
    type: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5UInt8V2eeoiySbAB_ABtFZ",
    left: 100, right: 20, expected: 80,
    callee: "witness_method $UInt8, #AdditiveArithmetic.\"-\" : <Self where Self : AdditiveArithmetic> (Self.Type) -> (Self, Self) -> Self : \(additiveArithmeticWitnessType)",
    substitution: "UInt8", applicationType: additiveArithmeticWitnessType)
  #expect(diagnostics(of: exactWitnessSubtraction).isEmpty)

  // Multiplication is a `Numeric` witness rather than an additive one.
  let exactWitnessMultiplication = exactIndirectBinaryCoreOperation(
    type: "Int16", initializer: "$ss5Int16V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5Int16V2eeoiySbAB_ABtFZ",
    left: 30, right: 40, expected: 1200,
    callee: "witness_method $Int16, #Numeric.\"*\" : <Self where Self : Numeric> (Self.Type) -> (Self, Self) -> Self : \(numericWitnessType)",
    substitution: "Int16", applicationType: numericWitnessType)
  #expect(diagnostics(of: exactWitnessMultiplication).isEmpty)

  // Fixed-width division and remainder use truncating core integer semantics
  // on the edge where the divisor is nonzero and no division overflow occurs.
  let exactWitnessDivision = exactIndirectBinaryCoreOperation(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    left: -100, right: 5, expected: -20,
    callee: "witness_method $Int8, #BinaryInteger.\"/\" : <Self where Self : BinaryInteger> (Self.Type) -> (Self, Self) -> Self : \(binaryIntegerSameTypeWitnessType)",
    substitution: "Int8", applicationType: binaryIntegerSameTypeWitnessType)
  #expect(diagnostics(of: exactWitnessDivision).isEmpty)

  let exactWitnessRemainder = exactIndirectBinaryCoreOperation(
    type: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5UInt8V2eeoiySbAB_ABtFZ",
    left: 250, right: 20, expected: 10,
    callee: "witness_method $UInt8, #BinaryInteger.\"%\" : <Self where Self : BinaryInteger> (Self.Type) -> (Self, Self) -> Self : \(binaryIntegerSameTypeWitnessType)",
    substitution: "UInt8", applicationType: binaryIntegerSameTypeWitnessType)
  #expect(diagnostics(of: exactWitnessRemainder).isEmpty)

  // BinaryInteger bitwise witnesses are pure operations on the same indirect
  // memory shape. Each result is width-exact even when a sign bit is set.
  let exactWitnessBitwiseAnd = exactIndirectBinaryCoreOperation(
    type: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5UInt8V2eeoiySbAB_ABtFZ",
    left: 84, right: 54, expected: 20,
    callee: "witness_method $UInt8, #BinaryInteger.\"&\" : <Self where Self : BinaryInteger> (Self.Type) -> (Self, Self) -> Self : \(binaryIntegerSameTypeWitnessType)",
    substitution: "UInt8", applicationType: binaryIntegerSameTypeWitnessType)
  #expect(diagnostics(of: exactWitnessBitwiseAnd).isEmpty)

  let exactWitnessBitwiseOr = exactIndirectBinaryCoreOperation(
    type: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5UInt8V2eeoiySbAB_ABtFZ",
    left: 80, right: 6, expected: 86,
    callee: "witness_method $UInt8, #BinaryInteger.\"|\" : <Self where Self : BinaryInteger> (Self.Type) -> (Self, Self) -> Self : \(binaryIntegerSameTypeWitnessType)",
    substitution: "UInt8", applicationType: binaryIntegerSameTypeWitnessType)
  #expect(diagnostics(of: exactWitnessBitwiseOr).isEmpty)

  let exactWitnessBitwiseXor = exactIndirectBinaryCoreOperation(
    type: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5UInt8V2eeoiySbAB_ABtFZ",
    left: 85, right: 15, expected: 90,
    callee: "witness_method $UInt8, #BinaryInteger.\"^\" : <Self where Self : BinaryInteger> (Self.Type) -> (Self, Self) -> Self : \(binaryIntegerSameTypeWitnessType)",
    substitution: "UInt8", applicationType: binaryIntegerSameTypeWitnessType)
  #expect(diagnostics(of: exactWitnessBitwiseXor).isEmpty)

  // `120 + 10` traps in `Int8`; it has no wrapped normal result that could
  // make the following comparison exact and prune the unbracketed edge.
  let trappingWitnessAddition = exactIndirectBinaryCoreOperation(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    left: 120, right: 10, expected: -126,
    callee: "witness_method $Int8, #AdditiveArithmetic.\"+\" : <Self where Self : AdditiveArithmetic> (Self.Type) -> (Self, Self) -> Self : \(additiveArithmeticWitnessType)",
    substitution: "Int8", applicationType: additiveArithmeticWitnessType)
  #expect(
    diagnostics(of: trappingWitnessAddition) == [
      "ex.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // Division by zero is likewise a trap, not an exact zero result.
  let trappingWitnessDivision = exactIndirectBinaryCoreOperation(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    left: 4, right: 0, expected: 0,
    callee: "witness_method $Int8, #BinaryInteger.\"/\" : <Self where Self : BinaryInteger> (Self.Type) -> (Self, Self) -> Self : \(binaryIntegerSameTypeWitnessType)",
    substitution: "Int8", applicationType: binaryIntegerSameTypeWitnessType)
  #expect(
    diagnostics(of: trappingWitnessDivision) == [
      "ex.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  func fixedWidthReportingWitness(_ type: String, _ requirement: String) -> String {
    "witness_method $\(type), #FixedWidthInteger.\(requirement) : <Self where Self : FixedWidthInteger> (Self) -> (Self) -> (partialValue: Self, overflow: Bool) : \(reportingOverflowWitnessType)"
  }

  // Reporting-overflow addition completes instead of trapping. The wrapped
  // partial value and the overflow flag are both exact in either direction:
  // `100 + 20` is `(120, false)` and `120 + 10` is `(-126, true)` in `Int8`.
  let additionReportPartial = exactIndirectReportingOverflowPartial(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    left: 120, right: 10, expectedPartial: -126,
    callee: fixedWidthReportingWitness("Int8", "addingReportingOverflow"),
    substitution: "Int8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: additionReportPartial).isEmpty)
  let additionReportOverflow = exactIndirectReportingOverflowFlag(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    left: 120, right: 10, expectedOverflow: true,
    callee: fixedWidthReportingWitness("Int8", "addingReportingOverflow"),
    substitution: "Int8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: additionReportOverflow).isEmpty)
  let additionReportNoOverflow = exactIndirectReportingOverflowFlag(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    left: 100, right: 20, expectedOverflow: false,
    callee: fixedWidthReportingWitness("Int8", "addingReportingOverflow"),
    substitution: "Int8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: additionReportNoOverflow).isEmpty)

  // Unsigned subtraction reporting uses modulo-width bits: `1 - 10` is
  // `(247, true)` in `UInt8`.
  let subtractionReportPartial = exactIndirectReportingOverflowPartial(
    type: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5UInt8V2eeoiySbAB_ABtFZ",
    left: 1, right: 10, expectedPartial: 247,
    callee: fixedWidthReportingWitness("UInt8", "subtractingReportingOverflow"),
    substitution: "UInt8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: subtractionReportPartial).isEmpty)
  let subtractionReportOverflow = exactIndirectReportingOverflowFlag(
    type: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC",
    left: 1, right: 10, expectedOverflow: true,
    callee: fixedWidthReportingWitness("UInt8", "subtractingReportingOverflow"),
    substitution: "UInt8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: subtractionReportOverflow).isEmpty)

  // Narrow multiplication uses the whole mathematical product for the flag:
  // `300 * 300` is `(24464, true)` in `Int16`.
  let multiplicationReportPartial = exactIndirectReportingOverflowPartial(
    type: "Int16", initializer: "$ss5Int16V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5Int16V2eeoiySbAB_ABtFZ",
    left: 300, right: 300, expectedPartial: 24464,
    callee: fixedWidthReportingWitness("Int16", "multipliedReportingOverflow"),
    substitution: "Int16", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: multiplicationReportPartial).isEmpty)
  let multiplicationReportOverflow = exactIndirectReportingOverflowFlag(
    type: "Int16", initializer: "$ss5Int16V22_builtinIntegerLiteralABBI_tcfC",
    left: 300, right: 300, expectedOverflow: true,
    callee: fixedWidthReportingWitness("Int16", "multipliedReportingOverflow"),
    substitution: "Int16", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: multiplicationReportOverflow).isEmpty)

  // Word-width signed multiplication needs the high word as well as the low
  // wrapped result: `4_000_000_000²` overflows `Int` and wraps to the exact
  // negative partial value below.
  let wordMultiplicationReportPartial = exactIndirectReportingOverflowPartial(
    type: "Int", initializer: "$sSi22_builtinIntegerLiteralSiBI_tcfC",
    comparison: "$sSi2eeoiySbSi_SitFZ",
    left: 4_000_000_000, right: 4_000_000_000, expectedPartial: -2_446_744_073_709_551_616,
    callee: fixedWidthReportingWitness("Int", "multipliedReportingOverflow"),
    substitution: "Int", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: wordMultiplicationReportPartial).isEmpty)
  let wordMultiplicationReportOverflow = exactIndirectReportingOverflowFlag(
    type: "Int", initializer: "$sSi22_builtinIntegerLiteralSiBI_tcfC",
    left: 4_000_000_000, right: 4_000_000_000, expectedOverflow: true,
    callee: fixedWidthReportingWitness("Int", "multipliedReportingOverflow"),
    substitution: "Int", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: wordMultiplicationReportOverflow).isEmpty)

  // Division reporting has exact nontrapping results even for division by
  // zero: the partial value is the dividend and the flag is true. The signed
  // minimum divided by negative one is the only nonzero divisor overflow.
  let zeroDivisionReportPartial = exactIndirectReportingOverflowPartial(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    left: 4, right: 0, expectedPartial: 4,
    callee: fixedWidthReportingWitness("Int8", "dividedReportingOverflow"),
    substitution: "Int8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: zeroDivisionReportPartial).isEmpty)
  let zeroDivisionReportOverflow = exactIndirectReportingOverflowFlag(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    left: 4, right: 0, expectedOverflow: true,
    callee: fixedWidthReportingWitness("Int8", "dividedReportingOverflow"),
    substitution: "Int8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: zeroDivisionReportOverflow).isEmpty)
  let minimumDivisionReportPartial = exactIndirectReportingOverflowPartial(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    left: -128, right: -1, expectedPartial: -128,
    callee: fixedWidthReportingWitness("Int8", "dividedReportingOverflow"),
    substitution: "Int8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: minimumDivisionReportPartial).isEmpty)
  let ordinaryDivisionReportNoOverflow = exactIndirectReportingOverflowFlag(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    left: -100, right: 5, expectedOverflow: false,
    callee: fixedWidthReportingWitness("Int8", "dividedReportingOverflow"),
    substitution: "Int8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: ordinaryDivisionReportNoOverflow).isEmpty)

  // For the signed minimum divided by negative one, the reported remainder
  // is exact zero while the overflow flag remains true.
  let minimumRemainderReportPartial = exactIndirectReportingOverflowPartial(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    left: -128, right: -1, expectedPartial: 0,
    callee: fixedWidthReportingWitness("Int8", "remainderReportingOverflow"),
    substitution: "Int8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: minimumRemainderReportPartial).isEmpty)
  let minimumRemainderReportOverflow = exactIndirectReportingOverflowFlag(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    left: -128, right: -1, expectedOverflow: true,
    callee: fixedWidthReportingWitness("Int8", "remainderReportingOverflow"),
    substitution: "Int8", applicationType: reportingOverflowWitnessType)
  #expect(diagnostics(of: minimumRemainderReportOverflow).isEmpty)

  // A regular left shift is a generic `BinaryInteger` witness in silgen.
  // The pure operation reads two exact memory operands and writes the exact
  // result cell: `4 << 2 == 16` selects only the bracketed edge.
  let exactWitnessLeftShift = exactIndirectBinaryCoreOperation(
    type: "Int", initializer: "$sSi22_builtinIntegerLiteralSiBI_tcfC",
    comparison: "$sSi2eeoiySbSi_SitFZ",
    left: 4, right: 2, expected: 16,
    callee: "witness_method $Int, #BinaryInteger.\"<<\" : <Self where Self : BinaryInteger><RHS where RHS : BinaryInteger> (Self.Type) -> (Self, RHS) -> Self : \(binaryIntegerWitnessType)",
    substitution: "Int, Int", applicationType: binaryIntegerWitnessType)
  #expect(diagnostics(of: exactWitnessLeftShift).isEmpty)

  // A negative regular shift amount reverses direction. For a signed type
  // the reversed right shift is arithmetic: `-64 << -1 == -32`.
  let exactNegativeWitnessShift = exactIndirectBinaryCoreOperation(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    left: -64, right: -1, expected: -32,
    callee: "witness_method $Int8, #BinaryInteger.\"<<\" : <Self where Self : BinaryInteger><RHS where RHS : BinaryInteger> (Self.Type) -> (Self, RHS) -> Self : \(binaryIntegerWitnessType)",
    substitution: "Int8, Int8", applicationType: binaryIntegerWitnessType)
  #expect(diagnostics(of: exactNegativeWitnessShift).isEmpty)

  // A signed right shift wider than the type replicates the sign bit in
  // every position rather than becoming opaque or zero: `-64 >> 8 == -1`
  // in eight bits.
  let exactWideSignedWitnessShift = exactIndirectBinaryCoreOperation(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    left: -64, right: 8, expected: -1,
    callee: "witness_method $Int8, #BinaryInteger.\">>\" : <Self where Self : BinaryInteger><RHS where RHS : BinaryInteger> (Self.Type) -> (Self, RHS) -> Self : \(binaryIntegerWitnessType)",
    substitution: "Int8, Int8", applicationType: binaryIntegerWitnessType)
  #expect(diagnostics(of: exactWideSignedWitnessShift).isEmpty)

  // Complement is the unary `BinaryInteger` witness through the same
  // indirect memory shape.
  let exactWitnessComplement = exactIndirectUnaryCoreOperation(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    input: 4, expected: -5,
    callee: "witness_method $Int8, #BinaryInteger.\"~\" : <Self where Self : BinaryInteger> (Self.Type) -> (Self) -> Self : \(unaryBinaryIntegerWitnessType)",
    substitution: "Int8", applicationType: unaryBinaryIntegerWitnessType)
  #expect(diagnostics(of: exactWitnessComplement).isEmpty)

  // Signed negation is exact away from the type minimum.
  let exactWitnessNegation = exactIndirectUnaryCoreOperation(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    input: 4, expected: -4,
    callee: "witness_method $Int8, #SignedNumeric.\"-\" : <Self where Self : SignedNumeric> (Self.Type) -> (Self) -> Self : \(unarySignedNumericWitnessType)",
    substitution: "Int8", applicationType: unarySignedNumericWitnessType)
  #expect(diagnostics(of: exactWitnessNegation).isEmpty)

  // Negating the signed minimum traps and therefore has no proven normal
  // result. Comparing it to that same bit pattern must not become an exact
  // true edge that hides the unbracketed alternative.
  let trappingWitnessNegation = exactIndirectUnaryCoreOperation(
    type: "Int8", initializer: "$ss4Int8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss4Int8V2eeoiySbAB_ABtFZ",
    input: -128, expected: -128,
    callee: "witness_method $Int8, #SignedNumeric.\"-\" : <Self where Self : SignedNumeric> (Self.Type) -> (Self) -> Self : \(unarySignedNumericWitnessType)",
    substitution: "Int8", applicationType: unarySignedNumericWitnessType)
  #expect(
    diagnostics(of: trappingWitnessNegation) == [
      "ex.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // The protocol-extension spelling of wrapping addition is a direct generic
  // function reference, still with indirect memory operands. Modulo-width
  // arithmetic is exact: `250 &+ 10 == 4` in `UInt8`.
  let exactWrappingExtensionAddition = exactIndirectBinaryCoreOperation(
    type: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5UInt8V2eeoiySbAB_ABtFZ",
    left: 250, right: 10, expected: 4,
    callee: "function_ref @$ss17FixedWidthIntegerPsE2apoiyxx_xtFZ : \(fixedWidthIntegerExtensionType)",
    substitution: "UInt8", applicationType: fixedWidthIntegerExtensionType)
  #expect(diagnostics(of: exactWrappingExtensionAddition).isEmpty)

  // Wrapping subtraction uses the other protocol-extension spelling and
  // wraps below zero in an unsigned type: `1 &- 10 == 247` in `UInt8`.
  let exactWrappingExtensionSubtraction = exactIndirectBinaryCoreOperation(
    type: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5UInt8V2eeoiySbAB_ABtFZ",
    left: 1, right: 10, expected: 247,
    callee: "function_ref @$ss17FixedWidthIntegerPsE2asoiyxx_xtFZ : \(fixedWidthIntegerExtensionType)",
    substitution: "UInt8", applicationType: fixedWidthIntegerExtensionType)
  #expect(diagnostics(of: exactWrappingExtensionSubtraction).isEmpty)

  // Wrapping multiplication is the corresponding fixed-width-integer
  // witness. It wraps in the type rather than trapping on the overflow.
  let exactWrappingWitnessMultiplication = exactIndirectBinaryCoreOperation(
    type: "UInt8", initializer: "$ss5UInt8V22_builtinIntegerLiteralABBI_tcfC",
    comparison: "$ss5UInt8V2eeoiySbAB_ABtFZ",
    left: 16, right: 16, expected: 0,
    callee: "witness_method $UInt8, #FixedWidthInteger.\"&*\" : <Self where Self : FixedWidthInteger> (Self.Type) -> (Self, Self) -> Self : \(fixedWidthIntegerWitnessType)",
    substitution: "UInt8", applicationType: fixedWidthIntegerWitnessType)
  #expect(diagnostics(of: exactWrappingWitnessMultiplication).isEmpty)

  // Masking shifts are direct concrete operators rather than protocol
  // witnesses. Their amount is reduced modulo the type width, so
  // `4 &<< 9 == 8` in eight bits.
  let exactMaskingShift = program(body: """
    bb0:
      %40 = metatype $@thin Int8.Type
      %41 = integer_literal $Builtin.IntLiteral, 4, loc "ex.swift":2:9, scope 2
      %42 = function_ref @$ss4Int8V22_builtinIntegerLiteralABBI_tcfC : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:9, scope 2
      %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:9, scope 2
      %44 = integer_literal $Builtin.IntLiteral, 9, loc "ex.swift":2:15, scope 2
      %45 = apply %42(%44, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:15, scope 2
      %46 = function_ref @$ss4Int8V3alloiyA2B_ABtFZ : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Int8, loc "ex.swift":2:12, scope 2
      %47 = apply %46(%43, %45, %40) : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Int8, loc "ex.swift":2:12, scope 2
      %48 = integer_literal $Builtin.IntLiteral, 8, loc "ex.swift":2:21, scope 2
      %49 = apply %42(%48, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:21, scope 2
      %50 = function_ref @$ss4Int8V2eeoiySbAB_ABtFZ : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Bool, loc "ex.swift":2:18, scope 2
      %51 = apply %50(%47, %49, %40) : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Bool, loc "ex.swift":2:18, scope 2
      %52 = struct_extract %51, #Bool._value, loc "ex.swift":2:18, scope 2
      cond_br %52, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactMaskingShift).isEmpty)

  // Masking right shift uses the sibling concrete spelling and remains an
  // arithmetic shift on a signed type: `-64 &>> 9 == -32` because nine
  // reduces to one modulo eight.
  let exactMaskingRightShift = program(body: """
    bb0:
      %40 = metatype $@thin Int8.Type
      %41 = integer_literal $Builtin.IntLiteral, -64, loc "ex.swift":2:9, scope 2
      %42 = function_ref @$ss4Int8V22_builtinIntegerLiteralABBI_tcfC : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:9, scope 2
      %43 = apply %42(%41, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:9, scope 2
      %44 = integer_literal $Builtin.IntLiteral, 9, loc "ex.swift":2:16, scope 2
      %45 = apply %42(%44, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:16, scope 2
      %46 = function_ref @$ss4Int8V3aggoiyA2B_ABtFZ : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Int8, loc "ex.swift":2:13, scope 2
      %47 = apply %46(%43, %45, %40) : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Int8, loc "ex.swift":2:13, scope 2
      %48 = integer_literal $Builtin.IntLiteral, -32, loc "ex.swift":2:22, scope 2
      %49 = apply %42(%48, %40) : $@convention(method) (Builtin.IntLiteral, @thin Int8.Type) -> Int8, loc "ex.swift":2:22, scope 2
      %50 = function_ref @$ss4Int8V2eeoiySbAB_ABtFZ : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Bool, loc "ex.swift":2:19, scope 2
      %51 = apply %50(%47, %49, %40) : $@convention(method) (Int8, Int8, @thin Int8.Type) -> Bool, loc "ex.swift":2:19, scope 2
      %52 = struct_extract %51, #Bool._value, loc "ex.swift":2:19, scope 2
      cond_br %52, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactMaskingRightShift).isEmpty)

  // The same shape with the comparison operands inverted is an exact false:
  // only the unbracketed edge remains, and the use on it is before any save.
  let exactInvertedComparison = program(body: """
    bb0:
      %1 = integer_literal $Builtin.Int64, 4, loc "ex.swift":2:9, scope 2
      %2 = integer_literal $Builtin.Int64, 5, loc "ex.swift":2:12, scope 2
      %3 = builtin "cmp_eq_Int64"(%1 : $Builtin.Int64, %2 : $Builtin.Int64) : $Builtin.Int1, loc "ex.swift":2:5, scope 2
      cond_br %3, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(
    diagnostics(of: exactInvertedComparison) == [
      "ex.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // One literal fewer of exactness: the condition is opaque, both edges are
  // control flow again and the unbracketed edge is a violation.
  let opaqueCondition = program(body: """
    bb0:
      %1 = integer_literal $Builtin.Int64, 4, loc "ex.swift":2:9, scope 2
      cond_br %1, bb1, bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(
    diagnostics(of: opaqueCondition) == [
      "ex.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // An exact integer scrutinee selects exactly one `switch_value` edge. The
  // case the value cannot spell carries an unbracketed use that never
  // executes, and the default edge is equally unreachable.
  let exactSwitchValue = program(body: """
    bb0:
      %1 = integer_literal $Builtin.Int64, 2, loc "ex.swift":2:9, scope 2
      switch_value %1 : $Builtin.Int64, case 1: bb1, case 2: bb2, default bb4, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(use))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb4:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactSwitchValue).isEmpty)

  // The same switch over a value nothing proves exact keeps every edge, and
  // the unbracketed alternatives are violations.
  let opaqueSwitchValue = program(body: """
    bb0:
      switch_value %1 : $Builtin.Int64, case 1: bb1, case 2: bb2, default bb4, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(use))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb4:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(
    diagnostics(of: opaqueSwitchValue) == [
      "ex.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // An exact enum construction selects exactly the matching `switch_enum`
  // case edge; the case the tag contradicts is not control flow.
  let exactEnumCase = program(body: """
    bb0:
      %1 = enum $Choice, #Choice.first!enumelt, loc "ex.swift":2:9, scope 2
      switch_enum %1 : $Choice, case #Choice.first!enumelt: bb1, case #Choice.second!enumelt: bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactEnumCase).isEmpty)

  // A whole-enum store seeds the exact tag in local memory, so the address
  // form of the selection has the same single edge.
  let exactEnumCaseThroughMemory = program(body: """
    bb0:
      %1 = alloc_stack $Choice, loc "ex.swift":2:9, scope 2
      %2 = enum $Choice, #Choice.first!enumelt, loc "ex.swift":2:10, scope 2
      store %2 to %1 : $*Choice, loc "ex.swift":2:11, scope 2
      switch_enum_addr %1 : $*Choice, case #Choice.first!enumelt: bb1, case #Choice.second!enumelt: bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactEnumCaseThroughMemory).isEmpty)

  // An exact case matched by no spelled alternative branches only to the
  // default edge.
  let exactCaseFallsToDefault = program(body: """
    bb0:
      %1 = enum $Choice, #Choice.other!enumelt, loc "ex.swift":2:9, scope 2
      switch_enum %1 : $Choice, case #Choice.first!enumelt: bb1, default bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(use))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactCaseFallsToDefault).isEmpty)

  // Exact integers survive a local-memory round trip: the value loaded back
  // is the literal the store wrote, so the switch still has only the edge
  // that integer selects.
  let exactIntegerThroughMemory = program(body: """
    bb0:
      %1 = alloc_stack $Builtin.Int64, loc "ex.swift":2:9, scope 2
      %2 = integer_literal $Builtin.Int64, 7, loc "ex.swift":2:10, scope 2
      store %2 to %1 : $*Builtin.Int64, loc "ex.swift":2:11, scope 2
      %3 = load %1 : $*Builtin.Int64, loc "ex.swift":2:12, scope 2
      switch_value %3 : $Builtin.Int64, case 7: bb1, default bb2, loc "ex.swift":2:5, scope 2
    bb1:
      \(indented(save))
      \(indented(use))
      \(indented(restore))
      br bb3, loc "ex.swift":6:3, scope 2
    bb2:
      \(indented(use))
      br bb3, loc "ex.swift":7:3, scope 2
    \(epilogue)
    """)
  #expect(diagnostics(of: exactIntegerThroughMemory).isEmpty)
}

/// A closure written inside a marked function may mention vector state, but
/// executing it is use at that control-flow edge: it may no more run before
/// the lazy save or after the restore than an inlined vector instruction may.
/// The same is true when one statically known closure merely forwards to the
/// closure carrying the vector body.
@Test func floatingPointClosureApplicationsFollowTheBracket() {
  func module(body: String, nested: Bool = false) -> String {
    let inner = """
      // closure #1 in bracketed(), loc "c.swift":10:9, scope 3
      sil private [ossa] @$s1F9bracketedyyXEfU_ : $@convention(thin) () -> () {
      bb0:
        %40 = float_literal $Builtin.FPIEEE64, 0x3FE0000000000000, loc "c.swift":10:16, scope 3
        %41 = tuple (), loc "c.swift":11:3, scope 3
        return %41, loc "c.swift":11:3, scope 3
      } // end sil function '$s1F9bracketedyyXEfU_'
      """
    let outer = nested
      ? """
      // closure #2 in bracketed(), loc "c.swift":12:9, scope 4
      sil private [ossa] @$s1F9bracketedyyXEfU0_ : $@convention(thin) () -> () {
      bb0:
        %50 = function_ref @$s1F9bracketedyyXEfU_ : $@convention(thin) () -> (), loc "c.swift":12:10, scope 4
        %51 = apply %50() : $@convention(thin) () -> (), loc "c.swift":12:10, scope 4
        %52 = tuple (), loc "c.swift":13:3, scope 4
        return %52, loc "c.swift":13:3, scope 4
      } // end sil function '$s1F9bracketedyyXEfU0_'
      """
      : ""
    return """
      sil_stage raw

      // save(), loc "c.swift":1:6, scope 1
      sil [_semantics "tarwin.floatingpoint.save"] [ossa] @$s1F4saveyyF : $@convention(thin) () -> () {
      bb0:
        %0 = tuple (), loc "c.swift":1:20, scope 1
        return %0, loc "c.swift":1:20, scope 1
      } // end sil function '$s1F4saveyyF'

      // restore(), loc "c.swift":1:6, scope 1
      sil [_semantics "tarwin.floatingpoint.restore"] [ossa] @$s1F7restoreyyF : $@convention(thin) () -> () {
      bb0:
        %0 = tuple (), loc "c.swift":1:20, scope 1
        return %0, loc "c.swift":1:20, scope 1
      } // end sil function '$s1F7restoreyyF'

      \(inner)
      \(outer)

      // helper(_:), loc "c.swift":14:6, scope 5
      sil hidden @$s1F6helperyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> ()

      // bracketed(), loc "c.swift":2:6, scope 2
      sil [_semantics "tarwin.floatingpoint"] [ossa] @$s1F9bracketedyyF : $@convention(thin) () -> () {
      bb0:
      \(body)
        %90 = tuple (), loc "c.swift":8:1, scope 2
        return %90, loc "c.swift":8:1, scope 2
      } // end sil function '$s1F9bracketedyyF'
      """
  }

  func diagnostics(of sil: String) -> [String] {
    var program = SILProgram()
    program.add(sil: sil)
    return KernelContextChecker(program: program, modules: ["F"])
      .floatingPointDiagnostics().map(\.rendered)
  }

  let save = """
    %10 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "c.swift":3:3, scope 2
    %11 = apply %10() : $@convention(thin) () -> (), loc "c.swift":3:3, scope 2
    """
  let restore = """
    %30 = function_ref @$s1F7restoreyyF : $@convention(thin) () -> (), loc "c.swift":5:3, scope 2
    %31 = apply %30() : $@convention(thin) () -> (), loc "c.swift":5:3, scope 2
    """
  func applyClosure(_ symbol: String) -> String {
    """
    %20 = function_ref @\(symbol) : $@convention(thin) () -> (), loc "c.swift":4:3, scope 2
    %21 = apply %20() : $@convention(thin) () -> (), loc "c.swift":4:3, scope 2
    """
  }

  #expect(
    diagnostics(of: module(body: """
      \(save)
      \(applyClosure("$s1F9bracketedyyXEfU_"))
      \(restore)
      """)).isEmpty)
  #expect(
    diagnostics(of: module(body: """
      \(applyClosure("$s1F9bracketedyyXEfU_"))
      \(save)
      \(restore)
      """)) == [
      "c.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])
  #expect(
    diagnostics(of: module(body: """
      \(save)
      \(restore)
      \(applyClosure("$s1F9bracketedyyXEfU_"))
      """)) == [
      "c.swift:2:6: error: 'bracketed()' uses floating-point or vector state after the final restore of the user state it saved"
    ])
  #expect(
    diagnostics(of: module(body: """
      \(applyClosure("$s1F9bracketedyyXEfU0_"))
      \(save)
      \(restore)
      """, nested: true)) == [
      "c.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // A phi or merged memory fact does not choose one callee. One edge may
  // carry the vector-using closure, so applying the merged value before the
  // save is a before-save use even though the other edge is clean.
  #expect(
    diagnostics(of: module(body: """
      cond_br %1, bb1, bb2, loc "c.swift":3:5, scope 2
      bb1:
      %20 = function_ref @$s1F9bracketedyyXEfU_ : $@convention(thin) () -> (), loc "c.swift":4:3, scope 2
      br bb3(%20 : $@convention(thin) () -> ()), loc "c.swift":4:5, scope 2
      bb2:
      %21 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "c.swift":5:3, scope 2
      br bb3(%21 : $@convention(thin) () -> ()), loc "c.swift":5:5, scope 2
      bb3(%22 : $@convention(thin) () -> ()):
      %23 = apply %22() : $@convention(thin) () -> (), loc "c.swift":6:3, scope 2
      \(save)
      \(restore)
      """)) == [
      "c.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // Reabstraction hides the closure behind a helper or thunk capture rather
  // than making it the spelled callee. Capture provenance still identifies
  // the vector-using body the application may enter.
  #expect(
    diagnostics(of: module(body: """
      %20 = function_ref @$s1F9bracketedyyXEfU_ : $@convention(thin) () -> (), loc "c.swift":4:3, scope 2
      %21 = thin_to_thick_function %20 to $@callee_guaranteed () -> (), loc "c.swift":4:4, scope 2
      %22 = tuple (%21) : ($@callee_guaranteed () -> ()), loc "c.swift":4:5, scope 2
      %23 = function_ref @$s1F6helperyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "c.swift":4:6, scope 2
      %24 = partial_apply [callee_guaranteed] %23(%22) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "c.swift":4:7, scope 2
      %25 = apply %24() : $@callee_guaranteed () -> (), loc "c.swift":4:8, scope 2
      \(save)
      \(restore)
      """)) == [
      "c.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])
}

/// A vector-using closure handed to a non-escaping helper is used at the
/// helper-call edge when the callee body invokes exactly that parameter. The
/// proof is positional and interprocedural: a helper that merely accepts the
/// closure, or invokes another parameter, is not itself vector use.
@Test func floatingPointClosureUseFollowsInvokedHelperParameters() {
  func module(invoker: String, call: String) -> String {
    """
    sil_stage raw

    // save(), loc "h.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint.save"] [ossa] @$s1F4saveyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "h.swift":1:20, scope 1
      return %0, loc "h.swift":1:20, scope 1
    } // end sil function '$s1F4saveyyF'

    // restore(), loc "h.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint.restore"] [ossa] @$s1F7restoreyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "h.swift":1:20, scope 1
      return %0, loc "h.swift":1:20, scope 1
    } // end sil function '$s1F7restoreyyF'

    // closure #1 in bracketed(), loc "h.swift":10:9, scope 3
    sil private [ossa] @$s1F9bracketedyyXEfU_ : $@convention(thin) () -> () {
    bb0:
      %40 = float_literal $Builtin.FPIEEE64, 0x3FE0000000000000, loc "h.swift":10:16, scope 3
      %41 = tuple (), loc "h.swift":11:3, scope 3
      return %41, loc "h.swift":11:3, scope 3
    } // end sil function '$s1F9bracketedyyXEfU_'

    // closure #2 in bracketed(), loc "h.swift":11:9, scope 4
    sil private [ossa] @$s1F9bracketedyyXEfU0_ : $@convention(thin) () -> () {
    bb0:
      %45 = tuple (), loc "h.swift":11:16, scope 4
      return %45, loc "h.swift":11:16, scope 4
    } // end sil function '$s1F9bracketedyyXEfU0_'

    \(invoker)

    // bracketed(), loc "h.swift":2:6, scope 2
    sil [_semantics "tarwin.floatingpoint"] [ossa] @$s1F9bracketedyyF : $@convention(thin) () -> () {
    bb0:
      %20 = function_ref @$s1F9bracketedyyXEfU_ : $@convention(thin) () -> (), loc "h.swift":3:3, scope 2
      %21 = thin_to_thick_function %20 to $@callee_guaranteed () -> (), loc "h.swift":3:4, scope 2
    \(call)
      %90 = tuple (), loc "h.swift":8:1, scope 2
      return %90, loc "h.swift":8:1, scope 2
    } // end sil function '$s1F9bracketedyyF'
    """
  }

  let invoke = """
    // invoke(_:), loc "h.swift":12:6, scope 5
    sil hidden @$s1F6invokeyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed @callee_guaranteed () -> ()):
      %60 = apply %0() : $@callee_guaranteed () -> (), loc "h.swift":12:25, scope 5
      %61 = tuple (), loc "h.swift":12:30, scope 5
      return %61, loc "h.swift":12:30, scope 5
    } // end sil function '$s1F6invokeyyyyXEF'
    """
  let forwardAndInvoke = """
    // forward(_:), loc "h.swift":13:6, scope 6
    sil hidden @$s1F7forwardyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed @callee_guaranteed () -> ()):
      %50 = function_ref @$s1F6invokeyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":13:10, scope 6
      %51 = apply %50(%0) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":13:11, scope 6
      %52 = tuple (), loc "h.swift":13:30, scope 6
      return %52, loc "h.swift":13:30, scope 6
    } // end sil function '$s1F7forwardyyyyXEF'

    // invoke(_:), loc "h.swift":12:6, scope 5
    sil hidden @$s1F6invokeyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed @callee_guaranteed () -> ()):
      %60 = apply %0() : $@callee_guaranteed () -> (), loc "h.swift":12:25, scope 5
      %61 = tuple (), loc "h.swift":12:30, scope 5
      return %61, loc "h.swift":12:30, scope 5
    } // end sil function '$s1F6invokeyyyyXEF'
    """
  let invokeSecond = """
    // invokeSecond(_:_:), loc "h.swift":15:6, scope 8
    sil hidden @$s1F12invokeSecondyyyyXE_yyyXEtF : $@convention(thin) (@guaranteed @callee_guaranteed () -> (), @guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed @callee_guaranteed () -> (), %1 : @guaranteed @callee_guaranteed () -> ()):
      %80 = apply %1() : $@callee_guaranteed () -> (), loc "h.swift":15:35, scope 8
      %81 = tuple (), loc "h.swift":15:40, scope 8
      return %81, loc "h.swift":15:40, scope 8
    } // end sil function '$s1F12invokeSecondyyyyXE_yyyXEtF'
    """
  let inactive = """
    // inactive(_:), loc "h.swift":14:6, scope 7
    sil hidden @$s1F8inactiveyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed @callee_guaranteed () -> ()):
      %70 = tuple (), loc "h.swift":14:30, scope 7
      return %70, loc "h.swift":14:30, scope 7
    } // end sil function '$s1F8inactiveyyyyXEF'
    """

  func diagnostics(of sil: String) -> [String] {
    var program = SILProgram()
    program.add(sil: sil)
    return KernelContextChecker(program: program, modules: ["F"])
      .floatingPointDiagnostics().map(\.rendered)
  }
  func save() -> String {
    """
      %10 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "h.swift":4:3, scope 2
      %11 = apply %10() : $@convention(thin) () -> (), loc "h.swift":4:3, scope 2
    """
  }
  func restore() -> String {
    """
      %30 = function_ref @$s1F7restoreyyF : $@convention(thin) () -> (), loc "h.swift":6:3, scope 2
      %31 = apply %30() : $@convention(thin) () -> (), loc "h.swift":6:3, scope 2
    """
  }
  func call(_ target: String) -> String {
    """
      %22 = function_ref @\(target) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":5:3, scope 2
      %23 = apply %22(%21) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":5:3, scope 2
    """
  }
  let vectorFirstCall = """
    %24 = function_ref @$s1F9bracketedyyXEfU0_ : $@convention(thin) () -> (), loc "h.swift":5:2, scope 2
    %25 = thin_to_thick_function %24 to $@callee_guaranteed () -> (), loc "h.swift":5:2, scope 2
    %22 = function_ref @$s1F12invokeSecondyyyyXE_yyyXEtF : $@convention(thin) (@guaranteed @callee_guaranteed () -> (), @guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":5:3, scope 2
    %23 = apply %22(%21, %25) : $@convention(thin) (@guaranteed @callee_guaranteed () -> (), @guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":5:3, scope 2
    """
  let vectorSecondCall = """
    %24 = function_ref @$s1F9bracketedyyXEfU0_ : $@convention(thin) () -> (), loc "h.swift":5:2, scope 2
    %25 = thin_to_thick_function %24 to $@callee_guaranteed () -> (), loc "h.swift":5:2, scope 2
    %22 = function_ref @$s1F12invokeSecondyyyyXE_yyyXEtF : $@convention(thin) (@guaranteed @callee_guaranteed () -> (), @guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":5:3, scope 2
    %23 = apply %22(%25, %21) : $@convention(thin) (@guaranteed @callee_guaranteed () -> (), @guaranteed @callee_guaranteed () -> ()) -> (), loc "h.swift":5:3, scope 2
    """

  #expect(
    diagnostics(of: module(invoker: invoke, call: """
    \(save())
    \(call("$s1F6invokeyyyyXEF"))
    \(restore())
    """)).isEmpty)
  #expect(
    diagnostics(of: module(invoker: invoke, call: """
    \(call("$s1F6invokeyyyyXEF"))
    \(save())
    \(restore())
    """)) == [
      "h.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])
  #expect(
    diagnostics(of: module(invoker: invoke, call: """
    \(save())
    \(restore())
    \(call("$s1F6invokeyyyyXEF"))
    """)) == [
      "h.swift:2:6: error: 'bracketed()' uses floating-point or vector state after the final restore of the user state it saved"
    ])
  #expect(
    diagnostics(of: module(invoker: forwardAndInvoke, call: """
    \(call("$s1F7forwardyyyyXEF"))
    \(save())
    \(restore())
    """)) == [
      "h.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])
  #expect(
    diagnostics(of: module(invoker: inactive, call: """
    \(call("$s1F8inactiveyyyyXEF"))
    \(save())
    \(restore())
    """)).isEmpty)

  // Positions are exact. `invokeSecond` invokes only its second parameter:
  // the vector closure in the first parameter is inert, while moving it to
  // the invoked second parameter makes the same call edge a bracket violation.
  #expect(
    diagnostics(of: module(invoker: invokeSecond, call: """
    \(vectorFirstCall)
    \(save())
    \(restore())
    """)).isEmpty)
  #expect(
    diagnostics(of: module(invoker: invokeSecond, call: """
    \(vectorSecondCall)
    \(save())
    \(restore())
    """)) == [
      "h.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])
}

/// A capture follows the same positional rule as an explicit helper operand.
/// When the partially applied helper is statically available, merely carrying
/// the vector closure in its trailing capture is inert; invoking exactly that
/// capture position is execution at the partial application's call edge.
@Test func floatingPointPartialCapturesFollowTheirInvokedPositions() {
  let straightLineApplication = """
    %20 = function_ref @$s1F9bracketedyyXEfU_ : $@convention(thin) () -> (), loc "pc.swift":3:3, scope 2
    %21 = thin_to_thick_function %20 to $@callee_guaranteed () -> (), loc "pc.swift":3:4, scope 2
    %22 = function_ref @$s1F6helperyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "pc.swift":4:3, scope 2
    %23 = partial_apply [callee_guaranteed] %22(%21) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "pc.swift":4:4, scope 2
    %24 = apply %23() : $@callee_guaranteed () -> (), loc "pc.swift":5:3, scope 2
    %25 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "pc.swift":6:3, scope 2
    %26 = apply %25() : $@convention(thin) () -> (), loc "pc.swift":6:3, scope 2
    %27 = function_ref @$s1F7restoreyyF : $@convention(thin) () -> (), loc "pc.swift":7:3, scope 2
    %28 = apply %27() : $@convention(thin) () -> (), loc "pc.swift":7:3, scope 2
    """

  func module(helperBody: String, bracketedBody: String) -> String {
    """
    sil_stage raw

    // save(), loc "pc.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint.save"] [ossa] @$s1F4saveyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "pc.swift":1:20, scope 1
      return %0, loc "pc.swift":1:20, scope 1
    } // end sil function '$s1F4saveyyF'

    // restore(), loc "pc.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint.restore"] [ossa] @$s1F7restoreyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "pc.swift":1:20, scope 1
      return %0, loc "pc.swift":1:20, scope 1
    } // end sil function '$s1F7restoreyyF'

    // closure #1 in bracketed(), loc "pc.swift":10:9, scope 3
    sil private [ossa] @$s1F9bracketedyyXEfU_ : $@convention(thin) () -> () {
    bb0:
      %40 = float_literal $Builtin.FPIEEE64, 0x3FE0000000000000, loc "pc.swift":10:16, scope 3
      %41 = tuple (), loc "pc.swift":11:3, scope 3
      return %41, loc "pc.swift":11:3, scope 3
    } // end sil function '$s1F9bracketedyyXEfU_'

    // closure #2 in bracketed(), loc "pc.swift":11:9, scope 4
    sil private [ossa] @$s1F9bracketedyyXEfU0_ : $@convention(thin) () -> () {
    bb0:
      %45 = tuple (), loc "pc.swift":11:16, scope 4
      return %45, loc "pc.swift":11:16, scope 4
    } // end sil function '$s1F9bracketedyyXEfU0_'

    // helper(_:), loc "pc.swift":12:6, scope 4
    sil hidden [ossa] @$s1F6helperyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@callee_guaranteed () -> ()):
    \(helperBody)
    } // end sil function '$s1F6helperyyyyXEF'

    // bracketed(), loc "pc.swift":2:6, scope 2
    sil [_semantics "tarwin.floatingpoint"] [ossa] @$s1F9bracketedyyF : $@convention(thin) () -> () {
    bb0:
    \(bracketedBody)
      %29 = tuple (), loc "pc.swift":8:1, scope 2
      return %29, loc "pc.swift":8:1, scope 2
    } // end sil function '$s1F9bracketedyyF'
    """
  }

  func diagnostics(of sil: String) -> [String] {
    var program = SILProgram()
    program.add(sil: sil)
    return KernelContextChecker(program: program, modules: ["F"])
      .floatingPointDiagnostics().map(\.rendered)
  }

  let inactiveHelper = """
    %50 = tuple (), loc "pc.swift":13:3, scope 4
    return %50, loc "pc.swift":13:3, scope 4
    """
  let invokingHelper = """
    %50 = apply %0() : $@callee_guaranteed () -> (), loc "pc.swift":13:3, scope 4
    %51 = tuple (), loc "pc.swift":14:3, scope 4
    return %51, loc "pc.swift":14:3, scope 4
    """

  #expect(
    diagnostics(of: module(helperBody: inactiveHelper, bracketedBody: straightLineApplication)).isEmpty)
  #expect(
    diagnostics(of: module(helperBody: invokingHelper, bracketedBody: straightLineApplication)) == [
      "pc.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])

  // Control-flow merging correlates equal-length capture suffixes by their
  // trailing position rather than concatenating them. If the merge counted
  // both one-capture alternatives as a two-capture object, arity analysis
  // would fail closed and even this inert helper would look like vector use.
  let mergedApplication = """
    %1 = integer_literal $Builtin.Int1, 1, loc "pc.swift":3:3, scope 2
    cond_br %1, bb1, bb2, loc "pc.swift":3:5, scope 2
    bb1:
    %20 = function_ref @$s1F9bracketedyyXEfU_ : $@convention(thin) () -> (), loc "pc.swift":4:3, scope 2
    %21 = thin_to_thick_function %20 to $@callee_guaranteed () -> (), loc "pc.swift":4:4, scope 2
    %22 = function_ref @$s1F6helperyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "pc.swift":4:5, scope 2
    %23 = partial_apply [callee_guaranteed] %22(%21) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "pc.swift":4:6, scope 2
    br bb3(%23 : $@callee_guaranteed () -> ()), loc "pc.swift":4:7, scope 2
    bb2:
    %30 = function_ref @$s1F9bracketedyyXEfU0_ : $@convention(thin) () -> (), loc "pc.swift":5:3, scope 2
    %31 = thin_to_thick_function %30 to $@callee_guaranteed () -> (), loc "pc.swift":5:4, scope 2
    %32 = function_ref @$s1F6helperyyyyXEF : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "pc.swift":5:5, scope 2
    %33 = partial_apply [callee_guaranteed] %32(%31) : $@convention(thin) (@guaranteed @callee_guaranteed () -> ()) -> (), loc "pc.swift":5:6, scope 2
    br bb3(%33 : $@callee_guaranteed () -> ()), loc "pc.swift":5:7, scope 2
    bb3(%40 : $@callee_guaranteed () -> ()):
    %41 = apply %40() : $@callee_guaranteed () -> (), loc "pc.swift":6:3, scope 2
    %25 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "pc.swift":7:3, scope 2
    %26 = apply %25() : $@convention(thin) () -> (), loc "pc.swift":7:3, scope 2
    %27 = function_ref @$s1F7restoreyyF : $@convention(thin) () -> (), loc "pc.swift":8:3, scope 2
    %28 = apply %27() : $@convention(thin) () -> (), loc "pc.swift":8:3, scope 2
    """
  #expect(
    diagnostics(of: module(helperBody: inactiveHelper, bracketedBody: mergedApplication)).isEmpty)
  #expect(
    diagnostics(of: module(helperBody: invokingHelper, bracketedBody: mergedApplication)) == [
      "pc.swift:2:6: error: 'bracketed()' uses floating-point or vector state before the bracketing lazy save"
    ])
}

/// A return that hands a floating-point result to the caller is use the rule
/// counts everywhere, but it is not evidence of bracket misordering: the
/// restore correctly stands before it in a bracketed body.
@Test func floatingPointReturnIsUseButNotMisordering() {
  let sil = """
    sil_stage raw

    // save(), loc "r.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint.save"] [ossa] @$s1F4saveyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "r.swift":1:20, scope 1
      return %0, loc "r.swift":1:20, scope 1
    } // end sil function '$s1F4saveyyF'

    // restore(), loc "r.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint.restore"] [ossa] @$s1F7restoreyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "r.swift":1:20, scope 1
      return %0, loc "r.swift":1:20, scope 1
    } // end sil function '$s1F7restoreyyF'

    // scaled(), loc "r.swift":2:6, scope 2
    sil [_semantics "tarwin.floatingpoint"] [ossa] @$s1F6scaledySdSiF : $@convention(thin) (Int) -> Double {
    bb0(%0 : $Int):
      %1 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "r.swift":3:3, scope 2
      %2 = apply %1() : $@convention(thin) () -> (), loc "r.swift":3:3, scope 2
      %3 = float_literal $Builtin.FPIEEE64, 0x3FE0000000000000, loc "r.swift":4:9, scope 2
      %6 = struct_extract %3 : $Builtin.FPIEEE64, loc "r.swift":4:10, scope 2
      %4 = function_ref @$s1F7restoreyyF : $@convention(thin) () -> (), loc "r.swift":5:3, scope 2
      %5 = apply %4() : $@convention(thin) () -> (), loc "r.swift":5:3, scope 2
      return %6 : $Double, loc "r.swift":6:3, scope 2
    } // end sil function '$s1F6scaledySdSiF'
    """
  var program = SILProgram()
  program.add(sil: sil)
  let checker = KernelContextChecker(program: program, modules: ["F"])
  #expect(checker.floatingPointDiagnostics().isEmpty)
}

/// The bracket's entry points may be assembly routines: the annotation file
/// states what no Swift attribute can, and the marked function is held to
/// the same ordering against those symbols.
@Test func floatingPointBracketMayBeAnnotatedAssembly() {
  let sil = """
    sil_stage raw

    // bracketed(), loc "a.swift":1:6, scope 1
    sil [_semantics "tarwin.floatingpoint"] [ossa] @$s1F9bracketedyyF : $@convention(thin) () -> () {
    bb0:
      %1 = function_ref @fixture_fp_save : $@convention(thin) () -> (), loc "a.swift":2:3, scope 1
      %2 = apply %1() : $@convention(thin) () -> (), loc "a.swift":2:3, scope 1
      %3 = float_literal $Builtin.FPIEEE64, 0x3FE0000000000000, loc "a.swift":3:9, scope 1
      %4 = function_ref @fixture_fp_restore : $@convention(thin) () -> (), loc "a.swift":4:3, scope 1
      %5 = apply %4() : $@convention(thin) () -> (), loc "a.swift":4:3, scope 1
      %6 = tuple (), loc "a.swift":5:1, scope 1
      return %6, loc "a.swift":5:1, scope 1
    } // end sil function '$s1F9bracketedyyF'

    // fixture_fp_save
    sil @fixture_fp_save : $@convention(thin) () -> ()

    // fixture_fp_restore
    sil @fixture_fp_restore : $@convention(thin) () -> ()
    """
  var program = SILProgram()
  program.add(sil: sil)
  let checker = KernelContextChecker(
    program: program, modules: ["F"],
    annotations: ContextAnnotations(text: "fpsave fixture_fp_save\nfprestore fixture_fp_restore\n")!)
  #expect(checker.floatingPointDiagnostics().isEmpty)
  // Without one half of the annotation the program has no complete bracket.
  var halved = SILProgram()
  halved.add(sil: sil)
  let partial = KernelContextChecker(
    program: halved, modules: ["F"],
    annotations: ContextAnnotations(text: "fpsave fixture_fp_save\n")!)
  #expect(
    partial.floatingPointDiagnostics().map(\.rendered) == [
      "a.swift:1:6: error: 'bracketed()' is @KernelFloatingPoint in a program that declares no complete floating-point bracket, so its use cannot be bracketed with the section 12.10 lazy save and restore"
    ])
}

@Test func localFunctionValuesAreNotCallableInAnyContext() {
  let sil = """
    // leaf(), loc "v.swift":1:6, scope 1
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M4leafyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "v.swift":1:20, scope 1
      return %0, loc "v.swift":1:20, scope 1
    } // end sil function '$s1M4leafyyF'

    // direct(), loc "v.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M6directyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M4leafyyF : $@convention(thin) () -> (), loc "v.swift":4:3, scope 2
      %1 = apply %0() : $@convention(thin) () -> (), loc "v.swift":4:3, scope 2
      %2 = tuple (), loc "v.swift":5:1, scope 2
      return %2, loc "v.swift":5:1, scope 2
    } // end sil function '$s1M6directyyF'

    // indirect(), loc "v.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M9indirectyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M4leafyyF : $@convention(thin) () -> (), loc "v.swift":8:12, scope 3
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "v.swift":8:12, scope 3
      %2 = apply %1() : $@callee_guaranteed () -> (), loc "v.swift":9:3, scope 3
      %3 = tuple (), loc "v.swift":10:1, scope 3
      return %3, loc "v.swift":10:1, scope 3
    } // end sil function '$s1M9indirectyyF'
    """
  #expect(
    check(sil) == [
      "v.swift:9:3: error: TARWIN-K0001: 'indirect()' runs in @AnyContext but calls a function value whose context is not declared"
    ])
}

@Test func nonEscapingClosuresPassedToAnyContextWitnessesAreChecked() {
  let sil = """
    sil_stage raw

    public protocol Operation {
      @_semantics("tarwin.context.any") func with(_ body: () -> ())
    }

    // sleeps(), loc "w.swift":1:6, scope 1
    sil [ossa] @$s1W6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "w.swift":1:20, scope 1
      return %0, loc "w.swift":1:20, scope 1
    } // end sil function '$s1W6sleepsyyF'

    // caller(), loc "w.swift":3:6, scope 2
    sil [ossa] @$s1W6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1W6calleryyFyyXEfU_ : $@convention(thin) () -> (), loc "w.swift":4:15, scope 2
      %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "w.swift":4:15, scope 2
      %2 = witness_method $Concrete, #Operation.with : <Self where Self : Operation> (Self) -> (() -> ()) -> () : $@convention(witness_method: Operation) <τ_0_0 where τ_0_0 : Operation> (@guaranteed @noescape @callee_guaranteed () -> (), @in_guaranteed τ_0_0) -> (), loc "w.swift":4:3, scope 2
      %3 = apply %2<Concrete>(%1, %4) : $@convention(witness_method: Operation) <τ_0_0 where τ_0_0 : Operation> (@guaranteed @noescape @callee_guaranteed () -> (), @in_guaranteed τ_0_0) -> (), loc "w.swift":4:3, scope 2
      %5 = tuple (), loc "w.swift":5:1, scope 2
      return %5, loc "w.swift":5:1, scope 2
    } // end sil function '$s1W6calleryyF'

    // closure #1 in caller(), loc "w.swift":4:15, scope 3
    sil private [ossa] @$s1W6calleryyFyyXEfU_ : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1W6sleepsyyF : $@convention(thin) () -> (), loc "w.swift":4:17, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "w.swift":4:17, scope 3
      return %1, loc "w.swift":4:25, scope 3
    } // end sil function '$s1W6calleryyFyyXEfU_'

    // Concrete.with(_:), loc "w.swift":8:8, scope 4
    sil [_semantics "tarwin.context.any"] [ossa] @$s1W8ConcreteV4withyyycF : $@convention(method) (@guaranteed @noescape @callee_guaranteed () -> (), @in_guaranteed Concrete) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> (), %1 : $Concrete):
      %2 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "w.swift":9:5, scope 4
      %3 = tuple (), loc "w.swift":10:1, scope 4
      return %3, loc "w.swift":10:1, scope 4
    } // end sil function '$s1W8ConcreteV4withyyycF'

    sil_witness_table Concrete: Operation module W {
      method #Operation.with: <Self where Self : Operation> (Self) -> (() -> ()) -> () : @$s1W8ConcreteV4withyyycF
    }
    """
  #expect(
    check(sil) == [
      "w.swift:4:17: error: TARWIN-K0001: 'closure #1 in caller()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])

  let sleepableRequirement = sil.split(separator: "\n", omittingEmptySubsequences: false).map {
    line in
    line.contains("@_semantics(\"tarwin.context.any\")") && line.contains("func with")
      ? "    func with(_ body: () -> ())" : String(line)
  }.joined(separator: "\n")
  #expect(check(sleepableRequirement) == [])
}

@Test func storedNonEscapingClosuresKeepProvenance() {
  let sil = """
    // sleeps(), loc "s.swift":1:6, scope 1
    sil [ossa] @$s1S6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "s.swift":1:20, scope 1
      return %0, loc "s.swift":1:20, scope 1
    } // end sil function '$s1S6sleepsyyF'

    // run(_:), loc "s.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1S3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "s.swift":4:3, scope 2
      %2 = tuple (), loc "s.swift":5:1, scope 2
      return %2, loc "s.swift":5:1, scope 2
    } // end sil function '$s1S3runyyyyXEF'

    // caller(), loc "s.swift":7:6, scope 3
    sil [ossa] @$s1S6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $@callee_guaranteed () -> (), loc "s.swift":8:7, scope 3
      %1 = function_ref @$s1S6calleryyFyyXEfU_ : $@convention(thin) () -> (), loc "s.swift":8:14, scope 3
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "s.swift":8:14, scope 3
      store %2 to %0 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":8:14, scope 3
      %3 = begin_access [read] [static] %0 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":9:7, scope 3
      %4 = load %3 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":9:7, scope 3
      end_access %3 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":9:7, scope 3
      %5 = function_ref @$s1S3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "s.swift":9:3, scope 3
      %6 = apply %5(%4) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "s.swift":9:3, scope 3
      dealloc_stack %0 : $*@callee_guaranteed () -> (), loc "s.swift":10:1, scope 3
      %7 = tuple (), loc "s.swift":10:1, scope 3
      return %7, loc "s.swift":10:1, scope 3
    } // end sil function '$s1S6calleryyF'

    // closure #1 in caller(), loc "s.swift":8:14, scope 4
    sil private [ossa] @$s1S6calleryyFyyXEfU_ : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1S6sleepsyyF : $@convention(thin) () -> (), loc "s.swift":8:16, scope 4
      %1 = apply %0() : $@convention(thin) () -> (), loc "s.swift":8:16, scope 4
      return %1, loc "s.swift":8:25, scope 4
    } // end sil function '$s1S6calleryyFyyXEfU_'
    """
  #expect(
    check(sil) == [
      "s.swift:8:16: error: TARWIN-K0001: 'closure #1 in caller()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func tupleDestructionKeepsExactClosureProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "t.swift":1:6, scope 1
    sil [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "t.swift":1:20, scope 1
      return %0, loc "t.swift":1:20, scope 1
    } // end sil function '$s1M6sleepsyyF'

    // run(_:), loc "t.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "t.swift":4:3, scope 2
      %2 = tuple (), loc "t.swift":5:1, scope 2
      return %2, loc "t.swift":5:1, scope 2
    } // end sil function '$s1M3runyyyyXEF'

    // caller(), loc "t.swift":7:6, scope 3
    sil [ossa] @$s1M6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M6calleryyFyyXEfU_ : $@convention(thin) () -> (), loc "t.swift":8:14, scope 3
      %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "t.swift":8:14, scope 3
      %2 = integer_literal $Builtin.Int64, 0, loc "t.swift":8:30, scope 3
      %3 = tuple (%1, %2), loc "t.swift":8:12, scope 3
      (%4, %5) = destructure_tuple %3 : $(@noescape @callee_guaranteed () -> (), Builtin.Int64), loc "t.swift":9:12, scope 3
      %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "t.swift":10:3, scope 3
      %7 = apply %6(%4) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "t.swift":10:3, scope 3
      %8 = tuple (), loc "t.swift":11:1, scope 3
      return %8, loc "t.swift":11:1, scope 3
    } // end sil function '$s1M6calleryyF'

    // closure #1 in caller(), loc "t.swift":8:14, scope 4
    sil private [ossa] @$s1M6calleryyFyyXEfU_ : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "t.swift":8:16, scope 4
      %1 = apply %0() : $@convention(thin) () -> (), loc "t.swift":8:16, scope 4
      return %1, loc "t.swift":8:25, scope 4
    } // end sil function '$s1M6calleryyFyyXEfU_'
    """
  #expect(
    check(sil) == [
      "t.swift:8:16: error: TARWIN-K0001: 'closure #1 in caller()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func mergedClosureAlternativesAreEachChecked() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "a.swift":1:6, scope 1
    sil [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "a.swift":1:20, scope 1
      return %0, loc "a.swift":1:20, scope 1
    } // end sil function '$s1M6sleepsyyF'

    // run(_:), loc "a.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "a.swift":4:3, scope 2
      %2 = tuple (), loc "a.swift":5:1, scope 2
      return %2, loc "a.swift":5:1, scope 2
    } // end sil function '$s1M3runyyyyXEF'

    // first(), loc "a.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M5firstyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "a.swift":7:20, scope 3
      return %0, loc "a.swift":7:20, scope 3
    } // end sil function '$s1M5firstyyF'

    // second(), loc "a.swift":9:6, scope 4
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "a.swift":10:3, scope 4
      %1 = apply %0() : $@convention(thin) () -> (), loc "a.swift":10:3, scope 4
      %2 = tuple (), loc "a.swift":11:1, scope 4
      return %2, loc "a.swift":11:1, scope 4
    } // end sil function '$s1M6secondyyF'

    // caller(), loc "a.swift":13:6, scope 5
    sil [ossa] @$s1M6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_box ${ var @callee_guaranteed () -> () }, var, name "f", loc "a.swift":14:7, scope 5
      %8 = begin_borrow [lexical] [var_decl] %0, loc "a.swift":14:7, scope 5
      %9 = project_box %8, 0, loc "a.swift":14:7, scope 5
      %1 = function_ref @$s1M5firstyyF : $@convention(thin) () -> (), loc "a.swift":14:14, scope 5
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "a.swift":14:14, scope 5
      store %2 to [init] %9, loc "a.swift":14:14, scope 5
      %3 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "a.swift":15:14, scope 5
      %4 = thin_to_thick_function %3 to $@noescape @callee_guaranteed () -> (), loc "a.swift":15:14, scope 5
      %10 = begin_access [modify] [unknown] %9, loc "a.swift":15:14, scope 5
      assign %4 to %10, loc "a.swift":15:14, scope 5
      end_access %10, loc "a.swift":15:14, scope 5
      %11 = begin_access [read] [unknown] %9, loc "a.swift":16:7, scope 5
      %5 = load [copy] %11, loc "a.swift":16:7, scope 5
      end_access %11, loc "a.swift":16:7, scope 5
      %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "a.swift":16:3, scope 5
      %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "a.swift":16:3, scope 5
      %12 = tuple (), loc "a.swift":17:1, scope 5
      return %12, loc "a.swift":17:1, scope 5
    } // end sil function '$s1M6calleryyF'
    """
  #expect(
    check(sil) == [
      "a.swift:10:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func branchMergedClosureAlternativesAreEachChecked() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "b.swift":1:6, scope 1
    sil [ossa] @$s1B6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "b.swift":1:20, scope 1
      return %0, loc "b.swift":1:20, scope 1
    } // end sil function '$s1B6sleepsyyF'

    // run(_:), loc "b.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1B3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "b.swift":4:3, scope 2
      %2 = tuple (), loc "b.swift":5:1, scope 2
      return %2, loc "b.swift":5:1, scope 2
    } // end sil function '$s1B3runyyyyXEF'

    // first(), loc "b.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1B5firstyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "b.swift":7:20, scope 3
      return %0, loc "b.swift":7:20, scope 3
    } // end sil function '$s1B5firstyyF'

    // second(), loc "b.swift":9:6, scope 4
    sil [_semantics "tarwin.context.any"] [ossa] @$s1B6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1B6sleepsyyF : $@convention(thin) () -> (), loc "b.swift":10:3, scope 4
      %1 = apply %0() : $@convention(thin) () -> (), loc "b.swift":10:3, scope 4
      %2 = tuple (), loc "b.swift":11:1, scope 4
      return %2, loc "b.swift":11:1, scope 4
    } // end sil function '$s1B6secondyyF'

    // caller(), loc "b.swift":13:6, scope 5
    sil [ossa] @$s1B6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = integer_literal $Builtin.Int1, 0, loc "b.swift":14:7, scope 5
      %1 = function_ref @$s1B5firstyyF : $@convention(thin) () -> (), loc "b.swift":15:14, scope 5
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "b.swift":15:14, scope 5
      %3 = function_ref @$s1B6secondyyF : $@convention(thin) () -> (), loc "b.swift":16:14, scope 5
      %4 = thin_to_thick_function %3 to $@noescape @callee_guaranteed () -> (), loc "b.swift":16:14, scope 5
      cond_br %0, bb1(%2), bb2, loc "b.swift":17:3, scope 5

    bb1(%8 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      br bb3(%8), loc "b.swift":18:5, scope 5

    bb2:
      br bb3(%4), loc "b.swift":20:5, scope 5

    bb3(%9 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %10 = function_ref @$s1B3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "b.swift":22:3, scope 5
      %11 = apply %10(%9) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "b.swift":22:3, scope 5
      %12 = tuple (), loc "b.swift":23:1, scope 5
      return %12, loc "b.swift":23:1, scope 5
    } // end sil function '$s1B6calleryyF'
    """
  #expect(
    check(sil) == [
      "b.swift:10:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// `select_enum` is the SSA form of the same control-flow alternative merge
/// a branch phi represents. Each selected arm may execute, so provenance is
/// the bounded union of the arm values rather than opaque merely because no
/// branch instruction printed the merge.
@Test func selectEnumClosureAlternativesAreEachChecked() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "s.swift":1:6, scope 1
    sil hidden [ossa] @$s1S6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "s.swift":1:20, scope 1
      return %0, loc "s.swift":1:20, scope 1
    } // end sil function '$s1S6sleepsyyF'

    // run(_:), loc "s.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1S3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "s.swift":4:3, scope 2
      %2 = tuple (), loc "s.swift":5:1, scope 2
      return %2, loc "s.swift":5:1, scope 2
    } // end sil function '$s1S3runyyyyXEF'

    // first(), loc "s.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1S5firstyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "s.swift":7:20, scope 3
      return %0, loc "s.swift":7:20, scope 3
    } // end sil function '$s1S5firstyyF'

    // second(), loc "s.swift":9:6, scope 4
    sil [_semantics "tarwin.context.any"] [ossa] @$s1S6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1S6sleepsyyF : $@convention(thin) () -> (), loc "s.swift":10:3, scope 4
      %1 = apply %0() : $@convention(thin) () -> (), loc "s.swift":10:3, scope 4
      %2 = tuple (), loc "s.swift":11:1, scope 4
      return %2, loc "s.swift":11:1, scope 4
    } // end sil function '$s1S6secondyyF'

    // caller(), loc "s.swift":13:6, scope 5
    sil hidden [ossa] @$s1S6calleryyF : $@convention(thin) (Builtin.Int1) -> () {
    bb0(%0 : $Builtin.Int1):
      %1 = function_ref @$s1S5firstyyF : $@convention(thin) () -> (), loc "s.swift":15:14, scope 5
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "s.swift":15:14, scope 5
      %3 = function_ref @$s1S6secondyyF : $@convention(thin) () -> (), loc "s.swift":16:14, scope 5
      %4 = thin_to_thick_function %3 to $@noescape @callee_guaranteed () -> (), loc "s.swift":16:14, scope 5
      %5 = select_enum %0 : $Builtin.Int1, case 0: %2, case 1: %4 : $@noescape @callee_guaranteed () -> (), loc "s.swift":17:10, scope 5
      %6 = function_ref @$s1S3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "s.swift":18:3, scope 5
      %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "s.swift":18:3, scope 5
      %8 = tuple (), loc "s.swift":19:1, scope 5
      return %8, loc "s.swift":19:1, scope 5
    } // end sil function '$s1S6calleryyF'
    """
  #expect(
    check(sil) == [
      "s.swift:10:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// A scalar selection whose tag is a compile-time literal has exactly one
/// reachable alternative. The unchosen sleeping closure is still present in
/// the module, but it is not provenance of the selected function value and
/// must not be checked as though the select were a control-flow merge.
@Test func exactIntegerSelectChoosesOnlyTheProvenAlternative() {
  let sil = closureMemoryModule(file: "si.swift", callerBody: """
    %0 = integer_literal $Builtin.Int1, 0, loc "si.swift":12:7, scope 4
    %1 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "si.swift":12:24, scope 4
    %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "si.swift":12:24, scope 4
    %3 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "si.swift":13:24, scope 4
    %4 = thin_to_thick_function %3 to $@noescape @callee_guaranteed () -> (), loc "si.swift":13:24, scope 4
    %5 = select_enum %0 : $Builtin.Int1, case 0: %2, case 1: %4 : $@noescape @callee_guaranteed () -> (), loc "si.swift":14:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "si.swift":15:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "si.swift":15:3, scope 4
  """, extraDeclarations: """
  // goodClosure(), loc "si.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "si.swift":23:1, scope 8
    return %0, loc "si.swift":23:1, scope 8
  } // end sil function '$s1M11goodClosureyyF'
  """, secondIsAnyContext: false)
  #expect(check(sil).isEmpty)
}

/// Arithmetic and widening casts spelled by fixed-width integer builtins are
/// exact integer evidence when the mathematical result is unambiguous. The folded sum
/// selects only the good closure rather than unioning every selection
/// alternative.
@Test func exactBuiltinIntegerArithmeticChoosesOnlyTheProvenAlternative() {
  let sil = closureMemoryModule(file: "bi.swift", callerBody: """
    %0 = integer_literal $Builtin.Int32, 1, loc "bi.swift":12:7, scope 4
    %10 = builtin "zextOrBitCast_Int32_Int64"(%0) : $Builtin.Int64, loc "bi.swift":12:10, scope 4
    %1 = integer_literal $Builtin.Int64, 1, loc "bi.swift":12:11, scope 4
    %2 = builtin "add_Int64"(%10, %1) : $Builtin.Int64, loc "bi.swift":12:14, scope 4
    %3 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "bi.swift":12:24, scope 4
    %4 = thin_to_thick_function %3 to $@noescape @callee_guaranteed () -> (), loc "bi.swift":12:24, scope 4
    %5 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "bi.swift":13:24, scope 4
    %6 = thin_to_thick_function %5 to $@noescape @callee_guaranteed () -> (), loc "bi.swift":13:24, scope 4
    %7 = select_value %2 : $Builtin.Int64, case 2: %4, default %6 : $@noescape @callee_guaranteed () -> (), loc "bi.swift":14:14, scope 4
    %8 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "bi.swift":15:3, scope 4
    %9 = apply %8(%7) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "bi.swift":15:3, scope 4
  """, extraDeclarations: """
  // goodClosure(), loc "bi.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "bi.swift":23:1, scope 8
    return %0, loc "bi.swift":23:1, scope 8
  } // end sil function '$s1M11goodClosureyyF'
  """, secondIsAnyContext: false)
  #expect(check(sil).isEmpty)
}

/// A comparison builtin is exact Boolean evidence in the same dataflow. Its
/// one-bit result selects only the alternative proven by the comparison rather
/// than every closure the selection could name.
@Test func exactBuiltinComparisonChoosesOnlyTheProvenAlternative() {
  let sil = closureMemoryModule(file: "bc.swift", callerBody: """
    %0 = integer_literal $Builtin.Int64, 1, loc "bc.swift":12:7, scope 4
    %1 = integer_literal $Builtin.Int64, 1, loc "bc.swift":12:11, scope 4
    %2 = builtin "cmp_eq_Int64"(%0, %1) : $Builtin.Int1, loc "bc.swift":12:14, scope 4
    %3 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "bc.swift":12:24, scope 4
    %4 = thin_to_thick_function %3 to $@noescape @callee_guaranteed () -> (), loc "bc.swift":12:24, scope 4
    %5 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "bc.swift":13:24, scope 4
    %6 = thin_to_thick_function %5 to $@noescape @callee_guaranteed () -> (), loc "bc.swift":13:24, scope 4
    %7 = select_enum %2 : $Builtin.Int1, case 0: %6, case 1: %4 : $@noescape @callee_guaranteed () -> (), loc "bc.swift":14:14, scope 4
    %8 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "bc.swift":15:3, scope 4
    %9 = apply %8(%7) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "bc.swift":15:3, scope 4
  """, extraDeclarations: """
  // goodClosure(), loc "bc.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "bc.swift":23:1, scope 8
    return %0, loc "bc.swift":23:1, scope 8
  } // end sil function '$s1M11goodClosureyyF'
  """, secondIsAnyContext: false)
  #expect(check(sil).isEmpty)
}

/// Checked integer arithmetic returns a SIL tuple whose payload and overflow
/// flag are separate facts. In the proven non-overflowing case extracting the
/// payload preserves the folded mathematical integer rather than collapsing
/// it to unknown scalar dataflow.
@Test func exactBuiltinCheckedArithmeticPayloadChoosesOnlyTheProvenAlternative() {
  let sil = closureMemoryModule(file: "bo.swift", callerBody: """
    %0 = integer_literal $Builtin.Int64, 1, loc "bo.swift":12:7, scope 4
    %1 = integer_literal $Builtin.Int64, 1, loc "bo.swift":12:11, scope 4
    %11 = integer_literal $Builtin.Int1, -1, loc "bo.swift":12:13, scope 4
    %2 = builtin "sadd_with_overflow_Int64"(%0, %1, %11) : $(Builtin.Int64, Builtin.Int1), loc "bo.swift":12:14, scope 4
    %3 = tuple_extract %2 : $(Builtin.Int64, Builtin.Int1), 0, loc "bo.swift":12:18, scope 4
    %4 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "bo.swift":12:24, scope 4
    %5 = thin_to_thick_function %4 to $@noescape @callee_guaranteed () -> (), loc "bo.swift":12:24, scope 4
    %6 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "bo.swift":13:24, scope 4
    %7 = thin_to_thick_function %6 to $@noescape @callee_guaranteed () -> (), loc "bo.swift":13:24, scope 4
    %8 = select_value %3 : $Builtin.Int64, case 2: %5, default %7 : $@noescape @callee_guaranteed () -> (), loc "bo.swift":14:14, scope 4
    %9 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "bo.swift":15:3, scope 4
    %10 = apply %9(%8) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "bo.swift":15:3, scope 4
  """, extraDeclarations: """
  // goodClosure(), loc "bo.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "bo.swift":23:1, scope 8
    return %0, loc "bo.swift":23:1, scope 8
  } // end sil function '$s1M11goodClosureyyF'
  """, secondIsAnyContext: false)
  #expect(check(sil).isEmpty)
}

/// Exact scalar selection is layout evidence as well as value provenance:
/// when `select_value` proves the same zero index on a store and load, the
/// exact indexed slot keeps the good closure even though a different index in
/// the same allocation contains the sleeping one.
@Test func exactScalarSelectPreservesTheSelectedIndex() {
  let sil = closureMemoryModule(file: "sx.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "sx.swift":12:7, scope 4
    %1 = integer_literal $Builtin.Int64, 0, loc "sx.swift":12:9, scope 4
    %2 = integer_literal $Builtin.Int64, 0, loc "sx.swift":12:14, scope 4
    %3 = integer_literal $Builtin.Int64, 1, loc "sx.swift":12:19, scope 4
    %4 = select_value %1 : $Builtin.Int64, case 0: %2, default %3 : $Builtin.Int64, loc "sx.swift":12:24, scope 4
    %5 = index_addr %0 : $*@noescape @callee_guaranteed () -> (), %4 : $Builtin.Int64, loc "sx.swift":12:7, scope 4
    %6 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "sx.swift":13:24, scope 4
    %7 = thin_to_thick_function %6 to $@noescape @callee_guaranteed () -> (), loc "sx.swift":13:24, scope 4
    %8 = integer_literal $Builtin.Int64, 1, loc "sx.swift":13:9, scope 4
    %9 = index_addr %0 : $*@noescape @callee_guaranteed () -> (), %8 : $Builtin.Int64, loc "sx.swift":13:7, scope 4
    store %7 to %9 : $*@noescape @callee_guaranteed () -> (), loc "sx.swift":13:7, scope 4
    %10 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "sx.swift":14:24, scope 4
    %11 = thin_to_thick_function %10 to $@noescape @callee_guaranteed () -> (), loc "sx.swift":14:24, scope 4
    store %11 to %5 : $*@noescape @callee_guaranteed () -> (), loc "sx.swift":14:7, scope 4
    %12 = index_addr %0 : $*@noescape @callee_guaranteed () -> (), %4 : $Builtin.Int64, loc "sx.swift":15:14, scope 4
    %13 = load %12 : $*@noescape @callee_guaranteed () -> (), loc "sx.swift":15:14, scope 4
    %14 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "sx.swift":15:3, scope 4
    %15 = apply %14(%13) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "sx.swift":15:3, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "sx.swift":16:1, scope 4
  """, extraDeclarations: """
  // goodClosure(), loc "sx.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "sx.swift":23:1, scope 8
    return %0, loc "sx.swift":23:1, scope 8
  } // end sil function '$s1M11goodClosureyyF'
  """, secondIsAnyContext: false)
  #expect(check(sil).isEmpty)
}

/// Enum selection uses case identity rather than positional integer evidence.
/// An exact `enum` construction proves which case arm the select takes even
/// when both arms are function values with otherwise identical shapes.
@Test func exactEnumCaseSelectChoosesOnlyTheProvenAlternative() {
  let sil = closureMemoryModule(file: "se.swift", callerBody: """
    %0 = enum $E, #E.first!enumelt, loc "se.swift":12:7, scope 4
    %1 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "se.swift":12:24, scope 4
    %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "se.swift":12:24, scope 4
    %3 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "se.swift":13:24, scope 4
    %4 = thin_to_thick_function %3 to $@noescape @callee_guaranteed () -> (), loc "se.swift":13:24, scope 4
    %5 = select_enum %0, case #E.first!enumelt: %2, case #E.second!enumelt: %4 : $@noescape @callee_guaranteed () -> (), loc "se.swift":14:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "se.swift":15:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "se.swift":15:3, scope 4
  """, extraDeclarations: """
  // goodClosure(), loc "se.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "se.swift":23:1, scope 8
    return %0, loc "se.swift":23:1, scope 8
  } // end sil function '$s1M11goodClosureyyF'
  """, secondIsAnyContext: false)
  #expect(check(sil).isEmpty)
}

/// When a statically exact enum case is not one of the explicit selection
/// cases, the default arm is the only possible result. The explicit arm is
/// unreachable rather than another alternative in a conservative merge.
@Test func exactEnumCaseSelectUsesOnlyDefaultWhenTheCaseIsNotCovered() {
  let sil = closureMemoryModule(file: "sd.swift", callerBody: """
    %0 = enum $E, #E.second!enumelt, loc "sd.swift":12:7, scope 4
    %1 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "sd.swift":12:24, scope 4
    %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "sd.swift":12:24, scope 4
    %3 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "sd.swift":13:24, scope 4
    %4 = thin_to_thick_function %3 to $@noescape @callee_guaranteed () -> (), loc "sd.swift":13:24, scope 4
    %5 = select_enum %0, case #E.first!enumelt: %2, default %4 : $@noescape @callee_guaranteed () -> (), loc "sd.swift":14:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "sd.swift":15:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "sd.swift":15:3, scope 4
  """, extraDeclarations: """
  // goodClosure(), loc "sd.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "sd.swift":23:1, scope 8
    return %0, loc "sd.swift":23:1, scope 8
  } // end sil function '$s1M11goodClosureyyF'
  """, secondIsAnyContext: false)
  #expect(check(sil).isEmpty)
}

/// An aggregate parameter is part of the same handoff contract as a bare
/// closure parameter: when its exact construction contains non-escaping
/// closures, those bodies are checked where the aggregate is written even
/// though the tuple itself is not a function value.
@Test func aggregateClosureElementsPassedToAnyContextAreChecked() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "a.swift":1:6, scope 1
    sil hidden [ossa] @$s1A6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "a.swift":1:20, scope 1
      return %0, loc "a.swift":1:20, scope 1
    } // end sil function '$s1A6sleepsyyF'

    // runPair(_:), loc "a.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1A7runPairyytyyXEt_yyXEtF : $@convention(thin) (@guaranteed ($@noescape @callee_guaranteed () -> (), $@noescape @callee_guaranteed () -> ())) -> () {
    bb0(%0 : @guaranteed ($@noescape @callee_guaranteed () -> (), $@noescape @callee_guaranteed () -> ())):
      %1 = tuple (), loc "a.swift":4:1, scope 2
      return %1, loc "a.swift":4:1, scope 2
    } // end sil function '$s1A7runPairyytyyXEt_yyXEtF'

    // first(), loc "a.swift":6:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1A5firstyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "a.swift":6:20, scope 3
      return %0, loc "a.swift":6:20, scope 3
    } // end sil function '$s1A5firstyyF'

    // second(), loc "a.swift":8:6, scope 4
    sil [_semantics "tarwin.context.any"] [ossa] @$s1A6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1A6sleepsyyF : $@convention(thin) () -> (), loc "a.swift":9:3, scope 4
      %1 = apply %0() : $@convention(thin) () -> (), loc "a.swift":9:3, scope 4
      %2 = tuple (), loc "a.swift":10:1, scope 4
      return %2, loc "a.swift":10:1, scope 4
    } // end sil function '$s1A6secondyyF'

    // caller(), loc "a.swift":12:6, scope 5
    sil hidden [ossa] @$s1A6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1A5firstyyF : $@convention(thin) () -> (), loc "a.swift":13:14, scope 5
      %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "a.swift":13:14, scope 5
      %2 = function_ref @$s1A6secondyyF : $@convention(thin) () -> (), loc "a.swift":14:14, scope 5
      %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "a.swift":14:14, scope 5
      %4 = tuple (%1, %3) : ($@noescape @callee_guaranteed () -> (), $@noescape @callee_guaranteed () -> ()), loc "a.swift":15:10, scope 5
      %5 = alloc_stack ($@noescape @callee_guaranteed () -> (), $@noescape @callee_guaranteed () -> ()), loc "a.swift":15:7, scope 5
      store %4 to %5 : $*($@noescape @callee_guaranteed () -> (), $@noescape @callee_guaranteed () -> ()), loc "a.swift":15:7, scope 5
      %6 = load %5 : $*($@noescape @callee_guaranteed () -> (), $@noescape @callee_guaranteed () -> ()), loc "a.swift":16:10, scope 5
      %7 = function_ref @$s1A7runPairyytyyXEt_yyXEtF : $@convention(thin) (@guaranteed ($@noescape @callee_guaranteed () -> (), $@noescape @callee_guaranteed () -> ())) -> (), loc "a.swift":16:3, scope 5
      %8 = apply %7(%6) : $@convention(thin) (@guaranteed ($@noescape @callee_guaranteed () -> (), $@noescape @callee_guaranteed () -> ())) -> (), loc "a.swift":16:3, scope 5
      dealloc_stack %5 : $*($@noescape @callee_guaranteed () -> (), $@noescape @callee_guaranteed () -> ()), loc "a.swift":17:1, scope 5
      %9 = tuple (), loc "a.swift":17:1, scope 5
      return %9, loc "a.swift":17:1, scope 5
    } // end sil function '$s1A6calleryyF'
    """
  #expect(
    check(sil) == [
      "a.swift:9:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func switchEnumPayloadKeepsClosureProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "e.swift":1:6, scope 1
    sil [ossa] @$s1E6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "e.swift":1:20, scope 1
      return %0, loc "e.swift":1:20, scope 1
    } // end sil function '$s1E6sleepsyyF'

    // run(_:), loc "e.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1E3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "e.swift":4:3, scope 2
      %2 = tuple (), loc "e.swift":5:1, scope 2
      return %2, loc "e.swift":5:1, scope 2
    } // end sil function '$s1E3runyyyyXEF'

    // second(), loc "e.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1E6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1E6sleepsyyF : $@convention(thin) () -> (), loc "e.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "e.swift":8:3, scope 3
      %2 = tuple (), loc "e.swift":9:1, scope 3
      return %2, loc "e.swift":9:1, scope 3
    } // end sil function '$s1E6secondyyF'

    // caller(), loc "e.swift":11:6, scope 4
    sil [ossa] @$s1E6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1E6secondyyF : $@convention(thin) () -> (), loc "e.swift":12:14, scope 4
      %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "e.swift":12:14, scope 4
      %2 = enum $Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, %1 : $@noescape @callee_guaranteed () -> (), loc "e.swift":12:7, scope 4
      switch_enum %2 : $Optional<@noescape @callee_guaranteed () -> ()>, case #Optional.some!enumelt: bb1, case #Optional.none!enumelt: bb2, loc "e.swift":13:3, scope 4

    bb1(%8 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %9 = function_ref @$s1E3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "e.swift":14:5, scope 4
      %10 = apply %9(%8) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "e.swift":14:5, scope 4
      %11 = tuple (), loc "e.swift":15:5, scope 4
      return %11, loc "e.swift":15:5, scope 4

    bb2:
      %12 = tuple (), loc "e.swift":17:1, scope 4
      return %12, loc "e.swift":17:1, scope 4
    } // end sil function '$s1E6calleryyF'
    """
  #expect(
    check(sil) == [
      "e.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func multiPayloadEnumKeepsPositionalClosureProvenance() {
  let sil = """
    sil_stage raw

    // benign(), loc "m.swift":1:6, scope 1
    sil [ossa] @$s1M6benignyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "m.swift":1:20, scope 1
      return %0, loc "m.swift":1:20, scope 1
    } // end sil function '$s1M6benignyyF'

    // sleeps(), loc "m.swift":3:6, scope 2
    sil [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "m.swift":3:20, scope 2
      return %0, loc "m.swift":3:20, scope 2
    } // end sil function '$s1M6sleepsyyF'

    // run(_:), loc "m.swift":5:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "m.swift":6:3, scope 3
      %2 = tuple (), loc "m.swift":7:1, scope 3
      return %2, loc "m.swift":7:1, scope 3
    } // end sil function '$s1M3runyyyyXEF'

    // second(), loc "m.swift":9:6, scope 4
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "m.swift":10:3, scope 4
      %1 = apply %0() : $@convention(thin) () -> (), loc "m.swift":10:3, scope 4
      %2 = tuple (), loc "m.swift":11:1, scope 4
      return %2, loc "m.swift":11:1, scope 4
    } // end sil function '$s1M6secondyyF'

    // caller(), loc "m.swift":13:6, scope 5
    sil [ossa] @$s1M6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M6benignyyF : $@convention(thin) () -> (), loc "m.swift":14:14, scope 5
      %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "m.swift":14:14, scope 5
      %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "m.swift":14:24, scope 5
      %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "m.swift":14:24, scope 5
      %4 = tuple (%1, %3), loc "m.swift":14:7, scope 5
      %5 = enum $E, #E.pair!enumelt, %4, loc "m.swift":14:7, scope 5
      switch_enum %5, case #E.pair!enumelt: bb1, case #E.none!enumelt: bb2, loc "m.swift":15:3, scope 5

    bb1(%8 : $(@noescape @callee_guaranteed () -> (), @noescape @callee_guaranteed () -> ())):
      %9 = tuple_extract %8, 1, loc "m.swift":16:14, scope 5
      %10 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "m.swift":16:3, scope 5
      %11 = apply %10(%9) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "m.swift":16:3, scope 5
      br bb3, loc "m.swift":17:3, scope 5

    bb2:
      br bb3, loc "m.swift":18:3, scope 5

    bb3:
      %12 = tuple (), loc "m.swift":19:1, scope 5
      return %12, loc "m.swift":19:1, scope 5
    } // end sil function '$s1M6calleryyF'
    """
  #expect(
    check(sil) == [
      "m.swift:10:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func enumPayloadExtractionKeepsClosureProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "x.swift":1:6, scope 1
    sil [ossa] @$s1X6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "x.swift":1:20, scope 1
      return %0, loc "x.swift":1:20, scope 1
    } // end sil function '$s1X6sleepsyyF'

    // run(_:), loc "x.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1X3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "x.swift":4:3, scope 2
      %2 = tuple (), loc "x.swift":5:1, scope 2
      return %2, loc "x.swift":5:1, scope 2
    } // end sil function '$s1X3runyyyyXEF'

    // second(), loc "x.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1X6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1X6sleepsyyF : $@convention(thin) () -> (), loc "x.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "x.swift":8:3, scope 3
      %2 = tuple (), loc "x.swift":9:1, scope 3
      return %2, loc "x.swift":9:1, scope 3
    } // end sil function '$s1X6secondyyF'

    // caller(), loc "x.swift":11:6, scope 4
    sil [ossa] @$s1X6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1X6secondyyF : $@convention(thin) () -> (), loc "x.swift":12:14, scope 4
      %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "x.swift":12:14, scope 4
      %2 = enum $Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, %1 : $@noescape @callee_guaranteed () -> (), loc "x.swift":12:7, scope 4
      %3 = unchecked_enum_data %2 : $Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "x.swift":13:14, scope 4
      %4 = function_ref @$s1X3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "x.swift":13:3, scope 4
      %5 = apply %4(%3) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "x.swift":13:3, scope 4
      %6 = tuple (), loc "x.swift":14:1, scope 4
      return %6, loc "x.swift":14:1, scope 4
    } // end sil function '$s1X6calleryyF'
    """
  #expect(
    check(sil) == [
      "x.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func singleFieldStructExtractionKeepsClosureProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "f.swift":1:6, scope 1
    sil [ossa] @$s1F6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "f.swift":1:20, scope 1
      return %0, loc "f.swift":1:20, scope 1
    } // end sil function '$s1F6sleepsyyF'

    // run(_:), loc "f.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1F3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "f.swift":4:3, scope 2
      %2 = tuple (), loc "f.swift":5:1, scope 2
      return %2, loc "f.swift":5:1, scope 2
    } // end sil function '$s1F3runyyyyXEF'

    // second(), loc "f.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1F6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1F6sleepsyyF : $@convention(thin) () -> (), loc "f.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "f.swift":8:3, scope 3
      %2 = tuple (), loc "f.swift":9:1, scope 3
      return %2, loc "f.swift":9:1, scope 3
    } // end sil function '$s1F6secondyyF'

    // caller(), loc "f.swift":11:6, scope 4
    sil [ossa] @$s1F6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1F6secondyyF : $@convention(thin) () -> (), loc "f.swift":12:14, scope 4
      %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "f.swift":12:14, scope 4
      %2 = struct $Box (%1 : $@noescape @callee_guaranteed () -> ()), loc "f.swift":12:7, scope 4
      %3 = struct_extract %2 : $Box, #Box.body, loc "f.swift":13:14, scope 4
      %4 = function_ref @$s1F3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "f.swift":13:3, scope 4
      %5 = apply %4(%3) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "f.swift":13:3, scope 4
      %6 = tuple (), loc "f.swift":14:1, scope 4
      return %6, loc "f.swift":14:1, scope 4
    } // end sil function '$s1F6calleryyF'
    """
  #expect(
    check(sil) == [
      "f.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func multiFieldStructExtractionKeepsExactClosureProvenance() {
  let sil = """
    sil_stage raw

    struct Box {
      @_hasStorage var tag: Builtin.Int64 { get set }
      @_hasStorage var body: @noescape @callee_guaranteed () -> () { get set }
    }

    // sleeps(), loc "g.swift":1:6, scope 1
    sil [ossa] @$s1G6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "g.swift":1:20, scope 1
      return %0, loc "g.swift":1:20, scope 1
    } // end sil function '$s1G6sleepsyyF'

    // run(_:), loc "g.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1G3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "g.swift":4:3, scope 2
      %2 = tuple (), loc "g.swift":5:1, scope 2
      return %2, loc "g.swift":5:1, scope 2
    } // end sil function '$s1G3runyyyyXEF'

    // second(), loc "g.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1G6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1G6sleepsyyF : $@convention(thin) () -> (), loc "g.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "g.swift":8:3, scope 3
      %2 = tuple (), loc "g.swift":9:1, scope 3
      return %2, loc "g.swift":9:1, scope 3
    } // end sil function '$s1G6secondyyF'

    // caller(), loc "g.swift":11:6, scope 4
    sil [ossa] @$s1G6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1G6secondyyF : $@convention(thin) () -> (), loc "g.swift":12:14, scope 4
      %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "g.swift":12:14, scope 4
      %2 = integer_literal $Builtin.Int64, 0, loc "g.swift":12:20, scope 4
      %3 = struct $Box (%2, %1), loc "g.swift":12:7, scope 4
      %4 = struct_extract %3 : $Box, #Box.body, loc "g.swift":13:14, scope 4
      %5 = function_ref @$s1G3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "g.swift":13:3, scope 4
      %6 = apply %5(%4) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "g.swift":13:3, scope 4
      %7 = tuple (), loc "g.swift":14:1, scope 4
      return %7, loc "g.swift":14:1, scope 4
    } // end sil function '$s1G6calleryyF'
    """
  #expect(
    check(sil) == [
      "g.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func overwritingOneStructFieldPreservesSiblingMemoryProvenance() {
  let sil = """
    sil_stage raw

    struct Box {
      @_hasStorage var tag: Builtin.Int64 { get set }
      @_hasStorage var body: @noescape @callee_guaranteed () -> () { get set }
    }

    // sleeps(), loc "h.swift":1:6, scope 1
    sil [ossa] @$s1H6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "h.swift":1:20, scope 1
      return %0, loc "h.swift":1:20, scope 1
    } // end sil function '$s1H6sleepsyyF'

    // run(_:), loc "h.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1H3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "h.swift":4:3, scope 2
      %2 = tuple (), loc "h.swift":5:1, scope 2
      return %2, loc "h.swift":5:1, scope 2
    } // end sil function '$s1H3runyyyyXEF'

    // second(), loc "h.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1H6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1H6sleepsyyF : $@convention(thin) () -> (), loc "h.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "h.swift":8:3, scope 3
      %2 = tuple (), loc "h.swift":9:1, scope 3
      return %2, loc "h.swift":9:1, scope 3
    } // end sil function '$s1H6secondyyF'

    // caller(), loc "h.swift":11:6, scope 4
    sil [ossa] @$s1H6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $Box, loc "h.swift":12:7, scope 4
      %1 = function_ref @$s1H6secondyyF : $@convention(thin) () -> (), loc "h.swift":12:24, scope 4
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "h.swift":12:24, scope 4
      %3 = integer_literal $Builtin.Int64, 0, loc "h.swift":12:20, scope 4
      %4 = struct $Box (%3, %2), loc "h.swift":12:7, scope 4
      store %4 to %0 : $*Box, loc "h.swift":12:7, scope 4
      %5 = integer_literal $Builtin.Int64, 1, loc "h.swift":13:15, scope 4
      %6 = struct_element_addr %0 : $*Box, #Box.tag, loc "h.swift":13:7, scope 4
      store %5 to %6 : $*Builtin.Int64, loc "h.swift":13:7, scope 4
      %7 = struct_element_addr %0 : $*Box, #Box.body, loc "h.swift":14:14, scope 4
      %8 = load %7 : $*@noescape @callee_guaranteed () -> (), loc "h.swift":14:14, scope 4
      %9 = function_ref @$s1H3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "h.swift":14:3, scope 4
      %10 = apply %9(%8) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "h.swift":14:3, scope 4
      dealloc_stack %0 : $*Box, loc "h.swift":15:1, scope 4
      %11 = tuple (), loc "h.swift":15:1, scope 4
      return %11, loc "h.swift":15:1, scope 4
    } // end sil function '$s1H6calleryyF'
    """
  #expect(
    check(sil) == [
      "h.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func reabstractedNonEscapingClosureCapturesAreChecked() {
  let sil = """
    // sleeps(), loc "r.swift":1:6, scope 1
    sil [ossa] @$s1R6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "r.swift":1:20, scope 1
      return %0, loc "r.swift":1:20, scope 1
    } // end sil function '$s1R6sleepsyyF'

    // run(_:), loc "r.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1R3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "r.swift":4:3, scope 2
      %2 = tuple (), loc "r.swift":5:1, scope 2
      return %2, loc "r.swift":5:1, scope 2
    } // end sil function '$s1R3runyyyyXEF'

    // caller(), loc "r.swift":7:6, scope 3
    sil [ossa] @$s1R6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1R6calleryyFyyXEfU_ : $@convention(thin) () -> (), loc "r.swift":8:14, scope 3
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "r.swift":8:14, scope 3
      %2 = convert_escape_to_noescape [not_guaranteed] %1 to $@noescape @callee_guaranteed () -> (), loc "r.swift":8:14, scope 3
      %3 = function_ref @$s1R5thunkySayXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "r.swift":8:14, scope 3
      %4 = partial_apply [callee_guaranteed] %3(%2) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "r.swift":8:14, scope 3
      %5 = convert_function %4 to $@callee_guaranteed () -> (), loc "r.swift":8:14, scope 3
      %6 = convert_escape_to_noescape [not_guaranteed] %5 to $@noescape @callee_guaranteed () -> (), loc "r.swift":8:14, scope 3
      %7 = function_ref @$s1R3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "r.swift":8:3, scope 3
      %8 = apply %7(%6) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "r.swift":8:3, scope 3
      %9 = tuple (), loc "r.swift":9:1, scope 3
      return %9, loc "r.swift":9:1, scope 3
    } // end sil function '$s1R6calleryyF'

    // thunk for @callee_guaranteed () -> (), loc "r.swift":8:14, scope 4
    sil shared [transparent] [serialized] [reabstraction_thunk] [ossa] @$s1R5thunkySayXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "r.swift":8:14, scope 4
      %2 = tuple (), loc "r.swift":8:14, scope 4
      return %2, loc "r.swift":8:14, scope 4
    } // end sil function '$s1R5thunkySayXEF'

    // closure #1 in caller(), loc "r.swift":8:14, scope 5
    sil private [ossa] @$s1R6calleryyFyyXEfU_ : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1R6sleepsyyF : $@convention(thin) () -> (), loc "r.swift":8:16, scope 5
      %1 = apply %0() : $@convention(thin) () -> (), loc "r.swift":8:16, scope 5
      return %1, loc "r.swift":8:25, scope 5
    } // end sil function '$s1R6calleryyFyyXEfU_'
    """
  #expect(
    check(sil) == [
      "r.swift:8:16: error: TARWIN-K0001: 'closure #1 in caller()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// A reabstraction capture need not be the closure SSA value itself: the
/// compiler may capture a small aggregate whose field is the closure. The
/// capture proof must therefore walk exact aggregate construction as well as
/// nested partial applications; otherwise packing the same sleeping closure
/// into a tuple would launder it out of TARWIN-K0001.
@Test func aggregateReabstractionCapturesKeepClosureProvenance() {
  let sil = """
    // sleeps(), loc "g.swift":1:6, scope 1
    sil hidden [ossa] @$s1G6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "g.swift":1:20, scope 1
      return %0, loc "g.swift":1:20, scope 1
    } // end sil function '$s1G6sleepsyyF'

    // run(_:), loc "g.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1G3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "g.swift":4:3, scope 2
      %2 = tuple (), loc "g.swift":5:1, scope 2
      return %2, loc "g.swift":5:1, scope 2
    } // end sil function '$s1G3runyyyyXEF'

    // caller(), loc "g.swift":7:6, scope 3
    sil hidden [ossa] @$s1G6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1G6calleryyFyyXEfU_ : $@convention(thin) () -> (), loc "g.swift":8:14, scope 3
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "g.swift":8:14, scope 3
      %2 = convert_escape_to_noescape [not_guaranteed] %1 to $@noescape @callee_guaranteed () -> (), loc "g.swift":8:14, scope 3
      %3 = tuple (%2, %2) : ($@noescape @callee_guaranteed () -> (), $@noescape @callee_guaranteed () -> ()), loc "g.swift":8:14, scope 3
      %4 = function_ref @$s1G5thunkySayXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "g.swift":8:14, scope 3
      %5 = partial_apply [callee_guaranteed] %4(%3) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "g.swift":8:14, scope 3
      %6 = convert_escape_to_noescape [not_guaranteed] %5 to $@noescape @callee_guaranteed () -> (), loc "g.swift":8:14, scope 3
      %7 = function_ref @$s1G3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "g.swift":8:3, scope 3
      %8 = apply %7(%6) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "g.swift":8:3, scope 3
      %9 = tuple (), loc "g.swift":9:1, scope 3
      return %9, loc "g.swift":9:1, scope 3
    } // end sil function '$s1G6calleryyF'

    // thunk for @callee_guaranteed () -> (), loc "g.swift":8:14, scope 4
    sil shared [transparent] [serialized] [reabstraction_thunk] [ossa] @$s1G5thunkySayXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = tuple (), loc "g.swift":8:14, scope 4
      return %1, loc "g.swift":8:14, scope 4
    } // end sil function '$s1G5thunkySayXEF'

    // closure #1 in caller(), loc "g.swift":8:14, scope 5
    sil private [ossa] @$s1G6calleryyFyyXEfU_ : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1G6sleepsyyF : $@convention(thin) () -> (), loc "g.swift":8:16, scope 5
      %1 = apply %0() : $@convention(thin) () -> (), loc "g.swift":8:16, scope 5
      return %1, loc "g.swift":8:25, scope 5
    } // end sil function '$s1G6calleryyFyyXEfU_'
    """
  #expect(
    check(sil) == [
      "g.swift:8:16: error: TARWIN-K0001: 'closure #1 in caller()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// Nested partial application composes rather than replaces captures. Here
/// the sleeping closure is captured first and an integer is captured second;
/// both are needed to saturate the reabstraction thunk's trailing parameter
/// list. If the second instruction replaced the capture list, the closure
/// passed to `run` would lose its body provenance.
@Test func nestedReabstractionCapturesKeepClosureProvenance() {
  let sil = """
    // sleeps(), loc "np.swift":1:6, scope 1
    sil hidden [ossa] @$s2NP6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "np.swift":1:20, scope 1
      return %0, loc "np.swift":1:20, scope 1
    } // end sil function '$s2NP6sleepsyyF'

    // run(_:), loc "np.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s2NP3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "np.swift":4:3, scope 2
      %2 = tuple (), loc "np.swift":5:1, scope 2
      return %2, loc "np.swift":5:1, scope 2
    } // end sil function '$s2NP3runyyyyXEF'

    // caller(), loc "np.swift":7:6, scope 3
    sil hidden [ossa] @$s2NP6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s2NP6calleryyFyyXEfU_ : $@convention(thin) () -> (), loc "np.swift":8:14, scope 3
      %1 = thin_to_thick_function %0 to $@callee_guaranteed () -> (), loc "np.swift":8:14, scope 3
      %2 = convert_escape_to_noescape [not_guaranteed] %1 to $@noescape @callee_guaranteed () -> (), loc "np.swift":8:14, scope 3
      %3 = function_ref @$s2NP5thunkySi_ySayXEtF : $@convention(thin) (Int, @guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "np.swift":8:14, scope 3
      %4 = partial_apply [callee_guaranteed] %3(%2) : $@convention(thin) (Int, @guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "np.swift":8:14, scope 3
      %5 = integer_literal $Builtin.Int64, 7, loc "np.swift":8:15, scope 3
      %6 = partial_apply [callee_guaranteed] %4(%5) : $@convention(thin) (Int) -> (), loc "np.swift":8:16, scope 3
      %7 = convert_escape_to_noescape [not_guaranteed] %6 to $@noescape @callee_guaranteed () -> (), loc "np.swift":8:17, scope 3
      %8 = function_ref @$s2NP3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "np.swift":8:3, scope 3
      %9 = apply %8(%7) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "np.swift":8:3, scope 3
      %10 = tuple (), loc "np.swift":9:1, scope 3
      return %10, loc "np.swift":9:1, scope 3
    } // end sil function '$s2NP6calleryyF'

    // thunk for @callee_guaranteed () -> (), loc "np.swift":8:14, scope 4
    sil shared [transparent] [serialized] [reabstraction_thunk] [ossa] @$s2NP5thunkySi_ySayXEtF : $@convention(thin) (Int, @guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : Int, %1 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %2 = apply %1() : $@noescape @callee_guaranteed () -> (), loc "np.swift":8:14, scope 4
      %3 = tuple (), loc "np.swift":8:14, scope 4
      return %3, loc "np.swift":8:14, scope 4
    } // end sil function '$s2NP5thunkySi_ySayXEtF'

    // closure #1 in caller(), loc "np.swift":8:14, scope 5
    sil private [ossa] @$s2NP6calleryyFyyXEfU_ : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s2NP6sleepsyyF : $@convention(thin) () -> (), loc "np.swift":8:16, scope 5
      %1 = apply %0() : $@convention(thin) () -> (), loc "np.swift":8:16, scope 5
      return %1, loc "np.swift":8:25, scope 5
    } // end sil function '$s2NP6calleryyFyyXEfU_'
    """
  #expect(
    check(sil) == [
      "np.swift:8:16: error: TARWIN-K0001: 'closure #1 in caller()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// Optional-like payloads are built in memory in compiled code: the closure
/// is stored through the payload address `init_enum_data_addr` projects and
/// the tag follows in `inject_enum_addr`. The destructive take that reads it
/// back names the same payload slot, so the body written there is still the
/// body the context proof must check.
@Test func enumPayloadBuiltInMemoryKeepsClosureProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "e.swift":1:6, scope 1
    sil hidden [ossa] @$s1E6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "e.swift":1:20, scope 1
      return %0, loc "e.swift":1:20, scope 1
    } // end sil function '$s1E6sleepsyyF'

    // run(_:), loc "e.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1E3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "e.swift":4:3, scope 2
      %2 = tuple (), loc "e.swift":5:1, scope 2
      return %2, loc "e.swift":5:1, scope 2
    } // end sil function '$s1E3runyyyyXEF'

    // second(), loc "e.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1E6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1E6sleepsyyF : $@convention(thin) () -> (), loc "e.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "e.swift":8:3, scope 3
      %2 = tuple (), loc "e.swift":9:1, scope 3
      return %2, loc "e.swift":9:1, scope 3
    } // end sil function '$s1E6secondyyF'

    // caller(), loc "e.swift":11:6, scope 4
    sil hidden [ossa] @$s1E6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $Optional<@noescape @callee_guaranteed () -> ()>, loc "e.swift":12:7, scope 4
      %1 = function_ref @$s1E6secondyyF : $@convention(thin) () -> (), loc "e.swift":12:24, scope 4
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "e.swift":12:24, scope 4
      %3 = init_enum_data_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "e.swift":12:7, scope 4
      store %2 to %3 : $*@noescape @callee_guaranteed () -> (), loc "e.swift":12:7, scope 4
      inject_enum_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "e.swift":12:7, scope 4
      %4 = unchecked_take_enum_data_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "e.swift":13:14, scope 4
      %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "e.swift":13:14, scope 4
      %6 = function_ref @$s1E3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "e.swift":13:3, scope 4
      %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "e.swift":13:3, scope 4
      dealloc_stack %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, loc "e.swift":14:1, scope 4
      %8 = tuple (), loc "e.swift":14:1, scope 4
      return %8, loc "e.swift":14:1, scope 4
    } // end sil function '$s1E6calleryyF'
    """
  #expect(
    check(sil) == [
      "e.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// Rebuilding enum payload storage on only one control-flow arm does not
/// prove that the first payload is gone on the arm that bypassed the rebuild.
/// The preparation address therefore starts as uninitialized only when no
/// older payload can reach it; otherwise the exact replacement merges with
/// that older payload instead of laundering the slot.
@Test func conditionalEnumReinitializationKeepsEarlierPayloadProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "n.swift":1:6, scope 1
    sil hidden [ossa] @$s1N6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "n.swift":1:20, scope 1
      return %0, loc "n.swift":1:20, scope 1
    } // end sil function '$s1N6sleepsyyF'

    // run(_:), loc "n.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1N3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "n.swift":4:3, scope 2
      %2 = tuple (), loc "n.swift":5:1, scope 2
      return %2, loc "n.swift":5:1, scope 2
    } // end sil function '$s1N3runyyyyXEF'

    // badClosure(), loc "n.swift":7:6, scope 3
    sil hidden [ossa] @$s1N10badClosureyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1N6sleepsyyF : $@convention(thin) () -> (), loc "n.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "n.swift":8:3, scope 3
      %2 = tuple (), loc "n.swift":9:1, scope 3
      return %2, loc "n.swift":9:1, scope 3
    } // end sil function '$s1N10badClosureyyF'

    // goodClosure(), loc "n.swift":11:6, scope 4
    sil [_semantics "tarwin.context.any"] [ossa] @$s1N11goodClosureyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "n.swift":12:1, scope 4
      return %0, loc "n.swift":12:1, scope 4
    } // end sil function '$s1N11goodClosureyyF'

    // caller(), loc "n.swift":14:6, scope 5
    sil hidden [ossa] @$s1N6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $Optional<@noescape @callee_guaranteed () -> ()>, loc "n.swift":15:7, scope 5
      %1 = function_ref @$s1N10badClosureyyF : $@convention(thin) () -> (), loc "n.swift":15:24, scope 5
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "n.swift":15:24, scope 5
      %3 = init_enum_data_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "n.swift":15:7, scope 5
      store %2 to %3 : $*@noescape @callee_guaranteed () -> (), loc "n.swift":15:7, scope 5
      inject_enum_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "n.swift":15:7, scope 5
      %20 = integer_literal $Builtin.Int1, 0, loc "n.swift":16:9, scope 5
      cond_br %20, bb1, bb2, loc "n.swift":16:3, scope 5
    bb1:
      destroy_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, loc "n.swift":17:5, scope 5
      %4 = function_ref @$s1N11goodClosureyyF : $@convention(thin) () -> (), loc "n.swift":17:24, scope 5
      %5 = thin_to_thick_function %4 to $@noescape @callee_guaranteed () -> (), loc "n.swift":17:24, scope 5
      %6 = init_enum_data_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "n.swift":17:5, scope 5
      store %5 to %6 : $*@noescape @callee_guaranteed () -> (), loc "n.swift":17:5, scope 5
      inject_enum_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "n.swift":17:5, scope 5
      br bb2, loc "n.swift":18:3, scope 5
    bb2:
      %7 = unchecked_take_enum_data_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "n.swift":19:14, scope 5
      %8 = load %7 : $*@noescape @callee_guaranteed () -> (), loc "n.swift":19:14, scope 5
      %9 = function_ref @$s1N3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "n.swift":19:3, scope 5
      %10 = apply %9(%8) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "n.swift":19:3, scope 5
      dealloc_stack %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, loc "n.swift":20:1, scope 5
      %90 = tuple (), loc "n.swift":21:1, scope 5
      return %90, loc "n.swift":21:1, scope 5
    } // end sil function '$s1N6calleryyF'
    """
  #expect(
    check(sil) == [
      "n.swift:19:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
      "n.swift:7:6: error: TARWIN-K0001: 'run(_:)' runs in @AnyContext but calls 'badClosure()', which is @Sleepable",
    ])
}

/// The same memory holds an enum that was built as an SSA value and stored
/// whole: the payload is then read back through the destructive take's
/// projection of the aggregate the store seeded. Reconstructing that exact
/// element is what keeps the compiled `if let` shape inside the proof.
@Test func wholeEnumStoredThenTakenKeepsPayloadProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "o.swift":1:6, scope 1
    sil hidden [ossa] @$s1O6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "o.swift":1:20, scope 1
      return %0, loc "o.swift":1:20, scope 1
    } // end sil function '$s1O6sleepsyyF'

    // run(_:), loc "o.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1O3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed @noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "o.swift":4:3, scope 2
      %2 = tuple (), loc "o.swift":5:1, scope 2
      return %2, loc "o.swift":5:1, scope 2
    } // end sil function '$s1O3runyyyyXEF'

    // second(), loc "o.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1O6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1O6sleepsyyF : $@convention(thin) () -> (), loc "o.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "o.swift":8:3, scope 3
      %2 = tuple (), loc "o.swift":9:1, scope 3
      return %2, loc "o.swift":9:1, scope 3
    } // end sil function '$s1O6secondyyF'

    // caller(), loc "o.swift":11:6, scope 4
    sil hidden [ossa] @$s1O6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $Optional<@noescape @callee_guaranteed () -> ()>, loc "o.swift":12:7, scope 4
      %1 = function_ref @$s1O6secondyyF : $@convention(thin) () -> (), loc "o.swift":12:24, scope 4
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "o.swift":12:24, scope 4
      %3 = enum $Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, %2, loc "o.swift":12:7, scope 4
      store %3 to %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, loc "o.swift":12:7, scope 4
      %4 = unchecked_take_enum_data_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "o.swift":13:14, scope 4
      %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "o.swift":13:14, scope 4
      %6 = function_ref @$s1O3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "o.swift":13:3, scope 4
      %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "o.swift":13:3, scope 4
      dealloc_stack %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, loc "o.swift":14:1, scope 4
      %8 = tuple (), loc "o.swift":14:1, scope 4
      return %8, loc "o.swift":14:1, scope 4
    } // end sil function '$s1O6calleryyF'
    """
  #expect(
    check(sil) == [
      "o.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// A whole-enum load of memory the injection seeded is the same aggregate
/// the SSA `enum` construction builds: extraction of its payload names the
/// stored closure exactly, so a reinitialization cannot be the only exact
/// shape the proof understands.
@Test func injectedEnumWholeLoadKeepsPayloadProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "i.swift":1:6, scope 1
    sil hidden [ossa] @$s1I6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "i.swift":1:20, scope 1
      return %0, loc "i.swift":1:20, scope 1
    } // end sil function '$s1I6sleepsyyF'

    // run(_:), loc "i.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1I3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "i.swift":4:3, scope 2
      %2 = tuple (), loc "i.swift":5:1, scope 2
      return %2, loc "i.swift":5:1, scope 2
    } // end sil function '$s1I3runyyyyXEF'

    // second(), loc "i.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1I6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1I6sleepsyyF : $@convention(thin) () -> (), loc "i.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "i.swift":8:3, scope 3
      %2 = tuple (), loc "i.swift":9:1, scope 3
      return %2, loc "i.swift":9:1, scope 3
    } // end sil function '$s1I6secondyyF'

    // caller(), loc "i.swift":11:6, scope 4
    sil hidden [ossa] @$s1I6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $Optional<@noescape @callee_guaranteed () -> ()>, loc "i.swift":12:7, scope 4
      %1 = function_ref @$s1I6secondyyF : $@convention(thin) () -> (), loc "i.swift":12:24, scope 4
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "i.swift":12:24, scope 4
      %3 = init_enum_data_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "i.swift":12:7, scope 4
      store %2 to %3 : $*@noescape @callee_guaranteed () -> (), loc "i.swift":12:7, scope 4
      inject_enum_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "i.swift":12:7, scope 4
      %4 = load %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, loc "i.swift":13:7, scope 4
      %5 = unchecked_enum_data %4 : $Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "i.swift":13:14, scope 4
      %6 = function_ref @$s1I3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "i.swift":13:3, scope 4
      %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "i.swift":13:3, scope 4
      dealloc_stack %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, loc "i.swift":14:1, scope 4
      %8 = tuple (), loc "i.swift":14:1, scope 4
      return %8, loc "i.swift":14:1, scope 4
    } // end sil function '$s1I6calleryyF'
    """
  #expect(
    check(sil) == [
      "i.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// `mark_uninitialized` names the storage of an initializer's self or a
/// captured variable before definite initialization; it is an alias of the
/// same slot, never a write through it. A store through the alias and a load
/// through the original address must therefore share one provenance fact.
@Test func markUninitializedAliasesLocalStorageProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "n.swift":1:6, scope 1
    sil hidden [ossa] @$s1N6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "n.swift":1:20, scope 1
      return %0, loc "n.swift":1:20, scope 1
    } // end sil function '$s1N6sleepsyyF'

    // run(_:), loc "n.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1N3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "n.swift":4:3, scope 2
      %2 = tuple (), loc "n.swift":5:1, scope 2
      return %2, loc "n.swift":5:1, scope 2
    } // end sil function '$s1N3runyyyyXEF'

    // second(), loc "n.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1N6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1N6sleepsyyF : $@convention(thin) () -> (), loc "n.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "n.swift":8:3, scope 3
      %2 = tuple (), loc "n.swift":9:1, scope 3
      return %2, loc "n.swift":9:1, scope 3
    } // end sil function '$s1N6secondyyF'

    // caller(), loc "n.swift":11:6, scope 4
    sil hidden [ossa] @$s1N6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "n.swift":12:7, scope 4
      %1 = mark_uninitialized [var] %0 : $*@noescape @callee_guaranteed () -> (), loc "n.swift":12:7, scope 4
      %2 = function_ref @$s1N6secondyyF : $@convention(thin) () -> (), loc "n.swift":12:24, scope 4
      %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "n.swift":12:24, scope 4
      store %3 to %1 : $*@noescape @callee_guaranteed () -> (), loc "n.swift":12:7, scope 4
      %4 = load %0 : $*@noescape @callee_guaranteed () -> (), loc "n.swift":13:14, scope 4
      %5 = function_ref @$s1N3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "n.swift":13:3, scope 4
      %6 = apply %5(%4) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "n.swift":13:3, scope 4
      dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "n.swift":14:1, scope 4
      %7 = tuple (), loc "n.swift":14:1, scope 4
      return %7, loc "n.swift":14:1, scope 4
    } // end sil function '$s1N6calleryyF'
    """
  #expect(
    check(sil) == [
      "n.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// Noncopyable kernel primitives are wrapped in ownership markers on nearly
/// every use in compiled output. The markers rename the value or the address
/// without copying, moving or writing it, so the closure stored through a
/// marked address is the closure a load through the marked alias reads back.
@Test func nonCopyableOwnershipMarkersPreserveMemoryProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "c.swift":1:6, scope 1
    sil hidden [ossa] @$s1C6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "c.swift":1:20, scope 1
      return %0, loc "c.swift":1:20, scope 1
    } // end sil function '$s1C6sleepsyyF'

    // run(_:), loc "c.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1C3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "c.swift":4:3, scope 2
      %2 = tuple (), loc "c.swift":5:1, scope 2
      return %2, loc "c.swift":5:1, scope 2
    } // end sil function '$s1C3runyyyyXEF'

    // second(), loc "c.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1C6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1C6sleepsyyF : $@convention(thin) () -> (), loc "c.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "c.swift":8:3, scope 3
      %2 = tuple (), loc "c.swift":9:1, scope 3
      return %2, loc "c.swift":9:1, scope 3
    } // end sil function '$s1C6secondyyF'

    // caller(), loc "c.swift":11:6, scope 4
    sil hidden [ossa] @$s1C6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "c.swift":12:7, scope 4
      %1 = moveonlywrapper_to_copyable_addr %0 : $*@noescape @callee_guaranteed () -> (), loc "c.swift":12:7, scope 4
      %2 = function_ref @$s1C6secondyyF : $@convention(thin) () -> (), loc "c.swift":12:24, scope 4
      %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "c.swift":12:24, scope 4
      store %3 to %1 : $*@noescape @callee_guaranteed () -> (), loc "c.swift":12:7, scope 4
      %4 = load %0 : $*@noescape @callee_guaranteed () -> (), loc "c.swift":13:14, scope 4
      %5 = mark_unresolved_non_copyable_value [no_consume_or_assign] %4, loc "c.swift":13:14, scope 4
      %6 = function_ref @$s1C3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "c.swift":13:3, scope 4
      %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "c.swift":13:3, scope 4
      dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "c.swift":14:1, scope 4
      %8 = tuple (), loc "c.swift":14:1, scope 4
      return %8, loc "c.swift":14:1, scope 4
    } // end sil function '$s1C6calleryyF'
    """
  #expect(
    check(sil) == [
      "c.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// Mutating an enum payload in place projects the same payload slot the
/// initialization wrote: a closure stored into the projected address is the
/// closure the whole-enum load carries once the tag is injected.
@Test func inPlaceEnumDataMutationKeepsPayloadProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "p.swift":1:6, scope 1
    sil hidden [ossa] @$s1P6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "p.swift":1:20, scope 1
      return %0, loc "p.swift":1:20, scope 1
    } // end sil function '$s1P6sleepsyyF'

    // run(_:), loc "p.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1P3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "p.swift":4:3, scope 2
      %2 = tuple (), loc "p.swift":5:1, scope 2
      return %2, loc "p.swift":5:1, scope 2
    } // end sil function '$s1P3runyyyyXEF'

    // second(), loc "p.swift":7:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1P6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1P6sleepsyyF : $@convention(thin) () -> (), loc "p.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "p.swift":8:3, scope 3
      %2 = tuple (), loc "p.swift":9:1, scope 3
      return %2, loc "p.swift":9:1, scope 3
    } // end sil function '$s1P6secondyyF'

    // caller(), loc "p.swift":11:6, scope 4
    sil hidden [ossa] @$s1P6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $Optional<@noescape @callee_guaranteed () -> ()>, loc "p.swift":12:7, scope 4
      %1 = function_ref @$s1P6secondyyF : $@convention(thin) () -> (), loc "p.swift":12:24, scope 4
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "p.swift":12:24, scope 4
      %3 = init_enum_data_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "p.swift":12:7, scope 4
      store %2 to %3 : $*@noescape @callee_guaranteed () -> (), loc "p.swift":12:7, scope 4
      inject_enum_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "p.swift":12:7, scope 4
      %4 = unchecked_inplace_enum_data_addr %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, #Optional.some!enumelt, loc "p.swift":13:14, scope 4
      %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "p.swift":13:14, scope 4
      %6 = function_ref @$s1P3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "p.swift":13:3, scope 4
      %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "p.swift":13:3, scope 4
      dealloc_stack %0 : $*Optional<@noescape @callee_guaranteed () -> ()>, loc "p.swift":14:1, scope 4
      %8 = tuple (), loc "p.swift":14:1, scope 4
      return %8, loc "p.swift":14:1, scope 4
    } // end sil function '$s1P6calleryyF'
    """
  #expect(
    check(sil) == [
      "p.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

@Test func ambiguousStoredClosureProvenanceIsRefused() {
  let sil = """
    // run(_:), loc "u.swift":1:6, scope 1
    sil [_semantics "tarwin.context.any"] [ossa] @$s1U3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "u.swift":2:3, scope 1
      %2 = tuple (), loc "u.swift":3:1, scope 1
      return %2, loc "u.swift":3:1, scope 1
    } // end sil function '$s1U3runyyyyXEF'

    // first(), loc "u.swift":5:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1U5firstyyF : $@convention(thin) () -> () {
    bb0:
      %0 = enum $KernelAllocationContext, #KernelAllocationContext.sleepable!enumelt, loc "u.swift":5:20, scope 2
      %1 = tuple (), loc "u.swift":5:21, scope 2
      return %1, loc "u.swift":5:21, scope 2
    } // end sil function '$s1U5firstyyF'

    // second(), loc "u.swift":7:6, scope 3
    sil [ossa] @$s1U6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "u.swift":7:20, scope 3
      return %0, loc "u.swift":7:20, scope 3
    } // end sil function '$s1U6secondyyF'

    // caller(), loc "u.swift":9:6, scope 4
    sil [ossa] @$s1U6calleryyFyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%9 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %0 = alloc_stack $@callee_guaranteed () -> (), loc "u.swift":10:7, scope 4
      %1 = function_ref @$s1U5firstyyF : $@convention(thin) () -> (), loc "u.swift":10:14, scope 4
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "u.swift":10:14, scope 4
      store %2 to %0 : $*@noescape @callee_guaranteed () -> (), loc "u.swift":10:14, scope 4
      store %9 to %0 : $*@noescape @callee_guaranteed () -> (), loc "u.swift":11:14, scope 4
      %5 = load %0 : $*@noescape @callee_guaranteed () -> (), loc "u.swift":12:7, scope 4
      %6 = function_ref @$s1U3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "u.swift":12:3, scope 4
      %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "u.swift":12:3, scope 4
      %8 = tuple (), loc "u.swift":13:1, scope 4
      return %8, loc "u.swift":13:1, scope 4
    } // end sil function '$s1U6calleryyF'
    """
  #expect(
    check(sil) == [
      "u.swift:5:20: error: TARWIN-K0001: 'first()' runs in @AnyContext but allocates with sleeping flags",
      "u.swift:12:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
    ])
}

@Test func propertyAccessorsInheritTheCallingContext() {
  let sil = """
    // sleeps(), loc "a.swift":1:6, scope 1
    sil hidden [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "a.swift":1:20, scope 1
      return %0, loc "a.swift":1:20, scope 1
    } // end sil function '$s1M6sleepsyyF'

    // Box.value.getter, loc "a.swift":4:8, scope 2
    sil hidden [ossa] @$s1M3BoxV5valueSivg : $@convention(method) (@in_guaranteed Box) -> Int {
    bb0(%0 : $Box):
      %1 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "a.swift":5:5, scope 2
      %2 = apply %1() : $@convention(thin) () -> (), loc "a.swift":5:5, scope 2
      %3 = integer_literal $Builtin.Int64, 0, loc "a.swift":6:3, scope 2
      return %3, loc "a.swift":6:3, scope 2
    } // end sil function '$s1M3BoxV5valueSivg'

    // user(), loc "a.swift":9:6, scope 3
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M4useryyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M3BoxV5valueSivg : $@convention(method) (@in_guaranteed Box) -> Int, loc "a.swift":10:3, scope 3
      %1 = apply %0(%2) : $@convention(method) (@in_guaranteed Box) -> Int, loc "a.swift":10:3, scope 3
      %3 = tuple (), loc "a.swift":11:1, scope 3
      return %3, loc "a.swift":11:1, scope 3
    } // end sil function '$s1M4useryyF'
    """
  #expect(
    check(sil) == [
      "a.swift:5:5: error: TARWIN-K0001: 'Box.value.getter' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// Common context fixture for exact local-memory provenance forms. By default
/// `second` is already `@AnyContext`, so its sleeping call is always the one
/// expected diagnostic; losing the closure in memory adds a second diagnostic
/// for an undeclared non-escaping value at the call to `run`. Tests that need
/// the propagation itself to be the only source of a body diagnostic pass
/// `secondIsAnyContext: false`, leaving `second` sleepable but otherwise
/// unannotated.
private func closureMemoryModule(
  file: String, callerBody: String, callerScalarType: String? = nil,
  extraDeclarations: String = "", secondIsAnyContext: Bool = true
) -> String {
  let secondAttributes = secondIsAnyContext ? "[_semantics \"tarwin.context.any\"] " : ""
  let callerSignature = callerScalarType.map { "(\($0)) -> ()" } ?? "() -> ()"
  let callerEntry = callerScalarType.map { "bb0(%20 : $\($0)):" } ?? "bb0:"
  return """
  sil_stage raw

  // sleeps(), loc "\(file)":1:6, scope 1
  sil hidden [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "\(file)":1:20, scope 1
    return %0, loc "\(file)":1:20, scope 1
  } // end sil function '$s1M6sleepsyyF'

  // run(_:), loc "\(file)":3:6, scope 2
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
  bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
    %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "\(file)":4:3, scope 2
    %2 = tuple (), loc "\(file)":5:1, scope 2
    return %2, loc "\(file)":5:1, scope 2
  } // end sil function '$s1M3runyyyyXEF'

  // second(), loc "\(file)":7:6, scope 3
  sil \(secondAttributes)[ossa] @$s1M6secondyyF : $@convention(thin) () -> () {
  bb0:
    %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "\(file)":8:3, scope 3
    %1 = apply %0() : $@convention(thin) () -> (), loc "\(file)":8:3, scope 3
    %2 = tuple (), loc "\(file)":9:1, scope 3
    return %2, loc "\(file)":9:1, scope 3
  } // end sil function '$s1M6secondyyF'

  \(extraDeclarations)
  // caller(), loc "\(file)":11:6, scope 4
  sil hidden [ossa] @$s1M6calleryyF : $@convention(thin) \(callerSignature) {
  \(callerEntry)
  \(callerBody)
    %90 = tuple (), loc "\(file)":20:1, scope 4
    return %90, loc "\(file)":20:1, scope 4
  } // end sil function '$s1M6calleryyF'
  """
}

/// Destruction on only one control-flow arm is not evidence that the value
/// stored before the branch is gone on the arm that bypassed it. The later
/// exact replacement must therefore merge with the older closure rather than
/// laundering the slot into only the replacement's provenance.
@Test func conditionalDestroyAndReplacementDoNotLaunderEarlierClosureProvenance() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "r.swift":1:6, scope 1
    sil hidden [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "r.swift":1:20, scope 1
      return %0, loc "r.swift":1:20, scope 1
    } // end sil function '$s1M6sleepsyyF'

    // run(_:), loc "r.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "r.swift":4:3, scope 2
      %2 = tuple (), loc "r.swift":5:1, scope 2
      return %2, loc "r.swift":5:1, scope 2
    } // end sil function '$s1M3runyyyyXEF'

    // badClosure(), loc "r.swift":7:6, scope 3
    sil hidden [ossa] @$s1M10badClosureyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "r.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "r.swift":8:3, scope 3
      %2 = tuple (), loc "r.swift":9:1, scope 3
      return %2, loc "r.swift":9:1, scope 3
    } // end sil function '$s1M10badClosureyyF'

    // goodClosure(), loc "r.swift":11:6, scope 4
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "r.swift":11:24, scope 4
      return %0, loc "r.swift":11:24, scope 4
    } // end sil function '$s1M11goodClosureyyF'

    // caller(), loc "r.swift":13:6, scope 5
    sil hidden [ossa] @$s1M6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "r.swift":14:7, scope 5
      %1 = function_ref @$s1M10badClosureyyF : $@convention(thin) () -> (), loc "r.swift":14:24, scope 5
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "r.swift":14:24, scope 5
      store %2 to %0 : $*@noescape @callee_guaranteed () -> (), loc "r.swift":14:7, scope 5
      %20 = integer_literal $Builtin.Int1, 0, loc "r.swift":15:9, scope 5
      cond_br %20, bb1, bb2, loc "r.swift":15:3, scope 5
    bb1:
      destroy_addr %0 : $*@noescape @callee_guaranteed () -> (), loc "r.swift":16:5, scope 5
      %3 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "r.swift":16:24, scope 5
      %4 = thin_to_thick_function %3 to $@noescape @callee_guaranteed () -> (), loc "r.swift":16:24, scope 5
      store %4 to %0 : $*@noescape @callee_guaranteed () -> (), loc "r.swift":16:5, scope 5
      br bb2, loc "r.swift":17:3, scope 5
    bb2:
      %5 = load %0 : $*@noescape @callee_guaranteed () -> (), loc "r.swift":18:14, scope 5
      %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "r.swift":18:3, scope 5
      %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "r.swift":18:3, scope 5
      dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "r.swift":19:1, scope 5
      %90 = tuple (), loc "r.swift":20:1, scope 5
      return %90, loc "r.swift":20:1, scope 5
    } // end sil function '$s1M6calleryyF'
    """
  #expect(
    check(sil) == [
      "r.swift:18:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
      "r.swift:7:6: error: TARWIN-K0001: 'run(_:)' runs in @AnyContext but calls 'badClosure()', which is @Sleepable",
    ])
}

/// Escape through opaque code may leave the old closure in memory, may
/// overwrite it and may publish the address for a later write. A later exact
/// store therefore merges with both the old provenance and the opaque write;
/// the older body remains a closed-world alternative instead of disappearing
/// behind the replacement.
@Test func escapedMemoryKeepsEarlierClosureAsAnAlternative() {
  let sil = """
    sil_stage raw

    // sleeps(), loc "s.swift":1:6, scope 1
    sil hidden [ossa] @$s1M6sleepsyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "s.swift":1:20, scope 1
      return %0, loc "s.swift":1:20, scope 1
    } // end sil function '$s1M6sleepsyyF'

    // run(_:), loc "s.swift":3:6, scope 2
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : @guaranteed $@noescape @callee_guaranteed () -> ()):
      %1 = apply %0() : $@noescape @callee_guaranteed () -> (), loc "s.swift":4:3, scope 2
      %2 = tuple (), loc "s.swift":5:1, scope 2
      return %2, loc "s.swift":5:1, scope 2
    } // end sil function '$s1M3runyyyyXEF'

    // badClosure(), loc "s.swift":7:6, scope 3
    sil hidden [ossa] @$s1M10badClosureyyF : $@convention(thin) () -> () {
    bb0:
      %0 = function_ref @$s1M6sleepsyyF : $@convention(thin) () -> (), loc "s.swift":8:3, scope 3
      %1 = apply %0() : $@convention(thin) () -> (), loc "s.swift":8:3, scope 3
      %2 = tuple (), loc "s.swift":9:1, scope 3
      return %2, loc "s.swift":9:1, scope 3
    } // end sil function '$s1M10badClosureyyF'

    // goodClosure(), loc "s.swift":11:6, scope 4
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "s.swift":11:24, scope 4
      return %0, loc "s.swift":11:24, scope 4
    } // end sil function '$s1M11goodClosureyyF'

    // opaqueWrite(_:), loc "s.swift":13:6, scope 5
    sil [_semantics "tarwin.context.any"] [ossa] @$s1M11opaqueWriteyyXEF : $@convention(thin) ($*@noescape @callee_guaranteed () -> ()) -> () {
    bb0(%0 : $*@noescape @callee_guaranteed () -> ()):
      %1 = tuple (), loc "s.swift":14:1, scope 5
      return %1, loc "s.swift":14:1, scope 5
    } // end sil function '$s1M11opaqueWriteyyXEF'

    // caller(), loc "s.swift":16:6, scope 6
    sil hidden [ossa] @$s1M6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "s.swift":17:7, scope 6
      %1 = function_ref @$s1M10badClosureyyF : $@convention(thin) () -> (), loc "s.swift":17:24, scope 6
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "s.swift":17:24, scope 6
      store %2 to %0 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":17:7, scope 6
      %3 = function_ref @$s1M11opaqueWriteyyXEF : $@convention(thin) ($*@noescape @callee_guaranteed () -> ()) -> (), loc "s.swift":18:3, scope 6
      %4 = apply %3(%0) : $@convention(thin) ($*@noescape @callee_guaranteed () -> ()) -> (), loc "s.swift":18:3, scope 6
      %5 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "s.swift":19:24, scope 6
      %6 = thin_to_thick_function %5 to $@noescape @callee_guaranteed () -> (), loc "s.swift":19:24, scope 6
      store %6 to %0 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":19:7, scope 6
      %7 = load %0 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":20:14, scope 6
      %8 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "s.swift":20:3, scope 6
      %9 = apply %8(%7) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "s.swift":20:3, scope 6
      dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":21:1, scope 6
      %90 = tuple (), loc "s.swift":22:1, scope 6
      return %90, loc "s.swift":22:1, scope 6
    } // end sil function '$s1M6calleryyF'
    """
  #expect(
    check(sil) == [
      "s.swift:20:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
      "s.swift:7:6: error: TARWIN-K0001: 'run(_:)' runs in @AnyContext but calls 'badClosure()', which is @Sleepable",
    ])
}

/// `store_borrow` returns the borrowed destination address and correct uses
/// of the storage go through it. That result is the same slot the store
/// wrote, not a fresh opaque address.
@Test func storeBorrowResultAliasesBorrowedStorageProvenance() {
  let sil = closureMemoryModule(file: "b.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "b.swift":12:7, scope 4
    %1 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "b.swift":12:24, scope 4
    %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "b.swift":12:24, scope 4
    %3 = store_borrow %2 to %0 : $*@noescape @callee_guaranteed () -> (), loc "b.swift":12:7, scope 4
    %4 = load %3 : $*@noescape @callee_guaranteed () -> (), loc "b.swift":13:14, scope 4
    %5 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "b.swift":13:3, scope 4
    %6 = apply %5(%4) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "b.swift":13:3, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "b.swift":14:1, scope 4
  """)
  #expect(
    check(sil) == [
      "b.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// An unpaired access begins the same address projection as `begin_access`;
/// its extra scratch-buffer operand is access bookkeeping, not a second base
/// the target projection may belong to.
@Test func beginUnpairedAccessAliasesTargetStorageProvenance() {
  let sil = closureMemoryModule(file: "u.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "u.swift":12:7, scope 4
    %1 = alloc_stack $Builtin.UnsafeValueBuffer, loc "u.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "u.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "u.swift":12:24, scope 4
    store %3 to %0 : $*@noescape @callee_guaranteed () -> (), loc "u.swift":12:7, scope 4
    %5 = begin_unpaired_access [read] [static] %0 : $*@noescape @callee_guaranteed () -> (), %1 : $*Builtin.UnsafeValueBuffer, loc "u.swift":13:14, scope 4
    %6 = load %5 : $*@noescape @callee_guaranteed () -> (), loc "u.swift":13:14, scope 4
    %7 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "u.swift":13:3, scope 4
    %8 = apply %7(%6) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "u.swift":13:3, scope 4
    end_unpaired_access [static] %1 : $*Builtin.UnsafeValueBuffer, loc "u.swift":14:1, scope 4
    dealloc_stack %1 : $*Builtin.UnsafeValueBuffer, loc "u.swift":14:1, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "u.swift":14:1, scope 4
  """)
  #expect(
    check(sil) == [
      "u.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// `drop_deinit` of an address is an identity projection: it suppresses the
/// aggregate deinitializer while keeping the fields readable. The projected
/// address therefore carries the same local-memory provenance.
@Test func dropDeinitAddressAliasesStorageProvenance() {
  let sil = closureMemoryModule(file: "d.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "d.swift":12:7, scope 4
    %1 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "d.swift":12:24, scope 4
    %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "d.swift":12:24, scope 4
    store %2 to %0 : $*@noescape @callee_guaranteed () -> (), loc "d.swift":12:7, scope 4
    %3 = drop_deinit %0 : $*@noescape @callee_guaranteed () -> (), loc "d.swift":13:7, scope 4
    %4 = load %3 : $*@noescape @callee_guaranteed () -> (), loc "d.swift":13:14, scope 4
    %5 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "d.swift":13:3, scope 4
    %6 = apply %5(%4) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "d.swift":13:3, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "d.swift":14:1, scope 4
  """)
  #expect(
    check(sil) == [
      "d.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// `explicit_copy_addr` differs from `copy_addr` only in ownership checking
/// for move-only values. It copies the same provenance-bearing bytes from
/// one local cell to another.
@Test func explicitCopyAddressCopiesStorageProvenance() {
  let sil = closureMemoryModule(file: "c.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "c.swift":12:7, scope 4
    %1 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "c.swift":13:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "c.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "c.swift":12:24, scope 4
    store %3 to %0 : $*@noescape @callee_guaranteed () -> (), loc "c.swift":12:7, scope 4
    explicit_copy_addr %0 to [init] %1 : $*@noescape @callee_guaranteed () -> (), loc "c.swift":13:7, scope 4
    %4 = load %1 : $*@noescape @callee_guaranteed () -> (), loc "c.swift":14:14, scope 4
    %5 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "c.swift":14:3, scope 4
    %6 = apply %5(%4) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "c.swift":14:3, scope 4
    dealloc_stack %1 : $*@noescape @callee_guaranteed () -> (), loc "c.swift":15:1, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "c.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "c.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// A taking address copy moves the source bytes. The destination keeps exact
/// provenance, while a later load through the source address is uninitialized
/// evidence and must fail closed rather than reuse the moved value.
@Test func takingCopyAddressMovesStorageProvenance() {
  let sil = closureMemoryModule(file: "t.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "t.swift":12:7, scope 4
    %1 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "t.swift":13:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "t.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "t.swift":12:24, scope 4
    store %3 to %0 : $*@noescape @callee_guaranteed () -> (), loc "t.swift":12:7, scope 4
    copy_addr [take] %0 to [init] %1 : $*@noescape @callee_guaranteed () -> (), loc "t.swift":13:7, scope 4
    %4 = load %0 : $*@noescape @callee_guaranteed () -> (), loc "t.swift":14:14, scope 4
    %5 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "t.swift":14:3, scope 4
    %6 = apply %5(%4) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "t.swift":14:3, scope 4
    dealloc_stack %1 : $*@noescape @callee_guaranteed () -> (), loc "t.swift":15:1, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "t.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "t.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable",
      "t.swift:14:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
    ])
}

/// A block parameter whose every address argument is the same local slot is
/// still that slot. Address identity is exact only because the alternatives
/// agree; the load through the parameter therefore keeps the closure written
/// before the branch instead of becoming shapeless memory.
@Test func branchParameterWithOneExactMemorySlotKeepsStoredClosureProvenance() {
  let sil = closureMemoryModule(file: "bp.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "bp.swift":12:7, scope 4
    %1 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "bp.swift":12:24, scope 4
    %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "bp.swift":12:24, scope 4
    store %2 to %0 : $*@noescape @callee_guaranteed () -> (), loc "bp.swift":12:7, scope 4
    %20 = integer_literal $Builtin.Int1, 0, loc "bp.swift":13:9, scope 4
    cond_br %20, bb1, bb2, loc "bp.swift":13:3, scope 4
  bb1:
    br bb3(%0 : $*@noescape @callee_guaranteed () -> ()), loc "bp.swift":14:5, scope 4
  bb2:
    br bb3(%0 : $*@noescape @callee_guaranteed () -> ()), loc "bp.swift":15:5, scope 4
  bb3(%4 : $*@noescape @callee_guaranteed () -> ()):
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "bp.swift":16:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "bp.swift":16:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "bp.swift":16:3, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "bp.swift":17:1, scope 4
  """, secondIsAnyContext: false)
  #expect(
    check(sil) == [
      "bp.swift:7:6: error: TARWIN-K0001: 'run(_:)' runs in @AnyContext but calls 'second()', which is @Sleepable"
    ])
}

/// Distinct address alternatives cannot be represented as one exact cell.
/// Choosing either side would invent writes on the other, so the parameter is
/// opaque memory even when both cells happen to contain the same closure.
@Test func branchParameterWithDistinctMemorySlotsFailsClosed() {
  let sil = closureMemoryModule(file: "bd.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "bd.swift":12:7, scope 4
    %1 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "bd.swift":13:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "bd.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "bd.swift":12:24, scope 4
    store %3 to %0 : $*@noescape @callee_guaranteed () -> (), loc "bd.swift":12:7, scope 4
    store %3 to %1 : $*@noescape @callee_guaranteed () -> (), loc "bd.swift":13:7, scope 4
    %20 = integer_literal $Builtin.Int1, 0, loc "bd.swift":14:9, scope 4
    cond_br %20, bb1, bb2, loc "bd.swift":14:3, scope 4
  bb1:
    br bb3(%0 : $*@noescape @callee_guaranteed () -> ()), loc "bd.swift":15:5, scope 4
  bb2:
    br bb3(%1 : $*@noescape @callee_guaranteed () -> ()), loc "bd.swift":16:5, scope 4
  bb3(%4 : $*@noescape @callee_guaranteed () -> ()):
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "bd.swift":17:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "bd.swift":17:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "bd.swift":17:3, scope 4
    dealloc_stack %1 : $*@noescape @callee_guaranteed () -> (), loc "bd.swift":18:1, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "bd.swift":18:1, scope 4
  """, secondIsAnyContext: false)
  #expect(
    check(sil) == [
      "bd.swift:17:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'"
    ])
}

/// A `load_borrow` value hint is a SIL guarantee that the memory contains
/// exactly that SSA value. It restores exact closure provenance even when an
/// opaque use of the address rightly made the memory dataflow unknown.
@Test func loadBorrowValueHintRestoresClosureProvenance() {
  let sil = closureMemoryModule(file: "v.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "v.swift":12:7, scope 4
    %1 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "v.swift":12:24, scope 4
    %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "v.swift":12:24, scope 4
    store %2 to %0 : $*@noescape @callee_guaranteed () -> (), loc "v.swift":12:7, scope 4
    %3 = function_ref @$s1M11opaqueWriteyyxXEF : $@convention(thin) ($*@noescape @callee_guaranteed () -> ()) -> (), loc "v.swift":13:3, scope 4
    %4 = apply %3(%0) : $@convention(thin) ($*@noescape @callee_guaranteed () -> ()) -> (), loc "v.swift":13:3, scope 4
    %5 = load_borrow %0 : $*@noescape @callee_guaranteed () -> (), value_hint %2 : $@noescape @callee_guaranteed () -> (), loc "v.swift":14:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "v.swift":14:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "v.swift":14:3, scope 4
    end_borrow %5 : $@noescape @callee_guaranteed () -> (), loc "v.swift":14:20, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "v.swift":15:1, scope 4
  """, extraDeclarations: """
  // opaqueWrite(_:), loc "v.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11opaqueWriteyyxXEF : $@convention(thin) ($*@noescape @callee_guaranteed () -> ()) -> () {
  bb0(%0 : $*@noescape @callee_guaranteed () -> ()):
    %1 = tuple (), loc "v.swift":23:1, scope 8
    return %1, loc "v.swift":23:1, scope 8
  } // end sil function '$s1M11opaqueWriteyyxXEF'
  """)
  #expect(
    check(sil) == [
      "v.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// `tuple_addr_constructor` is the address-only form of positional tuple
/// construction. When the printed type is flat, its operands are the exact
/// elements of the memory aggregate rather than an opaque write.
@Test func tupleAddressConstructorStoresClosureElementProvenance() {
  let sil = closureMemoryModule(file: "a.swift", callerBody: """
    %0 = alloc_stack $(@noescape @callee_guaranteed () -> (), Builtin.Int64), loc "a.swift":12:7, scope 4
    %1 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "a.swift":12:24, scope 4
    %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "a.swift":12:24, scope 4
    %3 = integer_literal $Builtin.Int64, 1, loc "a.swift":12:38, scope 4
    tuple_addr_constructor [init] %0 : $*(@noescape @callee_guaranteed () -> (), Builtin.Int64) with (%2 : $@noescape @callee_guaranteed () -> (), %3 : $Builtin.Int64), loc "a.swift":12:7, scope 4
    %4 = tuple_element_addr %0 : $*(@noescape @callee_guaranteed () -> (), Builtin.Int64), 0, loc "a.swift":13:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "a.swift":13:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "a.swift":13:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "a.swift":13:3, scope 4
    dealloc_stack %0 : $*(@noescape @callee_guaranteed () -> (), Builtin.Int64), loc "a.swift":14:1, scope 4
  """)
  #expect(
    check(sil) == [
      "a.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// An opaque tuple returned on one control-flow arm may be the value at a
/// join, but it is not proof that the exactly constructed tuple from the other
/// arm is gone. The opaque alternative has the same tuple type and therefore
/// the same positional shape; merging it shapelessly must not drop the exact
/// closure element from the closed-world alternatives.
@Test func opaqueTupleAlternativeKeepsExactElementProvenance() {
  let sil = closureMemoryModule(file: "q.swift", callerBody: """
    %20 = integer_literal $Builtin.Int1, 0, loc "q.swift":12:9, scope 4
    cond_br %20, bb1, bb2, loc "q.swift":12:3, scope 4
  bb1:
    %1 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "q.swift":13:24, scope 4
    %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "q.swift":13:24, scope 4
    %3 = integer_literal $Builtin.Int64, 1, loc "q.swift":13:38, scope 4
    %4 = tuple (%2, %3) : ($@noescape @callee_guaranteed () -> (), Builtin.Int64), loc "q.swift":13:7, scope 4
    br bb3(%4 : $(@noescape @callee_guaranteed () -> (), Builtin.Int64)), loc "q.swift":13:3, scope 4
  bb2:
    %5 = function_ref @$s1M11opaqueTupleyyXEtSjyF : $@convention(thin) () -> (@noescape @callee_guaranteed () -> (), Builtin.Int64), loc "q.swift":14:14, scope 4
    %6 = apply %5() : $@convention(thin) () -> (@noescape @callee_guaranteed () -> (), Builtin.Int64), loc "q.swift":14:14, scope 4
    br bb3(%6 : $(@noescape @callee_guaranteed () -> (), Builtin.Int64)), loc "q.swift":14:3, scope 4
  bb3(%7 : $(@noescape @callee_guaranteed () -> (), Builtin.Int64)):
    %8 = tuple_extract %7, 0, loc "q.swift":15:14, scope 4
    %9 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "q.swift":15:3, scope 4
    %10 = apply %9(%8) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "q.swift":15:3, scope 4
  """, extraDeclarations: """
  // goodClosure(), loc "q.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "q.swift":22:24, scope 8
    return %0, loc "q.swift":22:24, scope 8
  } // end sil function '$s1M11goodClosureyyF'

  // opaqueTuple(), loc "q.swift":24:6, scope 9
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11opaqueTupleyyXEtSjyF : $@convention(thin) () -> (@noescape @callee_guaranteed () -> (), Builtin.Int64) {
  bb0:
    %0 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "q.swift":25:10, scope 9
    %1 = thin_to_thick_function %0 to $@noescape @callee_guaranteed () -> (), loc "q.swift":25:10, scope 9
    %2 = integer_literal $Builtin.Int64, 1, loc "q.swift":25:24, scope 9
    %3 = tuple (%1, %2) : ($@noescape @callee_guaranteed () -> (), Builtin.Int64), loc "q.swift":25:3, scope 9
    return %3 : $(@noescape @callee_guaranteed () -> (), Builtin.Int64), loc "q.swift":25:3, scope 9
  } // end sil function '$s1M11opaqueTupleyyXEtSjyF'
  """, secondIsAnyContext: false)
  #expect(
    check(sil) == [
      "q.swift:15:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
      "q.swift:7:6: error: TARWIN-K0001: 'run(_:)' runs in @AnyContext but calls 'second()', which is @Sleepable",
    ])
}

/// Switching an enum in memory is a read of the tag, not a write through the
/// enum address. Across that terminator the borrowed payload projection still
/// denotes the exact payload cell the in-place enum construction wrote.
@Test func switchEnumAddressPreservesBorrowedPayloadProvenance() {
  let sil = closureMemoryModule(file: "e.swift", callerBody: """
    %0 = alloc_stack $E, loc "e.swift":12:7, scope 4
    %1 = alloc_stack $E, loc "e.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "e.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "e.swift":12:24, scope 4
    %4 = init_enum_data_addr %0 : $*E, #E.some!enumelt, loc "e.swift":12:7, scope 4
    store %3 to %4 : $*@noescape @callee_guaranteed () -> (), loc "e.swift":12:7, scope 4
    inject_enum_addr %0 : $*E, #E.some!enumelt, loc "e.swift":12:7, scope 4
    switch_enum_addr %0 : $*E, case #E.some!enumelt: bb1, default bb2, loc "e.swift":13:3, scope 4
  bb1:
    %10 = unchecked_borrow_enum_data_addr %0 : $*E, #E.some!enumelt in %1, loc "e.swift":14:7, scope 4
    %11 = load %10 : $*@noescape @callee_guaranteed () -> (), loc "e.swift":14:14, scope 4
    %12 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "e.swift":14:3, scope 4
    %13 = apply %12(%11) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "e.swift":14:3, scope 4
    br bb3, loc "e.swift":15:1, scope 4
  bb2:
    br bb3, loc "e.swift":15:1, scope 4
  bb3:
    dealloc_stack %1 : $*E, loc "e.swift":15:1, scope 4
    dealloc_stack %0 : $*E, loc "e.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "e.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// An opaque existential container stores its concrete value in one exact
/// payload cell. Preparing and opening that container are projections of the
/// cell, so a closure written between them remains visible to the proof.
@Test func existentialAddressContainerPreservesPayloadProvenance() {
  let sil = closureMemoryModule(file: "x.swift", callerBody: """
    %0 = alloc_stack $any P, loc "x.swift":12:7, scope 4
    %1 = init_existential_addr %0, $@noescape @callee_guaranteed () -> (), loc "x.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "x.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "x.swift":12:24, scope 4
    store %3 to %1 : $*@noescape @callee_guaranteed () -> (), loc "x.swift":12:7, scope 4
    %4 = open_existential_addr immutable_access %0 to $*@opened P, loc "x.swift":13:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "x.swift":13:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "x.swift":13:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "x.swift":13:3, scope 4
    destroy_addr %0 : $*any P, loc "x.swift":14:1, scope 4
    dealloc_stack %0 : $*any P, loc "x.swift":14:1, scope 4
  """)
  #expect(
    check(sil) == [
      "x.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// Re-preparing existential payload storage on only one control-flow arm is
/// destruction on that arm, not proof that the first payload is gone on the
/// bypassing arm. The replacement therefore merges with the earlier concrete
/// closure instead of laundering the existential payload.
@Test func conditionalExistentialReinitializationKeepsEarlierPayloadProvenance() {
  let sil = closureMemoryModule(file: "y.swift", callerBody: """
    %0 = alloc_stack $any P, loc "y.swift":12:7, scope 4
    %1 = init_existential_addr %0, $@noescape @callee_guaranteed () -> (), loc "y.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "y.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "y.swift":12:24, scope 4
    store %3 to %1 : $*@noescape @callee_guaranteed () -> (), loc "y.swift":12:7, scope 4
    %20 = integer_literal $Builtin.Int1, 0, loc "y.swift":13:9, scope 4
    cond_br %20, bb1, bb2, loc "y.swift":13:3, scope 4
  bb1:
    %4 = init_existential_addr %0, $@noescape @callee_guaranteed () -> (), loc "y.swift":14:5, scope 4
    %5 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "y.swift":14:24, scope 4
    %6 = thin_to_thick_function %5 to $@noescape @callee_guaranteed () -> (), loc "y.swift":14:24, scope 4
    store %6 to %4 : $*@noescape @callee_guaranteed () -> (), loc "y.swift":14:5, scope 4
    br bb2, loc "y.swift":15:3, scope 4
  bb2:
    %7 = open_existential_addr immutable_access %0 to $*@opened P, loc "y.swift":16:14, scope 4
    %8 = load %7 : $*@noescape @callee_guaranteed () -> (), loc "y.swift":16:14, scope 4
    %9 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "y.swift":16:3, scope 4
    %10 = apply %9(%8) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "y.swift":16:3, scope 4
    destroy_addr %0 : $*any P, loc "y.swift":17:1, scope 4
    dealloc_stack %0 : $*any P, loc "y.swift":17:1, scope 4
  """, extraDeclarations: """
  // goodClosure(), loc "y.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "y.swift":23:1, scope 8
    return %0, loc "y.swift":23:1, scope 8
  } // end sil function '$s1M11goodClosureyyF'
  """, secondIsAnyContext: false)
  #expect(
    check(sil) == [
      "y.swift:16:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
      "y.swift:7:6: error: TARWIN-K0001: 'run(_:)' runs in @AnyContext but calls 'second()', which is @Sleepable",
    ])
}

/// `Builtin.Borrow` formation and dereference are lifetime projections of
/// their target, in value form and address form alike. They do not erase the
/// target's SSA provenance or local-memory slot.
@Test func borrowProjectionsPreserveValueAndAddressProvenance() {
  let sil = closureMemoryModule(file: "r.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "r.swift":12:7, scope 4
    %1 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "r.swift":12:24, scope 4
    %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "r.swift":12:24, scope 4
    %3 = make_borrow %2 : $@noescape @callee_guaranteed () -> (), loc "r.swift":12:30, scope 4
    %4 = dereference_borrow %3 : $Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "r.swift":12:32, scope 4
    %5 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "r.swift":12:3, scope 4
    %6 = apply %5(%4) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "r.swift":12:3, scope 4
    store %2 to %0 : $*@noescape @callee_guaranteed () -> (), loc "r.swift":13:7, scope 4
    %7 = make_addr_borrow %0 : $*@noescape @callee_guaranteed () -> (), loc "r.swift":13:12, scope 4
    %8 = dereference_addr_borrow %7 : $Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "r.swift":13:14, scope 4
    %9 = load %8 : $*@noescape @callee_guaranteed () -> (), loc "r.swift":14:14, scope 4
    %10 = apply %5(%9) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "r.swift":14:3, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "r.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "r.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// A literal builtin index into contiguous storage is exact layout evidence:
/// the same indexed address on the store and load sides names the same child
/// slot rather than dynamically opaque whole-object memory.
@Test func literalIndexAddressPreservesStoredClosureProvenance() {
  let sil = closureMemoryModule(file: "i.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "i.swift":12:7, scope 4
    %1 = integer_literal $Builtin.Int64, 0, loc "i.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "i.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "i.swift":12:24, scope 4
    %4 = index_addr %0 : $*@noescape @callee_guaranteed () -> (), %1 : $Builtin.Int64, loc "i.swift":12:7, scope 4
    store %3 to %4 : $*@noescape @callee_guaranteed () -> (), loc "i.swift":12:7, scope 4
    %5 = index_addr %0 : $*@noescape @callee_guaranteed () -> (), %1 : $Builtin.Int64, loc "i.swift":13:14, scope 4
    %6 = load %5 : $*@noescape @callee_guaranteed () -> (), loc "i.swift":13:14, scope 4
    %7 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "i.swift":13:3, scope 4
    %8 = apply %7(%6) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "i.swift":13:3, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "i.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "i.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// A scalar pack index is exact layout evidence: setting and getting the
/// same component of local pack storage is a store and load of one child
/// slot, not an opaque whole-pack operation.
@Test func scalarPackElementPreservesStoredClosureProvenance() {
  let sil = closureMemoryModule(file: "p.swift", callerBody: """
    %0 = alloc_pack $Pack{@noescape @callee_guaranteed () -> ()}, loc "p.swift":12:7, scope 4
    %1 = scalar_pack_index 0 of $Pack{@noescape @callee_guaranteed () -> ()}, loc "p.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "p.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "p.swift":12:24, scope 4
    %8 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "p.swift":12:8, scope 4
    store %3 to %8 : $*@noescape @callee_guaranteed () -> (), loc "p.swift":12:8, scope 4
    pack_element_set %8 : $*@noescape @callee_guaranteed () -> () into %1 of %0 : $*Pack{@noescape @callee_guaranteed () -> ()}, loc "p.swift":12:7, scope 4
    %4 = pack_element_get %1 of %0 : $*Pack{@noescape @callee_guaranteed () -> ()} as $*@noescape @callee_guaranteed () -> (), loc "p.swift":13:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "p.swift":13:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "p.swift":13:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "p.swift":13:3, scope 4
    dealloc_stack %8 : $*@noescape @callee_guaranteed () -> (), loc "p.swift":15:1, scope 4
    dealloc_pack %0 : $*Pack{@noescape @callee_guaranteed () -> ()}, loc "p.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "p.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// A pack-slice index is exact when its static start and exact nested index
/// sum to one component. The projection remains positional across the extra
/// indexing instruction instead of becoming a dynamically opaque pack access.
@Test func exactPackPackIndexPreservesStoredClosureProvenance() {
  let closureType = "@noescape @callee_guaranteed () -> ()"
  let packType = "Pack{\(closureType), \(closureType)}"
  let sil = closureMemoryModule(file: "pp.swift", callerBody: """
    %0 = alloc_pack $\(packType), loc "pp.swift":12:7, scope 4
    %20 = scalar_pack_index 0 of $Pack{\(closureType)}, loc "pp.swift":12:8, scope 4
    %1 = pack_pack_index 1, %20 of $\(packType), loc "pp.swift":12:9, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "pp.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "pp.swift":12:24, scope 4
    %8 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "pp.swift":12:8, scope 4
    store %3 to %8 : $*@noescape @callee_guaranteed () -> (), loc "pp.swift":12:8, scope 4
    pack_element_set %8 : $*@noescape @callee_guaranteed () -> () into %1 of %0 : $*\(packType), loc "pp.swift":12:7, scope 4
    %21 = scalar_pack_index 1 of $\(packType), loc "pp.swift":13:8, scope 4
    %4 = pack_element_get %21 of %0 : $*\(packType) as $*@noescape @callee_guaranteed () -> (), loc "pp.swift":13:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "pp.swift":13:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "pp.swift":13:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "pp.swift":13:3, scope 4
    dealloc_stack %8 : $*@noescape @callee_guaranteed () -> (), loc "pp.swift":15:1, scope 4
    dealloc_pack %0 : $*\(packType), loc "pp.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "pp.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// A dynamic pack index over a compile-time exact operand is the one static
/// component that operand names. The projection chain stays positional
/// through it exactly as through a spelled scalar index, while a different
/// exact operand on the read side correctly fails to rejoin the provenance.
@Test func exactDynamicPackIndexPreservesStoredClosureProvenance() {
  let closureType = "@noescape @callee_guaranteed () -> ()"
  let packType = "Pack{\(closureType), \(closureType)}"
  let sil = closureMemoryModule(file: "pd.swift", callerBody: """
    %0 = alloc_pack $\(packType), loc "pd.swift":12:7, scope 4
    %20 = integer_literal $Builtin.Word, 1, loc "pd.swift":12:8, scope 4
    %1 = dynamic_pack_index %20 of $\(packType), loc "pd.swift":12:9, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "pd.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "pd.swift":12:24, scope 4
    %8 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "pd.swift":12:8, scope 4
    store %3 to %8 : $*@noescape @callee_guaranteed () -> (), loc "pd.swift":12:8, scope 4
    pack_element_set %8 : $*@noescape @callee_guaranteed () -> () into %1 of %0 : $*\(packType), loc "pd.swift":12:7, scope 4
    %21 = integer_literal $Builtin.Word, 1, loc "pd.swift":13:8, scope 4
    %9 = dynamic_pack_index %21 of $\(packType), loc "pd.swift":13:9, scope 4
    %4 = pack_element_get %9 of %0 : $*\(packType) as $*@noescape @callee_guaranteed () -> (), loc "pd.swift":13:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "pd.swift":13:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "pd.swift":13:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "pd.swift":13:3, scope 4
    dealloc_stack %8 : $*@noescape @callee_guaranteed () -> (), loc "pd.swift":15:1, scope 4
    dealloc_pack %0 : $*\(packType), loc "pd.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "pd.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])

  // The same shape with the read selecting a different exact component is
  // not a coincidence of positions: component 0 was never written, so the
  // closure context cannot be proven at the application.
  let mismatched = closureMemoryModule(file: "pd.swift", callerBody: """
    %0 = alloc_pack $\(packType), loc "pd.swift":12:7, scope 4
    %20 = integer_literal $Builtin.Word, 1, loc "pd.swift":12:8, scope 4
    %1 = dynamic_pack_index %20 of $\(packType), loc "pd.swift":12:9, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "pd.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "pd.swift":12:24, scope 4
    %8 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "pd.swift":12:8, scope 4
    store %3 to %8 : $*@noescape @callee_guaranteed () -> (), loc "pd.swift":12:8, scope 4
    pack_element_set %8 : $*@noescape @callee_guaranteed () -> () into %1 of %0 : $*\(packType), loc "pd.swift":12:7, scope 4
    %21 = integer_literal $Builtin.Word, 0, loc "pd.swift":13:8, scope 4
    %9 = dynamic_pack_index %21 of $\(packType), loc "pd.swift":13:9, scope 4
    %4 = pack_element_get %9 of %0 : $*\(packType) as $*@noescape @callee_guaranteed () -> (), loc "pd.swift":13:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "pd.swift":13:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "pd.swift":13:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "pd.swift":13:3, scope 4
    dealloc_stack %8 : $*@noescape @callee_guaranteed () -> (), loc "pd.swift":15:1, scope 4
    dealloc_pack %0 : $*\(packType), loc "pd.swift":15:1, scope 4
  """)
  #expect(
    check(mismatched) == [
      "pd.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable",
      "pd.swift:13:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
    ])
}

/// A dynamic pack index likewise is not the pack root. The write may overlap
/// any component and the read may select a different one, so exact closure
/// provenance cannot cross between two dynamic projections even though both
/// use the same pack allocation.
@Test func dynamicPackElementDoesNotLaunderStoredClosureProvenance() {
  let sil = closureMemoryModule(file: "dp.swift", callerBody: """
    %0 = alloc_pack $Pack{@noescape @callee_guaranteed () -> ()}, loc "dp.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "dp.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "dp.swift":12:24, scope 4
    %8 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "dp.swift":12:8, scope 4
    store %3 to %8 : $*@noescape @callee_guaranteed () -> (), loc "dp.swift":12:8, scope 4
    %21 = integer_literal $Builtin.Word, 1, loc "dp.swift":12:34, scope 4
    %22 = select_value %20 : $Builtin.Word, case 0: %20, default %21 : $Builtin.Word, loc "dp.swift":12:38, scope 4
    %30 = dynamic_pack_index %22 of $Pack{@noescape @callee_guaranteed () -> ()}, loc "dp.swift":12:40, scope 4
    pack_element_set %8 : $*@noescape @callee_guaranteed () -> () into %30 of %0 : $*Pack{@noescape @callee_guaranteed () -> ()}, loc "dp.swift":12:7, scope 4
    %24 = integer_literal $Builtin.Word, 1, loc "dp.swift":13:34, scope 4
    %25 = select_value %20 : $Builtin.Word, case 0: %20, default %24 : $Builtin.Word, loc "dp.swift":13:38, scope 4
    %31 = dynamic_pack_index %25 of $Pack{@noescape @callee_guaranteed () -> ()}, loc "dp.swift":13:40, scope 4
    %4 = pack_element_get %31 of %0 : $*Pack{@noescape @callee_guaranteed () -> ()} as $*@noescape @callee_guaranteed () -> (), loc "dp.swift":13:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "dp.swift":13:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "dp.swift":14:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "dp.swift":14:3, scope 4
    dealloc_stack %8 : $*@noescape @callee_guaranteed () -> (), loc "dp.swift":15:1, scope 4
    dealloc_pack %0 : $*Pack{@noescape @callee_guaranteed () -> ()}, loc "dp.swift":15:1, scope 4
  """, callerScalarType: "Builtin.Word")
  #expect(
    check(sil) == [
      "dp.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable",
      "dp.swift:14:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
    ])
}

/// An address-valued select does not write through either alternative. When
/// every alternative is another spelling of the same local slot, the selected
/// result remains an exact alias of that slot; only distinct alternatives have
/// to fail closed because memory identity has no sound union approximation.
@Test func addressSelectOfSameLocalSlotPreservesStorageProvenance() {
  let sil = closureMemoryModule(file: "s.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "s.swift":12:7, scope 4
    %1 = alloc_stack $E, loc "s.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "s.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "s.swift":12:24, scope 4
    store %3 to %0 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":12:7, scope 4
    %4 = unchecked_addr_cast %0 to $*@noescape @callee_guaranteed () -> (), loc "s.swift":13:7, scope 4
    %5 = begin_access [read] [unknown] %0 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":13:7, scope 4
    %6 = select_enum_addr %1 : $*E, case #E.first!enumelt: %4, default %5 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":14:14, scope 4
    %7 = load %6 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":14:14, scope 4
    %8 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "s.swift":14:3, scope 4
    %9 = apply %8(%7) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "s.swift":14:3, scope 4
    end_access %5 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":15:1, scope 4
    dealloc_stack %1 : $*E, loc "s.swift":15:1, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "s.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "s.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// An address-valued enum select can still be exact when the enum tag in
/// memory is exact. Distinct address alternatives do not force the result to
/// unknown memory once the tag proves that only the good-closure slot can be
/// selected.
@Test func exactEnumAddressSelectPreservesOnlyTheSelectedStorage() {
  let sil = closureMemoryModule(file: "sa.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "sa.swift":12:7, scope 4
    %1 = alloc_stack $E, loc "sa.swift":12:7, scope 4
    %10 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "sa.swift":12:8, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "sa.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "sa.swift":12:24, scope 4
    store %3 to %0 : $*@noescape @callee_guaranteed () -> (), loc "sa.swift":12:7, scope 4
    %11 = function_ref @$s1M11goodClosureyyF : $@convention(thin) () -> (), loc "sa.swift":13:24, scope 4
    %12 = thin_to_thick_function %11 to $@noescape @callee_guaranteed () -> (), loc "sa.swift":13:24, scope 4
    store %12 to %10 : $*@noescape @callee_guaranteed () -> (), loc "sa.swift":13:7, scope 4
    %13 = init_enum_data_addr %1 : $*E, #E.first!enumelt, loc "sa.swift":14:7, scope 4
    store %12 to %13 : $*@noescape @callee_guaranteed () -> (), loc "sa.swift":14:7, scope 4
    inject_enum_addr %1 : $*E, #E.first!enumelt, loc "sa.swift":14:7, scope 4
    %14 = select_enum_addr %1 : $*E, case #E.first!enumelt: %10, default %0 : $*@noescape @callee_guaranteed () -> (), loc "sa.swift":15:14, scope 4
    %15 = load %14 : $*@noescape @callee_guaranteed () -> (), loc "sa.swift":15:14, scope 4
    %16 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "sa.swift":15:3, scope 4
    %17 = apply %16(%15) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "sa.swift":15:3, scope 4
    dealloc_stack %1 : $*E, loc "sa.swift":16:1, scope 4
    dealloc_stack %10 : $*@noescape @callee_guaranteed () -> (), loc "sa.swift":16:1, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "sa.swift":16:1, scope 4
  """, extraDeclarations: """
  // goodClosure(), loc "sa.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11goodClosureyyF : $@convention(thin) () -> () {
  bb0:
    %0 = tuple (), loc "sa.swift":23:1, scope 8
    return %0, loc "sa.swift":23:1, scope 8
  } // end sil function '$s1M11goodClosureyyF'
  """, secondIsAnyContext: false)
  #expect(check(sil).isEmpty)
}

/// The indirect form of a memory-resident `Builtin.Borrow` initializes the
/// borrow cell with one target address. Dereferencing that cell projects the
/// same local slot rather than an opaque address.
@Test func memoryResidentBorrowDereferenceRecoversTargetStorage() {
  let sil = closureMemoryModule(file: "m.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "m.swift":12:7, scope 4
    %1 = alloc_stack $Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "m.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "m.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "m.swift":12:24, scope 4
    store %3 to %0 : $*@noescape @callee_guaranteed () -> (), loc "m.swift":12:7, scope 4
    init_borrow_addr %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()> with %0 : $*@noescape @callee_guaranteed () -> (), loc "m.swift":13:7, scope 4
    %4 = dereference_borrow_addr %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "m.swift":14:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "m.swift":14:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "m.swift":14:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "m.swift":14:3, scope 4
    dealloc_stack %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "m.swift":15:1, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "m.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "m.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable"
    ])
}

/// Dynamic contiguous-storage indices are may-alias evidence, not exact
/// aliases of the allocation root. Even when two index computations have the
/// same shape, their distinct SSA values may name different elements at run
/// time; a closure written through one must not become the provenance of a
/// load through the other.
@Test func dynamicIndexAddressDoesNotLaunderStoredClosureProvenance() {
  let sil = closureMemoryModule(file: "dyn.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "dyn.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "dyn.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "dyn.swift":12:24, scope 4
    %21 = integer_literal $Builtin.Int64, 1, loc "dyn.swift":12:34, scope 4
    %22 = select_value %20 : $Builtin.Int64, case 0: %20, default %21 : $Builtin.Int64, loc "dyn.swift":12:38, scope 4
    %4 = index_addr %0 : $*@noescape @callee_guaranteed () -> (), %22 : $Builtin.Int64, loc "dyn.swift":12:7, scope 4
    store %3 to %4 : $*@noescape @callee_guaranteed () -> (), loc "dyn.swift":12:7, scope 4
    %24 = integer_literal $Builtin.Int64, 1, loc "dyn.swift":13:34, scope 4
    %25 = select_value %20 : $Builtin.Int64, case 0: %20, default %24 : $Builtin.Int64, loc "dyn.swift":13:38, scope 4
    %5 = index_addr %0 : $*@noescape @callee_guaranteed () -> (), %25 : $Builtin.Int64, loc "dyn.swift":13:14, scope 4
    %6 = load %5 : $*@noescape @callee_guaranteed () -> (), loc "dyn.swift":13:14, scope 4
    %7 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "dyn.swift":14:3, scope 4
    %8 = apply %7(%6) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "dyn.swift":14:3, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "dyn.swift":15:1, scope 4
  """, callerScalarType: "Builtin.Int64")
  #expect(
    check(sil) == [
      "dyn.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable",
      "dyn.swift:14:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
    ])
}

/// An integer literal outside the host layout-index range is not truncated
/// into a smaller exact position. The indexed projection remains dynamic
/// evidence, so the checker neither traps while parsing the literal nor
/// launder provenance through it.
@Test func outOfRangeIndexLiteralFailsClosedWithoutTruncation() {
  let sil = closureMemoryModule(file: "big.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "big.swift":12:7, scope 4
    %1 = integer_literal $Builtin.Int64, 9223372036854775808, loc "big.swift":12:30, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "big.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "big.swift":12:24, scope 4
    %4 = index_addr %0 : $*@noescape @callee_guaranteed () -> (), %1 : $Builtin.Int64, loc "big.swift":12:7, scope 4
    store %3 to %4 : $*@noescape @callee_guaranteed () -> (), loc "big.swift":12:7, scope 4
    %5 = index_addr %0 : $*@noescape @callee_guaranteed () -> (), %1 : $Builtin.Int64, loc "big.swift":13:14, scope 4
    %6 = load %5 : $*@noescape @callee_guaranteed () -> (), loc "big.swift":13:14, scope 4
    %7 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "big.swift":14:3, scope 4
    %8 = apply %7(%6) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "big.swift":14:3, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "big.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "big.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable",
      "big.swift:14:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
    ])
}

/// Two different targets written to one memory-resident borrow are not a
/// bounded union of addresses. Choosing either one would invent aliasing
/// evidence, so the conflicting cell dereferences as an opaque address.
@Test func conflictingMemoryResidentBorrowTargetsFailClosed() {
  let sil = closureMemoryModule(file: "cb.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "cb.swift":12:7, scope 4
    %1 = alloc_stack $Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "cb.swift":12:7, scope 4
    %8 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "cb.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "cb.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "cb.swift":12:24, scope 4
    store %3 to %0 : $*@noescape @callee_guaranteed () -> (), loc "cb.swift":12:7, scope 4
    init_borrow_addr %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()> with %0 : $*@noescape @callee_guaranteed () -> (), loc "cb.swift":13:7, scope 4
    init_borrow_addr %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()> with %8 : $*@noescape @callee_guaranteed () -> (), loc "cb.swift":13:8, scope 4
    %4 = dereference_borrow_addr %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "cb.swift":14:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "cb.swift":14:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "cb.swift":14:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "cb.swift":14:3, scope 4
    dealloc_stack %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "cb.swift":15:1, scope 4
    dealloc_stack %8 : $*@noescape @callee_guaranteed () -> (), loc "cb.swift":15:1, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "cb.swift":15:1, scope 4
  """)
  #expect(
    check(sil) == [
      "cb.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable",
      "cb.swift:14:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
    ])
}

/// A dynamically computed borrow target is not an exact target even when the
/// computation may sometimes select the same storage. Reinitializing the cell
/// with it must erase the older exact target rather than preserving or merging
/// incompatible address identities.
@Test func dynamicMemoryResidentBorrowTargetFailsClosed() {
  let sil = closureMemoryModule(file: "db.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "db.swift":12:7, scope 4
    %1 = alloc_stack $Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "db.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "db.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "db.swift":12:24, scope 4
    store %3 to %0 : $*@noescape @callee_guaranteed () -> (), loc "db.swift":12:7, scope 4
    init_borrow_addr %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()> with %0 : $*@noescape @callee_guaranteed () -> (), loc "db.swift":13:7, scope 4
    %21 = integer_literal $Builtin.Int64, 1, loc "db.swift":13:34, scope 4
    %22 = select_value %20 : $Builtin.Int64, case 0: %20, default %21 : $Builtin.Int64, loc "db.swift":13:38, scope 4
    %23 = index_addr %0 : $*@noescape @callee_guaranteed () -> (), %22 : $Builtin.Int64, loc "db.swift":13:40, scope 4
    init_borrow_addr %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()> with %23 : $*@noescape @callee_guaranteed () -> (), loc "db.swift":13:8, scope 4
    %4 = dereference_borrow_addr %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "db.swift":14:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "db.swift":14:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "db.swift":14:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "db.swift":14:3, scope 4
    dealloc_stack %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "db.swift":15:1, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "db.swift":15:1, scope 4
  """, callerScalarType: "Builtin.Int64")
  #expect(
    check(sil) == [
      "db.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable",
      "db.swift:14:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
    ])
}

/// Passing a memory-resident borrow cell to opaque code can reinitialize it.
/// The old target is not evidence after that escape, and because a later
/// explicit initialization may or may not dominate the dereference the cell
/// remains conflicted rather than optimistically recovering either target.
@Test func escapedMemoryResidentBorrowFailsClosed() {
  let sil = closureMemoryModule(file: "eb.swift", callerBody: """
    %0 = alloc_stack $@noescape @callee_guaranteed () -> (), loc "eb.swift":12:7, scope 4
    %1 = alloc_stack $Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "eb.swift":12:7, scope 4
    %2 = function_ref @$s1M6secondyyF : $@convention(thin) () -> (), loc "eb.swift":12:24, scope 4
    %3 = thin_to_thick_function %2 to $@noescape @callee_guaranteed () -> (), loc "eb.swift":12:24, scope 4
    store %3 to %0 : $*@noescape @callee_guaranteed () -> (), loc "eb.swift":12:7, scope 4
    init_borrow_addr %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()> with %0 : $*@noescape @callee_guaranteed () -> (), loc "eb.swift":13:7, scope 4
    %8 = function_ref @$s1M11opaqueWriteyyxXEF : $@convention(thin) ($*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>) -> (), loc "eb.swift":13:9, scope 4
    %9 = apply %8(%1) : $@convention(thin) ($*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>) -> (), loc "eb.swift":13:9, scope 4
    %4 = dereference_borrow_addr %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "eb.swift":14:14, scope 4
    %5 = load %4 : $*@noescape @callee_guaranteed () -> (), loc "eb.swift":14:14, scope 4
    %6 = function_ref @$s1M3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "eb.swift":14:3, scope 4
    %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "eb.swift":14:3, scope 4
    dealloc_stack %1 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>, loc "eb.swift":15:1, scope 4
    dealloc_stack %0 : $*@noescape @callee_guaranteed () -> (), loc "eb.swift":15:1, scope 4
  """, extraDeclarations: """
  // opaqueWrite(_:), loc "eb.swift":22:6, scope 8
  sil [_semantics "tarwin.context.any"] [ossa] @$s1M11opaqueWriteyyxXEF : $@convention(thin) ($*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>) -> () {
  bb0(%0 : $*Builtin.Borrow<@noescape @callee_guaranteed () -> ()>):
    %1 = tuple (), loc "eb.swift":23:1, scope 8
    return %1, loc "eb.swift":23:1, scope 8
  } // end sil function '$s1M11opaqueWriteyyxXEF'
  """)
  #expect(
    check(sil) == [
      "eb.swift:8:3: error: TARWIN-K0001: 'second()' runs in @AnyContext but calls 'sleeps()', which is @Sleepable",
      "eb.swift:14:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'",
    ])
}

/// The check is a build step of the whole kernel, so it must stay linear in
/// the program: a chain of 50,000 `@AnyContext` functions, each calling the
/// next, the last one calling sleeping code. Measured on the build machine
/// the larger run takes about six seconds in a debug build; the bound only refuses a superlinear change.
@Test func checkingScalesLinearly() {
  let clock = ContinuousClock()
  func seconds(_ count: Int) -> Double {
    var text = ""
    for index in 0..<count {
      text += function(index, calls: index + 1, semantics: "tarwin.context.any")
    }
    text += function(count, calls: nil)
    let elapsed = clock.measure {
      var program = SILProgram()
      program.add(sil: text)
      var checker = KernelContextChecker(program: program, modules: ["S"])
      let context = checker.contextDiagnostics()
      #expect(context.count == 1)
      #expect(context.first?.position?.line == count)
      #expect(checker.recursionDiagnostics().isEmpty)
      #expect(checker.floatingPointDiagnostics().isEmpty)
    }
    return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
  }
  let small = seconds(5_000)
  let large = seconds(50_000)
  print("kernel profile check: 5,000 functions \(small) s, 50,000 functions \(large) s")
  #expect(large < small * 30 + 1)
}

/// Diagnostics of an inherited-context body are accounted to every function
/// that reaches it, but accounting must not copy the whole downstream list
/// into every frame of the walk: a chain of nested closures each adding one
/// violation costs the chain depth once, not its square. Deep chains are the
/// shape reabstraction thunks and accessor nesting produce in real modules.
@Test func violationAccountingDoesNotCopyTheChainAtEveryFrame() {
  func sil(depth: Int) -> String {
    var text = "sil_stage raw\n\n"
    for index in 1...depth {
      text += """

        // sleeps\(index)(), loc "s.swift":\(index):1, scope \(index)
        sil [ossa] @$s1S6sleeps\(index)yyF : $@convention(thin) () -> () {
        bb0:
          %0 = tuple (), loc "s.swift":\(index):2, scope \(index)
          return %0 : $()
        } // end sil function '$s1S6sleeps\(index)yyF'

        // closure #\(index) in root(), loc "s.swift":\(index):3, scope \(index)
        sil [ossa] @$s1S4rootyyFclosure\(index) : $@convention(thin) () -> () {
        bb0:
          %0 = function_ref @$s1S6sleeps\(index)yyF : $@convention(thin) () -> (), loc "s.swift":\(index):4, scope \(index)
          %1 = apply %0() : $@convention(thin) () -> (), loc "s.swift":\(index):4, scope \(index)

        """
      if index < depth {
        text += """
            %2 = function_ref @$s1S4rootyyFclosure\(index + 1) : $@convention(thin) () -> (), loc "s.swift":\(index):5, scope \(index)

          """
      }
      text += """
          %9 = tuple (), loc "s.swift":\(index):6, scope \(index)
          return %9 : $()
        } // end sil function '$s1S4rootyyFclosure\(index)'


        """
    }
    text += """

      // root(), loc "s.swift":1:1, scope 999
      sil [_semantics "tarwin.context.any"] [ossa] @$s1S4rootyyF : $@convention(thin) () -> () {
      bb0:
        %0 = function_ref @$s1S4rootyyFclosure1 : $@convention(thin) () -> (), loc "s.swift":1:2, scope 999
        %9 = tuple (), loc "s.swift":1:3, scope 999
        return %9 : $()
      } // end sil function '$s1S4rootyyF'
      """
    return text
  }
  let clock = ContinuousClock()
  func seconds(depth: Int) -> (Double, Int) {
    var program = SILProgram()
    program.add(sil: sil(depth: depth))
    var checker = KernelContextChecker(program: program, modules: ["S"])
    var count = 0
    let elapsed = clock.measure {
      count = checker.contextDiagnostics().count
    }
    return (
      Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18, count
    )
  }
  let small = seconds(depth: 256)
  let large = seconds(depth: 1024)
  // Every frame contributes exactly one violation of its own.
  #expect(small.1 == 256)
  #expect(large.1 == 1024)
  print("violation accounting: \(small.0) s at depth 256, \(large.0) s at depth 1024")
  // Copying the downstream list into every frame is quadratic in depth: four
  // times the depth would cost sixteen times the time. Honest accounting is
  // linear in the diagnostics it emits.
  #expect(large.0 < small.0 * 8 + 0.5)
}

/// Control-flow bracket validation is linear in the CFG the compiler
/// printed, not in the number of times a loop might execute. The generated
/// chain is deliberately printed opposite control-flow order and includes
/// cyclic edges, so a whole-graph pass that merely hopes print order will
/// propagate facts becomes quadratic while the block worklist stays linear.
@Test func floatingPointBracketControlFlowCostFollowsGraphSize() {
  func sil(blocks: Int) -> String {
    var body = """
      bb0:
        %10 = function_ref @$s1F4saveyyF : $@convention(thin) () -> (), loc "scale.swift":2:3, scope 2
        %11 = apply %10() : $@convention(thin) () -> (), loc "scale.swift":2:3, scope 2
        br bb1, loc "scale.swift":2:4, scope 2

      """
    for index in stride(from: blocks - 1, through: 1, by: -1) {
      body += """
        bb\(index):
          %\(20 + index) = float_literal $Builtin.FPIEEE64, 0x3FE0000000000000, loc "scale.swift":3:\(index), scope 2

        """
      if index % 7 == 0 {
        // A restore-free cycle that remains inside the bracket. Printing the
        // blocks backwards makes forward control flow arrive after the target
        // has already had its place in a naive whole-graph iteration order.
        body += """
            cond_br %1, bb\(index + 1), bb\(index), loc "scale.swift":4:\(index), scope 2

          """
      } else {
        body += """
            br bb\(index + 1), loc "scale.swift":4:\(index), scope 2

          """
      }
    }
    body += """
      bb\(blocks):
        %1000 = function_ref @$s1F7restoreyyF : $@convention(thin) () -> (), loc "scale.swift":5:3, scope 2
        %1001 = apply %1000() : $@convention(thin) () -> (), loc "scale.swift":5:3, scope 2
        %1002 = tuple (), loc "scale.swift":6:1, scope 2
        return %1002, loc "scale.swift":6:1, scope 2
      """
    return """
      sil_stage raw

      // save(), loc "scale.swift":1:6, scope 1
      sil [_semantics "tarwin.floatingpoint.save"] [ossa] @$s1F4saveyyF : $@convention(thin) () -> () {
      bb0:
        %0 = tuple (), loc "scale.swift":1:20, scope 1
        return %0, loc "scale.swift":1:20, scope 1
      } // end sil function '$s1F4saveyyF'

      // restore(), loc "scale.swift":1:6, scope 1
      sil [_semantics "tarwin.floatingpoint.restore"] [ossa] @$s1F7restoreyyF : $@convention(thin) () -> () {
      bb0:
        %0 = tuple (), loc "scale.swift":1:20, scope 1
        return %0, loc "scale.swift":1:20, scope 1
      } // end sil function '$s1F7restoreyyF'

      // bracketed(), loc "scale.swift":2:6, scope 2
      sil [_semantics "tarwin.floatingpoint"] [ossa] @$s1F9bracketedyyF : $@convention(thin) () -> () {
      \(body)
      } // end sil function '$s1F9bracketedyyF'
      """
  }

  let clock = ContinuousClock()
  func seconds(blocks: Int) -> (Double, Int) {
    var program = SILProgram()
    program.add(sil: sil(blocks: blocks))
    var count = -1
    let elapsed = clock.measure {
      count = KernelContextChecker(program: program, modules: ["F"])
        .floatingPointDiagnostics().count
    }
    return (
      Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18,
      count
    )
  }

  let small = seconds(blocks: 256)
  let large = seconds(blocks: 1024)
  #expect(small.1 == 0)
  #expect(large.1 == 0)
  print("floating-point control-flow check: \(small.0) s at 256 blocks, \(large.0) s at 1,024 blocks")
  #expect(large.0 < small.0 * 10 + 0.5)
}
