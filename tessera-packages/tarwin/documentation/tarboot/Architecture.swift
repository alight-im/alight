import DocKit

/// Conceptual map of tarboot's two loader forms, shared implementation core
/// and the ownership boundary at the kernel handoff.
@DocPage(title: "tarboot boot-chain architecture", path: "tarwin/tarboot/architecture")
enum TarbootArchitectureGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        tarboot is Tarwin's boot loader package. It contains one shared implementation core and two machine entry forms: a UEFI PE32+ application for UEFI machines and a raw payload for mobile SoC chains. Neither form is a separate product. Both authenticate the same signed boot sets, apply the same platform admission rules, run the same protected slot protocol, measure the same objects and publish the same boot information block contract.
        """#)

        DocText("Why there are two entry forms").docHeading(1).tocID("entry-forms")

        DocText(#"""
        The UEFI application starts in firmware boot services. It observes the firmware revision, Secure Boot state, ACPI table inventory, memory map, IOMMU coverage, TPM availability, entropy and boot storage before admission. Entropy is observed by command through the machine's TPM rather than inferred from the presence of UEFI's RNG protocol. The application uses boot-services allocation while firmware services are live, exits boot services exactly once and then owns the machine memory map it publishes.
        """#)

        DocText(#"""
        The raw SoC payload starts with a flattened device tree and a small physical arena supplied by a verified boot chain. The chain declares only what the payload cannot observe: verified-boot state, IOMMU coverage, device-tree specification level, boot-storage identity, trusted time, enrolled trust roots, revocation material, developer mode and the recovery key. Memory, processor evidence, the root of trust and entropy remain observations made by the payload itself.
        """#)

        DocText(#"""
        This division is deliberate. A declaration is not evidence merely because firmware wrote it into memory, and an observation is not portable merely because one boot chain can provide it. Shared policy consumes normalized facts; each entry form is responsible for proving those facts on its own machine boundary.
        """#)

        DocText("The shared implementation core").docHeading(1).tocID("shared-core")

        DocText(#"""
        The portable core owns platform admission, boot-set inventory and authentication, protected slot selection, rollback-floor policy, measured-boot log formats, device-tree copying and overlay handling, loader-image inspection and boot information publication. Architecture files underneath `uefi` and `soc` supply only machine access, firmware protocols, CPU discovery and control, memory-map manipulation and final entry.
        """#)

        DocText(#"""
        Parity is therefore structural, not a test nicety. A rule implemented in only one entry form is a boot-chain divergence. New boot policy belongs in the shared core unless the machine interface itself differs; when it must differ, the behavioral test needs to name the reason and prove the same external contract at both boundaries that can express it.
        """#)

        DocText("Failure ownership").docHeading(1).tocID("failure-ownership")

        DocText(#"""
        tarboot distinguishes machine refusal, boot-set rejection and kernel-handoff failure. Machine refusal is raised before a platform token exists and carries TARWIN-B0004. Boot-set rejection is tied to the selected slot and spends the one boot try the slot protocol allows. Handoff failure happens after authentication when memory ownership, the copied device tree, the measurement log or the boot information block cannot be published completely. Before boot services exit, every allocation made for a rejected object is returned unless the specification deliberately pins it for a successful handoff; in particular a half-read archive/signature pair and an unfinished device-tree copy are not left as anonymous loader memory.
        """#)

        DocText(#"""
        Exact refusal evidence belongs at the point the evidence is first normalized. The UEFI application and raw payload print operator text from the same shared mapping so that one rule cannot mean one thing on ACPI machines and another on device-tree machines. Diagnostic codes remain the machine-readable contract; prose is explanation, not a compatibility interface.
        """#)

        DocText("Ownership at kernel entry").docHeading(1).tocID("kernel-entry")

        DocText(#"""
        The kernel receives exactly one boot information block. Its physical address, train identity, memory inventory, framebuffer or panic-record information when present, device-tree address when copied, measurement-log extent and handoff data are final before entry. Loader-owned memory is not reclaimed after the jump. Firmware services, boot-set archives and temporary arenas are closed or left in the state the specification assigns before control transfers.
        """#)

        DocText(#"""
        A successful jump is the end of tarboot's authority. Anything needed by the kernel must already be in owned memory and named by the handoff; the kernel must never need to call back into a loader allocation, firmware boot service or unmeasured boot-chain memory.
        """#)
    }
}
