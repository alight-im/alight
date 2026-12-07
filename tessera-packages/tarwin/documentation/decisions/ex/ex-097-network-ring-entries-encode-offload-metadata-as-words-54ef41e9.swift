import DocKit

/// DocKit conversion of `EX-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-097 — Network ring entries encode offload metadata as words 9–10 of a request record and…", path: "tarwin/decisions/ex/ex-097-network-ring-entries-encode-offload-metadata-as-words-54ef41e9")
enum DecisionEX097NetworkRingEntriesEncodeOffloadMetadata54EF41E9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Network ring entries encode offload metadata as words 9–10 of a request record and words 7–8 of a completion record: offload flags then segment size. Flag bits mirror the InterfaceOffloads capability bits (checksum 1, TCP segmentation 2, UDP segmentation 4, receive coalescing 8, VLAN 16); no other bits exist. A segmentation flag requires a nonzero segment size, and a segment size without segmentation is invalid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.4 makes offload flags part of every network ring entry but assigns no bit meanings or positions. Mirroring the registration capability bits avoids two divergent namespaces for the same hardware facts; requiring the segment-size pairing keeps a partial train descriptor from being misread as either an ordinary frame or a differently segmented one. Zero metadata in the previously unused words decodes exactly as before, so existing ring traffic is wire-compatible.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 789, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
