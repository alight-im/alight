import Foundation
import TarwinStackDepthRv64
import Testing

@Test func stackEffectDecodesEveryStackPointerWrite() {
  #expect(stackEffect(word: 0xfe01_0113, address: 0) == .adjust(-32))  // addi sp, sp, -32
  #expect(stackEffect(word: 0x7f01_0113, address: 0) == .adjust(2032))  // addi sp, sp, 2032
  #expect(stackEffect(compressed: 0x1101, address: 0) == .adjust(-32))  // c.addi sp, -32
  #expect(stackEffect(compressed: 0x7141, address: 0) == .adjust(-496))  // c.addi16sp sp, -496
  #expect(stackEffect(compressed: 0x6105, address: 0) == .adjust(32))  // c.addi16sp sp, 32
  #expect(stackEffect(word: 0x0003_0113, address: 0) == .dynamic)  // addi sp, t1, 0
  #expect(stackEffect(compressed: 0x811a, address: 0) == .dynamic)  // c.mv sp, t1
  #expect(stackEffect(word: 0x41d1_0133, address: 0) == .dynamic)  // sub sp, sp, t4
  #expect(stackEffect(word: 0xff01_7113, address: 0) == .dynamic)  // andi sp, sp, -16
  #expect(stackEffect(word: 0x0085_b103, address: 0) == .dynamic)  // ld sp, 8(a1)
  #expect(stackEffect(compressed: 0x6102, address: 0) == .dynamic)  // c.ldsp sp, 0(sp)
  #expect(stackEffect(word: 0x1401_1173, address: 0) == .dynamic)  // csrrw sp, sscratch, sp
  #expect(stackEffect(word: 0x0000_1137, address: 0) == .dynamic)  // lui sp, 1
  #expect(stackEffect(compressed: 0x4105, address: 0) == .dynamic)  // c.li sp, 1
}

@Test func stackEffectLeavesOtherInstructionsAlone() {
  #expect(stackEffect(word: 0x0101_0293, address: 0) == .other)  // addi t0, sp, 16
  #expect(stackEffect(word: 0x0011_3423, address: 0) == .other)  // sd ra, 8(sp)
  #expect(stackEffect(compressed: 0xe406, address: 0) == .other)  // c.sdsp ra, 8(sp)
  #expect(stackEffect(compressed: 0x0808, address: 0) == .other)  // c.addi4spn a0, sp, 16
  #expect(stackEffect(word: 0x1401_1073, address: 0) == .other)  // csrw sscratch, sp
  #expect(stackEffect(word: 0x0000_0073, address: 0) == .other)  // ecall
  #expect(stackEffect(compressed: 0x9002, address: 0) == .other)  // c.ebreak
}

@Test func stackEffectDecodesControlTransfers() {
  #expect(stackEffect(word: 0x0005_1463, address: 0x1000) == .branch(0x1008))  // bnez a0, . + 8
  #expect(stackEffect(word: 0xfe05_1ee3, address: 0x1000) == .branch(0x0ffc))  // bnez a0, . - 4
  #expect(stackEffect(compressed: 0xc101, address: 0x1000) == .branch(0x1000))  // c.beqz a0, .
  #expect(stackEffect(word: 0x0000_0013, address: 0) == .padding)  // nop
  #expect(stackEffect(compressed: 0x0001, address: 0) == .padding)  // c.nop
  #expect(stackEffect(word: 0xc000_1073, address: 0) == .stop)  // unimp
  #expect(stackEffect(compressed: 0x0000, address: 0) == .stop)  // c.unimp
  #expect(stackEffect(word: 0x0100_00ef, address: 0x103e) == .call(0x104e))  // jal ra, .+16
  #expect(stackEffect(word: 0xff9f_f2ef, address: 0x1042) == .call(0x103a))  // jal t0, .-8
  #expect(stackEffect(word: 0x0080_006f, address: 0x1000) == .jump(0x1008))  // j .+8
  #expect(stackEffect(compressed: 0xbfd5, address: 0x104a) == .jump(0x103e))  // c.j .-12
  #expect(stackEffect(word: 0x0004_00e7, address: 0) == .indirectCall)  // jalr ra, 0(s0)
  #expect(stackEffect(compressed: 0x9402, address: 0) == .indirectCall)  // c.jalr s0
  #expect(stackEffect(word: 0x000e_8067, address: 0) == .indirectJump)  // jalr zero, 0(t4)
  #expect(stackEffect(compressed: 0x8e82, address: 0) == .indirectJump)  // c.jr t4
  #expect(stackEffect(word: 0x0000_8067, address: 0) == .leave)  // ret
  #expect(stackEffect(compressed: 0x8082, address: 0) == .leave)  // c.jr ra
  #expect(stackEffect(word: 0x1020_0073, address: 0) == .leave)  // sret
  #expect(stackEffect(word: 0x3020_0073, address: 0) == .leave)  // mret
}

