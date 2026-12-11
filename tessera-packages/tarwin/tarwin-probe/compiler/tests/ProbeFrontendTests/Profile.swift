import ProbeAnalysis
import TarwinProbe
import Testing

@testable import ProbeFrontend

private let oneMap = [ProbeMapShape(kind: .arrayMap, capacity: 64, elementSize: 8)]

private func verify(_ text: [UInt8], hook: ProbeHook = .tracepoint) -> ProbeVerification {
  verifyProbeModule(text, hook: hook, maps: oneMap, architecture: .aarch64)
}

private func upCount(_ rounds: Int, step: Int = 1) -> [UInt8] {
  module(
    """
    entry:
      br label %loop
    loop:
      %i = phi i64 [ 0, %entry ], [ %next, %loop ]
      %slot = and i64 %i, 63
      call void @tarwin_probe_map_store(i64 0, i64 %slot, i64 0, i64 8, i64 %i)
      %next = add i64 %i, \(step)
      %more = icmp ult i64 %next, \(rounds)
      br i1 %more, label %loop, label %done
    done:
      ret i64 0
    """)
}

@Test func aLoopCostsMoreTheMoreRoundsItIsProvenToRun() {
  guard let short = cost(verify(upCount(10))), let long = cost(verify(upCount(100))),
    let strided = cost(verify(upCount(100, step: 10)))
  else {
    Issue.record("counted loops did not verify")
    return
  }
  #expect(long > short)
  // A hundred in steps of ten is ten rounds.
  #expect(strided == short)
}

@Test func aLoopProvenToRunPastTheBudgetIsRefused() {
  guard case .rejected(.budget) = verify(upCount(100_000_000)) else {
    Issue.record("a hundred million rounds fit the budget")
    return
  }
}

@Test func aLoopCountingDownIsBounded() {
  let text = module(
    """
    entry:
      %word = load i64, ptr %context
      %start = and i64 %word, 31
      br label %loop
    loop:
      %i = phi i64 [ %start, %entry ], [ %next, %body ]
      %more = icmp ugt i64 %i, 0
      br i1 %more, label %body, label %done
    body:
      call void @tarwin_probe_map_store(i64 0, i64 %i, i64 0, i64 8, i64 1)
      %next = sub i64 %i, 1
      br label %loop
    done:
      ret i64 0
    """)
  #expect(cost(verify(text)) != nil)
}

@Test func aLoopWithoutAProvableCountIsRefused() {
  let cases = [
    // The step is not a constant.
    """
    entry:
      %step = load i64, ptr %context
      br label %loop
    loop:
      %i = phi i64 [ 0, %entry ], [ %next, %loop ]
      %next = add i64 %i, %step
      %more = icmp ult i64 %next, 10
      br i1 %more, label %loop, label %done
    done:
      ret i64 0
    """,
    // The limit is read inside the loop.
    """
    entry:
      br label %loop
    loop:
      %i = phi i64 [ 0, %entry ], [ %next, %loop ]
      %next = add i64 %i, 1
      %limit = call i64 @tarwin_probe_map_load(i64 0, i64 0, i64 0, i64 8)
      %more = icmp ult i64 %next, %limit
      br i1 %more, label %loop, label %done
    done:
      ret i64 0
    """,
    // Counting up to a limit it starts beyond: wraps the whole word.
    """
    entry:
      br label %loop
    loop:
      %i = phi i64 [ 20, %entry ], [ %next, %loop ]
      %next = add i64 %i, 1
      %more = icmp ne i64 %next, 10
      br i1 %more, label %loop, label %done
    done:
      ret i64 0
    """,
    // No exit at all.
    """
    entry:
      br label %loop
    loop:
      br label %loop
    """,
    // The test is skipped on one way round.
    """
    entry:
      %word = load i64, ptr %context
      %odd = trunc i64 %word to i1
      br label %loop
    loop:
      %i = phi i64 [ 0, %entry ], [ %next, %test ], [ %i, %loop ]
      br i1 %odd, label %loop, label %test
    test:
      %next = add i64 %i, 1
      %more = icmp ult i64 %next, 10
      br i1 %more, label %loop, label %done
    done:
      ret i64 0
    """,
  ]
  for body in cases {
    #expect(refusals(verify(module(body))).contains(.unprovenLoop))
  }
}

