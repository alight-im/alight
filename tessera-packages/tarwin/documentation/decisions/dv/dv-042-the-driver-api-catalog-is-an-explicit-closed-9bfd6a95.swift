import DocKit

/// DocKit conversion of `DV-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-042 — The Driver API catalog is an explicit closed, versioned set.", path: "tarwin/decisions/dv/dv-042-the-driver-api-catalog-is-an-explicit-closed-9bfd6a95")
enum DecisionDV042TheDriverApiCatalogIsAn9BFD6A95 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The Driver API catalog is an explicit closed, versioned set. The initial 26.11 catalog contains the 47 family spellings named by DeviceKit.md sections 10 through 15 and 18.4; `Camera` is the service-facing family, while `CameraSensor` and `ImageSignalProcessor` remain distinct hardware-driver families. Manifest validation rejects empty or uncataloged `offers`/`uses` names for the package's target version; versions before 26.11 have no catalog, and later versions inherit all earlier families until a future catalog revision adds one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md allows new families only by Driver API version and says devices of a class with no family cannot be supported, but does not give one machine-checkable catalog. Explicit introduction versions are the smallest representation that lets the twelve-month compatibility window distinguish an unknown spelling from a family introduced after an older target. Keeping all three camera spellings avoids collapsing the hardware families named in section 12.5 into the service authority name in section 18.4.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1150, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
