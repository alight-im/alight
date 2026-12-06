import DocKit

/// Conceptual guide to aarch64 Arm CCA Realm Management Interface support.
@DocPage(title: "aarch64 Arm CCA realms", path: "tarwin/arch-aarch64/arm-cca-realms")
enum TarwinAarch64ArmCCARealmsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Arm CCA changes the hypervisor boundary. A normal Tarwin guest is protected only by the host's stage-two translation and machine-policy proofs; a Realm adds a hardware-enforced protection boundary whose tables and execution contexts are owned by Realm Management Monitor firmware. Tarwin therefore does not emulate Realm security in the host. It uses FEAT_RME as machine admission evidence, speaks the Realm Management Interface exactly, and keeps ownership of security policy in the hypervisor and security compositions.
        """#)

        DocText("Evidence before authority").docHeading(1).tocID("evidence-before-authority")

        DocText(#"""
        FEAT_RME in the processor identification registers is necessary but not sufficient. The machine also has to answer RMI_VERSION and the five architectural RMI feature registers with values Tarwin can interpret. Version negotiation is major/minor evidence, not a string or a presence bit: Tarwin speaks the stable major-one interface and chooses only an exact shared revision. Feature-register zero supplies Realm IPA width, LPA2, SVE, debug and PMU dimensions. Register one supplies the RMM granule sizes, measurement hashes, REC-count order, L0 GPT geometry and protected-address width. Registers two and three expose device assignment, planes, auxiliary translation and indirect stage-two permission capability; register four is the full memory-encryption-context count.
        """#)

        DocText(#"""
        Reserved feature bits are not ignored. Firmware that sets them is claiming a contract newer than the implementation can reason about, and treating those bits as zero would silently change the security properties being offered. Feature dimension fields are also cross-checked: an absent SVE or PMU feature cannot carry a nonzero vector length or counter count, device-assignment dimensions cannot exist when assignment itself is absent, and a baseline Tarwin Realm requires the RMM's 16 KiB granule support and a usable measurement hash. Failure is absence of the confidential-computing capability, never a partial Realm.
        """#)

        DocText("Commands and results").docHeading(1).tocID("commands-and-results")

        DocText(#"""
        The architecture package owns SMC64 function identifiers and command-shape validation for RMM activation, feature discovery, granule delegation ranges, Realm and REC object lifetimes, Realm translation-table walks, RIPAS ranges and stateful operations. Constructors reject zero objects, overlapping object granules, misaligned or inverted ranges, out-of-width IPAs, impossible levels and malformed stateful-operation arguments before a world-changing secure-monitor call can consume them. This is admission of host input shape; the RMM remains the final architectural authority over object state and command legality.
        """#)

        DocText(#"""
        RMI is not the four-register TRNG call with a different number. Newer range and stateful commands return progress, output ranges, counts or donation requirements in x4 through x7. The architecture assembly therefore has a separate eight-register RMI conduit. It places the result pointer in a callee-owned register before SMC, performs one monitor call, and captures x0 through x7 exactly. Result words preserve the architecture's encoded failure detail: status is the low byte, RTT/GPT failure can carry level and address-number evidence, and an incomplete stateful operation carries memory-request and cancellability bits. A success check never erases that evidence.
        """#)

        DocText("Parameter granules").docHeading(1).tocID("parameter-granules")

        DocText(#"""
        RMI_REALM_CREATE and RMI_REC_CREATE consume architectural memory images, not native Swift structs. The package publishes exact little-endian codecs for the two 4 KiB creation-parameter granules and the 4 KiB REC run object. Writes are complete-object writes with reserved bytes zero. Reads validate every named field and require reserved intervals to stay zero, so unrelated data cannot ride into a security boundary as ignored bytes. Realm parameters include feature dimensions, hash selection, device-assignment enablement, auxiliary-plane state, the 64-byte Realm Personalization Value, translation roots and virtualization-device limits. REC parameters include runnability, MPIDR, entry PC and the eight architectural creation registers.
        """#)

        DocText(#"""
        REC entry and exit share one object split into architecturally assigned halves. Entry flags and general-purpose registers are written before RMI_REC_ENTER; exit reason, fault state, timer state, RIPAS/S2AP/device-validation evidence, host-call immediate, plane and PMU overflow are read after the call. The exit-reason decoder distinguishes known architectural reasons while preserving the exact raw fault fields. Unknown reasons are evidence the composition cannot consume, not a reason to guess a host-call or fault path.
        """#)

        DocText("Ownership boundary").docHeading(1).tocID("ownership-boundary")

        DocText(#"""
        Nothing in this package pins memory, delegates granules for real, chooses personalization values, verifies Realm measurements, serializes RECs, manages protection keys or decides whether a virtual device may enter the trust boundary. Those operations change machine ownership and security policy. The hypervisor must prove that every physical object passed to RMM firmware is a distinct, pinned, correctly delegated granule; that host mappings obey the Realm protection contract; that parameter images are stable across the command; that REC execution is serialized; and that stateful operations donate and reclaim memory in the order the RMM reports.
        """#)

        DocText(#"""
        The primitive surface is deliberately evidence-shaped so those proofs remain visible. `configuration.confidential` can be exposed only after processor FEAT_RME evidence, successful interface negotiation, valid machine capabilities and the hypervisor's delegation/lifecycle proofs agree. A probe or implementation that merely reaches an SMC proves almost nothing about confidentiality; Tarwin's boundary is exact machine evidence plus ownership, never firmware hope.
        """#)
    }
}