@Test func aCycleWithTwoEntriesIsRefused() {
  let text = module(
    """
    entry:
      %word = load i64, ptr %context
      %odd = trunc i64 %word to i1
      br i1 %odd, label %left, label %right
    left:
      br label %right
    right:
      br label %left
    """)
  #expect(refusals(verify(text)).contains(.unprovenLoop))
}

@Test func nestedLoopsMultiplyTheirBounds() {
  func nest(_ inner: Int) -> [UInt8] {
    module(
      """
      entry:
        br label %outer
      outer:
        %i = phi i64 [ 0, %entry ], [ %inext, %latch ]
        br label %inner
      inner:
        %j = phi i64 [ 0, %outer ], [ %jnext, %inner ]
        call void @tarwin_probe_map_store(i64 0, i64 %j, i64 0, i64 8, i64 %i)
        %jnext = add i64 %j, 1
        %jmore = icmp ult i64 %jnext, \(inner)
        br i1 %jmore, label %inner, label %latch
      latch:
        %inext = add i64 %i, 1
        %imore = icmp ult i64 %inext, 10
        br i1 %imore, label %outer, label %done
      done:
        ret i64 0
      """)
  }
  guard let narrow = cost(verify(nest(4))), let wide = cost(verify(nest(40))) else {
    Issue.record("nested loops did not verify")
    return
  }
  // Ten times the inner rounds, in each of the outer rounds.
  #expect(wide > narrow * 5)
}

@Test func theBoundIsTheCostliestPath() {
  func branch(heavy: Int, light: Int) -> [UInt8] {
    func stores(_ count: Int) -> String {
      (0..<count).map { _ in
        "  call void @tarwin_probe_map_store(i64 0, i64 1, i64 0, i64 8, i64 1)"
      }.joined(separator: "\n")
    }
    return module(
      """
      entry:
        %word = load i64, ptr %context
        %odd = trunc i64 %word to i1
        br i1 %odd, label %heavy, label %light
      heavy:
      \(stores(heavy))
        br label %done
      light:
      \(stores(light))
        br label %done
      done:
        ret i64 0
      """)
  }
  guard let base = cost(verify(branch(heavy: 8, light: 1))),
    let lighter = cost(verify(branch(heavy: 8, light: 4))),
    let heavier = cost(verify(branch(heavy: 9, light: 1)))
  else {
    Issue.record("branches did not verify")
    return
  }
  #expect(lighter == base)
  #expect(heavier > base)
}

@Test func anElementIndexNeedsAProvenRange() {
  func store(guarded: Bool) -> [UInt8] {
    module(
      """
      entry:
        %index = load i64, ptr %context
        %inside = icmp ult i64 %index, 64
        br i1 %inside, label %write, label %\(guarded ? "done" : "write")
      write:
        call void @tarwin_probe_map_store(i64 0, i64 %index, i64 0, i64 8, i64 1)
        br label %done
      done:
        ret i64 0
      """)
  }
  #expect(cost(verify(store(guarded: true))) != nil)
  #expect(refusals(verify(store(guarded: false))).contains(.helperArgument))
}

@Test func aRangeProvenTooWideForTheMapIsRefused() {
  let text = module(
    """
    entry:
      %index = load i64, ptr %context
      %inside = icmp ule i64 %index, 64
      br i1 %inside, label %write, label %done
    write:
      call void @tarwin_probe_map_store(i64 0, i64 %index, i64 0, i64 8, i64 1)
      br label %done
    done:
      ret i64 0
    """)
  guard case .rejected(.mapAccess) = verify(text) else {
    Issue.record("an index of 64 accepted in a map of 64")
    return
  }
}

