import DocKit

/// DocKit conversion of `AX-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-069 — The x64 package has the architecture half of kernel debugging (section 28.5) in…", path: "tarwin/decisions/ax/ax-069-the-x64-package-has-the-architecture-half-of-7c291f31")
enum DecisionAX069TheX64PackageHasTheArchitecture7C291F31 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 package has the architecture half of kernel debugging (section 28.5) in `KernelDebug.swift`. x64 has exactly four debug-address registers shared by execution breakpoints and data watchpoints, so `X64KernelDebugSet` allocates one pool of four rather than separate breakpoint and watchpoint banks. Registers have no privilege mask, therefore `X64KernelBreakpoint` and `X64KernelWatchpoint` accept only canonical kernel-half addresses: user execution cannot occupy those addresses, so an enabled register cannot also match user code. A watchpoint is a naturally aligned one-, two-, four- or eight-byte range, with RW=01 for writes or RW=11 for reads-or-writes; x64 has no read-only data encoding, so a debugger read-watch packet is refused rather than widened. `X64KernelDebugStatus` decodes DR6 with the DR7 active for the exception and preserves simultaneous step, breakpoint and watchpoint evidence as slot masks; the unsupported I/O RW encoding and an empty status are unknown evidence, never guessed. `x64KernelDebugTrap` classifies a kernel INT3 or #DB separately from `x64ExceptionDisposition`, whose release-image kernel-panic answer is unchanged. `X64TrapFrame` gains debugger writes for the sixteen integer registers, canonical program counter and stack pointer, and RFLAGS condition/TF/IF/DF/RF bits while IOPL, nested-task, virtual-8086 and other fixed protection/processor bits must match exactly; TF is the x64 step control because there is no monitor control register. Target-only `X64KernelDebugUnit` clears DR7 before writing addresses, publishes DR7 last, and clears DR6 after the handler copies it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires debug images to stop, step and resume the kernel but does not say how x64 provides that. Hardware debug registers need no writable kernel text and no instruction decoding; kernel-half validation is the only privilege scoping x64 offers, unlike aarch64's exception-level match controls. Refusing inexpressible ranges keeps the debugger from being told about accesses it did not ask for, while preserving simultaneous DR6 bits avoids losing evidence when a step completes at an instruction whose breakpoint or watchpoint also matched. Local enable bits are sufficient in long mode and exact-access legacy bits do not change the encodings used here; GD is left clear because it would trap the debugger's own register maintenance. Reset values of debug registers are not a defined empty session, so every CPU calls `reset()` at bring-up and after a power state that loses them, in every image. Host tests compare the encodings against an independently written architectural match model, cover simultaneous status evidence, shared-register exhaustion, exact duplicate/remove behavior, stopped-frame write validation and history-independent edit cost; `tests/check-entry-assembly.sh` proves the privileged register primitives at the link boundary. Execution probing of the programmed registers is subsequent probe work, as it was before AA-066's aarch64 probe existed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2864, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