private func bytes(_ words: [UInt32]) -> [UInt8] {
  words.flatMap { word in (0..<4).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } }
}

private func function(_ name: String, at address: UInt64, _ words: [UInt32]) -> StackFunction {
  StackFunction(name: name, address: address, code: bytes(words))
}

private func jal(from: UInt64, to: UInt64) -> UInt32 {
  let d = UInt32(truncatingIfNeeded: Int64(to) - Int64(from))
  return (d >> 20 & 1) << 31 | (d >> 1 & 0x3ff) << 21 | (d >> 11 & 1) << 20 | (d >> 12 & 0xff) << 12
    | 0xef
}

private let grow32: UInt32 = 0xfe01_0113
private let shrink32: UInt32 = 0x0201_0113
private let grow64: UInt32 = 0xfc01_0113
private let shrink64: UInt32 = 0x0401_0113
private let ret: UInt32 = 0x0000_8067

@Test func stackEffectsPairAuipcWithTheJumpThroughIt() {
  // auipc ra, 0x1; jalr ra, 16(ra): the `call` pseudo-instruction.
  #expect(
    stackEffects(code: bytes([0x0000_1097, 0x0100_80e7])[...], address: 0x8000)
      == [.other, .call(0x9010)])
  // auipc t1, 0xfffff; jalr zero, -8(t1): the `tail` pseudo-instruction.
  #expect(
    stackEffects(code: bytes([0xffff_f317, 0xff83_0067])[...], address: 0x8000)
      == [.other, .jump(0x6ff8)])
  // The pairing does not survive an instruction in between or another register.
  #expect(
    stackEffects(code: bytes([0x0000_1097, 0x0000_0013, 0x0100_80e7])[...], address: 0x8000)
      == [.other, .padding, .indirectCall])
  #expect(
    stackEffects(code: bytes([0x0000_1097, 0x0104_00e7])[...], address: 0x8000)
      == [.other, .indirectCall])
}

@Test func stackEffectsWalkMixedWidthsAndRefuseTornInstructions() {
  // c.addi sp, -32; addi sp, sp, 32; c.jr ra
  #expect(
    stackEffects(code: [0x01, 0x11, 0x13, 0x01, 0x01, 0x02, 0x82, 0x80][...], address: 0)
      == [.adjust(-32), .adjust(32), .leave])
  #expect(stackEffects(code: [0x01, 0x11, 0x13, 0x01][...], address: 0) == [.adjust(-32), .undecodable])
  #expect(stackEffects(code: [0x01][...], address: 0) == [.undecodable])
  #expect(stackEffects(code: [0x1f, 0, 0, 0, 0, 0][...], address: 0) == [.undecodable])
  #expect(
    stackVerdict(
      functions: [StackFunction(name: "t", address: 0x1000, code: [0x01])], annotations: .init(),
      stackBytes: 24576) == .violations([.undecodable(function: "t")]))
}

@Test func stackVerdictSumsFramesAlongTheDeepestPath() {
  let functions = [
    function("a", at: 0x1000, [grow32, jal(from: 0x1004, to: 0x2000), shrink32, ret]),
    function("b", at: 0x2000, [grow64, shrink64, ret]),
  ]
  #expect(
    stackVerdict(functions: functions, annotations: .init(), stackBytes: 120)
      == .within(.init(maximumDepth: 96, deepest: "a", functionCount: 2, edgeCount: 1)))
  // 80% of 119 is 95.
  #expect(
    stackVerdict(functions: functions, annotations: .init(), stackBytes: 119)
      == .violations([.overBudget(depth: 96, budget: 95, deepest: "a")]))
}

private func bnez(from: UInt64, to: UInt64) -> UInt32 {
  let offset = UInt32(truncatingIfNeeded: Int64(to) - Int64(from))
  return 0x0005_1063 | (offset >> 12 & 1) << 31 | (offset >> 5 & 0x3f) << 25
    | (offset >> 1 & 0xf) << 8 | (offset >> 11 & 1) << 7
}

