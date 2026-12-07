import DocKit

/// DocKit conversion of `BO-115` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-115 — EarlyBootComposition binds x64 publication over the ACPI multiprocessor-wakeup mailbox…", path: "tarwin/decisions/bo/bo-115-earlybootcomposition-binds-x64-publication-over-the-acpi-12e966ed")
enum DecisionBO115EarlybootcompositionBindsX64PublicationOverThe12E966ED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EarlyBootComposition` binds x64 publication over the ACPI multiprocessor-wakeup mailbox transport to the mailbox artifact admitted through the immutable handoff before any publication write. `admitX64WakeupMailbox` discovers the mechanism at the point of use through the immutable RSDP root — revalidating the complete root chain rather than trusting bytes located earlier — and binds it against the same pinned map bytes handoff admission validated, presented at the block's immutable map address. A handoff without the ACPI root is `wakeupMailboxAbsentInHandoff`, a checksum-valid MADT without the type-0x10 record is `wakeupMailboxAbsentInFirmware` rather than an empty artifact, discovery and binding malformation remain unchanged `ACPIX64WakeupMailboxDiscoveryFailure` and `X64WakeupMailboxBindingFailure` evidence, and a wrong map address is the same caller-substitution evidence inventory establishment produces. Admission is one-shot, is not an IM-044 machine-state phase and changes no state until validation succeeds. Publication over `.x64AcpiWakeupMailbox` without the artifact is exact `wakeupMailboxNotAdmitted` evidence before any publication write, while the INIT-SIPI-SIPI transport never requires the mailbox because the artifact is evidence for one transport, not a tax on the other.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 makes processor startup exact firmware evidence and BO-114 made the mailbox binding exact, but nothing bound that artifact into the composition's publication path: a composition could publish over the mailbox transport with a mailbox never proven against the immutable handoff, or refuse the INIT-SIPI-SIPI transport for evidence it does not need. Rediscovering through the immutable RSDP root at the point of use keeps table bytes inside the proven memory rather than trusting bytes located before admission, and exact refusal cases keep absent firmware capability distinct from substitution and mutation evidence. Tests: `EarlyBootCompositionTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 215, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
