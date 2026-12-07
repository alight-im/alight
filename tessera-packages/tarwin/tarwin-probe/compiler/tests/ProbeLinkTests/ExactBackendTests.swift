import Foundation
import ProbeAnalysis
import ProbeFrontend
import ProbeLink
import TarwinProbe
import Testing

private func packageFolder(filePath: String = #filePath) -> URL {
  URL(fileURLWithPath: filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
}

private func clangCompiler() -> String? {
  guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
  for folder in path.split(separator: ":") {
    let candidate = "\(folder)/clang"
    if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
  }
  return nil
}

private struct ExactBackendProbe {
  let cost: UInt64
  let object: [UInt8]
  let assembly: String
}

/// Run clang exactly as the compile service does for one output kind. The
/// test keeps diagnostics because a backend refusal is evidence about the
/// production argument vector, not merely missing harness equipment when the
/// host target being compiled is one this clang supports.
private func runClang(_ clang: String, arguments: [String]) throws -> (status: Int32, errors: String) {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: clang)
  process.arguments = arguments
  let errors = Pipe()
  process.standardOutput = FileHandle.nullDevice
  process.standardError = errors
  try process.run()
  let diagnostics = errors.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  return (process.terminationStatus, String(decoding: diagnostics, as: UTF8.self))
}

/// Verify `moduleBytes`, lower exactly the accepted byte string through the
/// production LLVM backend arguments and return the object plus the same
/// backend's assembly for cost comparison. Nil means the verified module is
/// not probe input; a clang failure remains a test failure at the caller for
/// targets whose backend exists in the installed LLVM.
private func compileExactBackendProbe(
  _ moduleBytes: [UInt8], architecture: ProbeArchitecture, hook: ProbeHook,
  maps: [ProbeMapShape] = [], clang: String, folder: URL
) throws -> ExactBackendProbe? {
  func backendArguments(module: String, destination: String) -> [String] {
    probeLLVMBackendArguments(architecture: architecture, module: module, to: destination)
  }
  let cost: UInt64
  switch verifyProbeModule(moduleBytes, hook: hook, maps: maps, architecture: architecture) {
  case .verified(let bound, _): cost = bound
  case .refused, .rejected, .unreadable: return nil
  }

  let module = folder.appendingPathComponent("verified-module.ll")
  let object = folder.appendingPathComponent("probe.o")
  let assembly = folder.appendingPathComponent("probe.s")
  try Data(moduleBytes).write(to: module)
  let objectResult = try runClang(
    clang,
    arguments: backendArguments(module: module.path, destination: object.path))
  guard objectResult.status == 0 else {
    Issue.record("clang refused the verified \(architecture) module: \(objectResult.errors)")
    return nil
  }
  let objectBytes = try Data(contentsOf: object)

  var assemblyArguments = backendArguments(module: module.path, destination: assembly.path)
  guard let compileIndex = assemblyArguments.firstIndex(of: "-c") else {
    Issue.record("the production backend arguments no longer name object emission")
    return nil
  }
  assemblyArguments[compileIndex] = "-S"
  let assemblyResult = try runClang(clang, arguments: assemblyArguments)
  guard assemblyResult.status == 0 else {
    Issue.record("clang could not disassemble through the exact backend: \(assemblyResult.errors)")
    return nil
  }
  return ExactBackendProbe(
    cost: cost, object: Array(objectBytes),
    assembly: try String(contentsOf: assembly, encoding: .utf8))
}

/// Instructions the exact backend emitted between the entry label and the
/// end of its function. Assembly directives, labels and comments are not
/// retired instructions; everything else is counted conservatively.
private func exactBackendEntryInstructions(_ assembly: String) -> Int {
  var inEntry = false
  var emitted = 0
  for line in assembly.split(separator: "\n") {
    let text = line.drop { $0 == " " || $0 == "\t" }
    if text.hasPrefix("\(probeEntrySymbol):") {
      inEntry = true
      continue
    }
    if inEntry && (text.hasPrefix(".size") || text.hasPrefix(".cfi_endproc")) { break }
    if inEntry && !text.isEmpty && !text.hasPrefix(".") && !text.hasPrefix("//")
      && !text.hasPrefix("#") && !text.hasSuffix(":")
    {
      emitted += 1
    }
  }
  return emitted
}

