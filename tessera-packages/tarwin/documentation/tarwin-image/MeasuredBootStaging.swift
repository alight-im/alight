import DocKit

/// Conceptual guide to measured-boot evidence in staged emulator images:
/// how `tarwin-image-stage` reproduces the measurement, memory ownership
/// and entry-state facts a production boot chain establishes, as host-side
/// evidence rather than firmware proof.
@DocPage(title: "Measured-boot staging evidence", path: "tarwin/image/staged-measurement")
enum MeasuredBootStagingGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `tarwin-image-stage` exists so an emulator can boot the exact machine a production boot chain would produce: the verified kernel image at a valid randomized placement, the measured boot set in owned memory, the boot information block and memory map tarboot's ownership proof admits, and the entry code that establishes the section 6.6 register state. Nothing about staging is a firmware or hardware-boot claim. Its value is precisely that the bytes fed to the emulator are the bytes admitted by the same proofs tarboot and the kernel apply, so an emulator run is evidence about the real boot contract rather than about a harness that merely resembles it.
        """#)

        DocText("Measured bytes, not approximate ones").docHeading(1).tocID("measured-bytes")

        DocText(#"""
        A real boot chain measures the boot set it actually loads. Staging therefore refuses any gap between the archive and the entered kernel: the complete TIRA structure must verify, the fixed members of section 6.3 must be present, uncompressed and digest exact, the canonical configuration must validate, every native-image role must verify, and the archive's kernel member must be byte-for-byte the kernel image being installed. A boot set failing those facts could not be the measured source of the staged kernel on any boot chain, so staging it would manufacture evidence for a boot that cannot happen. The kernel-member comparison runs in bounded bulk extents rather than one byte-source call per byte, because the comparison is over the archive the tool is already streaming, not a second copy.
        """#)

        DocText(#"""
        The boot information block then carries the authenticated configuration's facts rather than harness inventions: the command-options word the configuration requests, the debug-image security bit exactly as the signed configuration states it with every other security bit left as platform evidence, and the slot the configuration selects. `--debug-console` with a real boot set requires that signed debug flag rather than manufacturing one, because a staged boot claiming debug authority the signer never granted is not evidence about any production boot.
        """#)

        DocText("The event log").docHeading(1).tocID("the-event-log")

        DocText(#"""
        A real boot chain extends PCR 8 with the whole archive's hash and PCR 9 with the canonical configuration's, recording both in the TCG crypto-agile event log. Staging reproduces that log exactly: the archive measurement event, then the configuration measurement event, in PCR 8 then PCR 9 order, with the developer-mode statement measured behind the configuration only when the invoker explicitly stages that protected platform state through `--developer-mode`, which also sets the handoff security bit. The log is page-backed and reserved in the memory map like every other handoff object.
        """#)

        DocText(#"""
        The staging machine has no TPM register behind the log, so this is exact measurement evidence rather than proof of a live PCR. The distinction is deliberate and stated rather than smoothed over: an emulator kernel that validates the log is validating the same wire evidence it would see on hardware, while nothing claims the emulator proved platform state. SHA-256 measurement runs over the exact archive and configuration bytes as they are copied, in bounded chunks, so neither ingestion nor output construction requires a resident archive-sized staging array — the measurement is of the copied stream, re-proved by BLAKE3 to be the admitted artifact, never of a parallel model that could drift from the bytes actually handed over.
        """#)

        DocText("Ownership in the memory map").docHeading(1).tocID("ownership-in-the-memory-map")

        DocText(#"""
        The staged memory image is sparse: only owned objects occupy pages, and everything about the layout is explicit arithmetic rather than incidentally correct ordering. The first pages are the entry code, the boot information block and the memory map. The boot set owns every page its exact byte count rounds up to, as tarboot's page allocation does. The event log owns its rounded pages, device-tree backing follows with its canonical growth room reserved as owned padding, and on x64 the exact identity-map tables close the layout. The memory map marks the block and map as boot information and the boot set by kind, and the whole arrangement is admitted through tarboot's exact ownership proof before any image byte is written — staging never emits a handoff its own consumer would refuse.
        """#)

        DocText(#"""
        `--panic-record` reserves that many bytes at the end of RAM as the map's panic-record extent, outside everything the tool loads, so an emulator's reset leaves it as the kernel wrote it — which is exactly the machine section 28.4 needs for the next boot's panic collection to mean anything. Copied device-tree bytes are reserved firmware backing rather than boot information, and machine-resident firmware-table roots outside the flat image have their aligned structural prefixes covered by page-rounded reserved backing carved out of usable memory. On x64 the handoff is never half a UEFI machine: `--uefi-system-table` names the fixed system-table root beside the RSDP named by `--firmware-table`, disjoint resident prefixes may share merged page backing only when their bytes do not overlap, and any absent development root uses a disjoint aligned zeroed stand-in prefix inside the reserved compatibility page. Structural ownership is therefore exact even when emulator firmware contents are only bring-up evidence. The normalized backing extents are also subtracted before the uniform physical-placement rank space is formed, rather than colliding with the kernel after a draw; overlapping backing inputs are unioned so one byte cannot remove two positions.
        """#)

        DocText("Entry-state fidelity").docHeading(1).tocID("entry-state-fidelity")

        DocText(#"""
        Section 6.6 fixes the register state at kernel entry per architecture, and staging's entry code establishes exactly it rather than a convenient approximation. For x64 the protected-mode transition installs an exact four-level identity map of only the handoff objects and the kernel extent: aligned 2 MiB blocks wholly inside one extent use large pages, while edge blocks use small pages, so no hole or unrelated memory is rounded into the map — a machine that could execute memory the handoff does not own is not the machine the production entry contract describes.
        """#)

        DocText(#"""
        On rv64 the optional machine-entry mode goes further into the firmware contract the kernel depends on. `--machine-reset` makes the M-mode entry code answer the SBI system-reset call through a SiFive test finisher, so the kernel's reset path is exercised rather than stubbed. `--machine-clint` makes it answer SBI HSM as well: every hart but hart 0 waits, stopped, until the kernel's hart-start wakes it through its `msip` in the CLINT, which is exactly the secondary-processor boot contract of section 6.7. These are harness machine services, honestly outside the production evidence claim, but they make the kernel's own firmware-facing paths the thing under test rather than code written for the emulator alone.
        """#)

        DocText("Placement parity").docHeading(1).tocID("placement-parity")

        DocText(#"""
        The staged kernel's physical placement is drawn by the same uniform sampler the boot-options package defines for tarboot and soft reboot: every aligned start in the free extent that fits the measured geometry has equal weight, rejection words are discarded rather than folded, and a seeded run keeps the historical first draw so accepted placements are reproducible evidence. The staging harness is not a second production placement rule — it is the host-side consumer of the one rule, which is what lets a staged boot inform the production draw's behavior instead of merely its own.
        """#)

        DocText("The signature boundary in staging").docHeading(1).tocID("the-signature-boundary-in-staging")

        DocText(#"""
        Both unsigned bring-up images and signed production artifacts are accepted, but a signed image is staged only after its structure, signing identifier, transcript and hybrid proof verify against the leaf keys of the chain it carries. With `--signature` the staging command composes the same production authentication boundary as the verifier before interpretation: the detached TSG1 archive proof against independently supplied enrolled roots, canonical revocations and a trusted instant, the kernel member's embedded proof, signer-class equality between archive and kernel, and every non-kernel embedded proof during inventory verification. The tool enrolls nothing from artifact bytes; without `--signature` the same archive remains internal bring-up evidence rather than boot authority, and the report says so rather than laundering the difference.
        """#)
    }
}
