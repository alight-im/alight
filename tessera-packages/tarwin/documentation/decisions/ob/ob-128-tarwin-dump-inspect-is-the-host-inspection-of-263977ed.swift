import DocKit

/// DocKit conversion of `OB-128` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-128 — tarwin-dump-inspect is the host inspection of a committed kernel memory dump…", path: "tarwin/decisions/ob/ob-128-tarwin-dump-inspect-is-the-host-inspection-of-263977ed")
enum DecisionOB128TarwinDumpInspectIsTheHost263977ED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-dump-inspect` is the host inspection of a committed kernel memory dump: `KernelDumpInspection` opens a copied dump image only when `readKernelDumpHeader` and `verifyKernelDump` validate it whole at the block size the committed header itself names, renders one canonical line-oriented report of the architecture, boot context and every exact physical extent, and copies or hex-renders memory only for a range lying whole inside one extent. An image whose header, table or any payload byte does not check produces no partial diagnosis.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §28.4 rule 3 makes the dump boot-failure and kernel-defect evidence, but the writers alone leave a host operator to reimplement the commit-last block format before reading one byte of the memory a dying kernel stored. One inspection over the canonical writer-side readers keeps the operator and the writers on one interpretation of the format, in the pattern of `tarwin-panic-inspect` for panic records. Confining extraction to a single extent is the exact rule: bytes the kernel did not store are not evidence, and memory across an extent boundary is not contiguous in the payload the operator reads. Tests: `TarwinDebugImageTests.DumpInspect`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 50, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
