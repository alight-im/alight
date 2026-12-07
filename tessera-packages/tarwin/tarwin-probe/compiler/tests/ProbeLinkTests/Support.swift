import Foundation
import ProbeFrontend
import ProbeLink
import TarwinProbe

func compilerOnPath(_ name: String) -> String? {
  guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
  for folder in path.split(separator: ":") {
    let candidate = "\(folder)/\(name)"
    if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
  }
  return nil
}

func swiftCompiler() -> String? { compilerOnPath("swiftc") }

private func packageFolder(filePath: String = #filePath) -> URL {
  URL(fileURLWithPath: filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()
}

/// The object the installed compiler emits for a probe source, nil when this
/// machine cannot compile probes for the architecture.
func compileProbeObject(source: String, _ architecture: ProbeArchitecture) -> [UInt8]? {
  guard let swiftc = swiftCompiler() else { return nil }
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-probe-link-\(UUID().uuidString)")
  guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true))
    != nil
  else { return nil }
  defer { try? FileManager.default.removeItem(at: folder) }
  let input = folder.appendingPathComponent("probe.swift")
  let module = folder.appendingPathComponent("probe.ll")
  let output = folder.appendingPathComponent("probe.o")
  guard (try? Data(source.utf8).write(to: input)) != nil else { return nil }
  let compile = Process()
  compile.executableURL = URL(fileURLWithPath: swiftc)
  compile.arguments = probeCompilerArguments(
    architecture: architecture, output: .module,
    kit: packageFolder().appendingPathComponent("kit/ProbeKit.swift").path,
    source: input.path, to: module.path)
  compile.standardOutput = FileHandle.nullDevice
  compile.standardError = FileHandle.nullDevice
  guard (try? compile.run()) != nil else { return nil }
  compile.waitUntilExit()
  guard compile.terminationStatus == 0, let clang = compilerOnPath("clang") else { return nil }
  let backend = Process()
  backend.executableURL = URL(fileURLWithPath: clang)
  backend.arguments = probeLLVMBackendArguments(
    architecture: architecture, module: module.path, to: output.path)
  backend.standardOutput = FileHandle.nullDevice
  backend.standardError = FileHandle.nullDevice
  guard (try? backend.run()) != nil else { return nil }
  backend.waitUntilExit()
  guard backend.terminationStatus == 0, let data = try? Data(contentsOf: output) else {
    return nil
  }
  return Array(data)
}

func fixtureSource(_ name: String) -> String? {
  let file = packageFolder().appendingPathComponent("tests/ProbeFrontendTests/Fixtures")
    .appendingPathComponent(name)
  return try? String(contentsOf: file, encoding: .utf8)
}

/// A relocatable x64 object written by hand, for shapes the compiler does not
/// emit on demand and for sizes it would take minutes to compile.
struct ObjectBuilder {
  struct Part {
    var name: String
    var bytes: [UInt8]
    var flags: UInt64 = 6  // allocated, executable
    var type: UInt32 = 1
    /// (offset, kind, symbol, addend)
    var relocations: [(UInt64, UInt32, Int, Int64)] = []
  }
  struct Name {
    var name: String
    /// Index into `parts`, nil for an undefined symbol.
    var part: Int?
    var value: UInt64 = 0
    var info: UInt8 = 0x12  // global function
  }

  var parts: [Part] = []
  var names: [Name] = []
  var machine: UInt16 = 62
  /// Whether the synthetic object carries the compiler's control-flow
  /// property note, and which bits that note carries when it does.
  var emitsControlFlowProperty = true
  var controlFlowPropertyBits: UInt32?

