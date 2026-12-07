import DocKit

/// Conceptual guide to boot-set authentication, measurement, protected slots
/// and the final handoff published by tarboot.
@DocPage(title: "tarboot measured boot and handoff", path: "tarwin/tarboot/measured-boot-handoff")
enum TarbootMeasuredBootHandoffGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        After a platform is admitted, tarboot selects a protected slot, authenticates the boot set for that slot, measures the boot set and boot configuration, checks anti-rollback policy, installs the loader image and publishes the boot information block. These stages are ordered because each later stage consumes authority created by an earlier one. A failure is attributed to the stage whose evidence failed; it is never blurred into a generic boot error.
        """#)

        DocText("Protected slots").docHeading(1).tocID("protected-slots")

        DocText(#"""
        The protected slot object chooses A, B or recovery. Normal selection spends the slot's one unconfirmed try before boot-set authentication. Recovery selection is separate: the recovery key combination observed at power-on chooses recovery without treating that choice as fallback from the active slot. Fallback occurs only when the protected state proves that the previously selected boot did not confirm.
        """#)

        DocText(#"""
        The state itself is protected by the machine root of trust. TPM platforms store the exact pinned object in NV storage with atomic write semantics. DICE secure-element platforms encode the state in a monotonic counter so no earlier state can be restored. In both forms a malformed or unavailable object stops boot rather than being replaced with a convenient default.
        """#)

        DocText(#"""
        On UEFI, recovery installation media are evidence only as a pair: the archive and detached signature must both be present on exactly one separate simple file system. Tarboot enumerates every firmware handle before reaching that conclusion. If its fixed scan scratch cannot hold firmware's handle inventory, it first uses UEFI's required-size answer, borrows exactly enough page-rounded loader memory for the enumeration and releases that memory after the scan. A large handle population therefore changes the amount of temporary evidence storage, not the rule, and an incomplete inventory can never be read as absence of recovery media.
        """#)

        DocText("Authentication and measurement").docHeading(1).tocID("measurement")

        DocText(#"""
        Boot-set authentication establishes that the archive, inventory and configuration came from an acceptable signer and have not been damaged. Measurement is separate: it records what actually booted. On a TPM, the boot-set digest extends PCR 8 and the boot-configuration digest extends PCR 9, with matching crypto-agile event-log entries. Developer mode is measured as an additional PCR 9 event. On a DICE element the same measurements feed compound-device-identifier derivation while the event log retains the TPM-shaped evidence contract.
        """#)

        DocText(#"""
        Measurement failure is terminal. A partial measurement must not be presented as a successful boot, so implementation order computes required digests before irreversible extension or derivation where possible. Event-log publication is part of the handoff contract rather than debug output.
        """#)

        DocText("Rollback floor").docHeading(1).tocID("rollback-floor")

        DocText(#"""
        The anti-rollback floor is the lowest security version the machine may still boot. It is read before a boot set is accepted and may rise only after the boot that introduced the higher version is confirmed through protected state. This ordering prevents a mere attempt at a newer boot set from permanently rejecting older but still valid recovery paths.
        """#)

        DocText(#"""
        On UEFI the counter authorization is arranged for a loader running after firmware has closed the platform hierarchy, and the counter is write-locked for the rest of the boot. On a raw SoC payload the platform hierarchy remains available to tarboot until tarboot closes it before kernel entry. The policy is shared even though the machine mechanism differs.
        """#)

        DocText("Device trees and overlays").docHeading(1).tocID("device-trees")

        DocText(#"""
        Raw SoC boot starts from a device tree supplied by the chain. UEFI boot copies the firmware-supplied device tree before boot services exit when the authenticated boot set carries device-tree overlays. The copy is sized with explicit overlay room, overlays are merged in measured inventory order, the final tree is revalidated and the copied bytes are covered by loader-owned memory in the final memory map.
        """#)

        DocText(#"""
        The kernel receives the copy, never a pointer into firmware boot-time memory that disappears or changes ownership after exit-boot-services. A malformed overlay, incomplete copy or memory-coverage failure refuses handoff publication rather than passing a partial tree. Pre-installation overlay failure is distinct evidence on UEFI: because overlays are authenticated boot-set payload, the exact `deviceTreeOverlayRefused` outcome is charged to the selected slot rather than erased into machine-state `handoffPreparationRefused`, while failures of memory-map, entropy or reservation evidence remain uncharged machine state. The failure path also has ownership: scratch pages are returned whenever copying or merging does not complete, and the unfinished tree reservation is returned as well. Only a tree that survives complete validation remains deliberately pinned for the handoff, so a rejected boot set cannot accumulate anonymous boot-services memory while slot fallback is still being decided.
        """#)

        DocText("Boot information block").docHeading(1).tocID("tbib")

        DocText(#"""
        The boot information block is the single ownership transfer contract. It names train time, memory inventory, framebuffer and panic-record information when applicable, the copied device tree, measurement log, fresh boot entropy and the other immutable handoff objects required by Tarwin. On UEFI that entropy is two independent TPM2_GetRandom samples, separate from the placement sample; the kernel never receives bytes merely asserted by a firmware RNG protocol. Fields are complete before kernel entry; there is no lazy handoff and no callback into tarboot.
        """#)

        DocText(#"""
        Completeness is behavioral. A boot that reaches the kernel with a malformed memory inventory, an uncovered copied device tree or a missing measurement extent is a failed implementation even if kernel code happens not to consume the damaged field immediately. Tests therefore damage placement, coverage and ownership as well as content.
        """#)

        DocText("Validation evidence").docHeading(1).tocID("validation")

        DocText(#"""
        Host tests prove encoding, state machines and policy. QEMU boundary boots prove real machine-code behavior up to the current implementation boundary. Neither alone proves physical-firmware acceptance. Documentation and coverage ledgers must preserve that distinction: tarboot implementation completeness is necessary evidence, not a substitute for platform validation.
        """#)
    }
}
