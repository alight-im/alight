import DocKit

/// Conceptual guide to aarch64 stage-two translation control.
@DocPage(title: "aarch64 stage-two translation control", path: "tarwin/arch-aarch64/stage-two-translation-control")
enum TarwinAarch64StageTwoTranslationControlGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Stage-two translation is the boundary at which a guest's intermediate physical address becomes machine memory. On aarch64 the architecture package owns the exact VTCR_EL2, VTTBR_EL2, granule geometry and feature evidence. The hypervisor owns the tables, VM identity, device assignment and the decision about when a vCPU may observe a new translation context.
        """#)

        DocText("Granule and walk geometry").docHeading(1).tocID("granule-walk-geometry")

        DocText(#"""
        Tarwin uses the 16 KiB stage-two granule. In that granule each full table level resolves eleven address bits above fourteen page bits, while the initial lookup may concatenate as many as sixteen contiguous table pages and resolve four additional bits. Tarwin never selects a one-level walk: its regime starts at level 2 or 1 so a level-two block can retain huge-page shape. Two levels cover 25 through 40 input bits and three cover 41 through 51. There is no level-zero start for this stage-two granule, and width 52 is outside the 16 KiB input architecture even when 52-bit output addresses exist.
        """#)

        DocText(#"""
        The initial lookup can be architecturally smaller than one backing page or as large as sixteen contiguous pages. Input width determines its index bits, byte size, concatenation count and base alignment. That is why the control surface derives alignment from geometry rather than hard-coding the common 36-bit, two-level shape. Architectural alignment is a minimum contract, not an allocator policy.
        """#)

        DocText("Control and root registers").docHeading(1).tocID("control-root-registers")

        DocText(#"""
        VTCR_EL2 is constructed only from machine-wide evidence. Its T0SZ field names the input width exactly; SL0 names the start level derived from that width; PS names the selected output width; TG0, cacheability and shareability are fixed to Tarwin's 16 KiB write-back inner-shareable table-walk regime. Sixteen-bit VMIDs require FEAT_VMID16, hardware access and dirty-state updates require exact HAFDBS encodings, with HAFT and HDBSS decoded as threshold capabilities that include descriptor dirty-bit update rather than as mutually exclusive modes, and a 52-bit output requires stage-two FEAT_LPA2 evidence. FEAT_S2PIE and FEAT_S2POE are admitted only from the exact implemented encodings of ID_AA64MMFR3_EL1.S2PIE and S2POE and are represented as independent VTCR_EL2 controls. Bits for mechanisms the package does not synthesize remain zero and are malformed if foreign state decodes with them set.
        """#)

        DocText(#"""
        VTTBR_EL2 joins a width-validated VMID with a root whose alignment and completion are checked against the control geometry and output limit. Common-not-private translations remain disabled. Register assembly accessors are deliberately exact read and write operations with the architected instruction synchronization; Swift validation and readback, not assembly folklore, form the publication contract.
        """#)

        DocText("Descriptor contract").docHeading(1).tocID("descriptor-contract")

        DocText(#"""
        Leaf and table descriptors are architecture evidence, not hypervisor policy. Tarwin's canonical direct leaves use the HAP permission encodings read, read-write, read-execute and the architecture's write-only form needed by device-model or doorbell composition. There is no writable-executable host mapping. Device-nGnRE and non-cacheable normal memory are never executable; write-combining uses the same non-cacheable normal architectural type as uncached memory because aarch64 has no separate write-combining type. The access flag is mutable translation state and may be cleared for an aging epoch, but it is never permission evidence.
        """#)

        DocText(#"""
        With FEAT_S2PIE the same leaf no longer uses HAP/DBM/XN as direct permission bits. The scattered PIIndex bits — descriptor bit 6, bit 51, bit 53 and bit 54, matching the architectural and TF-RMM reference positions — select one four-bit entry of S2PIR_EL2. Tarwin publishes a fixed fail-closed S2PIR_EL2 in which only its canonical no-access, read-only, read-write, read-execute and write-only indices name usable ordinary permissions; foreign host register state is rejected. In this encoding descriptor bit 7 is the indirect dirty bit rather than HAP write: untracked writable memory publishes it set, tracked-clean memory publishes it clear and the observed-write transition sets it again.
        """#)

        DocText(#"""
        FEAT_S2POE adds a four-bit POIndex in leaf bits [62:59]. The overlay entry in S2POR_EL1 is a permission mask: it can remove read, write, user-execute or privileged-execute permission, but can never add a permission absent from the base label. The walker therefore carries exact S2PIR/S2POR evidence and reports missing register evidence as fail-closed composition state rather than guessing permissions. Reserved and MRO-qualified permission labels are preserved in the encoding layer but are not flattened into ordinary access until Tarwin has their architectural evidence; they do not silently become no-access or read-write memory. S2POR_EL1 is lower-exception-level machine state, so switching, admission, initialization and the invalidation required when permissions change remain hypervisor composition obligations.
        """#)

        DocText(#"""
        Output addresses fail closed against the selected descriptor format. In the base format bits [9:8] are inner-shareability evidence and output addresses end below 2^48. In the FEAT_LPA2 format those same descriptor positions carry output address bits [51:50], leaves carry no shareability field, and the 16 KiB granule gains a 64 GiB level-one block. The architecture package therefore keeps the two descriptor formats distinct rather than letting bits acquire contradictory meanings through a permissive mask.
        """#)

        DocText(#"""
        Strict decoding is part of the contract. A canonical leaf is exactly the constructor's encoding for its decoded permissions, memory type, output frame, access flag and contiguity. Reserved bits, split execute-never encodings, malformed memory types, wrong block levels and misaligned output frames are corruption evidence, not demand-fault input. The bounded walker likewise distinguishes an architecturally invalid zero descriptor from malformed nonzero state, unreadable owned table memory, an out-of-width input and a permission fault. Clear access-flag and writable-clean DBM states are reported as exact atomic-update obligations rather than silently mutated or collapsed into permission evidence. Composition may demand-fill only the architectural translation-fault shape.
        """#)

        DocText("Large mappings and fixed-cost walks").docHeading(1).tocID("large-mappings-fixed-cost-walks")

        DocText(#"""
        Level-three pages are 16 KiB, level-two blocks are 32 MiB and the LPA2 level-one block is 64 GiB. Extent selection checks only that fixed three-level architectural set; it never scans pages to discover that a naturally aligned range can be a block. A complete walk is at most one root and two lower-table reads in Tarwin's two- or three-level regime, so translation cost does not grow with memory size, VM count or mapping history.
        """#)

        DocText(#"""
        Direct-permission dirty state uses descriptor bit 51 as DBM together with HAP write. A tracked-clean writable leaf has DBM set and HAP write clear, so the first write is observed; the consumed write transitions the same leaf to DBM with HAP write set. Rearming clears write again, while sealing memory genuinely read-only clears both bits because DBM with write clear would otherwise still mean writable-clean. In the indirect encoding bit 51 is PIIndex evidence and bit 7 alone is the dirty bit, so the package has separate exact access-flag, first-publication, consumed-write, rearm and seal transitions that preserve PIIndex and POIndex rather than reusing the direct bit pattern. The nonmutating walker reports this first-write shape separately from an ordinary permission fault so composition can perform the atomic transition or rely on exact VTCR_EL2.HD hardware behavior; it never widens a read-only or untracked mapping into write access.
        """#)

        DocText("Hardware dirty-state tracking structure").docHeading(1).tocID("hardware-dirty-state-tracking-structure")

        DocText(#"""
        FEAT_HDBSS is a later threshold of the HAFDBS feature evidence and implies the access-flag, dirty-bit and table-access machinery beneath it. VTCR_EL2.HDBSS asks the stage-two machinery to use a pinned hardware dirty-state tracking structure; HDBSSBR_EL2 names its physical base and one of the exact architectural sizes from 4 KiB through 2 MiB, and HDBSSPROD_EL2 carries exact producer INDEX state plus the structure fault-status class. Each record is eight bytes and is written as a single-copy atomic value containing the dirtied leaf-aligned IPA, its final translation-table walk level and Valid; in Tarwin's Non-secure regime NSIPA is reserved zero. The architecture package constructs and decodes those registers and records without rounding size, truncating INDEX, masking reserved state or treating a faulted producer as clean evidence. It also exposes the exact full boundary: INDEX greater than or equal to the structure size divided by eight.

        Consumption is bounded architectural evidence rather than a scan of everything memory may contain. The caller-owned tracking-structure view validates that pinned memory covers the exact SZ entry capacity, interprets only entries below producer INDEX in ascending order, and decodes each occupied record under the implemented output width. INDEX equal to capacity is a complete full generation; INDEX beyond capacity is malformed machine state, never a wrap count. A faulted producer, a hole, a reserved bit, bad IPA alignment or output-width overflow makes the generation incomplete. Valid entries already delivered before a later corrupt entry remain conservative incomplete dirty evidence because re-marking a page dirty is idempotent, but the generation may not be cleared as complete. Explicit clearing covers exactly the architectural entries, with a bounded zero check that proves no stale or foreign record is being published as a fresh generation; both are separate publication or recovery behavior. Stopping production, memory ordering, publication, descriptor rearm and recovery after loss remain hypervisor composition proofs.
        """#)

        DocText(#"""
        HDBSS use is nevertheless not independent of descriptor update control: the architecture makes VTCR_EL2.HDBSS effectively zero unless VTCR_EL2.HA and VTCR_EL2.HD are both one. Tarwin therefore refuses to publish structure-only control state instead of encoding a bit the hardware will ignore. The HAFDBS identification field is a threshold scale, not a set of mutually exclusive modes: encoding four means HDBSS and necessarily includes HAFT and dirty-bit update evidence. Keeping that scale exact prevents both false capability and false incapacity.
        """#)

        DocText("Ownership boundary").docHeading(1).tocID("ownership-boundary")

        DocText(#"""
        Publishing these registers does not itself make a VMID reusable. Stage-two TLBI operations act on the VM context installed on the executing CPU, so quiescence, cross-core coordination, invalidation ordering and VMID lifetime are hypervisor composition evidence. The architecture package's role is to prevent malformed width, alignment, feature or register state from ever reaching that composition.
        """#)

        DocText(#"""
        The result is a narrow fail-closed contract: either the exact stage-two control the machine can implement is published, or the CPU is unsuitable evidence. It is never valid to silently narrow a VMID, widen an IPA, inherit firmware bits, assume a level-zero walk, or treat a 52-bit machine output as available in a 48-bit descriptor regime.
        """#)
    }
}
