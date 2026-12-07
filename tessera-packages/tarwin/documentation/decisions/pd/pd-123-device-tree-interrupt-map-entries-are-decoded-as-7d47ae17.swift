import DocKit

/// DocKit conversion of `PD-123` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-123 — Device-tree interrupt-map entries are decoded as all five DTSpec components: child unit…", path: "tarwin/decisions/pd/pd-123-device-tree-interrupt-map-entries-are-decoded-as-7d47ae17")
enum DecisionPD123DeviceTreeInterruptMapEntriesAre7D47AE17 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-tree `interrupt-map` entries are decoded as all five DTSpec components: child unit address, child interrupt specifier, parent phandle, parent unit address and parent interrupt specifier. Because each row's parent widths are that parent node's own `#address-cells` and `#interrupt-cells`, rows are walked rather than read at one fixed stride. A nexus lookup is indexed by the masked child address-and-specifier pair; the first row with one key wins, parent unit addresses carry a cascade into the next nexus, and translation is bounded by the tree depth. Only interrupt specifiers firmware gives the device (`interrupts` or `interrupts-extended`) are translated. For plain `interrupts` an explicit `interrupt-parent` wins; otherwise the devicetree parent is the interrupt parent when its `#interrupt-cells` marks it as an interrupt-domain root, and only a parent that is not such a root uses the inherited root reference. A wrong width, a missing child unit address, no matching row, or a malformed, trailing or over-capacity map resolves the interrupt to no resource, never to its untranslated child-domain specifier.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §19.1 requires the registry to carry the device's real interrupt resource, while DTSpec 0.4 §2.4.3 makes a nexus row a translation rather than a new interrupt fact. Passing an untranslated specifier onward would silently name the wrong controller input, so failure has to mean no interrupt resource. Inventing specifiers for a device that declares none would confuse translation with bus-specific interrupt-pin discovery (PCI config space, for example), which is not the device-tree enumerator's evidence. Indexing the masked pair keeps resolution independent of unrelated rows, as DeviceKit and Tarwin require of enumeration at machine scale. `EnumerationTests.testDeviceTreeInterruptMapsTranslateThroughNexusNodes` covers masking, cascades, unrouted and malformed maps; `testInterruptMapLookupDoesNotScanUnrelatedRows` is the cost evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2828, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
