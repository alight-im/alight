import DocKit

/// DocKit conversion of `PR-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-011 — Scalar hook contexts are fixed train-private arrays of naturally aligned 64-bit lanes…", path: "tarwin/decisions/pr/pr-011-scalar-hook-contexts-are-fixed-train-private-arrays-ac8e2fc1")
enum DecisionPR011ScalarHookContextsAreFixedTrainAC8E2FC1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Scalar hook contexts are fixed train-private arrays of naturally aligned 64-bit lanes, with lane counts assigned per hook family. Verifier `context` terms are accepted only when they name one complete lane for the probe's hook. Packet payload bytes are outside those scalar lanes and are available only through a packet/endpoint accessor that validates the complete one-, two-, four- or eight-byte range before reading it and returns a defined miss otherwise. Packet integers are interpreted in network byte order.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 restricts probes to the hook context but does not define memory layouts or packet indexing. A byte-count-only verifier cannot distinguish a field from padding or adjacent memory, and an unchecked dynamic packet index cannot be proven safe by scalar control-flow analysis. Complete-lane scalar reads make the static proof exact; a bounded runtime accessor makes dynamic packet subscripting defined without copying packets or exposing raw memory. Network byte order is the packet's own byte order, so the accessor does not depend on host endianness.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 342, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
