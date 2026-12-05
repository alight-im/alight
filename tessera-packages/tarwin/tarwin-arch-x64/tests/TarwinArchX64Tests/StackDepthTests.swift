import Foundation
import TarwinStackDepthX64
import Testing

private func effect(_ bytes: [UInt8], at address: UInt64 = 0) -> StackEffect? {
  guard let decoded = stackInstruction(code: bytes[...], at: 0, address: address),
    decoded.length == bytes.count
  else { return nil }
  return decoded.effect
}

@Test func stackInstructionDecodesEveryStackPointerWrite() {
  #expect(effect([0x55]) == .adjust(-8))  // push rbp
  #expect(effect([0x41, 0x54]) == .adjust(-8))  // push r12
  #expect(effect([0x6a, 0x00]) == .adjust(-8))  // push 0
  #expect(effect([0x68, 0x78, 0x56, 0x34, 0x12]) == .adjust(-8))  // push 0x12345678
  #expect(effect([0xff, 0x30]) == .adjust(-8))  // push [rax]
  #expect(effect([0x9c]) == .adjust(-8))  // pushfq
  #expect(effect([0x5d]) == .adjust(8))  // pop rbp
  #expect(effect([0x41, 0x5c]) == .adjust(8))  // pop r12
  #expect(effect([0x9d]) == .adjust(8))  // popfq
  #expect(effect([0x48, 0x83, 0xec, 0x20]) == .adjust(-32))  // sub rsp, 32
  #expect(effect([0x48, 0x81, 0xec, 0x00, 0x10, 0x00, 0x00]) == .adjust(-4096))  // sub rsp, 4096
  #expect(effect([0x48, 0x83, 0xc4, 0x20]) == .adjust(32))  // add rsp, 32
  #expect(effect([0x48, 0x8d, 0x64, 0x24, 0x20]) == .adjust(32))  // lea rsp, [rsp + 32]
  #expect(effect([0x48, 0x83, 0xe4, 0xf0]) == .adjust(-15))  // and rsp, -16
  #expect(effect([0x48, 0x89, 0xe5]) == .frameSave)  // mov rbp, rsp
  #expect(effect([0x48, 0x8b, 0xec]) == .frameSave)  // mov rbp, rsp (load form)
  #expect(effect([0x48, 0x89, 0xec]) == .frameRestore(0))  // mov rsp, rbp
  #expect(effect([0xc9]) == .frameRestore(8))  // leave
  #expect(effect([0x48, 0x8d, 0x65, 0xf0]) == .frameRestore(-16))  // lea rsp, [rbp - 16]
  #expect(effect([0x48, 0x89, 0xc4]) == .dynamic)  // mov rsp, rax
  #expect(effect([0x48, 0x8b, 0x67, 0x08]) == .dynamic)  // mov rsp, [rdi + 8]
  #expect(effect([0x48, 0x29, 0xc4]) == .dynamic)  // sub rsp, rax
  #expect(effect([0x48, 0x83, 0xe4, 0x0f]) == .dynamic)  // and rsp, 15
  #expect(effect([0x5c]) == .dynamic)  // pop rsp
  #expect(effect([0x48, 0x94]) == .dynamic)  // xchg rax, rsp
  #expect(effect([0x48, 0x8d, 0x24, 0x08]) == .dynamic)  // lea rsp, [rax + rcx]
  #expect(effect([0xc8, 0x20, 0x00, 0x00]) == .dynamic)  // enter 32, 0
}

@Test func stackInstructionLeavesOtherInstructionsAlone() {
  #expect(effect([0x48, 0x89, 0xe0]) == .other)  // mov rax, rsp
  #expect(effect([0x48, 0x89, 0x44, 0x24, 0x08]) == .other)  // mov [rsp + 8], rax
  #expect(effect([0x48, 0x83, 0xfc, 0x20]) == .other)  // cmp rsp, 32
  #expect(effect([0x48, 0xf7, 0xc4, 0x0f, 0x00, 0x00, 0x00]) == .other)  // test rsp, 15
  #expect(effect([0x48, 0x8d, 0x44, 0x24, 0xf8]) == .other)  // lea rax, [rsp - 8]
  #expect(effect([0x49, 0x89, 0xc4]) == .other)  // mov r12, rax
  #expect(effect([0xf3, 0x0f, 0x1e, 0xfa]) == .other)  // endbr64
  #expect(effect([0xf4]) == .other)  // hlt
  #expect(effect([0x0f, 0x05]) == .other)  // syscall
}

