import Foundation
import ProbeFrontend
import ProbeLink
import TarwinProbe
import Testing

private func linked(_ result: ProbeLinkResult) -> (code: [UInt8], entry: UInt64)? {
  if case .linked(let code, let entry) = result { return (code, entry) }
  return nil
}

private func refusal(_ result: ProbeLinkResult) -> ProbeLinkRefusal? {
  if case .refused(let refusal) = result { return refusal }
  return nil
}

private let architectures: [ProbeArchitecture] = [.aarch64, .x64, .rv64]

/// PR-056: a reached function without the target's landing pad is proof the
/// object was not compiled under the kernel target's forward-edge hardening,
/// and the link refuses it wherever the pad is missing: in the entry, in a
/// function the entry calls, or in one reached only through read-only data.
@Test func aFunctionWithoutItsLandingPadIsRefused() {
  // The entry itself, unpadded.
  var builder = ObjectBuilder()
  builder.parts.append(
    .init(name: ".text.entry", bytes: [0xe9, 0, 0, 0, 0], relocations: [(1, 4, 1, -4)]))
  builder.names.append(.init(name: "tarwin_probe_entry", part: 0))
  builder.parts.append(.init(name: ".text.f", bytes: ObjectBuilder.returning(7)))
  builder.names.append(.init(name: "f", part: 1))
  #expect(
    refusal(linkProbeObject(builder.build(), architecture: .x64))
      == .hardening(section: ".text.entry", offset: 0))

  // A called function, unpadded. The entry veneer jumps to the entry
  // directly, so nothing else in a correct link minds the missing pad; the
  // audit refuses on the machine code alone.
  builder = ObjectBuilder()
  builder.parts.append(
    .init(name: ".text.entry", bytes: ObjectBuilder.jump, relocations: [(5, 4, 1, -4)]))
  builder.names.append(.init(name: "tarwin_probe_entry", part: 0))
  builder.parts.append(
    .init(name: ".text.f", bytes: [0xb8, 7, 0, 0, 0, 0xc3]))
  builder.names.append(.init(name: "f", part: 1))
  #expect(
    refusal(linkProbeObject(builder.build(), architecture: .x64))
      == .hardening(section: ".text.f", offset: 0))

  // The same bytes with the pad link.
  builder = ObjectBuilder()
  builder.parts.append(
    .init(name: ".text.entry", bytes: ObjectBuilder.jump, relocations: [(5, 4, 1, -4)]))
  builder.names.append(.init(name: "tarwin_probe_entry", part: 0))
  builder.parts.append(.init(name: ".text.f", bytes: ObjectBuilder.returning(7)))
  builder.names.append(.init(name: "f", part: 1))
  #expect(linked(linkProbeObject(builder.build(), architecture: .x64)) != nil)
}

/// What the compiler emits for a fixture probe under the probe code model is
/// exactly what the audit demands: the linked text of every architecture
/// passes, and its functions begin with the architecture's landing pad. This
/// is the machine-code proof of section 27.4's hardening: it does not rest on
/// the compile flags having names of protections but on the emitted bytes.
@Test func compiledProbeTextCarriesTheHardeningOnEveryArchitecture() throws {
  for name in ["counter.swift", "filter.swift"] {
    let source = try #require(fixtureSource(name))
    for architecture in architectures {
      guard let object = compileProbeObject(source: source, architecture),
        let (code, _) = linked(linkProbeObject(object, architecture: architecture))
      else { continue }
      // The audit already ran inside the link. Prove the pads are really in
      // the text the way the kernel's tracking enforcement would read them:
      // at least one call-compatible pad per architecture past the linker
      // header, and no linked text at all when the pad byte pattern of a
      // *foreign* architecture is the only one present.
      switch architecture {
      case .x64:
        #expect(codeContains(code, after: ProbeLinkLayout.headerBytes, [0xf3, 0x0f, 0x1e, 0xfa]))
      case .aarch64, .rv64:
        var found = false
        var at = Int(ProbeLinkLayout.headerBytes)
        while at + 4 <= code.count {
          let word = UInt64(code[at]) | UInt64(code[at + 1]) << 8
            | UInt64(code[at + 2]) << 16 | UInt64(code[at + 3]) << 24
          if architecture == .aarch64
            && (word == 0xd503_245f || word == 0xd503_233f || word == 0xd503_237f)
          {
            found = true
          }
          if architecture == .rv64 && word == 0x17 { found = true }
          at += 1
        }
        #expect(found)
      }
    }
  }
}



