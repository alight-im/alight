import DocKit

/// DocKit conversion of `LD-116` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-116 — Image installation returns the exact .tirgpu entry count in the per-process…", path: "tarwin/decisions/ld/ld-116-image-installation-returns-the-exact-tirgpu-entry-count-49211a24")
enum DecisionLD116ImageInstallationReturnsTheExactTirgpu49211A24 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Image installation returns the exact `.tirgpu` entry count in the per-process registration, but never a GPU-entry base. The loader re-reads the one TLD1 GPU scalar from the immutable section being installed; the process owner registers the count with `libtirrt`, whose process-local registry allocates the consecutive base.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA section 21.2 requires consecutive process-unique GPU-entry identifiers and Tarwin section 7.3 says the GPU count exists for `libtirrt` registration, but neither assigns allocation of the process-unique base to the kernel loader. Returning only the signed image fact keeps the loader free of runtime-registry state and prevents an image or caller from choosing identifiers; re-reading the scalar during installation keeps the value bound to the bytes actually bound into the process rather than to a separate caller-supplied summary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1636, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
