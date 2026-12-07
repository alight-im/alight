import DocKit

/// DocKit conversion of `SE-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-040 — The gated writer validates a page-table store from the raw 64-bit word, decoded per…", path: "tarwin/decisions/se/se-040-the-gated-writer-validates-a-page-table-store-5404a2c8")
enum DecisionSE040TheGatedWriterValidatesAPage5404A2C8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The gated writer validates a page-table store from the raw 64-bit word, decoded per architecture (aarch64 16 KiB granule stage 1 with 48-bit output addresses, x64 4/5-level paging, rv64 Sv48 with Svpbmt/Svnapot), together with the role the protected page metadata records for the exact physical extent the entry names. Reserved encodings and encodings Tarwin never produces (aarch64 blocks above level 2, rv64 write-only, misaligned large pages) are refused. Beyond the three section 25.2.1 invariants it refuses a kernel-executable mapping of anything but kernel code, any kernel-executable user-reachable page, a next-level pointer that does not name a page-table page, and a user-reachable leaf in the kernel half or a kernel-only leaf in a process's half. Writable-and-executable is judged across modes, so an aarch64 entry writable by the kernel and executable by user mode is refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2.1 requires the writer to validate the write itself; a decision made from a caller's description of the mapping lets a compromised caller describe one entry and store another. Leaf permissions are the widest a path can grant (table entries only restrict), so checking the leaf is sound and stays one fixed decode plus one role lookup per store. Refusing unknown encodings is the safest reading where the spec is silent on which encodings exist.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1591, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