@Test func stackInstructionDecodesControlTransfers() {
  #expect(effect([0xe8, 0x0b, 0x00, 0x00, 0x00], at: 0x1000) == .call(0x1010))
  #expect(effect([0xe8, 0xfb, 0xff, 0xff, 0xff], at: 0x1000) == .call(0x1000))
  #expect(effect([0xe9, 0x00, 0x01, 0x00, 0x00], at: 0x1000) == .jump(0x1105))
  #expect(effect([0xeb, 0xfe], at: 0x1000) == .jump(0x1000))
  #expect(effect([0x75, 0x10], at: 0x1000) == .branch(0x1012))  // jne
  #expect(effect([0x0f, 0x84, 0x00, 0x02, 0x00, 0x00], at: 0x1000) == .branch(0x1206))  // je
  #expect(effect([0xff, 0xd3]) == .indirectCall)  // call rbx
  #expect(effect([0xff, 0x15, 0x00, 0x00, 0x00, 0x00]) == .indirectCall)  // call [rip]
  #expect(effect([0x41, 0xff, 0xe0]) == .indirectJump)  // jmp r8
  #expect(effect([0xc3]) == .leave)  // ret
  #expect(effect([0xc2, 0x08, 0x00]) == .leave)  // ret 8
  #expect(effect([0x48, 0xcf]) == .leave)  // iretq
  #expect(effect([0x48, 0x0f, 0x07]) == .leave)  // sysretq
  #expect(effect([0xf2, 0x0f, 0x01, 0xca]) == .leave)  // erets
  #expect(effect([0xf3, 0x0f, 0x01, 0xca]) == .leave)  // eretu
  #expect(effect([0x0f, 0x0b]) == .stop)  // ud2
  #expect(effect([0x90]) == .padding)  // nop
  #expect(effect([0x0f, 0x1f, 0x44, 0x00, 0x00]) == .padding)  // nop dword [rax + rax]
  #expect(effect([0xcc]) == .padding)  // int3
}

/// Each row is one whole instruction; the decoder must consume exactly it.
@Test func stackInstructionMeasuresEveryEncodingForm() {
  let instructions: [[UInt8]] = [
    [0x48, 0xb8, 1, 2, 3, 4, 5, 6, 7, 8],  // movabs rax, imm64
    [0xb8, 1, 2, 3, 4],  // mov eax, imm32
    [0x66, 0xb8, 1, 2],  // mov ax, imm16
    [0xa1, 1, 2, 3, 4, 5, 6, 7, 8],  // mov eax, [moffs64]
    [0x66, 0x81, 0xc1, 0x34, 0x12],  // add cx, 0x1234
    [0xf6, 0xc1, 0x01],  // test cl, 1
    [0xf7, 0xd8],  // neg eax
    [0x48, 0x8b, 0x04, 0x25, 1, 2, 3, 4],  // mov rax, [abs32]
    [0x48, 0x8b, 0x05, 1, 2, 3, 4],  // mov rax, [rip + disp32]
    [0x48, 0x8b, 0x84, 0xc8, 1, 2, 3, 4],  // mov rax, [rax + rcx*8 + disp32]
    [0x65, 0x48, 0x8b, 0x04, 0x25, 0, 0, 0, 0],  // mov rax, gs:[0]
    [0xf0, 0x65, 0x4c, 0x0f, 0xc1, 0x2c, 0x25, 0, 0, 0, 0],  // lock xadd gs:[0], r13
    [0x0f, 0x01, 0xf8],  // swapgs
    [0x0f, 0x30],  // wrmsr
    [0x0f, 0xae, 0xe8],  // lfence
    [0x48, 0x0f, 0x38, 0xf6, 0x06],  // wrssq [rsi], rax
    [0xf3, 0x0f, 0x01, 0x2e],  // rstorssp [rsi]
    [0x66, 0x0f, 0x3a, 0x0f, 0xc1, 0x08],  // palignr xmm0, xmm1, 8
    [0x0f, 0x29, 0x04, 0x24],  // movaps [rsp], xmm0
    [0xc5, 0xf8, 0x77],  // vzeroupper
    [0xc5, 0xfc, 0x28, 0x04, 0x24],  // vmovaps ymm0, [rsp]
    [0xc4, 0xe3, 0x7d, 0x19, 0xc1, 0x01],  // vextractf128 xmm1, ymm0, 1
    [0x62, 0xf1, 0x7c, 0x48, 0x28, 0x04, 0x24],  // vmovaps zmm0, [rsp]
    [0x62, 0xf1, 0x7c, 0x48, 0x28, 0x44, 0x24, 0x01],  // vmovaps zmm0, [rsp + 64]
  ]
  for bytes in instructions {
    #expect(effect(bytes) == .other, "\(bytes)")
    // The same instruction with bytes after it has the same length.
    #expect(stackInstruction(code: (bytes + [0x90, 0x90])[...], at: 0, address: 0)?.length == bytes.count)
  }
}

