import Foundation
import TarwinStackDepthAarch64
import Testing

@Test func stackEffectDecodesEveryStackPointerWrite() {
  #expect(stackEffect(word: 0xd100_83ff, address: 0) == .adjust(-32))  // sub sp, sp, #32
  #expect(stackEffect(word: 0x9100_83ff, address: 0) == .adjust(32))  // add sp, sp, #32
  #expect(stackEffect(word: 0xd140_07ff, address: 0) == .adjust(-4096))  // sub sp, sp, #1, lsl #12
  #expect(stackEffect(word: 0xa9bf_7bfd, address: 0) == .adjust(-16))  // stp x29, x30, [sp, #-16]!
  #expect(stackEffect(word: 0xa8c1_7bfd, address: 0) == .adjust(16))  // ldp x29, x30, [sp], #16
  #expect(stackEffect(word: 0xf81d_0ffe, address: 0) == .adjust(-48))  // str x30, [sp, #-48]!
  #expect(stackEffect(word: 0xf843_07fe, address: 0) == .adjust(48))  // ldr x30, [sp], #48
  #expect(stackEffect(word: 0x6dbf_27e8, address: 0) == .adjust(-16))  // stp d8, d9, [sp, #-16]!
  #expect(stackEffect(word: 0xadbf_07e0, address: 0) == .adjust(-32))  // stp q0, q1, [sp, #-32]!
  #expect(stackEffect(word: 0x9100_013f, address: 0) == .dynamic)  // mov sp, x9
  #expect(stackEffect(word: 0xcb29_63ff, address: 0) == .dynamic)  // sub sp, sp, x9
}

@Test func stackEffectLeavesOtherInstructionsAlone() {
  #expect(stackEffect(word: 0x9100_03e9, address: 0) == .other)  // mov x9, sp
  #expect(stackEffect(word: 0xa901_27e8, address: 0) == .other)  // stp x8, x9, [sp, #16]
  #expect(stackEffect(word: 0xf900_07e0, address: 0) == .other)  // str x0, [sp, #8]
  #expect(stackEffect(word: 0xf100_83ff, address: 0) == .other)  // cmp sp, #32 (subs, Rd = xzr)
  #expect(stackEffect(word: 0xd503_201f, address: 0) == .other)  // nop
}

@Test func stackEffectDecodesControlTransfers() {
  #expect(stackEffect(word: 0x9400_0004, address: 0x1000) == .call(0x1010))
  #expect(stackEffect(word: 0x97ff_ffff, address: 0x1000) == .call(0xffc))
  #expect(stackEffect(word: 0x1400_0002, address: 0x1000) == .jump(0x1008))
  #expect(stackEffect(word: 0xd63f_0260, address: 0) == .indirectCall)  // blr x19
  #expect(stackEffect(word: 0xd73f_0a7f, address: 0) == .indirectCall)  // blraa x19, sp
  #expect(stackEffect(word: 0xd61f_0200, address: 0) == .indirectJump)  // br x16
  #expect(stackEffect(word: 0xd65f_03c0, address: 0) == .leave)  // ret
  #expect(stackEffect(word: 0xd65f_0bff, address: 0) == .leave)  // retaa
  #expect(stackEffect(word: 0xd69f_03e0, address: 0) == .leave)  // eret
}

private func function(_ name: String, at address: UInt64, _ words: [UInt32]) -> StackFunction {
  StackFunction(
    name: name, address: address, end: address + UInt64(words.count) * 4,
    words: words.enumerated().map { (address + UInt64($0.offset) * 4, $0.element) })
}

private func bl(from: UInt64, to: UInt64) -> UInt32 {
  0x9400_0000 | UInt32(truncatingIfNeeded: (Int64(to) - Int64(from)) / 4) & 0x03ff_ffff
}

@Test func stackVerdictSumsFramesAlongTheDeepestPath() {
  let functions = [
    function("a", at: 0x1000, [0xd100_83ff, bl(from: 0x1004, to: 0x2000), 0x9100_83ff, 0xd65f_03c0]),
    function("b", at: 0x2000, [0xd101_03ff, 0x9101_03ff, 0xd65f_03c0]),
  ]
  #expect(
    stackVerdict(functions: functions, annotations: .init(), stackBytes: 120)
      == .within(.init(maximumDepth: 96, deepest: "a", functionCount: 2, edgeCount: 1)))
  // 80% of 119 is 95.
  #expect(
    stackVerdict(functions: functions, annotations: .init(), stackBytes: 119)
      == .violations([.overBudget(depth: 96, budget: 95, deepest: "a")]))
}

