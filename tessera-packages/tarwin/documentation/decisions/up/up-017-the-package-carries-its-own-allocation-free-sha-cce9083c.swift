import DocKit

/// DocKit conversion of `UP-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-017 — The package carries its own allocation-free SHA-256.", path: "tarwin/decisions/up/up-017-the-package-carries-its-own-allocation-free-sha-cce9083c")
enum DecisionUP017ThePackageCarriesItsOwnAllocationCCE9083C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The package carries its own allocation-free SHA-256.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinBoot's implementation is internal to that package and other packages may not be edited; boot set and delta digests must be computed in kernel context without allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2103, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
