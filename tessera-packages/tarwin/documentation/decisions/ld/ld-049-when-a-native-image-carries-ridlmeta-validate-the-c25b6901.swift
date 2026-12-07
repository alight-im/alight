import DocKit

/// DocKit conversion of `LD-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-049 — When a native image carries .ridlmeta, validate the complete KLF-RIDL 1.0 metadata blob…", path: "tarwin/decisions/ld/ld-049-when-a-native-image-carries-ridlmeta-validate-the-c25b6901")
enum DecisionLD049WhenANativeImageCarriesRidlmetaC25B6901 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When a native image carries `.ridlmeta`, validate the complete KLF-RIDL 1.0 metadata blob even when no early import consumes it: consume the exact record sequence, require valid UTF-8 strings, nonzero ABI UUIDs, one current ABI, known status values and no trailing bytes. Early binding still requires the requested UUID to be current or supported and rejects retired UUIDs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TIR §27.8 and TVISA §6.2 define `.ridlmeta` as the verbatim RIDL metadata blob, while KLF-RIDL §24.3 gives its exact encoding. Admitting malformed or trailing metadata lets signed bytes outside the wire format ride in an otherwise valid native image and weakens later runtime registration evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1029, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
