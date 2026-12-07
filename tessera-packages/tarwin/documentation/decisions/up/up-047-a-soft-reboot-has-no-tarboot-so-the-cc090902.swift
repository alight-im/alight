import DocKit

/// DocKit conversion of `UP-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-047 — A soft reboot has no tarboot, so the running kernel admits and installs the next kernel…", path: "tarwin/decisions/up/up-047-a-soft-reboot-has-no-tarboot-so-the-cc090902")
enum DecisionUP047ASoftRebootHasNoTarbootCC090902 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        A soft reboot has no `tarboot`, so the running kernel admits and installs the next kernel image itself, with `tarboot`'s own operations (§29.3 steps 2 and 3; this takes up what UP-029 left to `tarboot`). `admitSoftRebootKernel` in the module `TarwinUpdateAuthority` is step 2's "verifies it" for the `kernel` member of the boot set in reserved memory: the member must be a Tessera-profile kernel ELF for the running machine with an entry and loader records, built for the train the boot set is of and not expired (`trainNoteIsAdmitted`, profile kernel), needing no CPU feature or vector scale the machine lacks (`SoftRebootProcessor`: the feature set and vector scale `tarboot` established at boot), and carrying its own signature by a signer of the class that signed the boot set (decision BO-052; `PlatformTrainAuthority.kernelImageAdmitted`, which verifies the boot set's signature again to learn that class and applies the installation's trust to it). The checks and their order are those of `tarboot`'s `installMeasuredKernel`, so an image a soft reboot enters is one a boot from the same slot would have installed. `placeSoftRebootKernel` is step 3's placement: the physical base is drawn from the aligned positions of the layout's kernel space that hold the image and the virtual base from `tarboot`'s `KernelPositions` (the 2^18 positions of §7.6), each from its own fresh entropy word; the range is zeroed and `installKernelImage` stages the segments and applies the relative relocations; the result carries the physical entry for `SoftRebootJump` and the virtual base for the block's `kernelVirtual`. An admission is bound to the reserved copy it was made in, and placement refuses any other. The entered kernel's check of its own image (UP-045) for an installed image is `installedKernelCodeMatches`, selected by `acceptSoftReboot(installedMachine:)`: every executable segment at its place in memory equals the boot set's kernel file; relocated and written data is not compared.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2133, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
