import DocKit

/// DocKit conversion of `PD-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-046 — EmbeddedControllerFirmware joins the controller to drivers/platform: ECRegionHost wraps…", path: "tarwin/decisions/pd/pd-046-embeddedcontrollerfirmware-joins-the-controller-to-drivers-db2da669")
enum DecisionPD046EmbeddedcontrollerfirmwareJoinsTheControllerToDriversDB2DA669 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `EmbeddedControllerFirmware` joins the controller to `drivers/platform`: `ECRegionHost` wraps the machine's `AMLHost` and serves address space 3 from the endpoint attached for the device the region is declared under (the longest attached path that is an ancestor of the region), refusing regions with no attached controller; `connectEmbeddedController` runs `_REG(3, 1)` after attachment and `_REG(3, 0)` before detachment; `serveEmbeddedController` runs `_Qxx` (two upper-case hexadecimal digits) for each event taken and skips events with no method. The `ECDT` is parsed (`ECBootResources`) but the controller is not used before its driver starts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The namespace is loaded before any driver runs, so the host must accept controllers afterwards. ACPI requires firmware not to touch the region before `_REG` except with an `ECDT`; refusing early access fails closed where serving it from the enumerator would put a second owner on the controller's ports. An event with no method is legal (controllers raise events firmware of a given model ignores).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2497, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
