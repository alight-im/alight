import DocKit

/// DocKit conversion of `BO-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-098 — A UEFI machine whose firmware publishes a flattened device tree alongside its mandatory…", path: "tarwin/decisions/bo/bo-098-a-uefi-machine-whose-firmware-publishes-a-flattened-b11a61ca")
enum DecisionBO098AUefiMachineWhoseFirmwarePublishesB11A61CA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A UEFI machine whose firmware publishes a flattened device tree alongside its mandatory ACPI receives that tree with the measured boot set's overlays merged: tarboot copies the firmware tree into never-released EfiLoaderData pages with BO-070's fixed room, applies the authenticated overlays in boot-set member order after PCR/DICE measurement and before the first kernel image byte is installed, validates the merged tree and its loader-owned backing again after ExitBootServices, and names the copy at boot-information offset 40. A UEFI machine publishing no flattened tree has nothing for overlays to alter, so they remain inert signed payload there. This supersedes only BO-070's final UEFI pass-through sentence; section 5.2 still makes ACPI 6.4 mandatory on UEFI and the RSDP remains the machine's primary firmware description.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.3 does not scope "the device-tree overlays for the platform" to the raw SoC chain, and Appendix A.1 has independent RSDP and device-tree fields. A measured platform overlay must not be silently ignored when the kernel is handed the description it applies to. Both boot paths use `mergeMeasuredBootSetDeviceTreeOverlays`, so member order, authentication boundaries, overlay size, protected nodes and refusal ordering cannot drift; the raw-path overlay ordering and refusal tests exercise that shared composition, and the UEFI QEMU machine publishes a supplemental tree so its boot-to-kernel run exercises the loader-page copy and post-exit publication checks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3007, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
