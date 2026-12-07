import DocKit

/// DocKit conversion of `UP-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-049 — The soft-reboot sequence itself holds the next kernel image to what tarboot holds one…", path: "tarwin/decisions/up/up-049-the-soft-reboot-sequence-itself-holds-the-next-af6685da")
enum DecisionUP049TheSoftRebootSequenceItselfHoldsAF6685DA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The soft-reboot sequence itself holds the next kernel image to what `tarboot` holds one to (§29.3 step 2 as TW-049 corrected it; this is the composition UP-047 left open). `SoftRebootPlatform` gains `admitKernelImage(bootSet:train:signed:)`, which `softReboot` calls on the copy in reserved memory after the boot set's signature, security version and claims were accepted and before PCR 12 is extended or anything is stopped; a refusal unloads the copy and ends the sequence as `.aborted(.kernelImage)`, so the running system goes on, nothing was measured and the slot keeps its tries (the firmware path would refuse the same image). The signature half of the check is the authority's: `SoftRebootAuthority` refines `TrainAuthority` with `kernelImageSigned(kernel:bootSet:)` and `softReboot` requires it, so `TrainAuthority` and its other users (installation, recovery) are unchanged; `PlatformTrainAuthority` conforms by reading the image's notes and applying `kernelImageAdmitted` (BO-052's class rule). The sequence's module cannot name `TarwinUpdateAuthority`, so the platform runs `admitSoftRebootKernel` and keeps the admission until `prepareHandoff` installs it with `placeSoftRebootKernel`, at a physical placement and a `KernelPositions` virtual base drawn from two words the next kernel never receives (the block's eight entropy words are separate draws). Both platforms that run do this. `HostedSoftRebootPlatform` takes the processors as `tarboot` established them (`SoftRebootProcessor`), and `acceptHostedSoftReboot` takes the entered kernel's ELF machine and holds its code to the installation (`installedMachine`). The QEMU probe's new kernel is a static position-independent link (`tests/SoftRebootProbe/kernel.ld`) that `tarwin-probe-train` converts with `linkKernelImage`, signs with the boot set's signer and packs; its old kernel admits and installs it on each ISA, and the new kernel, which like `tarboot`'s boot-path test kernel runs PC-relative where it was installed, finds its one relocated word slid to the block's `kernelVirtual`, a `KernelPositions` position, and its code the image's. The processors' features in the probe are the architecture's baseline as the harness states it, since nothing booted its old kernel through `tarboot`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The audit after UP-047: no soft reboot that runs admitted its kernel image, the sequence had no step where it could, and a boot set whose kernel was for another train or signed by another class was measured into PCR 12 and entered; both running soft reboots entered the member's unrelocated file bytes. An abort rather than a reboot through firmware because nothing has been changed yet and `tarboot` would refuse the image too. A closure for the signature answer rather than a generic authority parameter keeps the platform protocol free of the authority's type.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2135, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
