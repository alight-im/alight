import DocKit

/// DocKit conversion of `GP-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-079 — tessera.tvgpu transport-memory ownership is evaluated as exact half-open guest-physical…", path: "tarwin/decisions/gp/gp-079-tessera-tvgpu-transport-memory-ownership-is-evaluated-as-db4fadca")
enum DecisionGP079TesseraTvgpuTransportMemoryOwnershipIsDB4FADCA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tessera.tvgpu` transport-memory ownership is evaluated as exact half-open guest-physical byte spans across both rings and every live image backing, and the whole evaluation completes before any ring byte is zeroed or a lane or registration is published. A span accepted as image backing remains reserved for its whole registered byte count even when the linear image occupies fewer bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay.md requires disjoint transport memory but does not state the span algebra or the ordering of ownership validation against publication-time zeroing. Half-open exact spans make page-aligned adjacent allocations disjoint while catching every overlapping byte. Evaluating all ownership before mutation preserves the atomic accept/refuse rule of GP-075: a refusal cannot leave one ring zeroed or one backing partially registered.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1268, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
