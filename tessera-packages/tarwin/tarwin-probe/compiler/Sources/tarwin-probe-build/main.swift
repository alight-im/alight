import Foundation
import ProbeBuild
import TarwinProbe
import TarwinSecurity

// tarwin-probe-build: one probe source to its verified, linked text, or to a
// signed canonical probe image.
//
//   tarwin-probe-build --architecture aarch64|x64|rv64 --hook <hook>
//       --kit <ProbeKit.swift> [--map array|hash|percpu|ring:<capacity>:<element bytes>]...
//       --output <text file> <source.swift>
//
//   tarwin-probe-build ... --hook-identifier <n> --train <yy.m.w>
//       --hardening <word|minimum> --device-seed <32-byte file>
//       --signed-output <image+signature file> [--artifact-output <file>]
//       [--public-keys-output <file>] --output <text file> <source.swift>
//
// Maps are given in manifest order. The seed is the host development
// keyring's derivation input, moved into the keyring and erased by it; the
// two probe-role signing halves are derived from it with the context
// "probe device". The signed output is the canonical ELF immediately followed
// by its detached hybrid signature, the exact byte string `Probe.attach`
// copies. The optional public-keys output is the concatenated Ed25519 and
// ML-DSA-65 public identity in the same order verification takes it.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-probe-build: \(message)\n".utf8))
  exit(1)
}

let architectures: [String: ProbeArchitecture] = ["aarch64": .aarch64, "x64": .x64, "rv64": .rv64]
let hooks: [String: ProbeHook] = [
  "tracepoint": .tracepoint, "entry": .entry, "exit": .exit, "scheduler": .scheduler,
  "sys-enter": .sysEnter, "sys-exit": .sysExit, "block": .block, "file-event": .fileEvent,
  "packet": .packet, "endpoint": .endpoint, "audit": .audit,
]
let kinds: [String: ProbeMapKind] = [
  "array": .arrayMap, "hash": .hashTable, "percpu": .perCpu, "ring": .ring,
]

var architecture: ProbeArchitecture?
var hook: ProbeHook?
var kit: String?
var output: String?
var source: String?
var maps: [ProbeMapShape] = []
var hookIdentifier: UInt64?
var trainText: String?
var hardeningText: String?
var deviceSeedPath: String?
var signedOutput: String?
var artifactOutput: String?
var publicKeysOutput: String?

func integer(_ text: String) -> UInt64? {
  if text.hasPrefix("0x") || text.hasPrefix("0X") {
    return UInt64(text.dropFirst(2), radix: 16)
  }
  return UInt64(text)
}

func train(_ text: String) -> ProbeTrainVersion? {
  let parts = text.split(separator: ".", omittingEmptySubsequences: false)
  guard parts.count == 3, let year = UInt8(parts[0]), let month = UInt8(parts[1]),
    let week = UInt8(parts[2])
  else { return nil }
  return ProbeTrainVersion(year: year, month: month, week: week)
}

var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
  func value() -> String {
    guard let value = arguments.next() else { fail("\(argument) needs a value") }
    return value
  }
  switch argument {
  case "--architecture":
    let name = value()
    guard let known = architectures[name] else { fail("unknown architecture \(name)") }
    architecture = known
  case "--hook":
    let name = value()
    guard let known = hooks[name] else { fail("unknown hook \(name)") }
    hook = known
  case "--kit": kit = value()
  case "--output": output = value()
  case "--signed-output": signedOutput = value()
  case "--artifact-output": artifactOutput = value()
  case "--public-keys-output": publicKeysOutput = value()
  case "--device-seed": deviceSeedPath = value()
  case "--hook-identifier":
    guard let parsed = integer(value()), parsed != 0 else { fail("bad hook identifier") }
    hookIdentifier = parsed
  case "--train": trainText = value()
  case "--hardening": hardeningText = value()
  case "--map":
    let text = value()
    let parts = text.split(separator: ":")
    guard parts.count == 3, let kind = kinds[String(parts[0])], let capacity = UInt64(parts[1]),
      let element = UInt64(parts[2])
    else { fail("bad map \(text)") }
    maps.append(ProbeMapShape(kind: kind, capacity: capacity, elementSize: element))
  default:
    guard !argument.hasPrefix("--"), source == nil else { fail("unexpected \(argument)") }
    source = argument
  }
}
guard let architecture, let hook, let kit, let output, let source else {
  fail("--architecture, --hook, --kit, --output and a source file are required")
}

func write(_ bytes: [UInt8], to path: String) {
  do {
    try Data(bytes).write(to: URL(fileURLWithPath: path), options: [.atomic])
  } catch {
    fail("cannot write \(path)")
  }
}

