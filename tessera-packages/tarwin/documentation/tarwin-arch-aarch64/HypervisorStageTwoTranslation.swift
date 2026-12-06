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
        VTCR_EL2 is constructed only from machine-wide evidence. Its T0SZ field names the input width exactly; SL0 names the start level derived from that width; PS names the selected output width; TG0, cacheability and shareability are fixed to Tarwin's 16 KiB write-back inner-shareable table-walk regime. Sixteen-bit VMIDs require FEAT_VMID16, hardware access and dirty-state updates require exact HAFDBS encodings, with HAFT and HDBSS kept as distinct evidence rather than mistaken for descriptor dirty-bit update, and a 52-bit output requires stage-two FEAT_LPA2 evidence. Bits for mechanisms the package does not synthesize remain zero and are malformed if foreign state decodes with them set.
        """#)

        DocText(#"""
        VTTBR_EL2 joins a width-validated VMID with a root whose alignment and completion are checked against the control geometry and output limit. Common-not-private translations remain disabled. Register assembly accessors are deliberately exact read and write operations with the architected instruction synchronization; Swift validation and readback, not assembly folklore, form the publication contract.
        """#)

        DocText("Descriptor contract").docHeading(1).tocID("descriptor-contract")

        DocText(#"""
        Leaf and table descriptors are architecture evidence, not hypervisor policy. Tarwin's canonical leaves use the direct HAP permission encodings read, read-write, read-execute and the architecture's write-only form needed by device-model or doorbell composition. There is no writable-executable host mapping. Device-nGnRE and non-cacheable normal memory are never executable; write-combining uses the same non-cacheable normal architectural type as uncached memory because aarch64 has no separate write-combining type. The access flag is mutable translation state and may be cleared for an aging epoch, but it is never permission evidence.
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
        Direct-permission dirty state uses descriptor bit 51 as DBM together with HAP write. A tracked-clean writable leaf has DBM set and HAP write clear, so the first write is observed; the consumed write transitions the same leaf to DBM with HAP write set. Rearming clears write again, while sealing memory genuinely read-only clears both bits because DBM with write clear would otherwise still mean writable-clean. The nonmutating walker reports this first-write shape separately from an ordinary permission fault so composition can perform the atomic transition or rely on exact VTCR_EL2.HD hardware behavior; it never widens a read-only or untracked mapping into write access.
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
