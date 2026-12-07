import DocKit

/// DocKit conversion of `AX-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-006 — x64 secondary-start support represents both startup mechanisms named by Tarwin rather…", path: "tarwin/decisions/ax/ax-006-x64-secondary-start-support-represents-both-startup-327f9bef")
enum DecisionAX006X64SecondaryStartSupportRepresentsBoth327F9BEF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 secondary-start support represents both startup mechanisms named by Tarwin rather than selecting one globally: the classic sequence is directed INIT assert, directed INIT deassert, then the same SIPI command issued twice by composition with architectural delays; the ACPI path is the exact 4-KiB multiprocessor wakeup mailbox layout with command written after APIC ID and wakeup vector. Trampoline installation, timing, release ordering and the online handshake remain boot composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.7 permits INIT-SIPI-SIPI or the ACPI mailbox but does not define their shared representation. Encoding both exact mechanisms lets platform discovery choose without duplicating bit-level logic, while keeping firmware timing and publication outside the serializer avoids hiding a blocking or non-cancellable firmware wait in an architectural primitive.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1320, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