@Test func aHelperNeedsConstantMapOffsetAndWidth() {
  for arguments in [
    "i64 %word, i64 1, i64 0, i64 8", "i64 0, i64 1, i64 %word, i64 8",
    "i64 0, i64 1, i64 0, i64 %word", "i64 0, i64 1, i64 0, i64 3",
  ] {
    let text = module(
      """
      entry:
        %word = load i64, ptr %context
        %value = call i64 @tarwin_probe_map_load(\(arguments))
        ret i64 0
      """)
    #expect(refusals(verify(text)).contains(.helperArgument))
  }
}

@Test func stackSlotsAreUsableOnlyInsideTheirBounds() {
  func slot(index: String, prelude: String = "") -> [UInt8] {
    module(
      """
      entry:
        %slot = alloca [4 x i64], align 8
        %word = load i64, ptr %context
      \(prelude)
        %place = getelementptr inbounds [4 x i64], ptr %slot, i64 0, i64 \(index)
        store i64 %word, ptr %place
        %back = load i64, ptr %place
        ret i64 0
      """)
  }
  #expect(cost(verify(slot(index: "3"))) != nil)
  #expect(cost(verify(slot(index: "%at", prelude: "  %at = and i64 %word, 3"))) != nil)
  #expect(refusals(verify(slot(index: "4"))).contains(.memoryAccess))
  #expect(refusals(verify(slot(index: "-1"))).contains(.memoryAccess))
  #expect(refusals(verify(slot(index: "%word"))).contains(.memoryAccess))
  #expect(
    refusals(verify(slot(index: "%at", prelude: "  %at = and i64 %word, 7")))
      .contains(.memoryAccess))
}

@Test func theContextIsReadOnlyAndReadInWholeLanes() {
  let write = module(
    """
    entry:
      store i64 1, ptr %context
      ret i64 0
    """)
  #expect(refusals(verify(write)).contains(.memoryAccess))
  let partial = module(
    """
    entry:
      %byte = load i8, ptr %context
      ret i64 0
    """)
  #expect(refusals(verify(partial)).contains(.memoryAccess))
  let skewed = module(
    """
    entry:
      %place = getelementptr i8, ptr %context, i64 4
      %word = load i64, ptr %place
      ret i64 0
    """)
  #expect(refusals(verify(skewed)).contains(.memoryAccess))
}

@Test func aContextLaneChosenAtRunTimeNeedsARangeInsideTheContext() {
  func lane(mask: Int) -> [UInt8] {
    module(
      """
      entry:
        %word = load i64, ptr %context
        %lane = and i64 %word, \(mask)
        %place = getelementptr i64, ptr %context, i64 %lane
        %value = load i64, ptr %place
        ret i64 0
      """)
  }
  #expect(cost(verify(lane(mask: 3))) != nil)
  guard case .rejected(.bounds) = verify(lane(mask: 63)) else {
    Issue.record("a lane up to 63 accepted")
    return
  }
}

@Test func pointersTheVerifierCannotFollowAreNotDereferenced() {
  let cases = [
    // Chosen between two slots at run time.
    """
    entry:
      %a = alloca i64
      %b = alloca i64
      %word = load i64, ptr %context
      %odd = trunc i64 %word to i1
      %either = select i1 %odd, ptr %a, ptr %b
      store i64 1, ptr %either
      ret i64 0
    """,
    // Null.
    """
    entry:
      %word = load i64, ptr null
      ret i64 0
    """,
    // A pointer kept in memory.
    """
    entry:
      %a = alloca ptr
      store ptr %context, ptr %a
      ret i64 0
    """,
    // A slot whose size is decided at run time.
    """
    entry:
      %word = load i64, ptr %context
      %a = alloca i64, i64 %word
      ret i64 0
    """,
  ]
  for body in cases {
    let found = refusals(verify(module(body)))
    #expect(found.contains(.memoryAccess) || found.contains(.unsupported))
  }
}

