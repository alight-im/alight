import DocKit

/// DocKit conversion of `ST-040` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-040 — Kernel TRFS namespace lookup, confined path resolution and symbolic-link target reading…", path: "tarwin/decisions/st/st-040-kernel-trfs-namespace-lookup-confined-path-resolution-and-817bbb35")
enum DecisionST040KernelTrfsNamespaceLookupConfinedPath817BBB35 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel TRFS namespace lookup, confined path resolution and symbolic-link target reading use borrowed caller-owned byte buffers as their allocating-free spellings (`lookupBytes`, `resolveBytes`, `scopedLookupBytes` and `readLinkBytes`). Array-valued forms are hosted compatibility wrappers excluded from Embedded builds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §8.2 excludes implicit Swift heap use from kernel code, while the namespace still needs byte-exact paths and symlink targets. Borrowed memory makes ownership and lifetime explicit without changing the path grammar, rights checks or authenticated target bytes; hosted wrappers keep tests and user-space tools source-compatible without making allocation part of the kernel boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1547, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
