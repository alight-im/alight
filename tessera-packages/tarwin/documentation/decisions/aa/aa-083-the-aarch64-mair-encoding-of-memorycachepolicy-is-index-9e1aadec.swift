import DocKit

/// DocKit conversion of `AA-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-083 — The aarch64 MAIR encoding of MemoryCachePolicy is index 0 normal write-back, index 1…", path: "tarwin/decisions/aa/aa-083-the-aarch64-mair-encoding-of-memorycachepolicy-is-index-9e1aadec")
enum DecisionAA083TheAarch64MairEncodingOfMemorycachepolicy9E1AADEC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 MAIR encoding of `MemoryCachePolicy` is index 0 normal write-back, index 1 Device-nGnRE for device memory, index 2 normal non-cacheable for write-combining and index 3 normal non-cacheable for uncached ordinary RAM. Write-combining and uncached share the same architected memory type because AArch64 has no write-combining type, but keep separate AttrIndx values so exact encoding comparison still observes the object-policy mutation. This supersedes the aarch64 encoding half of MM-050.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 19.3 names Device-nGnRE, not the stronger nGnRnE type, for MMIO, and section 13.3's uncached Memory policy is a policy of ordinary RAM, not device memory. The previous encoding gave device translations the wrong architected type and gave uncached RAM device-memory access and ordering semantics it did not ask for; normal non-cacheable is the weakest ordinary-memory type that satisfies uncached, while retaining distinct indexes avoids losing exact cache-policy evidence even though the two normal-memory encodings are the same byte. Host tests cover the MAIR bytes and the leaf indexes of all four policies.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2921, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