func reportFailure(_ failure: ProbeBuildFailure) -> Never {
  switch failure {
  case .environment(let message): fail(message)
  case .compiler(let diagnostics): fail("the compiler refused the source\n\(diagnostics)")
  case .unreadable(let error): fail("the module is unreadable: \(error)")
  case .refused(let findings):
    fail(
      "outside the probe profile:\n"
        + findings.map { "  \($0.function): \($0.refusal) (module line \($0.line))" }
        .joined(separator: "\n"))
  case .rejected(let failure): fail("rejected by the analysis: \(failure)")
  case .link(let refusal): fail("cannot link: \(refusal)")
  case .compileInputChanged:
    fail("the probe source or ProbeKit changed during compilation; no output is trustworthy")
  case .evidence: fail("cannot bind the verified evidence to the linked probe")
  case .signing(let result): fail("cannot sign the verified probe: \(result)")
  case .signatureInvalid: fail("the device-key operations produced a signature that does not verify")
  }
}

if signedOutput != nil || artifactOutput != nil || publicKeysOutput != nil {
  guard let signedOutput, let deviceSeedPath, let hookIdentifier, let trainText,
    let train = train(trainText), let hardeningText
  else {
    fail(
      "signing needs --signed-output, --device-seed, --hook-identifier, --train and --hardening"
    )
  }
  let hardening: UInt64
  if hardeningText == "minimum" {
    // The compile service owns target hardening policy. `minimum` resolves
    // the mandatory word in the package rather than letting an operator copy
    // a number that can drift away from the compiler's enforcement surface.
    hardening = ProbeHardeningPolicy.minimumWord(for: architecture)
  } else {
    guard let parsed = integer(hardeningText),
      ProbeHardeningPolicy.validWord(parsed, architecture: architecture)
    else { fail("bad hardening word") }
    hardening = parsed
  }
  guard var seedData = try? Data(contentsOf: URL(fileURLWithPath: deviceSeedPath)),
    seedData.count == 32
  else { fail("the device seed is not exactly 32 bytes") }

  let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 4)
  defer { storage.deallocate() }
  guard var keyring = KernelKeyring(storage: storage) else { fail("cannot make the keyring") }
  // Hand the keyring the only file-backed seed bytes. `install` erases that
  // buffer on every outcome, so neither success nor refusal leaves a second
  // seed copy in the byte array used as a staging buffer.
  guard let parent = seedData.withUnsafeMutableBytes({
    keyring.install(material: $0, as: .derivation)
  }) else { fail("the device seed did not enter the keyring") }
  let context = [UInt8]("probe device".utf8)
  guard let classical = context.withUnsafeBytes({
    keyring.derive(from: parent, context: $0, as: .signing)
  }), let postQuantum = context.withUnsafeBytes({
    keyring.derive(from: parent, context: $0, as: .postQuantumSigning)
  }) else { fail("the probe device key halves did not derive") }

  var publicIdentity: [UInt8] = []
  if publicKeysOutput != nil {
    var edPublic = [UInt8](repeating: 0, count: 32)
    var mlPublic = [UInt8](repeating: 0, count: 1952)
    var keyWork = [Int32](repeating: 0, count: mldsa65SigningWorkCount)
    let copied = edPublic.withUnsafeMutableBytes { keyring.copyPublicKey(of: classical, into: $0) }
      && mlPublic.withUnsafeMutableBytes { mlOut in
        keyWork.withUnsafeMutableBufferPointer { work in
          keyring.copyPostQuantumPublicKey(of: postQuantum, into: mlOut, work: work)
        }
      }
    guard copied else { fail("the public key identity did not copy") }
    publicIdentity = edPublic + mlPublic
  }

  var random = [UInt8](repeating: 0, count: 32)
  var generator = SystemRandomNumberGenerator()
  for index in random.indices { random[index] = UInt8.random(in: .min ... .max, using: &generator) }
  var signWork = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
  let result = random.withUnsafeBytes { randomBytes in
    signWork.withUnsafeMutableBufferPointer { work in
      buildAndSignProbeWithKeyring(
        source: source, kit: kit, architecture: architecture, hook: hook,
        hookIdentifier: hookIdentifier, maps: maps, train: train, hardening: hardening,
        keyring: keyring, classicalKey: classical, postQuantumKey: postQuantum,
        random: randomBytes, work: work)
    }
  }
  switch result {
  case .failure(let failure): reportFailure(failure)
  case .success(let signed):
    write(signed.text, to: output)
    guard let attachWire = signed.attachWire else { fail("the signed probe cannot form its attach wire") }
    write(attachWire, to: signedOutput)
    if let artifactOutput { write(signed.artifact, to: artifactOutput) }
    if publicKeysOutput != nil { write(publicIdentity, to: publicKeysOutput!) }
    print(
      "entry \(signed.entryOffset) bytes \(signed.text.count) cost \(signed.worstCaseCost) stack \(signed.stackBytes) image \(signed.image.count) signature \(signed.signature.count)"
    )
  }
} else {
  switch buildProbe(source: source, kit: kit, architecture: architecture, hook: hook, maps: maps) {
  case .success(let build):
    write(build.text, to: output)
    print(
      "entry \(build.entryOffset) bytes \(build.text.count) cost \(build.worstCaseCost) stack \(build.stackBytes)"
    )
  case .failure(let failure): reportFailure(failure)
  }
}