@Test func stackVerdictRefusesWhatItCannotBound() {
  let dynamic = [function("d", at: 0x1000, [0x9100_013f, 0xd65f_03c0])]
  #expect(
    stackVerdict(functions: dynamic, annotations: .init(), stackBytes: 32768)
      == .violations([.dynamicStackPointer(function: "d")]))
  #expect(
    stackVerdict(
      functions: dynamic, annotations: .init(text: "frame d 64\n")!, stackBytes: 32768)
      == .within(.init(maximumDepth: 64, deepest: "d", functionCount: 1, edgeCount: 0)))

  let indirect = [function("i", at: 0x1000, [0xd63f_0260, 0xd61f_0200])]
  #expect(
    stackVerdict(functions: indirect, annotations: .init(), stackBytes: 32768)
      == .violations([.indirectCall(function: "i"), .indirectJump(function: "i")]))

  // Calls into code that is no function of the image are charged the stack
  // the annotation states for them.
  let external = [function("e", at: 0x1000, [0xd100_43ff, 0xd63f_0260, 0x9100_43ff, 0xd65f_03c0])]
  #expect(
    stackVerdict(functions: external, annotations: .init(), stackBytes: 32768)
      == .violations([.indirectCall(function: "e")]))
  #expect(
    stackVerdict(
      functions: external, annotations: .init(text: "external e 48\n")!, stackBytes: 32768)
      == .within(.init(maximumDepth: 64, deepest: "e", functionCount: 1, edgeCount: 0)))

  let outside = [function("o", at: 0x1000, [bl(from: 0x1000, to: 0x9000)])]
  #expect(
    stackVerdict(functions: outside, annotations: .init(), stackBytes: 32768)
      == .violations([.callOutsideImage(function: "o", target: 0x9000)]))

  let cycle = [
    function("p", at: 0x1000, [bl(from: 0x1000, to: 0x2000), 0xd65f_03c0]),
    function("q", at: 0x2000, [bl(from: 0x2000, to: 0x1000), 0xd65f_03c0]),
  ]
  guard case .violations(let found) = stackVerdict(
    functions: cycle, annotations: .init(), stackBytes: 32768)
  else {
    Issue.record("a call cycle was certified")
    return
  }
  #expect(found.count == 1)
  if case .indirectRecursion = found[0] {} else { Issue.record("wrong violation \(found)") }
  // With every member's bound stated the cycle is charged each frame times
  // its bound: p (16 bytes) at most twice, q (32 bytes) at most once.
  let framed = [
    function("p", at: 0x1000, [0xd100_43ff, bl(from: 0x1004, to: 0x2000), 0x9100_43ff, 0xd65f_03c0]),
    function("q", at: 0x2000, [0xd100_83ff, bl(from: 0x2004, to: 0x1000), 0x9100_83ff, 0xd65f_03c0]),
  ]
  #expect(
    stackVerdict(
      functions: framed, annotations: .init(text: "activations p 2\nactivations q 1\n")!,
      stackBytes: 32768)
      == .within(.init(maximumDepth: 64, deepest: "p", functionCount: 2, edgeCount: 2)))
  #expect(
    stackVerdict(
      functions: framed, annotations: .init(text: "activations p 2\n")!, stackBytes: 32768)
      == .violations([.indirectRecursion(function: "q")]))

  #expect(
    stackVerdict(
      functions: dynamic, annotations: .init(text: "frame d 0\nframe gone 0\n")!, stackBytes: 32768)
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

@Test func stackImageRejectsWhatIsNotAnAarch64Image() {
  #expect(throws: StackImageError.notAarch64ELF64) { try stackFunctions(elf: []) }
  var header = [UInt8](repeating: 0, count: 64)
  header.replaceSubrange(0..<6, with: [0x7f, 0x45, 0x4c, 0x46, 2, 1])
  header[18] = 62  // x86-64
  #expect(throws: StackImageError.notAarch64ELF64) { try stackFunctions(elf: header) }
  header[18] = 183
  header[58] = 64  // section header size; no sections
  #expect(throws: StackImageError.noSymbols) { try stackFunctions(elf: header) }
  header[40] = 0xff  // section table past the end
  header[41] = 0xff
  header[60] = 1
  #expect(throws: StackImageError.truncated) { try stackFunctions(elf: header) }
}

/// A chain of 100,000 functions with one call each; the check is linear in
/// functions plus edges.
@Test func stackVerdictScalesLinearlyInFunctions() {
  let count = 100_000
  var functions: [StackFunction] = []
  functions.reserveCapacity(count)
  for index in 0..<count {
    let address = 0x10_0000 + UInt64(index) * 16
    let next = index + 1 < count ? bl(from: address + 4, to: address + 16) : 0xd503_201f
    functions.append(function("f\(index)", at: address, [0xd100_43ff, next, 0x9100_43ff, 0xd65f_03c0]))
  }
  let clock = ContinuousClock()
  var verdict = StackVerdict.violations([])
  let elapsed = clock.measure {
    verdict = stackVerdict(functions: functions, annotations: .init(), stackBytes: 4_000_000)
  }
  #expect(
    verdict
      == .within(
        .init(maximumDepth: 1_600_000, deepest: "f0", functionCount: count, edgeCount: count - 1)))
  print("stack depth check: \(count) functions in \(elapsed)")
  #expect(elapsed < .seconds(20))
}

