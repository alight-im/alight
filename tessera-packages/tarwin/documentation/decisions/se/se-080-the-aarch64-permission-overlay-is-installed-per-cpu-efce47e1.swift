import DocKit

/// DocKit conversion of `SE-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-080 — The aarch64 permission overlay is installed per CPU before user code runs by writing…", path: "tarwin/decisions/se/se-080-the-aarch64-permission-overlay-is-installed-per-cpu-efce47e1")
enum DecisionSE080TheAarch64PermissionOverlayIsInstalledEFCE47E1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 permission overlay is installed per CPU before user code runs by writing POR_EL2 completely before TCR2_EL2.POE is set: every overlay index except the gate's receives the unrestricted permission (read, write and execute), and the gate's index receives read-only. POR_EL2's reset value is not architected, so enabling the overlay against reset state risks closing ordinary memory's index zero — which the overlay's masking semantics would apply to every unindexed page, including the kernel's own executable text. The unrestricted value is read-write-execute because the overlay masks the leaf's permissions rather than replacing them: any lesser value would silently strip execution or writes from memory nothing intended to restrict. The protected-data rows of the security execution probe run the full `KeyedProtectedMemoryPort` lifetime over `Aarch64PermissionOverlay` on a run whose writable leaves carry the overlay index; QEMU's emulated aarch64 CPUs do not implement FEAT_S1POE, so under emulation the rows report not run and the mechanism's compile coverage is the probe's and the ports gate's.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 25.2 requires FEAT_S1POE permission overlays where present but does not fix the installation order or the initialization of indices outside the gate. The overlay register's reset state being unarchitected makes initialization order observable machine behavior: enabling first can make the very next instruction fetch fault. Masking semantics mean the unrestricted encoding, not the gate's open encoding, is the only correct value for memory the gate does not own. Tests: `tests/SecurityExecutionProbe` overlay rows; compile coverage in `ports/check-embedded.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 192, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
