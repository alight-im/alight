import DocKit

/// DocKit conversion of `OB-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-065 — PolledNvme disables and re-enables the controller, so the storage driver's queues are…", path: "tarwin/decisions/ob/ob-065-pollednvme-disables-and-re-enables-the-controller-so-0bb470b8")
enum DecisionOB065PollednvmeDisablesAndReEnablesThe0BB470B8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `PolledNvme` disables and re-enables the controller, so the storage driver's queues are gone, then runs one admin and one I/O queue pair of sixteen entries with the I/O completion queue created without an interrupt and one command in flight. It requires 4 KiB controller pages (CAP.MPSMIN 0) and the NVM command set, honours MDTS, writes with PRP1 and a PRP list page (at most 513 pages a write) and refuses a namespace whose format carries metadata or whose block is not 512 bytes to 64 KiB.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.4 rule 3 needs a writer for the boot device; NVMe is the boot device of the desktop and server profiles. A reset is the only state the writer can rely on after a panic in or under the storage driver. Metadata formats need a second buffer or interleaved blocks for no benefit to a dump partition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 455, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
