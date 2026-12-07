import DocKit

/// DocKit conversion of `GP-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-018 — TvGpuSoftwareDeviceLane composes one authenticated Mosaic grant, one paravirtual…", path: "tarwin/decisions/gp/gp-018-tvgpusoftwaredevicelane-composes-one-authenticated-mosaic-7f75cbe6")
enum DecisionGP018TvgpusoftwaredevicelaneComposesOneAuthenticatedMosaic7F75CBE6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TvGpuSoftwareDeviceLane` composes one authenticated Mosaic grant, one paravirtual transport endpoint and one portable software surface into the device-side execution lane. It consumes only private copied commands, treats unparseable command bytes as lane-quarantining transport corruption, publishes exact terminal failure for a parseable command whose source/serial/admission check fails, and retains one backpressured completion receipt in FIFO order until the completion ring accepts it. The lane is intentionally single-grant; multiple surfaces are independent prebound lanes rather than a wire-local surface registry.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay profile 1 requires the portable provider to execute ring bytes and keep rendered/released/failed distinct, but it does not define where the device endpoint meets the software rasterizer or how completion-ring fullness is handled. Making the composition one authenticated lane avoids inventing context or surface authority from writable ring bytes. Retaining the exact receipt implements backpressure without completion loss, reordering, allocation or pretending that internal execution already signaled the client.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1291, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
