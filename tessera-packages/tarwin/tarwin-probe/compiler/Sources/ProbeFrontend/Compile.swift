import TarwinProbe

// How the compile service turns one probe source into the module the
// verifier reads (§27.1): Embedded Swift, Swift 6 strict concurrency, whole
// module, no allocation, compiled together with `kit/ProbeKit.swift`.

public enum ProbeCompilerOutput: Sendable {
  /// The module `lowerProbeModule` reads.
  case module
  /// The back end's assembly for the same module.
  case assembly
  /// The back end's relocatable object for the same module, one section per
  /// function, which `linkProbeObject` links.
  case object
}

/// The embedded target triple the Swift compiler knows each architecture by.
public func probeCompilerTarget(_ architecture: ProbeArchitecture) -> String {
  switch architecture {
  case .aarch64: return "aarch64-none-none-elf"
  case .x64: return "x86_64-unknown-none-elf"
  case .rv64: return "riscv64-none-none-eabi"
  }
}

/// Arguments for `swiftc`, in order.
public func probeCompilerArguments(
  architecture: ProbeArchitecture, output: ProbeCompilerOutput, kit: String, source: String,
  to destination: String
) -> [String] {
  [
    "-enable-experimental-feature", "Embedded", "-enable-experimental-feature", "Extern",
    "-swift-version", "6", "-wmo", "-O", "-no-allocations", "-parse-as-library",
    "-module-name", "probe", "-target", probeCompilerTarget(architecture),
  ] + (output == .object ? ["-Xfrontend", "-function-sections"] : []) + [
    output == .module ? "-emit-ir" : output == .assembly ? "-emit-assembly" : "-c", kit, source,
    "-o", destination,
  ]
}