@Test func stackInstructionRefusesWhatIsNotLongModeCode() {
  #expect(stackInstruction(code: [0x06][...], at: 0, address: 0) == nil)  // push es
  #expect(stackInstruction(code: [0xea, 0, 0, 0, 0, 0, 0][...], at: 0, address: 0) == nil)  // far jmp
  #expect(stackInstruction(code: [0xe8, 0x00][...], at: 0, address: 0) == nil)  // cut short
  #expect(stackInstruction(code: [0x48][...], at: 0, address: 0) == nil)
  #expect(stackInstruction(code: [UInt8](repeating: 0x66, count: 16)[...], at: 0, address: 0) == nil)
  #expect(stackEffects(code: [0x55, 0x06, 0x5d][...], address: 0) == [.adjust(-8), .undecodable])
  // Zero fill after a return is padding, not `add [rax], al`.
  #expect(stackEffects(code: [0xc3, 0x00, 0x00, 0x00][...], address: 0) == [.leave, .padding, .padding, .padding])
  #expect(
    stackVerdict(
      functions: [StackFunction(name: "t", address: 0x1000, code: [0x06])], annotations: .init(),
      stackBytes: 24576) == .violations([.undecodable(function: "t")]))
  // The same bytes pass once the symbol is declared foreign.
  #expect(
    stackVerdict(
      functions: [StackFunction(name: "t", address: 0x1000, code: [0x06])],
      annotations: .init(text: "foreign t\n")!, stackBytes: 24576)
      == .within(.init(maximumDepth: 0, deepest: "t", functionCount: 1, edgeCount: 0)))
}

private func call(from: UInt64, to: UInt64) -> [UInt8] {
  let relative = UInt32(truncatingIfNeeded: Int64(to) - Int64(from) - 5)
  return [0xe8] + (0..<4).map { UInt8(truncatingIfNeeded: relative >> ($0 * 8)) }
}

private let sub32: [UInt8] = [0x48, 0x83, 0xec, 0x20]
private let add32: [UInt8] = [0x48, 0x83, 0xc4, 0x20]
private let ret: [UInt8] = [0xc3]

@Test func stackVerdictSumsFramesAlongTheDeepestPath() {
  // Each function owns its return address: a is 8 + 32, b is 8 + 56.
  let functions = [
    StackFunction(
      name: "a", address: 0x1000, code: sub32 + call(from: 0x1004, to: 0x2000) + add32 + ret),
    StackFunction(
      name: "b", address: 0x2000, code: [0x48, 0x83, 0xec, 0x38, 0x48, 0x83, 0xc4, 0x38] + ret),
  ]
  #expect(
    stackVerdict(functions: functions, annotations: .init(), stackBytes: 130)
      == .within(.init(maximumDepth: 104, deepest: "a", functionCount: 2, edgeCount: 1)))
  // 80% of 129 is 103.
  #expect(
    stackVerdict(functions: functions, annotations: .init(), stackBytes: 129)
      == .violations([.overBudget(depth: 104, budget: 103, deepest: "a")]))
}

