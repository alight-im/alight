import DocKit

/// DocKit conversion of `DV-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-058 — The canonical hardware bus path of a device-tree node is its exact DTSpec path byte…", path: "tarwin/decisions/dv/dv-058-the-canonical-hardware-bus-path-of-a-device-7cbf5bec")
enum DecisionDV058TheCanonicalHardwareBusPathOf7CBF5BEC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The canonical hardware bus path of a device-tree node is its exact DTSpec path byte encoding: `/` for the root and `/`-joined raw node-name bytes below it, with no Unicode normalization, escaping, case folding or unit-address rewriting. Names containing NUL or `/`, empty non-root names, duplicate full paths and paths over the 512-byte stable-identity bound reject the whole firmware inventory. Platform inventory and virtio-mmio snapshots carry these bytes alongside node-local offsets.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §5.1 and DV-056 require canonical bus-path evidence but do not define the device-tree encoding. Raw exact bytes are the only representation that neither invents normalization semantics nor collapses distinct firmware names. Rejecting ambiguous separators and duplicate paths is necessary because stable identity would otherwise mint the same cross-boot identity for two positions; rejecting overlong paths keeps the inventory and derivation bounds consistent instead of failing later in a driver-visible insertion. Carrying the path in inventory lets slot construction use evidence directly without re-walking or reinterpreting the FDT.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1166, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
