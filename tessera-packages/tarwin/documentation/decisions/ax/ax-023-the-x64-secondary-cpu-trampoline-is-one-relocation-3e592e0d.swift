import DocKit

/// DocKit conversion of `AX-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-023 — The x64 secondary-CPU trampoline is one relocation-free 4 KiB template copied to a low page.", path: "tarwin/decisions/ax/ax-023-the-x64-secondary-cpu-trampoline-is-one-relocation-3e592e0d")
enum DecisionAX023TheX64SecondaryCpuTrampolineIs3E592E0D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 secondary-CPU trampoline is one relocation-free 4 KiB template copied to a low page. Real-mode INIT-SIPI-SIPI enters offset zero and ACPI multiprocessor wakeup enters fixed offset `0x300`; both converge in long mode, consume the same embedded control publication, enter the higher-half bootstrap taillessly, and never perform a CALL before supervisor shadow-stack activation. The classic transition's initial CR3 must be below 4 GiB because protected-mode activation architecturally writes only its low 32 bits. The ACPI path is valid only when firmware enters with paging already enabled in the kernel's selected LA48/LA57 mode; the trampoline validates the LA57 bit and halts on mismatch rather than making an impossible mode transition. Before the bootstrap jump it programs the kernel per-CPU GS base, constructs the end-of-stack supervisor restore token with WRSS, publishes exact IA32_S_CET state, performs RSTORSSP, and discards the architectural previous-SSP token with INCSSP because no prior kernel shadow stack exists. The supplied bootstrap entry must begin with ENDBR64 under IBT.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 permits either classic x64 startup IPIs or the ACPI mailbox and requires security features enabled before any other kernel code, but does not define how a real-mode CPU reaches a higher-half kernel or how an initially inactive CET SSP is established. A single position-independent publication avoids divergent SIPI/ACPI machine states. x86 shadow-stack token construction is intentionally not an ordinary writable store: WRSS is enabled only for that one initialization write, while the architected RSTORSSP/INCSSP sequence provides a valid empty supervisor stack without fabricating an unwind target. Low CR3 and same-mode ACPI entry are hardware constraints, not optional composition policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1418, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
