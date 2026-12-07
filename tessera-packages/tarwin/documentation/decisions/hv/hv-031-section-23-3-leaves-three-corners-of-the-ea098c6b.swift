import DocKit

/// DocKit conversion of `HV-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-031 — Section 23.3 leaves three corners of the Intel run path (VMXGuestCpu, HV-025) to the…", path: "tarwin/decisions/hv/hv-031-section-23-3-leaves-three-corners-of-the-ea098c6b")
enum DecisionHV031Section233LeavesThreeCornersEA098C6B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 23.3 leaves three corners of the Intel run path (`VMXGuestCpu`, HV-025) to the implementation, and the `vmx-guest` fuzz target (FZ-016) showed each answered wrongly. An NMI whose delivery a VM exit cut short is delivered again with blocking by NMI, STI and MOV SS cleared in the interruptibility state, since the processor set NMI blocking when delivery began and sets it again when the retry is delivered. INIT ends every kind of interrupt blocking; `initialize()` has no VMCS to write, so it marks the state reset and the next run, or a set 4 read before it, finds none. The address a guest writes to the paravirtual clock and wall-clock registers must be a multiple of four (the steal-time record was already held to 64 bytes): the kernel loads and stores the records' 32-bit and 64-bit fields in place, and a guest that names another address takes #GP, enabled or not. R8 to R15 are words 7 to 14 of the register save area, the entry stub's order; the mapping had them two words higher, so emulation used the wrong register and R15 lay outside the area.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        KVM clears NMI blocking the same way before re-injection and resets the interruptibility state on INIT. Refusing a misaligned record costs no real guest anything (Linux and Tessera place them in aligned per-CPU data) and keeps every kernel access to guest memory an aligned one on every architecture, rather than depending on unaligned loads being harmless.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1581, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
