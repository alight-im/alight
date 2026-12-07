import DocKit

/// DocKit conversion of `GP-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-076 — On the tessera.tvgpu control page, a REG_SUBMIT store of 3 registers the image as the…", path: "tarwin/decisions/gp/gp-076-on-the-tessera-tvgpu-control-page-a-reg-c0871eb7")
enum DecisionGP076OnTheTesseraTvgpuControlPageC0871EB7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On the `tessera.tvgpu` control page, a `REG_SUBMIT` store of 3 registers the image as the lane's one presentation surface; stores of 1 and 2 register and retire plain images. A lane has at most one live surface registration, a surface is also a registered image for blit-source resolution, and a lane with no registered surface fails its first command's submission as inadmissible.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        MosaicDisplay profile 1 binds one surface grant per lane, but the device interface's registration protocol otherwise gave the device no way to know which registered image a present command targets: commands name a wire integer, and guessing or first-use binding would make an untrusted byte choose the presentation target. One explicit surface role keeps target selection part of the atomic registration evaluation, keeps blit-source images unprivileged, and matches the lane-per-surface grant model the compositor path already composes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1273, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
