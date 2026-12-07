import DocKit

/// DocKit conversion of `DV-109` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-109 — DeviceKit.md Appendix A.2 defines the match forms over a property value and section…", path: "tarwin/decisions/dv/dv-109-devicekit-md-appendix-a-2-defines-the-match-5c8c859e")
enum DecisionDV109DevicekitMdAppendixA2Defines5C8C859E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        DeviceKit.md Appendix A.2 defines the match forms over a property value and section 10.3 says platform nodes are matched by `compatible` strings or `_HID` and `_CID`, but a node's `dt.compatible` and `acpi.cid` are lists (section 5.1 allows array values) and A.2 does not say how a form reads a list. `MatchForm.matches` (`tarwin-device/Sources/TarwinDeviceKit/Matching.swift`) compared the whole property, so a manifest entry naming one `compatible` string never matched a node that carries two, and the manager would never offer a driver whose `probe` accepts it. A form that compares a value (equality, any-of, range, mask, prefix) now matches when the whole property or any one element of a list property satisfies it; `present` is unchanged. Only the list's own elements are read, never lists nested inside it, and a dictionary may still name the whole list. Specificity and score ranking are unchanged: they count the dictionary's forms, not which element matched. Cost is the list's length per form, bounded by the registry's property size limit and independent of the registry (benchmark `DeviceKitMatchingTests.testMatchingAListPropertyBenchmark`). Registry queries (`RegistryQuery`) keep exact equality: they are a client's lookup by a value it read, not driver matching.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2651, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
