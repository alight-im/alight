import DocKit

/// DocKit conversion of `UP-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-033 — The soft-reboot probe reboots into a train a release build would publish.…", path: "tarwin/decisions/up/up-033-the-soft-reboot-probe-reboots-into-a-train-e610bebc")
enum DecisionUP033TheSoftRebootProbeRebootsIntoE610BEBC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The soft-reboot probe reboots into a train a release build would publish. `tarwin-probe-train` packs the new kernel into slot B's boot set as the §6.3 archive (`packBootSetArchive`), signs it and the train's revision-3 manifest with a development platform key (`TarwinTrainSigning`), and the old kernel holds them with the root it enrolled, an empty revocation list and the trusted instant. On target the old kernel checks the manifest's signature and authenticates the boot set's copy in reserved memory with `PlatformTrainAuthority`, that is `tarboot`'s archive, configuration, inventory and hybrid Ed25519/ML-DSA-65 chain verification compiled as kernel code, and places the next kernel from `kernelImage(ofBootSet:)`, the archive's `kernel` member. Besides a damaged copy it must refuse, with nothing measured, consumed or stopped, the same boot set when the installation enrolled another root and when the anti-rollback floor is above the set's security version. This replaces the probe container and harness authority of UP-022; the TPM and slot variable remain models in machine memory, the kernel images are flat images entered at their first byte rather than the ELF the loader admits, and the manifest names a delta the probe does not carry, since a soft reboot begins after installation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.3 step 2 says the kernel verifies the boot set; with a stand-in authority the on-target run showed the sequence but not that the real verifier runs in a kernel on each ISA within the memory soft reboot reserves. Using the release-side packer and signer means the probe breaks when the archive, envelope or manifest format and their verifier drift apart. The key is derived from fixed bytes and enrolled only by the probe's machine.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2119, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