@Test func stackVerdictFollowsTheFramePointer() {
  // push rbp; mov rbp, rsp; sub rsp, 32; and rsp, -16; leave; ret; then a
  // second exit block that restores through the frame pointer again.
  let code: [UInt8] =
    [0x55, 0x48, 0x89, 0xe5] + sub32 + [0x48, 0x83, 0xe4, 0xf0, 0xc9] + ret
    + [0x48, 0x8d, 0x65, 0xf8, 0x5d] + ret
  #expect(
    stackVerdict(
      functions: [StackFunction(name: "f", address: 0x1000, code: code)], annotations: .init(),
      stackBytes: 24576)
      == .within(.init(maximumDepth: 8 + 8 + 32 + 15, deepest: "f", functionCount: 1, edgeCount: 0)))
  // Restoring from a frame pointer the function never set is not bounded.
  #expect(
    stackVerdict(
      functions: [StackFunction(name: "g", address: 0x1000, code: [0xc9] + ret)],
      annotations: .init(), stackBytes: 24576) == .violations([.dynamicStackPointer(function: "g")]))
}

@Test func stackVerdictChargesEveryWayOutOfAFunction() {
  // a: sub rsp, 32; jne c; falls into b. b: sub rsp, 32; add; ret. c: 8 + 56.
  let a = StackFunction(name: "a", address: 0x1000, code: sub32 + [0x0f, 0x85, 0xf6, 0x0f, 0x00, 0x00])
  let b = StackFunction(name: "b", address: 0x100a, code: sub32 + add32 + ret)
  let c = StackFunction(
    name: "c", address: 0x2000, code: [0x48, 0x83, 0xec, 0x38, 0x48, 0x83, 0xc4, 0x38] + ret)
  #expect(a.end == b.address)
  #expect(
    stackVerdict(functions: [c, b, a], annotations: .init(), stackBytes: 24576)
      == .within(.init(maximumDepth: 40 + 64, deepest: "a", functionCount: 3, edgeCount: 2)))
  // Without the branch only the fall-through remains.
  let plain = StackFunction(name: "a", address: 0x1006, code: sub32)
  #expect(
    stackVerdict(functions: [plain, b], annotations: .init(), stackBytes: 24576)
      == .within(.init(maximumDepth: 80, deepest: "a", functionCount: 2, edgeCount: 1)))
}

@Test func stackVerdictJoinsALoopThatSpansLabels() {
  // f: push rbx. access (a label a fault handler knows): nop; jne f+1; pop rbx; ret.
  let f = StackFunction(name: "f", address: 0x1000, code: [0x53, 0x90], declared: true)
  let access = StackFunction(name: "access", address: 0x1002, code: [0x90, 0x75, 0xfc, 0x5b] + ret)
  #expect(
    stackVerdict(functions: [f, access], annotations: .init(), stackBytes: 24576)
      == .within(.init(maximumDepth: 16, deepest: "f", functionCount: 1, edgeCount: 0)))
  // The label stands for its function as a declared callee and cannot carry
  // facts of its own.
  let caller = StackFunction(name: "k", address: 0x2000, code: [0xff, 0xd3] + ret, declared: true)
  #expect(
    stackVerdict(
      functions: [f, access, caller], annotations: .init(text: "calls k access\n")!,
      stackBytes: 24576)
      == .within(.init(maximumDepth: 24, deepest: "k", functionCount: 2, edgeCount: 1)))
  #expect(
    stackVerdict(
      functions: [f, access], annotations: .init(text: "frame access 0\n")!, stackBytes: 24576)
      == .violations([.unknownAnnotatedSymbol("access")]))
  // A declared function is never absorbed: the jump back is a call cycle.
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
  // f: call 1f; ret; 1: ret. The call targets a label inside f.
  let local = [StackFunction(name: "f", address: 0x1000, code: [0xe8, 0x01, 0x00, 0x00, 0x00] + ret + ret)]
  #expect(
    stackVerdict(functions: local, annotations: .init(), stackBytes: 24576)
      == .violations([.dynamicStackPointer(function: "f")]))
  #expect(
    stackVerdict(functions: local, annotations: .init(text: "frame f 16\n")!, stackBytes: 24576)
      == .within(.init(maximumDepth: 16, deepest: "f", functionCount: 1, edgeCount: 0)))
}

