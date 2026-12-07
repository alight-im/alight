import DocKit

/// DocKit conversion of `HV-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-013 — Freestanding hypervisor debug guests carry a minimal target-independent compiler…", path: "tarwin/decisions/hv/hv-013-freestanding-hypervisor-debug-guests-carry-a-minimal-b3dee684")
enum DecisionHV013FreestandingHypervisorDebugGuestsCarryAB3DEE684 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Freestanding hypervisor debug guests carry a minimal target-independent compiler runtime for the 128-bit unsigned division primitives emitted by Swift's `dividingFullWidth` implementation. The runtime is bitwise long division in test-harness support code, exports only `__udivti3` and `__umodti3`, and is linked only into diagnostic guests; kernel policy, virtualization logic and device models remain Embedded Swift. The harness discovers the host Swift toolchain from `SWIFT_TOOLCHAIN` or `PATH` and selects QEMU's pre-7.0 `x-h` or ratified `h` RISC-V hypervisor property from the emulator version, with `RV64_QEMU_CPU` as an explicit override.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 36 permits privileged low-level machine support but does not specify how freestanding Embedded Swift obtains compiler integer-runtime primitives, and the workspace rule forbids machine-specific toolchain paths. Leaving division undefined makes otherwise correct kernel code depend on a host SDK layout; a tiny exact runtime is the narrowest diagnostic-guest support boundary. QEMU renamed the experimental hypervisor property when the RISC-V H extension was ratified, so version-dependent selection is host discovery rather than a semantic fallback.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1261, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
