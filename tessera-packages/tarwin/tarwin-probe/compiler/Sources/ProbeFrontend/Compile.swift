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

/// The code model a probe is compiled under beyond the kernel profile's
/// language (PR-044). A hit runs on the kernel stack of whatever the hook
/// interrupted, with interrupts possibly enabled and no floating-point or
/// vector state saved: the text may use neither a red zone below the stack
/// pointer nor a floating-point or vector register.
public func probeCodeModelArguments(_ architecture: ProbeArchitecture) -> [String] {
  switch architecture {
  case .aarch64: return ["-Xcc", "-mgeneral-regs-only"]
  case .x64: return ["-Xcc", "-mno-red-zone", "-Xcc", "-mno-sse", "-Xcc", "-mno-mmx"]
  // The embedded RV64 target has no F, D or V extension to begin with.
  case .rv64: return []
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
  ] + probeCodeModelArguments(architecture) + (output == .object ? ["-Xfrontend", "-function-sections"] : []) + [
    output == .module ? "-emit-ir" : output == .assembly ? "-emit-assembly" : "-c", kit, source,
    "-o", destination,
  ]
}
