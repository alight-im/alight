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
    sil [ossa] @$s1U5firstyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "u.swift":5:20, scope 2
      return %0, loc "u.swift":5:20, scope 2
    } // end sil function '$s1U5firstyyF'

    // second(), loc "u.swift":7:6, scope 3
    sil [ossa] @$s1U6secondyyF : $@convention(thin) () -> () {
    bb0:
      %0 = tuple (), loc "u.swift":7:20, scope 3
      return %0, loc "u.swift":7:20, scope 3
    } // end sil function '$s1U6secondyyF'

    // caller(), loc "u.swift":9:6, scope 4
    sil [ossa] @$s1U6calleryyF : $@convention(thin) () -> () {
    bb0:
      %0 = alloc_stack $@callee_guaranteed () -> (), loc "u.swift":10:7, scope 4
      %1 = function_ref @$s1U5firstyyF : $@convention(thin) () -> (), loc "u.swift":10:14, scope 4
      %2 = thin_to_thick_function %1 to $@noescape @callee_guaranteed () -> (), loc "u.swift":10:14, scope 4
      store %2 to %0 : $*@noescape @callee_guaranteed () -> (), loc "u.swift":10:14, scope 4
      %3 = function_ref @$s1U6secondyyF : $@convention(thin) () -> (), loc "u.swift":11:14, scope 4
      %4 = thin_to_thick_function %3 to $@noescape @callee_guaranteed () -> (), loc "u.swift":11:14, scope 4
      store %4 to %0 : $*@noescape @callee_guaranteed () -> (), loc "u.swift":11:14, scope 4
      %5 = load %0 : $*@noescape @callee_guaranteed () -> (), loc "u.swift":12:7, scope 4
      %6 = function_ref @$s1U3runyyyyXEF : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "u.swift":12:3, scope 4
      %7 = apply %6(%5) : $@convention(thin) (@guaranteed @noescape @callee_guaranteed () -> ()) -> (), loc "u.swift":12:3, scope 4
      %8 = tuple (), loc "u.swift":13:1, scope 4
      return %8, loc "u.swift":13:1, scope 4
    } // end sil function '$s1U6calleryyF'
    """
  #expect(
    check(sil) == [
      "u.swift:12:3: error: TARWIN-K0001: 'caller()' passes a non-escaping function value whose context is not declared to @AnyContext 'run(_:)'"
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