@Test func stackVerdictChargesEveryWayOutOfAFunction() {
  // a grows 32, branches to c and falls into b; b is 32, c is 64.
  let a = function("a", at: 0x1000, [grow32, bnez(from: 0x1004, to: 0x2000)])
  let b = function("b", at: 0x1008, [grow32, shrink32, ret])
  let c = function("c", at: 0x2000, [grow64, shrink64, ret])
  #expect(
    stackVerdict(functions: [c, b, a], annotations: .init(), stackBytes: 24576)
      == .within(.init(maximumDepth: 96, deepest: "a", functionCount: 3, edgeCount: 2)))
  let plain = function("a", at: 0x1004, [grow32])
  #expect(
    stackVerdict(functions: [plain, b], annotations: .init(), stackBytes: 24576)
      == .within(.init(maximumDepth: 64, deepest: "a", functionCount: 2, edgeCount: 1)))
}

@Test func stackVerdictJoinsALoopThatSpansLabels() {
  // f grows 32; the label `access` loops back into f, then releases and returns.
  var f = function("f", at: 0x1000, [grow32, 0x0000_0013])
  f.declared = true
  let access = function("access", at: 0x1008, [bnez(from: 0x1008, to: 0x1004), shrink32, ret])
  #expect(
    stackVerdict(functions: [f, access], annotations: .init(), stackBytes: 24576)
      == .within(.init(maximumDepth: 32, deepest: "f", functionCount: 1, edgeCount: 0)))
  #expect(
    stackVerdict(
      functions: [f, access], annotations: .init(text: "frame access 0\n")!, stackBytes: 24576)
      == .violations([.unknownAnnotatedSymbol("access")]))
  // A declared function is never absorbed: the branch back is a call cycle.
  var declared = access
  declared.declared = true
  guard case .violations(let found) = stackVerdict(
    functions: [f, declared], annotations: .init(), stackBytes: 24576)
  else {
    Issue.record("a cycle between declared functions was certified")
    return
  }
  #expect(found.count == 1)
  if case .indirectRecursion = found[0] {} else { Issue.record("wrong violation \(found)") }
}

@Test func stackVerdictTreatsALocalCallAsStackTheImageDoesNotState() {
  // f calls a label inside itself.
  let local = [function("f", at: 0x1000, [jal(from: 0x1000, to: 0x1008), ret, ret])]
  #expect(
    stackVerdict(functions: local, annotations: .init(), stackBytes: 24576)
      == .violations([.dynamicStackPointer(function: "f")]))
  #expect(
    stackVerdict(functions: local, annotations: .init(text: "frame f 16\n")!, stackBytes: 24576)
      == .within(.init(maximumDepth: 16, deepest: "f", functionCount: 1, edgeCount: 0)))
}

@Test func stackVerdictSkipsForeignBytes() {
  let data = [StackFunction(name: "table", address: 0x1000, code: [0xff, 0xff, 0xff, 0xff])]
  #expect(
    stackVerdict(functions: data, annotations: .init(), stackBytes: 24576)
      == .violations([.undecodable(function: "table")]))
  #expect(
    stackVerdict(functions: data, annotations: .init(text: "foreign table\n")!, stackBytes: 24576)
      == .within(.init(maximumDepth: 0, deepest: "table", functionCount: 1, edgeCount: 0)))
  #expect(StackAnnotations(text: "foreign\n") == nil)
}