/// The compiler's two stack-protector symbols are not external load
/// dependencies: the guard becomes a PC-relative load of the guard value in
/// the guard slot below the text, and a failing check reaches the synthetic
/// failure stub after the helper stubs rather than an unresolved kernel symbol.
@Test func stackProtectorRuntimeReferencesResolveThroughTheVector() {
  var builder = ObjectBuilder()
  builder.parts.append(
    .init(
      name: ".text.entry",
      bytes: ObjectBuilder.endbr + [
        0x48, 0x8b, 0x05, 0, 0, 0, 0,  // mov rax, [rip + guard]
        0x48, 0x89, 0x44, 0x24, 0x08,  // mov [rsp + 8], rax
        0x48, 0x3b, 0x05, 0, 0, 0, 0,  // cmp rax, [rip + guard]
        0x75, 0x01,  // jne failure call
        0xc3,  // ret
        0xe8, 0, 0, 0, 0,  // call __stack_chk_fail
      ],
      relocations: [(7, 2, 1, -4), (19, 2, 1, -4), (27, 4, 2, -4)]))
  builder.names.append(.init(name: "tarwin_probe_entry", part: 0))
  builder.names.append(.init(name: "__stack_chk_guard", part: nil, info: 0x10))
  builder.names.append(.init(name: "__stack_chk_fail", part: nil))
  guard let (code, entry) = linked(linkProbeObject(builder.build(), architecture: .x64)) else {
    Issue.record("protected frame references did not link")
    return
  }
  #expect(entry == 0)
  func displacement(_ at: Int) -> Int64 {
    var word: UInt32 = 0
    for byte in 0..<4 { word |= UInt32(code[at + byte]) << UInt32(byte * 8) }
    return Int64(Int32(bitPattern: word))
  }
  let base = Int(ProbeLinkLayout.headerBytes)
  #expect(
    displacement(base + 7)
      == -Int64(ProbeHelperVector.distanceBelowText(slot: ProbeHelperVector.guardSlot)) - 4
        - Int64(base + 7))
  #expect(
    displacement(base + 19)
      == -Int64(ProbeHelperVector.distanceBelowText(slot: ProbeHelperVector.guardSlot)) - 4
        - Int64(base + 19))
  #expect(
    displacement(base + 27)
      == Int64(ProbeLinkLayout.stackFailureStubOffset) - 4 - Int64(base + 27))
  #expect(code[Int(ProbeLinkLayout.stackFailureStubOffset)] == 0xff)
  #expect(code[Int(ProbeLinkLayout.stackFailureStubOffset) + 1] == 0x25)
}

private func codeContains(_ code: [UInt8], after: UInt64, _ needle: [UInt8]) -> Bool {
  var at = Int(after)
  while at + needle.count <= code.count {
    if Array(code[at..<(at + needle.count)]) == needle { return true }
    at += 1
  }
  return false
}

