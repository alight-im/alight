import DocKit

/// DocKit conversion of `IM-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-004 — The kernel's region is the top two position spans of the address space: 2^18 positions…", path: "tarwin/decisions/im/im-004-the-kernel-s-region-is-the-top-two-e954019f")
enum DecisionIM004TheKernelSRegionIsTheE954019F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel's region is the top two position spans of the address space: 2^18 positions spaced one last-level block apart (32 MiB on aarch64, 2 MiB on x64 and rv64) fill the lower span, and the span above keeps every position's image (at most 1 GiB) below the top. `TarwinImage` is the single definition; the kernel refuses a handed-off base that is not one of those positions (`kernelVirtualBaseIsAdmissible`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.6 and §13.9 require exactly 2^18 aligned positions (18 bits) in the kernel's region. Block alignment lets the image be block mapped; the region lies inside the upper 2^47 bytes that every supported translation width provides (§13.1), consistent with BO-018 and BO-024.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2004, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
