import DocKit

/// DocKit conversion of `DV-077` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-077 — A Driver API version is representable only from the specification's first version 26.11 onward.", path: "tarwin/decisions/dv/dv-077-a-driver-api-version-is-representable-only-from-26c44754")
enum DecisionDV077ADriverApiVersionIsRepresentable26C44754 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A Driver API version is representable only from the specification's first version 26.11 onward. The year field is the exact two-digit `YY` component, so constructor and text admission reject 26.1 through 26.10, every earlier year, impossible months and a year component that cannot be written in two digits; there is no compatibility interpretation of a pre-release Driver API version.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md §19.1 says the first Driver API version is 26.11 and §24.1 makes the manifest field exactly `YY.M`, but does not state whether earlier calendar months are representable values that merely have empty catalogs. Treating them as versions would let a package target API behavior that never existed and make the first-version boundary meaningless. The two-digit restriction is the manifest wire form; it is not a prediction about century rollover policy, which the specification does not define.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1686, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