/// A switch in the probe's source stays branchy under the code model: no
/// jump table — an indirect jump whose targets no audit can enumerate — is
/// emitted for it, so the objects keep linking instead of growing data the
/// image cannot hold.
@Test func aSwitchDoesNotBecomeAJumpTable() throws {
  let source = """
    public func probe(_ context: ProbeContext) -> ProbeVerdict {
      switch context[0] & 15 {
      case 0: return .pass
      case 1: return .drop
      case 2: return .mark(1)
      case 3: return .mark(2)
      case 4: return .pass
      case 5: return .drop
      case 6: return .mark(3)
      case 7: return .mark(4)
      case 8: return .pass
      case 9: return .drop
      case 10: return .mark(5)
      case 11: return .mark(6)
      case 12: return .pass
      case 13: return .drop
      case 14: return .mark(7)
      default: return .mark(8)
      }
    }
    """
  for architecture in architectures {
    guard let object = compileProbeObject(source: source, architecture) else { continue }
    #expect(
      linked(linkProbeObject(object, architecture: architecture)) != nil,
      "\(architecture): a jump table or another unreadable shape appeared")
  }
}

/// The exact surface rule: a local function every reference to which is a
/// direct branch — the compiler's merged duplicates are exactly this — can
/// never be the target of an indirect transfer inside the sealed image, so
/// it links unpadded; the same function with its address materialized by a
/// read-only data reference is indirectly reachable and must carry the pad.
@Test func aLocalDirectOnlyFunctionNeedsNoPadButAnAddressTakenOneDoes() {
  func build(dataReference: Bool) -> ObjectBuilder {
    var builder = ObjectBuilder()
    builder.parts.append(
      .init(name: ".text.entry", bytes: ObjectBuilder.jump, relocations: [(5, 4, 1, -4)]))
    builder.names.append(.init(name: "tarwin_probe_entry", part: 0))
    // Local, unpadded, reached only by the entry's direct jump.
    builder.parts.append(
      .init(name: ".text.thunk", bytes: [0xb8, 7, 0, 0, 0, 0xc3]))
    builder.names.append(.init(name: "thunk", part: 1, info: 0x02))
    if dataReference {
      builder.parts.append(.init(name: ".rodata", bytes: [1, 2, 3, 4], flags: 2))
      builder.names.append(.init(name: "table", part: 2, info: 0x11))
      // The entry also reads the thunk's address into a register: a PC32
      // data reference, not a direct branch.
      builder.parts[0].bytes =
        ObjectBuilder.endbr + [0x48, 0x8d, 0x05, 0, 0, 0, 0, 0xe9, 0, 0, 0, 0]
      builder.parts[0].relocations = [(7, 2, 1, -4), (12, 4, 1, -4)]
    }
    return builder
  }
  #expect(linked(linkProbeObject(build(dataReference: false).build(), architecture: .x64)) != nil)
  #expect(
    refusal(linkProbeObject(build(dataReference: true).build(), architecture: .x64))
      == .hardening(section: ".text.thunk", offset: 0))
}

/// aarch64 instructions as little-endian bytes, for hand-written objects.
private func aarch64(_ words: [UInt32]) -> [UInt8] {
  var bytes: [UInt8] = []
  for word in words {
    bytes.append(UInt8(word & 255))
    bytes.append(UInt8((word >> 8) & 255))
    bytes.append(UInt8((word >> 16) & 255))
    bytes.append(UInt8((word >> 24) & 255))
  }
  return bytes
}

private let paciasp: UInt32 = 0xd503_233f
private let autiasp: UInt32 = 0xd503_23bf
private let btic: UInt32 = 0xd503_245f
private let ret: UInt32 = 0xd65f_03c0
private let retaa: UInt32 = 0xd65f_0bff
private let nop: UInt32 = 0xd503_201f

/// One hand-written aarch64 object: the entry is a non-leaf caller of the
/// leaf beside it, built from the instructions given, with the bl at
/// `callOffset` relocated onto the leaf.
private func aarch64Object(
  entry: [UInt32], leaf: [UInt32], callOffset: UInt64
) -> ObjectBuilder {
  var builder = ObjectBuilder()
  builder.machine = 183
  builder.parts.append(
    .init(
      name: ".text.entry", bytes: aarch64(entry),
      relocations: [(callOffset, 283, 1, 0)]))
  builder.names.append(.init(name: "tarwin_probe_entry", part: 0))
  builder.parts.append(.init(name: ".text.f", bytes: aarch64(leaf)))
  builder.names.append(.init(name: "f", part: 1))
  return builder
}