@Test func stackVerdictRefusesWhatItCannotBound() {
  let dynamic = [StackFunction(name: "d", address: 0x1000, code: [0x48, 0x89, 0xc4] + ret)]
  #expect(
    stackVerdict(functions: dynamic, annotations: .init(), stackBytes: 24576)
      == .violations([.dynamicStackPointer(function: "d")]))
  #expect(
    stackVerdict(
      functions: dynamic, annotations: .init(text: "frame d 64\n")!, stackBytes: 24576)
      == .within(.init(maximumDepth: 64, deepest: "d", functionCount: 1, edgeCount: 0)))

  let indirect = [StackFunction(name: "i", address: 0x1000, code: [0xff, 0xd3, 0x41, 0xff, 0xe0])]
  #expect(
    stackVerdict(functions: indirect, annotations: .init(), stackBytes: 24576)
      == .violations([.indirectCall(function: "i"), .indirectJump(function: "i")]))

  // Calls into code that is no function of the image are charged the stack
  // the annotation states for them, on top of the caller's own frame.
  let external = [StackFunction(name: "e", address: 0x1000, code: [0xff, 0xd3] + ret)]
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

  let outside = [StackFunction(name: "o", address: 0x1000, code: call(from: 0x1000, to: 0x9000) + ret)]
  #expect(
    stackVerdict(functions: outside, annotations: .init(), stackBytes: 24576)
      == .violations([.callOutsideImage(function: "o", target: 0x9000)]))

  let cycle = [
    StackFunction(name: "p", address: 0x1000, code: call(from: 0x1000, to: 0x2000) + ret),
    StackFunction(name: "q", address: 0x2000, code: call(from: 0x2000, to: 0x1000) + ret),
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

private func littleEndian32(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func littleEndian64(_ value: UInt64) -> [UInt8] {
  (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func instructionBytes(_ instructions: [[UInt8]], start: UInt64 = 0x1000) -> [(address: UInt64, bytes: [UInt8])] {
  var address = start
  return instructions.map { bytes in
    let instruction = (address: address, bytes: bytes)
    address += UInt64(bytes.count)
    return instruction
  }
}

private func readTableBytes(_ table: [UInt8], base: UInt64, address: UInt64, count: Int) -> [UInt8]? {
  guard address >= base, Int(address - base) + count <= table.count else { return nil }
  return Array(table[Int(address - base)..<Int(address - base) + count])
}

/// The position-independent sequence at 0x1000: compare rdi with two, jump
/// away above it, form the table address with RIP-relative lea, load a signed
/// 32-bit entry, add the table base and jump through it. The table is at
/// 0x2000 and the three targets are the returns after the jump.
private let relativeTableInstructions: [[UInt8]] = [
  [0x48, 0x83, 0xff, 0x02],  // cmpq $2, %rdi
  [0x77, 0x2a],  // ja 0x1030
  [0x48, 0x8d, 0x05] + littleEndian32(0x2000 - 0x100d),  // leaq 0x2000(%rip), %rax
  [0x48, 0x63, 0x0c, 0xb8],  // movslq (%rax,%rdi,4), %rcx
  [0x48, 0x01, 0xc1],  // addq %rax, %rcx
  [0xff, 0xe1],  // jmpq *%rcx
  [0xc3], [0xc3], [0xc3],
]

private func relativeTableBytes() -> [UInt8] {
  ([0x1016, 0x1017, 0x1018] as [UInt64]).flatMap {
    littleEndian32(UInt32(truncatingIfNeeded: Int64(bitPattern: $0) - 0x2000))
  }
}

private func relativeTableTargets(
  instructions: [[UInt8]] = relativeTableInstructions, table: [UInt8]? = nil, landings: Set<UInt64> = [0x1030]
) -> [UInt64]? {
  let bytes = table ?? relativeTableBytes()
  return jumpTableTargets(instructions: instructionBytes(instructions), position: 5, landings: landings) {
    address, count in readTableBytes(bytes, base: 0x2000, address: address, count: count)
  }
}

@Test func stackJumpTableIsProvenFromItsCompareAndRelativeEntries() {
  #expect(relativeTableTargets() == [0x1016, 0x1017, 0x1018])
  // jae admits one entry fewer than ja for the same compare immediate.
  var instructions = relativeTableInstructions
  instructions[1] = [0x73, 0x2a]
  #expect(relativeTableTargets(instructions: instructions) == [0x1016, 0x1017])
}

@Test func stackJumpTableRefusesARelativeSequenceItCannotProve() {
  // The table ends before the last entry.
  #expect(relativeTableTargets(table: Array(relativeTableBytes().dropLast())) == nil)
  // A branch of the image lands inside the guarded sequence.
  #expect(relativeTableTargets(landings: [0x1030, 0x1006]) == nil)
  #expect(relativeTableTargets(landings: [0x1030, 0x1004]) == nil)
  var instructions = relativeTableInstructions
  instructions[1] = [0x90, 0x90]  // no conditional branch after the compare
  #expect(relativeTableTargets(instructions: instructions) == nil)
  instructions = relativeTableInstructions
  instructions[2] = [0xbf, 1, 0, 0, 0]  // movl $1, %edi replaces the compared index
  #expect(relativeTableTargets(instructions: instructions) == nil)
  instructions = relativeTableInstructions
  instructions[4] = [0x48, 0x29, 0xc1]  // subq, not the target add
  #expect(relativeTableTargets(instructions: instructions) == nil)
  instructions = relativeTableInstructions
  instructions[5] = [0xff, 0xe0]  // jmpq *%rax: the table base, not the computed target
  #expect(relativeTableTargets(instructions: instructions) == nil)
}

/// The absolute sequence: compare rdi with two, jump away above it and read
/// the target directly from eight-byte table entries at 0x2000.
private let absoluteTableInstructions: [[UInt8]] = [
  [0x48, 0x83, 0xff, 0x02],  // cmpq $2, %rdi
  [0x77, 0x28],  // ja 0x1030
  [0xff, 0x24, 0xfd] + littleEndian32(0x2000),  // jmpq *0x2000(,%rdi,8)
  [0xc3], [0xc3], [0xc3],
]

private func absoluteTableBytes() -> [UInt8] {
  ([0x100d, 0x100e, 0x100f] as [UInt64]).flatMap(littleEndian64)
}

@Test func stackJumpTableIsProvenFromAbsoluteEntries() {
  let instructions = instructionBytes(absoluteTableInstructions)
  let table = absoluteTableBytes()
  #expect(
    jumpTableTargets(instructions: instructions, position: 2, landings: [0x1030]) { address, count in
      readTableBytes(table, base: 0x2000, address: address, count: count)
    } == [0x100d, 0x100e, 0x100f])
  // A memory jump with no index register is not the absolute table form.
  var wrong = absoluteTableInstructions
  wrong[2] = [0xff, 0x24, 0x25] + littleEndian32(0x2000)
  #expect(
    jumpTableTargets(instructions: instructionBytes(wrong), position: 2, landings: [0x1030]) { address, count in
      readTableBytes(table, base: 0x2000, address: address, count: count)
    } == nil)
}

@Test func stackJumpTableIsProvenFromALargeCodeModelBase() {
  // movabsq $0x2000, %rax; jmpq *(%rax,%rdi,8), as large-code-model LLVM
  // emits when the table address cannot be a signed 32-bit displacement.
  let instructions = instructionBytes([
    [0x48, 0x83, 0xff, 0x02],
    [0x77, 0x28],
    [0x48, 0xb8] + littleEndian64(0x2000),
    [0xff, 0x24, 0xf8],
    [0xc3], [0xc3], [0xc3],
  ])
  let table = ([0x1013, 0x1014, 0x1015] as [UInt64]).flatMap(littleEndian64)
  #expect(
    jumpTableTargets(instructions: instructions, position: 3, landings: [0x1030]) { address, count in
      readTableBytes(table, base: 0x2000, address: address, count: count)
    } == [0x1013, 0x1014, 0x1015])
  // Replacing the compared index before the memory jump is not the guarded table.
  let overwritten = instructionBytes([
    [0x48, 0x83, 0xff, 0x02],
    [0x77, 0x28],
    [0xbf, 1, 0, 0, 0],
    [0x48, 0xb8] + littleEndian64(0x2000),
    [0xff, 0x24, 0xf8],
    [0xc3], [0xc3], [0xc3],
  ])
  #expect(
    jumpTableTargets(instructions: overwritten, position: 4, landings: [0x1030]) { address, count in
      readTableBytes(table, base: 0x2000, address: address, count: count)
    } == nil)
}