/// `cmp x8,#2; b.hi; nop; adr x9,table; adr x10,base; mov w1,#1;
/// ldrb w11,[x9,x8]; add x10,x10,x11,lsl #2; br x10`, then four `ret`s; the
/// table follows at 0x2000.
private let tableWords: [UInt32] = [
  0xf100_091f,  // 0x1000 cmp x8, #2
  0x5400_0168,  // 0x1004 b.hi 0x1030
  0xd503_201f,  // 0x1008 nop
  0x1000_7fc9,  // 0x100c adr x9, 0x2004
  0x1000_00aa,  // 0x1010 adr x10, 0x1024
  0x5280_0021,  // 0x1014 mov w1, #1
  0x3868_692b,  // 0x1018 ldrb w11, [x9, x8]
  0x8b0b_094a,  // 0x101c add x10, x10, x11, lsl #2
  0xd61f_0140,  // 0x1020 br x10
  0xd65f_03c0, 0xd65f_03c0, 0xd65f_03c0, 0xd65f_03c0,
]

private func tableTargets(
  _ words: [UInt32] = tableWords, table: [UInt8] = [0, 1, 2], landings: Set<UInt64> = [0x1030]
) -> [UInt64]? {
  let placed = words.enumerated().map { (address: 0x1000 + UInt64($0.offset) * 4, word: $0.element) }
  return jumpTableTargets(words: placed, position: 8, landings: landings) { address, count in
    address >= 0x2004 && Int(address - 0x2004) + count <= table.count
      ? Array(table[Int(address - 0x2004)..<Int(address - 0x2004) + count]) : nil
  }
}

@Test func stackJumpTableIsProvenFromItsCompareAndItsEntries() {
  #expect(tableTargets() == [0x1024, 0x1028, 0x102c])
  // b.hs admits one index fewer than b.hi.
  var words = tableWords
  words[1] = 0x5400_0162
  #expect(tableTargets(words) == [0x1024, 0x1028])
  // A 32-bit compare bounds the index when the instruction before it wrote
  // the 32-bit register: `sub w8, w8, #1; cmp w8, #2`.
  words = [0x5100_0508, 0x7100_091f] + tableWords[1...]
  let placed = words.enumerated().map { (address: 0xffc + UInt64($0.offset) * 4, word: $0.element) }
  #expect(
    jumpTableTargets(words: placed, position: 9, landings: [0x1030]) { address, count in
      address == 0x2004 && count == 3 ? [0, 1, 2] : nil
    } == [0x1024, 0x1028, 0x102c])
}

@Test func stackJumpTableRefusesWhatItCannotProve() {
  // The table is not in read-only memory, or ends before the last entry.
  #expect(tableTargets(table: [0, 1]) == nil)
  // A branch of the image lands between the compare and the jump.
  #expect(tableTargets(landings: [0x1030, 0x1010]) == nil)
  #expect(tableTargets(landings: [0x1030, 0x1004]) == nil)
  var words = tableWords
  words[1] = 0xd503_201f  // no conditional branch after the compare
  #expect(tableTargets(words) == nil)
  words = tableWords
  words[0] = 0x7100_091f  // cmp w8: the high half of the index is unbounded
  #expect(tableTargets(words) == nil)
  words = tableWords
  words[5] = 0x5280_0028  // mov w8, #1 replaces the compared index
  #expect(tableTargets(words) == nil)
  words = tableWords
  words[5] = 0xf940_0129  // ldr x9, [x9]: not part of the sequence
  #expect(tableTargets(words) == nil)
  words = tableWords
  words[8] = 0xd61f_0160  // br x11: the entry, not the computed target
  #expect(tableTargets(words) == nil)
}

@Test func stackVerdictHonoursAliasesAndProvenJumps() {
  var switcher = function("switcher", at: 0x1000, tableWords)
  #expect(
    stackVerdict(functions: [switcher], annotations: .init(), stackBytes: 1000)
      == .violations([.indirectJump(function: "switcher")]))
  switcher.localJumps = [0x1020]
  #expect(
    stackVerdict(functions: [switcher], annotations: .init(), stackBytes: 1000)
      == .within(.init(maximumDepth: 0, deepest: "switcher", functionCount: 1, edgeCount: 0)))

  // `image_start` and `entry` name one address; facts stated for either apply.
  var entry = function("image_start", at: 0x3000, [0x9100_001f, 0xd65f_03c0])  // mov sp, x0
  entry.aliases = ["entry"]
  let stated = StackAnnotations(text: "frame entry 48\n")!
  #expect(
    stackVerdict(functions: [entry], annotations: stated, stackBytes: 1000)
      == .within(.init(maximumDepth: 48, deepest: "image_start", functionCount: 1, edgeCount: 0)))
}