  func build() -> [UInt8] {
    var file = [UInt8](repeating: 0, count: 64)
    func word(_ value: UInt64, _ bytes: Int) -> [UInt8] {
      (0..<bytes).map { UInt8((value >> (UInt64($0) * 8)) & 255) }
    }
    var strings: [UInt8] = [0]
    func intern(_ text: String) -> UInt64 {
      let at = UInt64(strings.count)
      strings.append(contentsOf: Array(text.utf8) + [0])
      return at
    }
    // Compiler objects carry the control-flow property note beside their
    // code. Add the architecture's production note automatically so every
    // hand-written object remains a compiler-shaped input; tests that need a
    // missing or wrong note build that negative shape explicitly below.
    var effectiveParts = parts
    func note(_ propertyType: UInt32, _ bits: UInt32) -> [UInt8] {
      word(4, 4) + word(16, 4) + word(5, 4) + [0x47, 0x4e, 0x55, 0]
        + word(UInt64(propertyType), 4) + word(4, 4) + word(UInt64(bits), 4) + word(0, 4)
    }
    if emitsControlFlowProperty {
      switch machine {
      case 62:
        effectiveParts.append(
          Part(
            name: ".note.gnu.property", bytes: note(0xc000_0002, controlFlowPropertyBits ?? 3),
            flags: 2, type: 7))
      case 243:
        effectiveParts.append(
          Part(
            name: ".note.gnu.property", bytes: note(0xc000_0000, controlFlowPropertyBits ?? 3),
            flags: 2, type: 7))
      default:
        break
      }
    }

    // Section order: null, each part, each part's relocations, symtab, strtab.
    var headers: [[UInt8]] = [[UInt8](repeating: 0, count: 64)]
    func header(
      name: UInt64, type: UInt32, flags: UInt64, offset: UInt64, size: UInt64, link: UInt32,
      info: UInt32, entry: UInt64
    ) -> [UInt8] {
      word(name, 4) + word(UInt64(type), 4) + word(flags, 8) + word(0, 8) + word(offset, 8)
        + word(size, 8) + word(UInt64(link), 4) + word(UInt64(info), 4) + word(1, 8)
        + word(entry, 8)
    }
    let relocated = effectiveParts.indices.filter { !effectiveParts[$0].relocations.isEmpty }
    let symbolTable = UInt32(1 + effectiveParts.count + relocated.count)
    for part in effectiveParts {
      headers.append(
        header(
          name: intern(part.name), type: part.type, flags: part.flags, offset: UInt64(file.count),
          size: UInt64(part.bytes.count), link: 0, info: 0, entry: 0))
      if part.type != 8 { file.append(contentsOf: part.bytes) }
    }
    for index in relocated {
      let start = UInt64(file.count)
      for (offset, kind, symbol, addend) in effectiveParts[index].relocations {
        file.append(contentsOf: word(offset, 8))
        file.append(contentsOf: word(UInt64(symbol + 1) << 32 | UInt64(kind), 8))
        file.append(contentsOf: word(UInt64(bitPattern: addend), 8))
      }
      headers.append(
        header(
          name: intern(".rela" + effectiveParts[index].name), type: 4, flags: 0, offset: start,
          size: UInt64(file.count) - start, link: symbolTable, info: UInt32(index + 1), entry: 24))
    }
    let symbolsStart = UInt64(file.count)
    file.append(contentsOf: [UInt8](repeating: 0, count: 24))
    for name in names {
      file.append(contentsOf: word(intern(name.name), 4))
      file.append(name.info)
      file.append(0)
      file.append(contentsOf: word(UInt64(name.part.map { $0 + 1 } ?? 0), 2))
      file.append(contentsOf: word(name.value, 8))
      file.append(contentsOf: word(0, 8))
    }
    headers.append(
      header(
        name: intern(".symtab"), type: 2, flags: 0, offset: symbolsStart,
        size: UInt64(file.count) - symbolsStart, link: symbolTable + 1, info: 1, entry: 24))
    let stringsName = intern(".strtab")
    headers.append(
      header(
        name: stringsName, type: 3, flags: 0, offset: UInt64(file.count),
        size: UInt64(strings.count), link: 0, info: 0, entry: 0))
    file.append(contentsOf: strings)
    let table = UInt64(file.count)
    for header in headers { file.append(contentsOf: header) }
    file.replaceSubrange(0..<4, with: [0x7f, 0x45, 0x4c, 0x46])
    file[4] = 2
    file[5] = 1
    file[6] = 1
    file.replaceSubrange(16..<18, with: word(1, 2))
    file.replaceSubrange(18..<20, with: word(UInt64(machine), 2))
    file.replaceSubrange(40..<48, with: word(table, 8))
    file.replaceSubrange(52..<54, with: word(64, 2))
    file.replaceSubrange(58..<60, with: word(64, 2))
    file.replaceSubrange(60..<62, with: word(UInt64(headers.count), 2))
    file.replaceSubrange(62..<64, with: word(UInt64(headers.count - 1), 2))
    return file
  }

  /// endbr64, the landing pad every x64 function of a probe begins with.
  static let endbr: [UInt8] = [0xf3, 0x0f, 0x1e, 0xfa]
  /// `endbr64; mov eax, value; ret`
  static func returning(_ value: UInt32) -> [UInt8] {
    endbr + [0xb8] + (0..<4).map { UInt8((value >> ($0 * 8)) & 255) } + [0xc3]
  }
  /// `endbr64; jmp rel32` with the displacement left for a relocation at
  /// offset 5.
  static let jump: [UInt8] = endbr + [0xe9, 0, 0, 0, 0]
}