/// Prove the complete exact-backend chain for one verified module byte
/// string: clang accepts that exact input, the emitted instructions remain
/// under the verifier's native-instruction bound, and the production linker
/// accepts the relocatable object into canonical probe text.
private func requireExactBackendChain(
  _ probe: ExactBackendProbe?, architecture: ProbeArchitecture
) {
  guard let probe else {
    Issue.record("the exact backend test input is not a verified \(architecture) probe module")
    return
  }
  let emitted = exactBackendEntryInstructions(probe.assembly)
  #expect(emitted > 0)
  #expect(
    probe.cost >= UInt64(emitted),
    "verified cost \(probe.cost) does not cover \(emitted) exact-backend entry instructions")

  switch linkProbeObject(probe.object, architecture: architecture) {
  case .linked(let code, let entry):
    #expect(!code.isEmpty)
    #expect(entry == 0)
  case .refused(let refusal):
    Issue.record("the exact backend object did not link: \(refusal)")
  }
}

/// The production backend boundary consumes the exact IR byte string the
/// verifier accepted. Build the hardening-completed form of one checked-in
/// verified AArch64 module, compile exactly that byte string through the
/// production clang arguments and prove the relocatable object remains
/// acceptable to the probe linker, rather than merely resembling compiler
/// output.
@Test func llvmBackendCompilesTheVerifiedAArch64ModuleIntoLinkableObject() throws {
  guard let clang = clangCompiler() else { return }
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-probe-backend-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let fixture = packageFolder()
    .appendingPathComponent("tests/ProbeFrontendTests/Fixtures/filter.aarch64.ll")
  // The checked-in compiler fixture predates the hardening flags. Add the
  // function attributes those flags place in a current AArch64 module, then
  // verify the exact byte string before handing that same string to clang.
  let original = try String(contentsOf: fixture, encoding: .utf8)
  let hardened = original.replacingOccurrences(
    of: "\"frame-pointer\"=\"non-leaf\"",
    with:
      "\"branch-target-enforcement\" \"frame-pointer\"=\"non-leaf\" "
      + "\"sign-return-address\"=\"non-leaf\" \"sign-return-address-key\"=\"a_key\"")

  let probe = try compileExactBackendProbe(
    Array(hardened.utf8), architecture: .aarch64, hook: .packet,
    clang: clang, folder: folder)
  requireExactBackendChain(probe, architecture: .aarch64)
}

/// x64 forward-edge hardening is a module fact (`cf-protection-branch`) that
/// the backend turns into ENDBR64 at every function entry. The exact-module
/// lowering chain is therefore exercised on a second architecture with a
/// different hardening representation and a variable-length instruction
/// encoding, not only on AArch64's fixed-width output.
@Test func llvmBackendCompilesTheVerifiedX64ModuleIntoLinkableObject() throws {
  guard let clang = clangCompiler() else { return }
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-probe-backend-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let fixture = packageFolder()
    .appendingPathComponent("tests/ProbeFrontendTests/Fixtures/filter.x64.ll")
  let original = try String(contentsOf: fixture, encoding: .utf8)
  let probe = try compileExactBackendProbe(
    Array(original.utf8), architecture: .x64, hook: .packet,
    clang: clang, folder: folder)
  requireExactBackendChain(probe, architecture: .x64)
}

/// Return false only when clang's diagnostic is specifically the absent
/// RISC-V backend. Other refusals, including a rejected production option,
/// must exercise the real lowering path below and fail there rather than
/// silently disabling RISC-V coverage.
private func clangLacksTheRISCvBackend(
  _ clang: String, folder: URL
) throws -> Bool {
  let module = folder.appendingPathComponent("riscv-target-probe.ll")
  let object = folder.appendingPathComponent("riscv-target-probe.o")
  try Data(
    """
    target triple = "riscv64-none-none-eabi"
    define i64 @probe_target_probe() {
    entry:
      ret i64 0
    }
    """.utf8
  ).write(to: module)
  let result = try runClang(
    clang,
    arguments: probeLLVMBackendArguments(
      architecture: .rv64, module: module.path, to: object.path))
  return result.status != 0
    && result.errors.contains("No available targets are compatible with triple")
}