@Test func theStackOfTheDeepestCallChainIsBounded() {
  func slots(_ bytes: Int) -> [UInt8] {
    module(
      """
      entry:
        %a = alloca [\(bytes) x i8]
        %word = call i64 @inner(ptr %context)
        ret i64 0
      """,
      extra: """
        define i64 @inner(ptr %context) {
        entry:
          %b = alloca [\(bytes) x i8]
          ret i64 0
        }
        """)
  }
  guard case .verified(_, let lowering) = verify(slots(64)) else {
    Issue.record("small slots refused")
    return
  }
  #expect(lowering.stackBytes == 128)
  #expect(refusals(verify(slots(1 << 20))).contains(.stackBudget))
}

@Test func callArgumentsSpilledByTheTargetABIAreInsideTheStackBound() {
  let manyParameters = (0..<10).map { "i64 %\($0)" }.joined(separator: ", ")
  let manyArguments = (0..<10).map { "i64 \($0)" }.joined(separator: ", ")
  let callee = """
    define i64 @inner(\(manyParameters)) {
    entry:
      %slot = alloca [64 x i8]
      ret i64 0
    }
    """
  let aarch64Module = module(
    "entry:\n  %word = call i64 @inner(\(manyArguments))\n  ret i64 0", extra: callee)
  guard case .verified(_, let aarch64Lowering) = verifyProbeModule(
    aarch64Module, hook: .tracepoint, architecture: .aarch64)
  else {
    Issue.record("a direct ten-argument aarch64 probe did not verify")
    return
  }
  // AArch64 passes eight words in integer registers; two spill beside the
  // callee's sixty-four-byte slot.
  #expect(aarch64Lowering.stackBytes == 80)

  let x64Module = module(
    "entry:\n  %word = call i64 @inner(\(manyArguments))\n  ret i64 0",
    extra: callee, triple: "x86_64-unknown-none-elf",
    attributes: #"noredzone "target-features"="+cx8,-avx,-mmx,-sse,-sse2""#)
  guard case .verified(_, let x64Lowering) = verifyProbeModule(
    x64Module, hook: .tracepoint, architecture: .x64)
  else {
    Issue.record("a direct ten-argument x64 probe did not verify")
    return
  }
  // x64's six argument registers spill four words, so the same source needs
  // thirty-two bytes of outgoing argument stack plus the call's return slot.
  #expect(x64Lowering.stackBytes == 104)
}

@Test func oddOutgoingArgumentAreasIncludeABIAlignmentAndCallSlots() {
  let sevenParameters = (0..<7).map { "i64 %\($0)" }.joined(separator: ", ")
  let sevenArguments = (0..<7).map { "i64 \($0)" }.joined(separator: ", ")
  let nineParameters = (0..<9).map { "i64 %\($0)" }.joined(separator: ", ")
  let nineArguments = (0..<9).map { "i64 \($0)" }.joined(separator: ", ")
  func callee(_ parameters: String) -> String {
    """
    define i64 @inner(\(parameters)) {
    entry:
      %slot = alloca [64 x i8]
      ret i64 0
    }
    """
  }
  let x64Module = module(
    "entry:\n  %word = call i64 @inner(\(sevenArguments))\n  ret i64 0",
    extra: callee(sevenParameters), triple: "x86_64-unknown-none-elf",
    attributes: #"noredzone "target-features"="+cx8,-avx,-mmx,-sse,-sse2""#)
  guard case .verified(_, let x64Lowering) = verifyProbeModule(
    x64Module, hook: .tracepoint, architecture: .x64)
  else {
    Issue.record("a seven-argument x64 probe did not verify")
    return
  }
  let aarch64Module = module(
    "entry:\n  %word = call i64 @inner(\(nineArguments))\n  ret i64 0",
    extra: callee(nineParameters))
  guard case .verified(_, let aarch64Lowering) = verifyProbeModule(
    aarch64Module, hook: .tracepoint, architecture: .aarch64)
  else {
    Issue.record("a nine-argument aarch64 probe did not verify")
    return
  }
  let rv64Module = module(
    "entry:\n  %word = call i64 @inner(\(nineArguments))\n  ret i64 0",
    extra: callee(nineParameters), triple: "riscv64-none-none-eabi",
    attributes: #""target-features"="+64bit,+m,-d,-f,-v,+experimental-zicfilp,+experimental-zicfiss""#)
  guard case .verified(_, let rv64Lowering) = verifyProbeModule(
    rv64Module, hook: .tracepoint, architecture: .rv64)
  else {
    Issue.record("a nine-argument rv64 probe did not verify")
    return
  }
  // One spilled word is still a sixteen-byte aligned outgoing area. On x64
  // the call instruction's return slot sits beneath it; AArch64 and RV64
  // keep their return addresses in link registers rather than probe stack memory.
  #expect([x64Lowering.stackBytes, aarch64Lowering.stackBytes, rv64Lowering.stackBytes] == [88, 80, 80])
}

@Test func wideRingEmissionsStackboundIncludesItsOutgoingArguments() {
  let declaration = "declare i64 @tarwin_probe_ring_emit_wide(i64, i64"
    + String(repeating: ", i64", count: 32) + ")"
  let payload = (0..<32).map { _ in "i64 0" }.joined(separator: ", ")
  let text = module(
    "entry:\n  %written = call i64 @tarwin_probe_ring_emit_wide(i64 0, i64 32, \(payload))\n  ret i64 0",
    extra: declaration)
  let ring = ProbeMapShape(kind: .ring, capacity: 64, elementSize: 256)
  guard case .verified(_, let aarch64Lowering) = verifyProbeModule(
    text, hook: .tracepoint, maps: [ring], architecture: .aarch64)
  else {
    Issue.record("a wide aarch64 ring probe did not verify")
    return
  }
  #expect(aarch64Lowering.stackBytes == 208)

  let x64Text = module(
    "entry:\n  %written = call i64 @tarwin_probe_ring_emit_wide(i64 0, i64 32, \(payload))\n  ret i64 0",
    extra: declaration, triple: "x86_64-unknown-none-elf",
    attributes: #"noredzone "target-features"="+cx8,-avx,-mmx,-sse,-sse2""#)
  guard case .verified(_, let x64Lowering) = verifyProbeModule(
    x64Text, hook: .tracepoint, maps: [ring], architecture: .x64)
  else {
    Issue.record("a wide x64 ring probe did not verify")
    return
  }
  #expect(x64Lowering.stackBytes == 232)
  #expect(x64Lowering.stackBytes > aarch64Lowering.stackBytes)

  let rv64Text = module(
    "entry:\n  %written = call i64 @tarwin_probe_ring_emit_wide(i64 0, i64 32, \(payload))\n  ret i64 0",
    extra: declaration, triple: "riscv64-none-none-eabi",
    attributes: #""target-features"="+64bit,+m,-d,-f,-v,+experimental-zicfilp,+experimental-zicfiss""#)
  guard case .verified(_, let rv64Lowering) = verifyProbeModule(
    rv64Text, hook: .tracepoint, maps: [ring], architecture: .rv64)
  else {
    Issue.record("a wide rv64 ring probe did not verify")
    return
  }
  #expect(rv64Lowering.stackBytes == aarch64Lowering.stackBytes)
}

@Test func whatTheProfileForbidsIsRefusedByName() {
  let cases: [(String, String, ProbeRefusal)] = [
    ("  call void asm \"nop\", \"\"()", "", .assembly),
    (
      "  %f = call i64 @tarwin_probe_map_load(i64 0, i64 0, i64 0, i64 8)\n  %p = inttoptr i64 %f to ptr",
      "", .rawPointerConversion
    ),
    ("  %p = ptrtoint ptr %context to i64", "", .rawPointerConversion),
    (
      "  %p = load i64, ptr inttoptr (i64 4096 to ptr)", "", .rawPointerConversion
    ),
    ("  %p = call ptr @malloc(i64 64)", "declare ptr @malloc(i64)", .heapAllocation),
    (
      "  %p = call ptr @swift_allocObject(ptr null, i64 32, i64 7)",
      "declare ptr @swift_allocObject(ptr, i64, i64)", .heapAllocation
    ),
    (
      "  %p = call ptr @swift_retain(ptr %context)", "declare ptr @swift_retain(ptr)",
      .unmanagedInstruction
    ),
    (
      "  %v = call i64 @llvm.aarch64.rndr()", "declare i64 @llvm.aarch64.rndr()",
      .targetIntrinsic
    ),
    ("  %v = call i64 @elsewhere(i64 1)", "declare i64 @elsewhere(i64)", .unresolvedCall),
    ("  %v = fadd double 1.0, 2.0", "", .unsupported),
    ("  %v = load atomic i64, ptr %context seq_cst, align 8", "", .unsupported),
    ("  %v = add <2 x i64> zeroinitializer, zeroinitializer", "", .unsupported),
    ("  %v = add i128 1, 2", "", .unsupported),
    ("  %v = cmpxchg ptr %context, i64 0, i64 1 seq_cst seq_cst", "", .unsupported),
  ]
  for (line, extra, reason) in cases {
    let text = module("entry:\n\(line)\n  ret i64 0", extra: extra)
    #expect(refusals(verify(text)).contains(reason), "\(line)")
  }
}

@Test func aCallThroughAPointerIsRefused() {
  let text = module(
    """
    entry:
      %f = alloca i64
      %v = call i64 %f(i64 1)
      ret i64 0
    """)
  #expect(refusals(verify(text)).contains(.indirectCall))
}

@Test func recursionIsRefusedHoweverLongTheCycle() {
  let direct = module(
    """
    entry:
      %v = call i64 @tarwin_probe_entry(ptr %context)
      ret i64 0
    """)
  #expect(refusals(verify(direct)).contains(.recursion))
  let mutual = module(
    """
    entry:
      %v = call i64 @first(ptr %context)
      ret i64 0
    """,
    extra: """
      define i64 @first(ptr %context) {
      entry:
        %v = call i64 @second(ptr %context)
        ret i64 0
      }
      define i64 @second(ptr %context) {
      entry:
        %v = call i64 @first(ptr %context)
        ret i64 0
      }
      """)
  #expect(refusals(verify(mutual)).contains(.recursion))
}

@Test func codeTheEntryCannotReachIsNotJudged() {
  let text = module(
    """
    entry:
      ret i64 0
    never:
      call void asm "nop", ""()
      ret i64 0
    """,
    extra: """
      define ptr @unused(i64 %word) {
      entry:
        %p = inttoptr i64 %word to ptr
        ret ptr %p
      }
      """)
  #expect(cost(verify(text)) != nil)
}

@Test func aCalleeIsChargedAtEveryCall() {
  func calls(_ count: Int) -> [UInt8] {
    let lines = (0..<count).map { "  %v\($0) = call i64 @work(ptr %context)" }
      .joined(separator: "\n")
    return module(
      "entry:\n\(lines)\n  ret i64 0",
      extra: """
        define i64 @work(ptr %context) {
        entry:
          %word = load i64, ptr %context
          call void @tarwin_probe_map_store(i64 0, i64 1, i64 0, i64 8, i64 %word)
          ret i64 0
        }
        """)
  }
  guard let once = cost(verify(calls(1))), let twice = cost(verify(calls(2))),
    let thrice = cost(verify(calls(3)))
  else {
    Issue.record("calls did not verify")
    return
  }
  #expect(twice > once)
  #expect(thrice - twice == twice - once)
}

@Test func aCalleeOnlyReceivesTheContextItself() {
  let text = module(
    """
    entry:
      %slot = alloca i64
      %v = call i64 @work(ptr %slot)
      ret i64 0
    """,
    extra: """
      define i64 @work(ptr %context) {
      entry:
        %word = load i64, ptr %context
        ret i64 0
      }
      """)
  #expect(refusals(verify(text)).contains(.memoryAccess))
}

@Test func theEntryMayOnlyReturnVerdicts() {
  func returning(_ body: String) -> [UInt8] { module("entry:\n\(body)") }
  // A tracing hook has no verdict to give.
  guard case .rejected(.hookEffect) = verify(returning("  ret i64 1")) else {
    Issue.record("a tracing probe passed a packet")
    return
  }
  #expect(cost(verify(returning("  ret i64 2"), hook: .packet)) != nil)
  // Pass with an operand, an unknown kind, and a word read from the context.
  for body in [
    "  ret i64 257", "  ret i64 9",
    "  %word = load i64, ptr %context\n  ret i64 %word",
    "  %word = load i64, ptr %context\n  %v = or i64 %word, 4\n  ret i64 %v",
  ] {
    #expect(refusals(verify(returning(body), hook: .packet)).contains(.verdict))
  }
  let mark = returning(
    "  %word = load i64, ptr %context\n  %high = shl i64 %word, 8\n  %v = or i64 %high, 4\n  ret i64 %v"
  )
  #expect(cost(verify(mark, hook: .packet)) != nil)
  guard case .rejected(.hookEffect) = verify(mark, hook: .endpoint) else {
    Issue.record("an endpoint filter marked")
    return
  }
}

@Test func aModuleWithoutAUsableEntryIsUnreadable() {
  let missing = Array("target triple = \"aarch64-none-none-elf\"\n".utf8)
  guard case .unreadable(.entry) = verify(missing) else {
    Issue.record("no entry accepted")
    return
  }
  let shape = Array(
    """
    target triple = "aarch64-none-none-elf"
    define void @tarwin_probe_entry(i64 %word) {
      ret void
    }
    """.utf8)
  guard case .unreadable(.entry) = verify(shape) else {
    Issue.record("wrong entry shape accepted")
    return
  }
  let cut = Array(
    """
    target triple = "aarch64-none-none-elf"
    define i64 @tarwin_probe_entry(ptr %context) {
    entry:
      ret i64 0
    """.utf8)
  guard case .unreadable(.syntax) = verify(cut) else {
    Issue.record("a cut-off function accepted")
    return
  }
  let dangling = module("entry:\n  br label %nowhere")
  guard case .unreadable(.syntax) = verify(dangling) else {
    Issue.record("a branch to no block accepted")
    return
  }
}

@Test func trapsAndCheckedArithmeticAreInsideTheProfile() {
  let text = module(
    """
    entry:
      %word = load i64, ptr %context
      %pair = call { i64, i1 } @llvm.uadd.with.overflow.i64(i64 %word, i64 1)
      %sum = extractvalue { i64, i1 } %pair, 0
      %over = extractvalue { i64, i1 } %pair, 1
      br i1 %over, label %trap, label %fine
    trap:
      call void @llvm.trap()
      unreachable
    fine:
      %slot = urem i64 %sum, 64
      call void @tarwin_probe_map_store(i64 0, i64 %slot, i64 0, i64 8, i64 %sum)
      ret i64 0
    """,
    extra: "declare { i64, i1 } @llvm.uadd.with.overflow.i64(i64, i64)")
  #expect(cost(verify(text)) != nil)
}

@Test func aSwitchIsBoundedByItsCostliestCase() {
  let text = module(
    """
    entry:
      %word = load i64, ptr %context
      switch i64 %word, label %done [
        i64 1, label %one
        i64 2, label %two
      ]
    one:
      call void @tarwin_probe_map_store(i64 0, i64 1, i64 0, i64 8, i64 1)
      br label %done
    two:
      call void @tarwin_probe_map_store(i64 0, i64 2, i64 0, i64 8, i64 1)
      call void @tarwin_probe_map_store(i64 0, i64 3, i64 0, i64 8, i64 1)
      br label %done
    done:
      ret i64 0
    """)
  #expect(cost(verify(text)) != nil)
}

@Test func aBlockMayOnlyEndWithoutASuccessorAfterATrap() {
  let text = module(
    """
    entry:
      %word = load i64, ptr %context
      %odd = trunc i64 %word to i1
      br i1 %odd, label %off, label %done
    off:
      unreachable
    done:
      ret i64 0
    """)
  #expect(refusals(verify(text)).contains(.unsupported))
}

@Test func aBlockThatRunsIntoTheNextIsRefused() {
  let text = module(
    """
    entry:
      %word = load i64, ptr %context
    """)
  #expect(refusals(verify(text)).contains(.unsupported))
}