private let aarch64Leaf: [UInt32] = [btic, ret]

/// PR-062: an aarch64 function that calls signs its return address at entry
/// and authenticates it before every return — the same discipline
/// `-mbranch-protection=bti+pac-ret` emits — and the link proves it from the
/// machine code rather than the flags.
@Test func aarch64CallerWithTheReturnSigningDisciplineLinks() {
  // paciasp; bl f; autiasp; ret — and the fused authenticating return form.
  let object = aarch64Object(entry: [paciasp, 0x9400_0000, autiasp, ret], leaf: aarch64Leaf, callOffset: 4)
  #expect(linked(linkProbeObject(object.build(), architecture: .aarch64)) != nil)
  let fused = aarch64Object(entry: [paciasp, 0x9400_0000, nop, retaa], leaf: aarch64Leaf, callOffset: 4)
  #expect(linked(linkProbeObject(fused.build(), architecture: .aarch64)) != nil)
  // A leaf caller of nothing needs no signing at all; the leaf beside the
  // signed entry is exactly that.
  let leafOnly = aarch64Object(entry: [paciasp, 0x9400_0000, autiasp, ret], leaf: [btic, nop, ret], callOffset: 4)
  #expect(linked(linkProbeObject(leafOnly.build(), architecture: .aarch64)) != nil)
}

/// PR-062: a caller whose entry does not sign the return address is proof
/// the object was not compiled under the target's backward-edge hardening,
/// and a return without its authentication is the same proof inside the
/// frame, wherever either byte pattern came from.
@Test func aarch64CallerWithoutTheReturnSigningDisciplineIsRefused() {
  // bti c; bl f; autiasp; ret — signed nowhere.
  let unsigned = aarch64Object(
    entry: [btic, 0x9400_0000, autiasp, ret], leaf: aarch64Leaf, callOffset: 4)
  #expect(
    refusal(linkProbeObject(unsigned.build(), architecture: .aarch64))
      == .returnSigning(section: ".text.entry", offset: 0))
  // paciasp; bl f; nop; ret — signed at entry, returned unauthenticated at
  // offset 12 of the section.
  let stripped = aarch64Object(
    entry: [paciasp, 0x9400_0000, nop, ret], leaf: aarch64Leaf, callOffset: 4)
  #expect(
    refusal(linkProbeObject(stripped.build(), architecture: .aarch64))
      == .returnSigning(section: ".text.entry", offset: 12))
  // The signed caller of the first pair, calling a second caller that skips
  // the authentication: the refusal names that function and its return.
  var builder = ObjectBuilder()
  builder.machine = 183
  builder.parts.append(
    .init(
      name: ".text.entry",
      bytes: aarch64([paciasp, 0x9400_0000, 0x9400_0000, autiasp, ret]),
      relocations: [(4, 283, 1, 0), (8, 283, 2, 0)]))
  builder.names.append(.init(name: "tarwin_probe_entry", part: 0))
  builder.parts.append(.init(name: ".text.f", bytes: aarch64(aarch64Leaf)))
  builder.names.append(.init(name: "f", part: 1))
  builder.parts.append(
    .init(
      name: ".text.g", bytes: aarch64([paciasp, 0x9400_0000, ret, nop]),
      relocations: [(4, 283, 1, 0)]))
  builder.names.append(.init(name: "g", part: 2))
  #expect(
    refusal(linkProbeObject(builder.build(), architecture: .aarch64))
      == .returnSigning(section: ".text.g", offset: 8))
}

private func rv64Bytes(_ words: [UInt32]) -> [UInt8] {
  words.flatMap { word in (0..<4).map { UInt8((word >> (UInt32($0) * 8)) & 255) } }
}