@Test func stackAnnotationsRejectMalformedLines() {
  #expect(StackAnnotations(text: "# only a comment\n\nframe a 16 # trailing\n")?.frames == ["a": 16])
  #expect(StackAnnotations(text: "foreign a\n")?.foreign == ["a"])
  #expect(StackAnnotations(text: "frame a\n") == nil)
  #expect(StackAnnotations(text: "frame a -1\n") == nil)
  #expect(StackAnnotations(text: "frame a 1\nframe a 2\n") == nil)
  #expect(StackAnnotations(text: "activations a 0\n") == nil)
  #expect(StackAnnotations(text: "calls a\n") == nil)
  #expect(StackAnnotations(text: "foreign\n") == nil)
  #expect(StackAnnotations(text: "exempt a\n") == nil)
  #expect(StackAnnotations(text: "external a\n") == nil)
  #expect(StackAnnotations(text: "external a 8\nexternal a 8\n") == nil)
}

@Test func stackImageRejectsWhatIsNotAnX64Image() {
  #expect(throws: StackImageError.wrongMachine) { try stackFunctions(elf: []) }
  var header = [UInt8](repeating: 0, count: 64)
  header.replaceSubrange(0..<6, with: [0x7f, 0x45, 0x4c, 0x46, 2, 1])
  header[18] = 183  // aarch64
  #expect(throws: StackImageError.wrongMachine) { try stackFunctions(elf: header) }
  header[18] = 62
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
      let next = index + 1 < count ? call(from: address + 4, to: address + 16) : [0x90]
      functions.append(
        StackFunction(name: "f\(index)", address: address, code: [0x48, 0x83, 0xec, 0x08] + next + [0x48, 0x83, 0xc4, 0x08] + ret))
    }
    verdict = stackVerdict(functions: functions, annotations: .init(), stackBytes: 4_000_000)
  }
  #expect(
    verdict
      == .within(
        .init(maximumDepth: 1_600_000, deepest: "f0", functionCount: count, edgeCount: count - 1)))
  print("x64 stack depth check: \(count) functions decoded and checked in \(elapsed)")
  #expect(elapsed < .seconds(20))
}

