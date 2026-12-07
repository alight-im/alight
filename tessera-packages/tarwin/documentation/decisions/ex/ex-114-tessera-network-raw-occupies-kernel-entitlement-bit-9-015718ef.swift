import DocKit

/// DocKit conversion of `EX-114` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-114 — tessera.network.raw occupies kernel entitlement bit 9.", path: "tarwin/decisions/ex/ex-114-tessera-network-raw-occupies-kernel-entitlement-bit-9-015718ef")
enum DecisionEX114TesseraNetworkRawOccupiesKernelEntitlement015718EF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tessera.network.raw` occupies kernel entitlement bit 9. Raw and ICMP Endpoint.create requires that exact bit; TCP and UDP creation continue to accept client, server or local. The objects carry family and protocol metadata immediately, while bind and packet I/O remain Unsupported until their endpoint semantics are defined. This slice adds no fixed-layout protocol-memory storage, so HK-024 dynamic-memory charging boundary is unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15 names `tessera.network.raw` but the spec assigns no entitlement bit encoding. The kernel bitset is internal and bits 0-8 are already specified, so bit 9 is the lowest unallocated kernel-local encoding. Raw/ICMP creation is the operation the spec gates; making bind or data transfer accidentally inherit TCP/UDP behavior would be worse than a narrow Unsupported backend.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 904, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
