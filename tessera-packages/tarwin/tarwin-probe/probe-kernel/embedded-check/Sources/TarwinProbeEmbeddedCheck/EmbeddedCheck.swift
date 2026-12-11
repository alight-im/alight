import Foundation

/// Compile the production probe-kernel composition as freestanding Embedded
/// Swift for every Tarwin target. This host tool deliberately performs no
/// linking or boot composition: it is the package gate that catches host-only
/// types, allocation and unsupported Swift constructs before the modules are
/// composed into a kernel image. Source module order is the dependency order;
/// every emitted `.swiftmodule` is private to the temporary target directory.
/// Every compiler invocation is submitted through the machine-wide Swift
/// queue, while this driver itself remains serial in dependency order.
/// Independent targets are attempted even after another target fails; the
/// final diagnostic names every exact `target:module` failure rather than
/// hiding later evidence behind the first refusal.
@main
enum TarwinProbeEmbeddedCheck {
  struct Module {
    let name: String
    let path: String
  }

  static let modules = [
    Module(name: "TarwinABI", path: "tarwin-syscall/Sources/TarwinABI"),
    Module(name: "TarwinSyscall", path: "tarwin-syscall/Sources/TarwinSyscall"),
    Module(name: "TarwinSyscallExact", path: "tarwin-syscall/edge/Sources/TarwinSyscallExact"),
    Module(name: "KCore", path: "kcore/Sources/KCore"),
    Module(name: "TarwinTime", path: "tarwin-time/Sources/TarwinTime"),
    Module(name: "TarwinObject", path: "tarwin-object/Sources/TarwinObject"),
    Module(name: "TarwinSync", path: "tarwin-sync/Sources/TarwinSync"),
    Module(name: "TarwinSched", path: "tarwin-sched/Sources/TarwinSched"),
    Module(name: "TarwinBoot", path: "tarwin-boot/Sources/TarwinBoot"),
    Module(name: "TarwinIPC", path: "tarwin-ipc/Sources/TarwinIPC"),
    Module(name: "TarwinIoCompletion", path: "tarwin-device/Sources/TarwinIoCompletion"),
    Module(name: "TarwinObjectCalls", path: "tarwin-syscall/providers/Sources/TarwinObjectCalls"),
    Module(name: "TarwinSyncCalls", path: "tarwin-syscall/providers/Sources/TarwinSyncCalls"),
    Module(name: "TarwinKernelCalls", path: "tarwin-syscall/providers/Sources/TarwinKernelCalls"),
    Module(name: "TarwinCallKernel", path: "tarwin-syscall/providers/Sources/TarwinCallKernel"),
    Module(name: "TarwinSecurity", path: "tarwin-security/Sources/TarwinSecurity"),
    Module(name: "TarwinProbe", path: "tarwin-probe/Sources/TarwinProbe"),
    Module(name: "TarwinProbeSecurity", path: "tarwin-probe/Sources/TarwinProbeSecurity"),
    Module(name: "TarwinProbeEntries", path: "tarwin-probe/Sources/TarwinProbeEntries"),
    Module(name: "TarwinProbeKernel", path: "tarwin-probe/probe-kernel/Sources/TarwinProbeKernel"),
    Module(name: "TarwinProbeVerified", path: "tarwin-probe/verified/Sources/TarwinProbeVerified"),
  ]

  static let targets = [
    "aarch64-none-none-elf",
    "x86_64-unknown-none-elf",
    "riscv64-none-none-eabi",
  ]

  static let embeddedArguments = [
    "-enable-experimental-feature", "Embedded",
    "-enable-experimental-feature", "Extern",
    "-enable-experimental-feature", "RawLayout",
    "-enable-experimental-feature", "Volatile",
    "-enable-builtin-module",
  ]