/// RISC-V is the third probe target and the one with variable-length
/// compressed instruction encodings. Use the checked-in verified tracing
/// module rather than a hand-written object: verification first proves its
/// loops and map effects, then exactly that byte string is lowered and
/// linked. Hosts whose clang has no RISC-V backend skip after diagnosing the
/// absent target backend; a clang that has the backend must accept the
/// production vector and produce linker-acceptable text.
@Test func llvmBackendCompilesTheVerifiedRISCvModuleIntoLinkableObject() throws {
  guard let clang = clangCompiler() else { return }
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-probe-backend-rv64-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  if try clangLacksTheRISCvBackend(clang, folder: folder) { return }

  let fixture = packageFolder()
    .appendingPathComponent("tests/ProbeFrontendTests/Fixtures/counter.rv64.ll")
  let module = try Data(contentsOf: fixture)
  let maps = [
    ProbeMapShape(kind: .arrayMap, capacity: 64, elementSize: 8),
    ProbeMapShape(kind: .ring, capacity: 1024, elementSize: 16),
    ProbeMapShape(kind: .hashTable, capacity: 1024, elementSize: ProbeHashMap.entryBytes),
  ]
  let probe = try compileExactBackendProbe(
    Array(module), architecture: .rv64, hook: .tracepoint, maps: maps,
    clang: clang, folder: folder)
  requireExactBackendChain(probe, architecture: .rv64)
}

/// Exact lowering cannot use clang's ordinary `-O0` input pipeline as a
/// proxy for "no IR transform": that pipeline still runs the always-inliner.
/// Modify the checked-in verified probe so one constant packet-read helper is
/// reached through an internal `alwaysinline` callee, prove that the modified
/// module remains verifier input, and require that callee and the direct
/// transfer to survive the production backend's assembly. This is behavioral
/// evidence that the input-language pass pipeline is empty for exactly the
/// kind of control-flow graph the verifier judged, while target instruction
/// selection and register allocation still run.
@Test func llvmBackendDoesNotInlineOrRewriteVerifiedModuleControlFlow() throws {
  guard let clang = clangCompiler() else { return }
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-probe-backend-exactness-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let fixture = packageFolder()
    .appendingPathComponent("tests/ProbeFrontendTests/Fixtures/filter.x64.ll")
  let original = try String(contentsOf: fixture, encoding: .utf8)
  let hardened = original
  let entryAttributes = "; Function Attrs: noredzone nounwind\n"
    + "define protected range(i64 1, 16776968) i64 @tarwin_probe_entry"
  let wrapper = """

; Function Attrs: noredzone nounwind
define internal i64 @probe_exact_alwaysinline_packet_read() alwaysinline #1 {
entry:
  %1 = call i64 @tarwin_probe_packet_read(i64 0, i64 1)
  ret i64 %1
}

"""
  var exactModule = hardened.replacingOccurrences(
    of: entryAttributes, with: wrapper + entryAttributes)
  exactModule = exactModule.replacingOccurrences(
    of: "%1 = tail call i64 @tarwin_probe_packet_read(i64 0, i64 1) #6",
    with: "%1 = call i64 @probe_exact_alwaysinline_packet_read()")
  #expect(exactModule != hardened)

  guard case .verified = verifyProbeModule(
    Array(exactModule.utf8), hook: .packet, architecture: .x64)
  else {
    Issue.record("the alwaysinline exactness module is not verified x64 probe input")
    return
  }

  let module = folder.appendingPathComponent("alwaysinline.ll")
  let assembly = folder.appendingPathComponent("alwaysinline.s")
  try Data(exactModule.utf8).write(to: module)
  var arguments = probeLLVMBackendArguments(
    architecture: .x64, module: module.path, to: assembly.path)
  guard let compileIndex = arguments.firstIndex(of: "-c") else {
    Issue.record("the production backend arguments no longer name compilation")
    return
  }
  arguments[compileIndex] = "-S"
  let result = try runClang(clang, arguments: arguments)
  guard result.status == 0 else {
    Issue.record("clang refused the exactness probe through the production vector: \(result.errors)")
    return
  }
  let emitted = try String(contentsOf: assembly, encoding: .utf8)
  #expect(emitted.contains("probe_exact_alwaysinline_packet_read:"))
  #expect(emitted.contains("callq\tprobe_exact_alwaysinline_packet_read"))

  // The regression input must be sensitive to the pass-pipeline boundary:
  // clang's ordinary zero-optimization pipeline still eliminates this exact
  // internal alwaysinline edge. Without that control, a misspelled or ignored
  // pass-disabling option could look identical to exact lowering.
  var controlArguments = arguments
  for index in controlArguments.indices.reversed()
  where controlArguments[index] == "-Xclang" || controlArguments[index] == "-disable-llvm-passes" {
    controlArguments.remove(at: index)
  }
  let controlAssembly = folder.appendingPathComponent("alwaysinline-control.s")
  guard let outputIndex = controlArguments.lastIndex(of: "-o"), outputIndex + 1 < controlArguments.count
  else {
    Issue.record("the production backend arguments no longer name an output")
    return
  }
  controlArguments[outputIndex + 1] = controlAssembly.path
  let control = try runClang(clang, arguments: controlArguments)
  guard control.status == 0 else {
    Issue.record("clang refused the exactness control input: \(control.errors)")
    return
  }
  let controlEmitted = try String(contentsOf: controlAssembly, encoding: .utf8)
  #expect(!controlEmitted.contains("callq\tprobe_exact_alwaysinline_packet_read"))
}