@Test func stackVerdictRefusesWhatItCannotBound() {
  let dynamic = [function("d", at: 0x1000, [0x0003_0113, ret])]
  #expect(
    stackVerdict(functions: dynamic, annotations: .init(), stackBytes: 24576)
      == .violations([.dynamicStackPointer(function: "d")]))
  #expect(
    stackVerdict(
      functions: dynamic, annotations: .init(text: "frame d 64\n")!, stackBytes: 24576)
      == .within(.init(maximumDepth: 64, deepest: "d", functionCount: 1, edgeCount: 0)))

  let indirect = [function("i", at: 0x1000, [0x0004_00e7, 0x000e_8067])]
  #expect(
    stackVerdict(functions: indirect, annotations: .init(), stackBytes: 24576)
      == .violations([.indirectCall(function: "i"), .indirectJump(function: "i")]))

  // Calls into code that is no function of the image are charged the stack
  // the annotation states for them, on top of the caller's own frame.
  let external = [function("e", at: 0x1000, [0x0004_00e7, 0x0000_8067])]
  let alone = stackVerdict(functions: external, annotations: .init(), stackBytes: 24576)
  #expect(alone == .violations([.indirectCall(function: "e")]))
  let own = stackVerdict(
    functions: external, annotations: .init(text: "external e 0\n")!, stackBytes: 24576)
  let charged = stackVerdict(
    functions: external, annotations: .init(text: "external e 48\n")!, stackBytes: 24576)
  if case .within(let base) = own, case .within(let more) = charged {
    #expect(more.maximumDepth == base.maximumDepth + 48)
  } else {
    Issue.record("external annotation was not accepted: \(own) \(charged)")
  }

  let outside = [function("o", at: 0x1000, [jal(from: 0x1000, to: 0x9000)])]
  #expect(
    stackVerdict(functions: outside, annotations: .init(), stackBytes: 24576)
      == .violations([.callOutsideImage(function: "o", target: 0x9000)]))

  let cycle = [
    function("p", at: 0x1000, [jal(from: 0x1000, to: 0x2000), ret]),
    function("q", at: 0x2000, [jal(from: 0x2000, to: 0x1000), ret]),
  ]
  guard case .violations(let found) = stackVerdict(
    functions: cycle, annotations: .init(), stackBytes: 24576)
  else {
    Issue.record("a call cycle was certified")
    return
  }
  #expect(found.count == 1)
  if case .indirectRecursion = found[0] {} else { Issue.record("wrong violation \(found)") }

  #expect(
    stackVerdict(
      functions: dynamic, annotations: .init(text: "frame d 0\nframe gone 0\n")!, stackBytes: 24576)
      == .violations([.unknownAnnotatedSymbol("gone")]))
}

@Test func stackAnnotationsRejectMalformedLines() {
  #expect(StackAnnotations(text: "# only a comment\n\nframe a 16 # trailing\n")?.frames == ["a": 16])
  #expect(StackAnnotations(text: "frame a\n") == nil)
  #expect(StackAnnotations(text: "frame a -1\n") == nil)
  #expect(StackAnnotations(text: "frame a 1\nframe a 2\n") == nil)
  #expect(StackAnnotations(text: "activations a 0\n") == nil)
  #expect(StackAnnotations(text: "calls a\n") == nil)
  #expect(StackAnnotations(text: "exempt a\n") == nil)
  #expect(StackAnnotations(text: "external a\n") == nil)
  #expect(StackAnnotations(text: "external a 8\nexternal a 8\n") == nil)
}

@Test func stackImageRejectsWhatIsNotAnRv64Image() {
  #expect(throws: StackImageError.wrongMachine) { try stackFunctions(elf: []) }
  var header = [UInt8](repeating: 0, count: 64)
  header.replaceSubrange(0..<6, with: [0x7f, 0x45, 0x4c, 0x46, 2, 1])
  header[18] = 183  // aarch64
  #expect(throws: StackImageError.wrongMachine) { try stackFunctions(elf: header) }
  header[18] = 243
  header[58] = 64  // section header size; no sections
  #expect(throws: StackImageError.noSymbols) { try stackFunctions(elf: header) }
  header[40] = 0xff  // section table past the end
  header[41] = 0xff
  header[60] = 1
  #expect(throws: StackImageError.truncated) { try stackFunctions(elf: header) }
}

/// A chain of 100,000 functions with one call each; decoding and the check
/// are linear in instructions plus edges.
@Test func stackVerdictScalesLinearlyInFunctions() {
  let count = 100_000
  let clock = ContinuousClock()
  var functions: [StackFunction] = []
  functions.reserveCapacity(count)
  var verdict = StackVerdict.violations([])
  let elapsed = clock.measure {
    for index in 0..<count {
      let address = 0x10_0000 + UInt64(index) * 16
      let next = index + 1 < count ? jal(from: address + 4, to: address + 16) : 0x0000_0013
      functions.append(function("f\(index)", at: address, [0xff01_0113, next, 0x0101_0113, ret]))
    }
    verdict = stackVerdict(functions: functions, annotations: .init(), stackBytes: 4_000_000)
  }
  #expect(
    verdict
      == .within(
        .init(maximumDepth: 1_600_000, deepest: "f0", functionCount: count, edgeCount: count - 1)))
  print("rv64 stack depth check: \(count) functions decoded and checked in \(elapsed)")
  #expect(elapsed < .seconds(20))
}