@Test func stackVerdictAcceptsAnyNameOfAFunction() {
  // `image_start` and `entry` name one address; facts stated for either apply.
  var entry = StackFunction(name: "image_start", address: 0x3000, code: [0x48, 0x89, 0xc4] + ret)
  entry.aliases = ["entry"]
  #expect(
    stackVerdict(
      functions: [entry], annotations: .init(text: "frame entry 48\n")!, stackBytes: 1000)
      == .within(.init(maximumDepth: 48, deepest: "image_start", functionCount: 1, edgeCount: 0)))
  // A stated call edge may name its callee by an alias too. The caller's
  // frame is its 32 bytes and the return address its call pushes.
  let caller = StackFunction(
    name: "caller", address: 0x4000, code: sub32 + [0xff, 0xd3] + add32 + ret)
  let alone = stackVerdict(
    functions: [caller], annotations: .init(text: "external caller 0\n")!, stackBytes: 1000)
  let joined = stackVerdict(
    functions: [entry, caller],
    annotations: .init(text: "frame entry 48\ncalls caller entry\n")!, stackBytes: 1000)
  if case .within(let base) = alone, case .within(let both) = joined {
    #expect(both.maximumDepth == base.maximumDepth + 48)
    #expect(both.deepest == "caller")
    #expect(both.edgeCount == 1)
  } else {
    Issue.record("an alias was not accepted: \(alone) \(joined)")
  }
}

@Test func stackVerdictBoundsACycleOnlyByAStatedActivationLimit() {
  let cycle = [
    StackFunction(
      name: "p", address: 0x1000, code: sub32 + call(from: 0x1004, to: 0x2000) + add32 + ret),
    StackFunction(
      name: "q", address: 0x2000, code: sub32 + call(from: 0x2004, to: 0x1000) + add32 + ret),
  ]
  func depth(_ text: String) -> Int? {
    if case .within(let report) = stackVerdict(
      functions: cycle, annotations: .init(text: text)!, stackBytes: 1_000_000)
    {
      return Int(report.maximumDepth)
    }
    return nil
  }
  #expect(depth("") == nil)
  // One function's limit does not bound the other's activations.
  #expect(depth("activations p 2\n") == nil)
  let twice = depth("activations p 2\nactivations q 2\n")
  let thrice = depth("activations p 3\nactivations q 3\n")
  #expect(twice != nil && thrice != nil)
  // One more activation of each: two 32-byte frames and two return addresses.
  if let twice, let thrice { #expect(thrice == twice + 80) }
}