/// The positive x64 chain is not evidence if verification would accept the
/// same byte string without its control-flow module facts. Reconstruct the
/// checked-in fixture's pre-hardening form by dropping exactly the two
/// flag definitions and references; verification must refuse it before clang
/// lowering is ever part of the evidence chain.
@Test func x64ModuleWithoutControlFlowModuleFactsIsRefusedBeforeLowering() throws {
  let fixture = packageFolder()
    .appendingPathComponent("tests/ProbeFrontendTests/Fixtures/filter.x64.ll")
  let hardened = try String(contentsOf: fixture, encoding: .utf8)
  let unhardened = hardened
    .replacingOccurrences(of: ", !23, !24", with: "")
    .replacingOccurrences(
      of: #"!23 = !{i32 8, !"cf-protection-branch", i32 1}"# + "\n", with: "")
    .replacingOccurrences(
      of: #"!24 = !{i32 8, !"cf-protection-return", i32 1}"# + "\n", with: "")
  #expect(unhardened != hardened)
  switch verifyProbeModule(Array(unhardened.utf8), hook: .packet, architecture: .x64) {
  case .refused(let findings):
    #expect(findings.map(\.refusal).contains(.codeModel))
  default:
    Issue.record("verification accepted x64 input without control-flow module facts")
  }
}

/// Every `-mllvm` switch the production backend vectors use must be an LLVM
/// option of the toolchain actually performing lowering. This is behavioral
/// equipment evidence: it invokes the option parser rather than restating the
/// argument strings, and would have rejected the removed RISC-V-only spelling
/// that no LLVM target backend implements.
@Test func llvmBackendAcceptsEveryBackendOptionSpelling() throws {
  guard let clang = clangCompiler() else { return }
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-probe-options-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let module = folder.appendingPathComponent("empty.ll")
  try Data("define i64 @f() {\nentry:\n  ret i64 0\n}\n".utf8).write(to: module)

  var options: Set<String> = []
  for architecture in [ProbeArchitecture.aarch64, .x64, .rv64] {
    let arguments = probeLLVMBackendArguments(
      architecture: architecture, module: module.path,
      to: folder.appendingPathComponent("probe.o").path)
    var index = 0
    while index + 1 < arguments.count {
      if arguments[index] == "-mllvm" { options.insert(arguments[index + 1]) }
      index += 1
    }
  }
  #expect(!options.isEmpty)

  for option in options.sorted() {
    let result = try runClang(
      clang,
      arguments: [
        "-x", "ir", "-c", module.path, "-target", "x86_64-unknown-none-elf",
        "-mllvm", option, "-o", folder.appendingPathComponent("probe.o").path,
      ])
    #expect(result.status == 0, "LLVM refused backend option \(option): \(result.errors)")
  }
}
