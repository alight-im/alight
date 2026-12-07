import DocKit

/// DocKit conversion of `AA-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-075 — The layer-zero aarch64 package owns the exact GICv4.1 direct-injection command and…", path: "tarwin/decisions/aa/aa-075-the-layer-zero-aarch64-package-owns-the-exact-9857496d")
enum DecisionAA075TheLayerZeroAarch64PackageOwns9857496D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The layer-zero aarch64 package owns the exact GICv4.1 direct-injection command and register encodings: VMAPP map/unmap (including the v4.1 Alloc and PTZ transitions), VMAPTI, VMOVI, VMOVP, VSYNC, VINVALL, virtual GICR_INVLPIR/INVALLR values and the GICR_VPENDBASER resident/non-resident/readback states. VMAPP and VMOVP targets reuse `ArmGICITSTarget`, because the redistributor may be named by physical base address or processor number according to the ITS's PTA evidence; validated constructors refuse a target form the machine does not implement. VMAPTI's vLPI is additionally checked against the vPE table width, and every vPE use against the machine-wide GICD_TYPER2 width. vPE allocation, command-queue serialization, multi-ITS membership, table memory and vCPU residency remain composition policy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.1 requires GICv4.1 direct injection where implemented, but does not fix the Swift boundary. Encoding at layer zero keeps bit construction and architectural width validation in one place instead of duplicating it in a hypervisor. The register values and command order invariants are architectural, while residency timing and table ownership are not; separating those facts keeps the primitive callable in any context without inventing policy. Host tests compare every produced command word with the architectural encoding and reject narrow widths, malformed targets, non-LPI doorbells, impossible table widths and physical/virtual target-form mismatches.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1178, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
