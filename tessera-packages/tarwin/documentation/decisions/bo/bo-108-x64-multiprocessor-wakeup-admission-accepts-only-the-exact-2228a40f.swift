import DocKit

/// DocKit conversion of `BO-108` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-108 — x64 multiprocessor-wakeup admission accepts only the exact type-0x10 length-24 MADT…", path: "tarwin/decisions/bo/bo-108-x64-multiprocessor-wakeup-admission-accepts-only-the-exact-2228a40f")
enum DecisionBO108X64MultiprocessorWakeupAdmissionAcceptsOnly2228A40F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 multiprocessor-wakeup admission accepts only the exact type-0x10 length-24 MADT record with mailbox version 1, zero reserved bytes and one nonzero page-aligned mailbox wholly inside the caller-pinned physical window. The reset vector is carried as evidence for returning a processor to mailbox polling but is not used for Tarwin's one-shot boot startup; absent type-0x10 evidence means only that the mailbox transport is absent, while malformed type-0x10 evidence refuses the mechanism exactly rather than letting a later record be guessed at.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 requires exact processor-startup evidence and ACPI 6.6 defines the mailbox record, but neither relaxes validation because the transport may be absent. Revalidating the MADT at the point of use keeps table bytes inside the caller's proven memory, exact failure evidence distinguishes absent firmware capability from corrupt evidence, and refusing malformed or duplicate records prevents a guessed mailbox outside the pinned window from becoming startup authority. Tests: `ACPIProcessorDiscoveryTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3120, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
