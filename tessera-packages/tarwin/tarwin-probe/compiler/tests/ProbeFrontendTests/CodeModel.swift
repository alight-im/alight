import ProbeAnalysis
import TarwinProbe
import Testing

@testable import ProbeFrontend

// PR-044: a hit runs on the stack of whatever the hook interrupted, with no
// floating-point or vector state saved, so a module is accepted only when
// every function the entry reaches was compiled without those registers and,
// on x64, without a red zone.

private let body = "entry:\n  ret i64 0"

private func judged(
  _ text: [UInt8], _ architecture: ProbeArchitecture, maps: [ProbeMapShape] = []
) -> [ProbeRefusal]? {
  switch verifyProbeModule(text, hook: .tracepoint, maps: maps, architecture: architecture) {
  case .verified: return []
  case .refused(let findings): return findings.map(\.refusal)
  default: return nil
  }
}

@Test func aModuleCompiledWithVectorRegistersIsRefused() {
  let cases: [(String, ProbeArchitecture, inside: String, outside: [String])] = [
    (
      "aarch64-none-none-elf", .aarch64, #""target-features"="+v8a,-fp-armv8,-neon""#,
      [
        #""target-features"="+v8a,+fp-armv8,+neon""#, #""target-features"="+v8a,-fp-armv8""#,
        #""target-features"="+v8a,-fp-armv8,-neon,+sve""#, "nounwind", "",
      ]
    ),
    (
      "x86_64-unknown-none-elf", .x64,
      #"noredzone "target-features"="+cx8,-avx,-mmx,-sse,-sse2""#,
      [
        // The red zone, each register set, and a feature list that says nothing.
        #""target-features"="+cx8,-avx,-mmx,-sse,-sse2""#,
        #"noredzone "target-features"="+cx8,+mmx,+sse,+sse2""#,
        #"noredzone "target-features"="+cx8,-avx,-mmx,-sse,+sse2""#,
        #"noredzone "target-features"="+cx8""#, "noredzone",
        // The word inside a string is not the attribute.
        #""note"="noredzone" "target-features"="+cx8,-avx,-mmx,-sse,-sse2""#,
      ]
    ),
    (
      "riscv64-none-none-eabi", .rv64, #""target-features"="+64bit,+m,-d,-f,-v,+experimental-zicfilp,+experimental-zicfiss""#,
      [
        #""target-features"="+64bit,+m,+d,+f,-v""#, #""target-features"="+64bit,+m,-d,-f,+v""#,
        #""target-features"="+64bit,+m""#,
        #""target-features"="+64bit,+m,-d,-f,-v,+experimental-zicfilp,-experimental-zicfiss""#,
        #""target-features"="+64bit,+m,-d,-f,-v,-experimental-zicfilp,+experimental-zicfiss""#,
      ]
    ),
  ]
  for (triple, architecture, inside, outside) in cases {
    #expect(
      judged(module(body, triple: triple, attributes: inside), architecture) == [],
      "\(architecture)")
    for attributes in outside {
      #expect(
        judged(module(body, triple: triple, attributes: attributes), architecture)
          == [.codeModel], "\(architecture): \(attributes)")
    }
  }
}

@Test func everyReachedFunctionIsHeldToTheCodeModel() {
  // A callee with its own attribute group outside the model is refused by
  // name; the same function unreached is not judged.
  let callee = """
    define i64 @work(ptr %context) #1 {
    entry:
      ret i64 0
    }
    attributes #1 = { "target-features"="+v8a,+fp-armv8,+neon" }
    """
  let calling = module("entry:\n  %word = call i64 @work(ptr %context)\n  ret i64 0", extra: callee)
  guard
    case .refused(let findings) = verifyProbeModule(
      calling, hook: .tracepoint, architecture: .aarch64)
  else {
    Issue.record("a callee outside the code model was accepted")
    return
  }
  #expect(findings.map(\.refusal) == [.codeModel])
  #expect(findings.first?.function == "work")
  #expect(judged(module(body, extra: callee), .aarch64) == [])

  // A definition that names no group has the target's defaults.
  let bare = Array(
    """
    target triple = "aarch64-none-none-elf"
    define i64 @tarwin_probe_entry(ptr %context) {
    entry:
      ret i64 0
    }
    """.utf8)
  #expect(judged(bare, .aarch64) == [.codeModel])
}

/// What `probeCompilerArguments` asks the compiler for is what the front end
/// requires: the fixtures were printed with those arguments.
@Test func theCompileServicesArgumentsProduceModulesInsideTheCodeModel() {
  for (name, architecture) in [
    ("counter.aarch64.ll", ProbeArchitecture.aarch64), ("counter.x64.ll", .x64),
    ("counter.rv64.ll", .rv64),
  ] {
    #expect(
      judged(fixture(name), architecture, maps: fixtureMaps) == [], "\(name)")
  }
}