  static func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("tarwin-probe-embedded-check: \(message)\n".utf8))
    exit(1)
  }

  /// Resolve a command through the caller's PATH rather than embedding a
  /// machine-specific toolchain location. `SWIFTC` may name either an
  /// executable path or a command visible on PATH.
  static func executable(_ command: String) -> URL? {
    let manager = FileManager.default
    if command.contains("/") {
      return manager.isExecutableFile(atPath: command) ? URL(fileURLWithPath: command) : nil
    }
    #if os(Windows)
      let separator: Character = ";"
      let extensions = [".exe", ".bat", ".cmd", ""]
    #else
      let separator: Character = ":"
      let extensions = [""]
    #endif
    for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: separator) {
      for suffix in extensions {
        let path = String(directory) + "/" + command + suffix
        if manager.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
      }
    }
    return nil
  }

  /// Run one compiler invocation through the machine-wide compile queue. The
  /// queue owns admission and parallelism; this tool remains a serial
  /// dependency-order driver and never starts a second compile itself.
  static func runQueuedCompiler(compiler: URL, queue: URL, arguments: [String]) throws -> Int32 {
    let process = Process()
    process.executableURL = queue
    process.standardOutput = FileHandle.standardOutput
    process.standardError = FileHandle.standardError
    process.arguments = ["run", compiler.path] + arguments
    try process.run()
    process.waitUntilExit()
    return process.terminationStatus
  }

  /// Probe the compiler once per target before attributing a failure to a
  /// production module. An empty Embedded Swift source has no Tarwin input,
  /// so failure here is missing compiler equipment—most often a toolchain
  /// without the freestanding standard libraries—rather than evidence about
  /// the probe composition. The gate still fails closed, but the diagnostic
  /// names the harness deficiency instead of falsely blaming `TarwinABI`.
  static func preflight(target: String, temporary: URL, compiler: URL, queue: URL) throws -> Bool {
    let source = temporary.appendingPathComponent("embedded-preflight-\(target).swift")
    try Data().write(to: source)
    defer { try? FileManager.default.removeItem(at: source) }

    let status = try runQueuedCompiler(
      compiler: compiler, queue: queue,
      arguments: ["-target", target, "-parse-as-library"]
        + embeddedArguments + ["-typecheck", source.path])
    if status != 0 {
      FileHandle.standardError.write(Data(
        "tarwin-probe-embedded-check: swiftc cannot compile empty Embedded Swift for \(target); use a toolchain with the freestanding standard libraries\n"
          .utf8))
      return false
    }
    return true
  }

  static func compile(
    _ module: Module, target: String, root: URL, objects: URL, compiler: URL, queue: URL
  ) throws -> Bool {
    let manager = FileManager.default
    let sourceDirectory = root.appendingPathComponent(module.path, isDirectory: true)
    let sources = try manager.contentsOfDirectory(
      at: sourceDirectory, includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "swift" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard !sources.isEmpty else { fail("no Swift sources in \(module.path)") }

    let arguments = [
      "-target", target,
      "-wmo", "-O", "-no-allocations", "-parse-as-library",
    ] + embeddedArguments + [
      "-I", objects.path,
      "-module-name", module.name,
      "-emit-module",
      "-emit-module-path", objects.appendingPathComponent("\(module.name).swiftmodule").path,
      "-c",
    ] + sources.map(\.path) + [
      "-o", objects.appendingPathComponent("\(module.name).o").path,
    ]
    let status = try runQueuedCompiler(compiler: compiler, queue: queue, arguments: arguments)
    return status == 0
  }

  static func main() throws {
    let environment = ProcessInfo.processInfo.environment
    guard let compiler = executable(environment["SWIFTC"] ?? "swiftc")
    else { fail("swiftc is not executable; set SWIFTC or PATH") }
    let queueCommand = environment["TARWIN_SWIFTQ"].flatMap { $0.isEmpty ? nil : $0 } ?? "swiftq"
    guard let queue = executable(queueCommand) else {
      fail("swiftq is required for Swift compile invocations; set TARWIN_SWIFTQ or PATH")
    }

    // EmbeddedCheck.swift lives at
    // tarwin-probe/probe-kernel/embedded-check/Sources/TarwinProbeEmbeddedCheck.
    // Six upward steps name the Tarwin source root without recording one
    // machine's absolute workspace location in the tool.
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<6 { root.deleteLastPathComponent() }

    let manager = FileManager.default
    let temporary = manager.temporaryDirectory.appendingPathComponent(
      "tarwin-probe-embedded-check-\(UUID().uuidString)", isDirectory: true)
    try manager.createDirectory(at: temporary, withIntermediateDirectories: false)
    defer { try? manager.removeItem(at: temporary) }

    var failures: [String] = []
    for target in targets {
      let objects = temporary.appendingPathComponent(target, isDirectory: true)
      try manager.createDirectory(at: objects, withIntermediateDirectories: false)
      guard try preflight(target: target, temporary: temporary, compiler: compiler, queue: queue)
      else {
        failures.append("\(target):embedded-preflight")
        continue
      }
      var targetFailed = false
      for module in modules {
        let compiled = try compile(
          module, target: target, root: root, objects: objects, compiler: compiler, queue: queue)
        if compiled { continue }
        targetFailed = true
        failures.append("\(target):\(module.name)")
      }
      if !targetFailed {
        print("Compiled TarwinProbeKernel and TarwinProbeVerified: \(target)")
      }
    }
    if !failures.isEmpty {
      FileHandle.standardError.write(Data(
        "tarwin-probe-embedded-check: freestanding compile failed for \(failures.joined(separator: " "))\n"
          .utf8))
      exit(1)
    }
  }
}
