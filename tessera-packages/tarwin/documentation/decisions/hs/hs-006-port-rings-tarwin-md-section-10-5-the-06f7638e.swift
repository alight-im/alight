import DocKit

/// DocKit conversion of `HS-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-006 — Port rings (Tarwin.md section 10.5), the time page and all shared memory are macOS…", path: "tarwin/decisions/hs/hs-006-port-rings-tarwin-md-section-10-5-the-06f7638e")
enum DecisionHS006PortRingsTarwinMdSection1006F7638E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Port rings (Tarwin.md section 10.5), the time page and all shared memory are macOS shared memory (`mach_make_memory_entry_64`) mapped into the task by the task host. Steady-state ring I/O makes no gate call, as on hardware.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 554, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
