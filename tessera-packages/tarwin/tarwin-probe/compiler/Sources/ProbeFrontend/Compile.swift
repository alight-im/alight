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
/// language (PR-044, PR-056, PR-062). A hit runs on the kernel stack of
/// whatever the hook interrupted, with interrupts possibly enabled and no
/// floating-point or vector state saved: the text may use neither a red zone
/// below the stack pointer nor a floating-point or vector register. The
/// target's control-flow hardening is emitted, not asserted: landing pads at
/// every function entry, exactly as the kernel image's own compile (the
/// kernel the probe runs in is mapped with indirect-branch tracking on), and
/// backward-edge protection in the full control-flow mode on x64 and rv64
/// plus a signed and authenticated return address in every aarch64 function
/// that calls — the instructions are architecturally compatible hints where
/// the hardware or the kernel's key setup is absent, and active protection
/// where it is present. No switch may become a jump table — its dispatch
/// would be an untracked indirect jump whose targets no audit can enumerate —
/// and a call that does not return is followed by a trap, so no reading of
/// the image runs on into the function placed after it.
public func probeCodeModelArguments(_ architecture: ProbeArchitecture) -> [String] {
  switch architecture {
  case .aarch64:
    // BTI landing pads and return-address signing at every non-leaf
    // function, exactly as the kernel's own compile: probe text executes
    // with the kernel's guarded pages. `paciasp`/`pacibsp` are themselves
    // call-compatible BTI pads, so a signed function needs no separate pad.
    return [
      "-Xcc", "-mgeneral-regs-only", "-Xcc", "-mbranch-protection=bti+pac-ret",
      "-Xllvm", "-min-jump-table-entries=2147483647", "-Xllvm", "-trap-unreachable",
    ]
  case .x64:
    return [
      "-Xcc", "-mno-red-zone", "-Xcc", "-mno-sse", "-Xcc", "-mno-mmx",
      "-Xcc", "-fcf-protection=full",
      "-Xllvm", "-min-jump-table-entries=2147483647", "-Xllvm", "-trap-unreachable",
    ]
  // The embedded RV64 target has no F, D or V extension to begin with.
  // Zicfilp landing pads at every function entry. Jump-table suppression is
  // LLVM's target-independent minimum-entry switch plus the zero maximum size
  // needed because a function optimized for size ignores the minimum-entry
  // count alone; LLVM has no RISC-V-specific spelling of that first switch.
  case .rv64:
    return [
      "-Xcc", "-fcf-protection=full", "-Xcc", "-march=rv64imac_zicfilp1p0_zicfiss1p0_zicsr2p0_zimop1p0",
      "-Xcc", "-mabi=lp64", "-Xcc", "-menable-experimental-extensions",
      "-Xllvm", "-min-jump-table-entries=2147483647",
      "-Xllvm", "-max-jump-table-size=0", "-Xllvm", "-trap-unreachable",
    ]
  }
}

/// Arguments for `swiftc`, in order.
public func probeCompilerArguments(
  architecture: ProbeArchitecture, output: ProbeCompilerOutput, kit: String, source: String,
  to destination: String
) -> [String] {
  [
    "-enable-experimental-feature", "Embedded", "-enable-experimental-feature", "Extern",
    // A probe runs on the kernel stack it interrupted. Frame checks are not
    // optional hardening: the compiler emits the architecture's guard compare
    // for protected frames, and the linker resolves `__stack_chk_guard` and
    // `__stack_chk_fail` into the read-only vector rather than leaving a load
    // dependency or dropping the check.
    "-Xfrontend", "-enable-stack-protector",
    "-swift-version", "6", "-wmo", "-O", "-no-allocations", "-parse-as-library",
    "-module-name", "probe", "-target", probeCompilerTarget(architecture),
  ] + probeCodeModelArguments(architecture) + (output == .object ? ["-Xfrontend", "-function-sections"] : []) + [
    output == .module ? "-emit-ir" : output == .assembly ? "-emit-assembly" : "-c", kit, source,
    "-o", destination,
  ]
}

/// Arguments for the LLVM compiler when it compiles the exact verified IR
/// module at `module` into the relocatable object at `destination`. These are
/// the back-end halves of `probeCodeModelArguments`: target features already
/// travel in the module's function attributes, while code-generation switches
/// such as jump-table suppression, unreachable traps, branch protection and
/// function sections have to be given to the backend invocation itself.
///
/// The compile service uses this operation rather than invoking `swiftc` on
/// the source a second time. `-O0` alone is not exactness evidence: clang's
/// zero-optimization pipeline still runs mandatory IR passes such as the
/// always-inliner, which can erase calls and duplicate control flow present
/// in the verified module. `-Xclang -disable-llvm-passes` is therefore part
/// of the production boundary. It makes clang's input-language pipeline empty
/// while leaving instruction selection, register allocation and every target
/// code-generation pass in place. Jump-table suppression uses the
/// target-independent
/// LLVM option spellings on all three architectures; in particular there is
/// no implemented `riscv-min-jump-table-entries` backend option, so giving
/// clang that spelling would make every RISC-V exact-module lowering fail
/// before code generation.
public func probeLLVMBackendArguments(
  architecture: ProbeArchitecture, module: String, to destination: String
) -> [String] {
  let model: [String]
  switch architecture {
  case .aarch64:
    model = [
      "-mgeneral-regs-only", "-mbranch-protection=bti+pac-ret",
      "-mllvm", "-min-jump-table-entries=2147483647", "-mllvm", "-trap-unreachable",
    ]
  case .x64:
    model = [
      "-mno-red-zone", "-mno-sse", "-mno-mmx", "-fcf-protection=full",
      "-mllvm", "-min-jump-table-entries=2147483647", "-mllvm", "-trap-unreachable",
    ]
  case .rv64:
    model = [
      "-fcf-protection=full", "-march=rv64imac_zicfilp1p0_zicfiss1p0_zicsr2p0_zimop1p0", "-mabi=lp64",
      "-menable-experimental-extensions",
      "-mllvm", "-min-jump-table-entries=2147483647",
      "-mllvm", "-max-jump-table-size=0", "-mllvm", "-trap-unreachable",
    ]
  }
  return [
    "-x", "ir", "-c", module, "-target", probeCompilerTarget(architecture),
    "-ffunction-sections", "-O0", "-Xclang", "-disable-llvm-passes",
  ] + model + ["-o", destination]
}
