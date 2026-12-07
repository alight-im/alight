import DocKit

/// DocKit conversion of `BO-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-070 — Device-tree overlays of a boot set are applied by the raw payload, which is the tarboot…", path: "tarwin/decisions/bo/bo-070-device-tree-overlays-of-a-boot-set-are-3c67e916")
enum DecisionBO070DeviceTreeOverlaysOfABoot3C67E916 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-tree overlays of a boot set are applied by the raw payload, which is the tarboot of a platform described by a device tree. An overlay is a flattened tree in the plug-in format `dtc -@` writes: fragments under the root, each naming its target by `target` (a phandle) or `target-path` and carrying `__overlay__`; `__fixups__` for references to labels of the platform's tree (resolved through its `__symbols__`), `__local_fixups__` for references among the overlay's own nodes, whose phandles are moved above the largest phandle of the tree, and `__symbols__`, whose labels join the tree's with the paths their nodes have after the merge so a later overlay can refer to them. The merge (`applyDeviceTreeOverlay` in `tarwin-boot`) agrees with libfdt's `fdtoverlay` in what the merged tree means. The kernel never receives the chain's own tree: tarboot copies it into its arena in a canonical layout (`openDeviceTree`: header, reservations, structure, strings) with 64 KiB behind it, merges the overlays there in member order (BO-044) once the boot set has been authenticated, floor-checked and measured and before any image byte is written, and names the copy in the boot information block; the memory map reserves the copy's whole extent as the tree. An overlay larger than 64 KiB, or a merge that outgrows the room, is refused. A fragment that would change `/cpus`, `/memory`, `/reserved-memory` or `/chosen` (as target, as ancestor of the target, or as a child merged into the root) is refused: tarboot has by then admitted the processors, built the memory map and read the chain's declarations from the tree it was given, and an overlay must not make the kernel see something else. Any refusal (malformed blob, unknown label, absent target, protected node, no room) refuses the boot set and is a failed attempt of its slot, like every other refusal for what a set holds (BO-062). Under UEFI the platform's description is ACPI (section 5.2); a flattened tree firmware also publishes is passed through unchanged and overlays, though authenticated and measured with the set, are not applied.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.3 puts "the device-tree overlays for the platform, if any" in the boot set and says nothing about their format, when they are applied, what they may change or what a bad one does. The `dtc` plug-in format is what every device-tree toolchain writes and libfdt is its reference, so parity with it is the checkable meaning of "applied". Merging into a copy leaves the tree every earlier decision was taken from intact and gives the edit a fixed bound in the no-allocation loader. Applying after measurement means nothing unmeasured ever shapes the tree; the overlays are bytes of the archive whose digest is extended. The protected nodes are exactly what the loader has already acted on; letting an overlay move memory or processors after admission would hand the kernel a description that contradicts its own memory map and CPU table. Tests: `DeviceTreeOverlayTests` (parity with `fdtoverlay` output for label, local-phandle, chained and path-target overlays; refusals; every truncation; benchmark: a 352 KB tree of 4,000 devices merged in about 11 ms on the shared host), `soCKernelBootHandsOverTheTreeWithTheBootSetOverlaysMerged`, `soCKernelBootRefusesABootSetWhoseOverlayDoesNotApplyBeforeInstallingAnything`; on QEMU the boot sets of `soc/qemu` carry an overlay (`overlay.py`) and the test kernel requires its node in the tree it is handed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1757, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
