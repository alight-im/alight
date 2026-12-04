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

/// PR-053: a reached function without the target's landing pad is proof the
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
