import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarwin-security/tests/SecurityExecutionProbe/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "Security execution probe", path: "tarwin/validation/security-execution-probe")
enum SecurityExecutionProbeValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Makes the attacks of the "Security" suite of Tarwin.md section 34.1 against
        the live protections of a bare-metal QEMU guest on aarch64, x64 and rv64,
        edits the page tables the hardware is walking through the kernel's own
        gated writer (section 25.2), and stores the kernel's protected records
        through the per-CPU alias and the protection key (section 25.2.1).

            ./run.sh                 # all three ISAs
            ./run.sh aarch64         # one ISA
            CAPTURE_DIR=out ./run.sh # also keep security-<isa>.capture

        It needs `swiftc`, `clang`, `ld.lld` and `qemu-system-<isa>` on `PATH`.
        """#)

        DocText("What runs").docHeading(1).tocID("what-runs")

        DocMarkdown(#"""
        The guest links the real `TarwinSecurity`, `TarwinSecurityKernel` and
        `TarwinSecurityPorts` modules with `KCore` and the ISA's architecture
        package, compiled freestanding with Embedded Swift. The architecture
        package's kernel entry points are linked but never reached: the upcalls they
        name resolve to a trapping instruction. `Probe.swift` builds a four-level address space (16 KiB
        pages on aarch64, 4 KiB elsewhere) in which code is read-execute, constants
        read-only, data read-write, page tables read-only to the kernel, and two
        pages belong to user space. `Boot-<isa>.S` turns translation and the
        baseline section 25.2 controls on, makes each access an attacker would
        make, and records the exception it raises. The optional x64 protection key
        and aarch64 overlay are activated through their port installation methods,
        so the rows cover the boot ordering a kernel CPU uses.

        | Suite | Cases |
        | --- | --- |
        | `security-user-memory` | kernel read, write and execution of a user page refused; `UserCopyGate` copies in both directions inside its window; the window is closed afterwards; a fault inside the window is contained and leaves it closed |
        | `security-return` | a normal return completes; a return address overwritten on the stack never reaches the gadget; (rv64) an ordinary store to a shadow-stack page is refused |
        | `security-indirect` | an indirect call to a function entry completes; an indirect branch into the middle of a function is refused |
        | `security-code-pointer` | a signed stored pointer authenticates and is called; the same pointer moved to another slot, used under another type tag, or stored unsigned is refused; (aarch64) the loader's process-IA primitive signs reproducibly under a pair distinct from the host pair and restores the host pair |
        | `security-stack` | the kernel's guard installs once from an entropy draw; a protected frame within bounds returns; one overrun by a word reaches the kernel's `__stack_chk_fail` before it returns; later frames are unaffected |
        | `security-gated-writer` | a direct store to a page table is refused; `GatedWriter.writePageTableEntry` refuses writable-and-executable, a writable mapping of code, kernel data, kernel code or a page table mapped to user, a table pointer naming a data page, and (aarch64) a kernel-executable user page; a valid entry is stored through the alias and the hardware walks it; the alias is unmapped again after the write; removal is walked too |
        | `security-protected-data` | a direct store to the protected run is refused; `KernelProtectedData` over `AliasProtectedMemoryPort` records an image, marks it executable, installs entitlements and creates a resource, each read back from the read-only run; direct stores to all three pages are still refused afterwards, the alias is unmapped and the interrupt state is what it was; removal; a port whose alias entry is already in use is refused. On x64 with supervisor protection keys, `X64ProtectionKey.install` activates CR4.PKS and closes key 1, then the same lifetime runs over `KeyedProtectedMemoryPort` on a second run mapped writable under that key, where the refusal is a protection-key fault. On aarch64 with FEAT_S1POE the same lifetime runs over `KeyedProtectedMemoryPort` on a second run whose writable leaves carry overlay index 1, where the refusal is the closed overlay's permission fault |

        A passing case prints `suite<TAB>case<TAB>outcome`; a failing one prints
        `FAIL suite case` with the trap's cause and address, and the run fails. A
        case the machine cannot run prints `not-run<TAB>suite<TAB>case<TAB>reason`
        and is never counted as passing.

        | ISA | Controls armed | Not run |
        | --- | --- | --- |
        | aarch64 | PAN, WXN, PAC (instruction key A), BTI on guarded pages; FEAT_S1POE where the CPU has it | permission overlay when the CPU has no FEAT_S1POE (always under QEMU) |
        | x64 | SMEP, SMAP, CR0.WP, NX; PKS is activated by `X64ProtectionKey.install` when the CPU has it | forged return (shadow stacks), mid-function branch (indirect branch tracking), code-pointer substitution |
        | rv64 | `sstatus.SUM` clear, Sv48 permissions; with a QEMU that models them, Zicfiss shadow stack and Zicfilp landing pads | code-pointer substitution; forged return and mid-function branch when QEMU has no Zicfiss or Zicfilp |
        """#)

        DocText("Limits").docHeading(1).tocID("limits")

        DocMarkdown(#"""
        - The return and indirect-branch attacks are observed on aarch64, and on
          rv64 when `qemu-system-riscv64` accepts `zicfiss` and `zicfilp` (QEMU 9.2
          and later); an older QEMU reports the two rows as not run. QEMU's
          emulated x64 CPU has no CET, so the probe carries no code for it; those
          rows need hardware or an emulator that has the feature. Code-pointer
          substitution is aarch64 only, the one ISA with pointer signing.
        - On rv64 the supervisor's landing pads and shadow stack are switched on by
          M-mode, asked through the SBI firmware-features call. The firmware QEMU
          carries may not answer it, so with those CPU features the guest boots
          under `Firmware-rv64.S`, the harness's own M-mode stub (console, reset
          and the two features), instead. The probe's Swift code is not compiled
          with landing pads or shadow-stack instructions, so the two controls are
          armed only around the assembly routine under test and disarmed in the
          trap handler; the row shows the CPU refusing the attack, not a kernel
          built with the instrumentation.
        - `security-stack` links the kernel's stack-protector runtime and compiles
          `TarwinSecurity` and the overrun frame with the protector on. The failure
          entry `tarwin_stack_check_failed` is the harness's (it records and
          abandons the frame), not the panic package's. On rv64 the guard is drawn
          from the timer because the guest has no entropy source, so that row says
          nothing about the guard's unpredictability there.
        - The speculative-execution suites of section 34.1 are per CPU model and
          cannot be observed under emulation. `../SpeculationExecutionProbe` runs
          the bounds-check-bypass and the process-switch branch-target ones on an
          x64 host's own CPU.
        - The guest is not the kernel. Its tables, trap handlers and identity
          mapping are the harness's; what is under test is `GatedWriter`,
          `UserCopyGate`, the entry validation, and the hardware controls
          themselves. The kernel's own boot path arming the same controls is the
          architecture packages' evidence, not this probe's.
        - The alias slot's own leaf table stays writable to the guest, standing in
          for the per-CPU slot the architecture's gate primitive owns.
        - `security-protected-data` runs on one CPU, so it does not show two CPUs
          storing at once or an alias staying invisible to another CPU. The
          protection-key rows need a CPU model with PKS (QEMU's `max` has it) and
          the overlay rows one with FEAT_S1POE. QEMU's emulated aarch64 CPUs do
          not implement the overlay extension, so under emulation the overlay rows
          are reported as not run; they need hardware or an emulator that has the
          feature. rv64 has no key rows: the architecture has neither keys nor
          overlays.
        - Rows are development evidence. They are not acceptance records for the
          `security.*` cases of the conformance catalog.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