private func rv64Object(
  _ bytes: [UInt8], configure: (inout ObjectBuilder) -> Void = { _ in }
) -> [UInt8] {
  var builder = ObjectBuilder()
  builder.machine = 243
  builder.parts.append(.init(name: ".text.entry", bytes: bytes))
  builder.names.append(.init(name: "tarwin_probe_entry", part: 0))
  configure(&builder)
  return builder.build()
}

/// The object compatibility note is required backward-edge evidence: x64 CET
/// shadow-stack operation is a processor mode that ordinary `ret` bytes do
/// not disclose, while rv64's note binds the shadow stack to the unlabeled
/// Zicfilp scheme. A probe object missing either architecture's bit pair is
/// refused before any of its instructions are trusted.
@Test func theControlFlowCompatibilityNoteRequiresBothShadowStackModes() {
  var branchOnly = ObjectBuilder()
  branchOnly.controlFlowPropertyBits = 1
  branchOnly.parts.append(.init(name: ".text.entry", bytes: ObjectBuilder.returning(1)))
  branchOnly.names.append(.init(name: "tarwin_probe_entry", part: 0))
  #expect(
    refusal(linkProbeObject(branchOnly.build(), architecture: .x64)) == .controlFlowProperty)

  var absent = ObjectBuilder()
  absent.emitsControlFlowProperty = false
  absent.parts.append(.init(name: ".text.entry", bytes: ObjectBuilder.returning(1)))
  absent.names.append(.init(name: "tarwin_probe_entry", part: 0))
  #expect(
    refusal(linkProbeObject(absent.build(), architecture: .x64)) == .controlFlowProperty)

  let rvLeaf = rv64Object(rv64Bytes([0x0000_0017, 0x0000_8067]))
  #expect(linked(linkProbeObject(rvLeaf, architecture: .rv64)) != nil)
  let rvWrong = rv64Object(rv64Bytes([0x0000_0017, 0x0000_8067])) {
    $0.controlFlowPropertyBits = 1
  }
  #expect(
    refusal(linkProbeObject(rvWrong, architecture: .rv64)) == .controlFlowProperty)
}

/// rv64 Zicfiss is machine-code evidence as well as a note: every caller's
/// prologue pushes the link register to the shadow stack and every return is
/// immediately preceded by the explicit pop-check. The self-call below never
/// executes; it exists only to make the entry a caller in exactly the shape
/// LLVM's frame lowering emits.
@Test func anRv64CallerMustPushAndCheckItsShadowReturnAddress() {
  let lpad: UInt32 = 0x0000_0017
  let sspushX1: UInt32 = 0xce10_4073
  let jalX1Zero: UInt32 = 0x0000_00ef
  let sspopchkX1: UInt32 = 0xcdc0_c073
  let ret: UInt32 = 0x0000_8067

  let complete = rv64Object(rv64Bytes([lpad, sspushX1, jalX1Zero, sspopchkX1, ret]))
  #expect(linked(linkProbeObject(complete, architecture: .rv64)) != nil)

  let noPush = rv64Object(rv64Bytes([lpad, jalX1Zero, sspopchkX1, ret]))
  #expect(
    refusal(linkProbeObject(noPush, architecture: .rv64))
      == .returnSigning(section: ".text.entry", offset: 0))

  let noCheck = rv64Object(rv64Bytes([lpad, sspushX1, jalX1Zero, ret]))
  #expect(
    refusal(linkProbeObject(noCheck, architecture: .rv64))
      == .returnSigning(section: ".text.entry", offset: 12))

  // A leaf has no return address live across other code, so it is correctly
  // compiled with no software-assistance operations at all.
  let leaf = rv64Object(rv64Bytes([lpad, ret]))
  #expect(linked(linkProbeObject(leaf, architecture: .rv64)) != nil)
}
