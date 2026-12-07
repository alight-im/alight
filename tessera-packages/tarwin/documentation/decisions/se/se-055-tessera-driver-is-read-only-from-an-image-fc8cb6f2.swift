import DocKit

/// DocKit conversion of `SE-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-055 — tessera.driver is read only from an image of profile system or driver (TW-032), in the…", path: "tarwin/decisions/se/se-055-tessera-driver-is-read-only-from-an-image-fc8cb6f2")
enum DecisionSE055TesseraDriverIsReadOnlyFromFC8CB6F2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tessera.driver` is read only from an image of profile `system` or `driver` (TW-032), in the same table and the same way as SE-054 reads `tessera.network.raw`: a signed note that names it in an `app`- or `kernel`-profile image is refused whole (`notPermittedForProfile`), and `LoaderExecutionAdmission` refuses the image. This replaces SE-054's last rule ("`tessera.driver` is not tied to a profile").
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TW-032 names the two profiles; SE-054 was written before it. The kernel image is not a process, makes no memory-object call and has no entitlement note to honour, so `kernel` is not read as included. Refusing rather than dropping the name is SE-054's fail-closed reading, kept so both profile rules behave alike.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2392, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
