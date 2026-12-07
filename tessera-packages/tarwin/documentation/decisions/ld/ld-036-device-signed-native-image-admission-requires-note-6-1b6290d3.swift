import DocKit

/// DocKit conversion of `LD-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-036 — Device-signed native-image admission requires note-6 finalization evidence to match…", path: "tarwin/decisions/ld/ld-036-device-signed-native-image-admission-requires-note-6-1b6290d3")
enum DecisionLD036DeviceSignedNativeImageAdmissionRequires1B6290D3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-signed native-image admission requires note-6 finalization evidence to match independent hashes of the exact TVISA input and `libtirrt` build, in the note's two-BLAKE3-256 order. A well-formed note by itself is not validation evidence; device signatures without matching evidence or this-device provenance are refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.3 accepts device keys only for images finalized by the compile service on this device, and IMAGE-WIRE note 6 exists to bind a finalized image to its exact TVISA input and runtime build. Treating note presence as validation would accept arbitrary device-signed bytes carrying an unrelated finalization claim; the independent hashes and device provenance are necessarily caller-established evidence because they are not derivable from the image.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1013, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
