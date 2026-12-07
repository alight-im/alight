import DocKit

/// Conceptual documentation for x64 confidential-computing discovery evidence.
@DocPage(title: "x64 confidential computing evidence", path: "tarwin/arch-x64/confidential-computing")
enum X64ConfidentialComputingGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Confidential virtual machines are not admitted from a vendor name, a model string or a single CPUID flag. The x64 architecture package now exposes exact AMD memory-encryption evidence and deliberately separates discovery, firmware enablement, machine-control publication and guest composition. This page describes the architectural evidence boundary; creating a confidential guest, protecting its memory and producing attestation evidence remain hypervisor and machine-composition responsibilities.
        """#)

        DocText("CPUID capability is not enablement").docHeading(1).tocID("capability-not-enablement")

        DocText(#"""
        CPUID.8000001F supplies two independent classes of facts. EAX enumerates instructions and facilities such as SME, SEV, SEV-ES, SEV-SNP, Secure TSC, RMPREAD, segmented RMP, debug-state swap and allowed SEV-feature reporting. EBX supplies encryption geometry: the page-table C-bit position in bits 5...0 and the reduction in system physical-address width in bits 11...6. Tarwin exposes all of these facts exactly rather than reducing them to one boolean. A feature bit without firmware enablement is not a usable confidential machine, and firmware status without the corresponding CPU capability is not either.
        """#)

        DocText(#"""
        The C-bit position is architectural state-encoding geometry, not a bit the kernel may choose. Machine-wide intersection therefore requires the same C-bit position on every CPU; a heterogeneous position has no common confidential-memory encoding and intersection returns nil so composition remains fail-closed. Physical-address reductions are different evidence: they constrain representable width rather than naming a different encryption encoding, so intersection keeps the larger reduction and therefore the narrower width both CPUs can represent.
        """#)

        DocText("Paired SEV status").docHeading(1).tocID("paired-status")

        DocText(#"""
        MSR_AMD64_SEV is read-only firmware/machine status. Its SEV, SEV-ES and SEV-SNP enablement bits are paired with CPUID capabilities in one per-CPU evidence value. SEV is usable only when both sides agree. SEV-ES additionally depends on usable SEV, and SEV-SNP depends on the complete SEV/SEV-ES chain. A malformed machine that enumerates or enables only a later bit cannot leapfrog the earlier architectural modes. `strongestAdmission` reports exactly the strongest surviving mode: unavailable, SEV, SEV-ES or SEV-SNP.
        """#)

        DocText(#"""
        RMPREAD and Secure TSC are not generic independent CPU features in Tarwin's model. They become usable only when their CPUID evidence accompanies the complete usable SEV-SNP chain. This prevents a composition from exposing SNP management instructions or time evidence on a machine whose confidential-guest mode was never admitted.
        """#)

        DocText("SYSCFG and activation remain distinct").docHeading(1).tocID("activation")

        DocText(#"""
        MSR_AMD64_SYSCFG carries separate memory-encryption, SNP and VMPL control bits. The architecture exposes them as control-publication evidence rather than treating them as discovery. In particular, firmware status can admit SEV-SNP even before Tarwin's own control publication is complete; conversely, a set SYSCFG bit is never enough to invent CPU capability or firmware support. Memory-encryption key setup, RMP activation and population order, ASID allocation policy, measurement, launch and attestation remain composition work rather than discovery evidence.
        """#)

        DocText("Memory-encrypted translation").docHeading(1).tocID("translation")

        DocText(#"""
        The encryption geometry above is not merely admission evidence: it is part of page-table encoding. `X64MemoryEncryptionEncoding` pairs the CPUID C-bit position and physical-address reduction with the host width used by the translation constructors. It derives one reduced data-address width and one shifted C-bit mask, refusing malformed geometry where the C-bit is outside the host width or overlaps the data-address width. Ordinary, large and shadow-stack leaf constructors can then carry exact encryption evidence: they validate the whole physical extent against the reduced width before setting the C-bit. Device mappings still choose the unencrypted form because encryption is a memory-ownership property, never a consequence of the PAT memory type.
        """#)

        DocText(#"""
        The insertion APIs on user and kernel translation builders pass the same evidence through to the exact leaf constructor rather than maintaining a parallel mapping-time snapshot. In particular, an evidence value for a different host width is refused before any table store. Direct-map insertion validates the reduced extent before its first leaf store so encryption geometry cannot turn the all-or-nothing construction into a partial map. When table backing is itself encrypted memory, the builder's table-encryption evidence adds the same architectural C-bit to every intermediate table entry and to the architectural root value loaded through CR3 while keeping the backing reservation in data-physical form. Object memory, shared-device memory and confidential-guest memory may still have different encryption policy; composition owns that policy and the memory-state transition ordering.
        """#)

        DocText("Reverse-map-table primitives").docHeading(1).tocID("rmp")

        DocText(#"""
        SEV-SNP ownership is machine state, not a software annotation. Once the evidence chain admits SNP and composition has activated the reverse map table, the architecture package supplies the exact host instructions needed to manage it: RMPUPDATE installs a validated ownership image, RMPREAD reads one architectural evidence image, and PSMASH splits an aligned two-megabyte RMP region into independent four-kilobyte entries while preserving validation state. Every operation validates physical geometry before the instruction is issued. A malformed image, an unaligned target, an out-of-width physical address or an ASID outside the supplied machine enumeration returns no machine access at all; a nonzero instruction status is returned exactly and is never retried or reinterpreted inside the primitive.
        """#)

        DocText(#"""
        RMPUPDATE input is canonicalized as a sixteen-byte architectural image. A shared hypervisor-owned page has exactly one representation — not assigned, guest physical address zero, not immutable and ASID zero — because nonzero ignored fields are future machine meaning the kernel cannot prove. A guest-private page must have a naturally aligned guest physical address and a nonzero ASID within the supplied SVM ASID evidence. RMPREAD output is decoded separately and preserves the huge-page-region status bit that is not part of update input. The processor-model-specific raw memory layout used on machines without RMPREAD is deliberately absent: Tarwin does not guess at one model's table format and call it architecture.
        """#)

        DocText(#"""
        The guest-side half is equally narrow. PVALIDATE validates or invalidates one canonical aligned virtual target and reports both machine outputs exactly: the EAX status and the carry flag's unchanged-validation evidence. Tarwin does not fold carry into a synthetic status because doing so would confuse two distinct architectural outcomes. RMPADJUST consumes a canonical attribute value: target VMPL number, read/write/user-execute/supervisor-execute permission and the VMSA-page bit, with every reserved bit rejected before machine access. The primitive deliberately does not pre-decide whether the executing VMPL has authority for that adjustment; hardware authority failure remains exact EAX evidence. Canonical-form and alignment validation happen before either instruction; proving that the translation names memory the guest may transition, sequencing host RMPUPDATE with guest validation, serializing permission changes and handling failures remain composition obligations.

        These primitives are still only the machine half. Composition owns the direct-map split that prevents host writes across mixed private/shared ownership, serialization of concurrent overlapping updates, population of the RMP memory itself, ASID allocation, page reclamation and the policy deciding when a page may become guest-private. This separation keeps retry, locking and guest lifecycle decisions out of a leaf instruction wrapper while making the instruction boundary exact.
        """#)

        DocText("Intel TDX boundary").docHeading(1).tocID("tdx")

        DocText(#"""
        The architecture does not infer Intel TDX host support from a scalar CPUID bit. CPUID.7.0:ECX[13] is only Total Memory Encryption architecture presence and is intersected as processor evidence. Before module initialization is even meaningful, the architecture package requires the firmware boundary exactly: IA32_TME_ACTIVATE must be locked and enabled, its KeyID-width field must leave a representable reduced data-physical width, and IA32_MKTME_KEYID_PARTITIONING must fit inside the nonzero KeyID space. KeyID zero is the unencrypted alias; ordinary MKTME keys begin at one, the first TDX key is the module's global key, and only later TDX keys are guest capacity. A TME-only or global-only partition is exact no-guest-capacity evidence rather than malformed input.
        """#)

        DocText(#"""
        Intel KeyID geometry is not AMD's C-bit geometry. The activated width reduces the usable data-physical width, and the contiguous KeyID field starts immediately above it. Composition therefore constructs a leaf or root physical encoding with the reduced width and unencoded data physical address, then applies the KeyID through the geometry helper. That helper compares the independent data-physical ownership evidence with the encoding and refuses unaligned addresses, KeyIDs outside the activated width, existing nonzero KeyID bits and physical-field mismatches; it never edits permission, cache, table or execution metadata. The owner-backed guest-KeyID bitmap is equally narrow: it vends each key in the firmware guest range exactly once, never touches the module global key, reports exact exhaustion and rejects out-of-range or double release without mutation. Its complete bitmap is bounded by the fifteen-bit architectural width rather than machine memory or guest history. Serialization, key destruction, cache-clean evidence and the decision when a released key may honestly be reused remain composition obligations. These mechanics remain pre-module evidence. A usable TDX host additionally requires evidence of the initialized TDX module and its SEAM behavior, including successful module initialization and exact error handling. Until that module-facing evidence exists, TDX guest admission remains unadmitted rather than optimistically detected: confidential-guest admission must never confuse firmware KeyID capacity with a machine that can actually protect a guest.
        """#)

        DocText(#"""
        The module-facing boundary is now represented without being overstated. Tarwin encodes a SEAMCALL selector exactly — leaf number, leaf ABI version, pending-interrupt detection mode and the module/P-SEAMLDR bit — while every reserved selector bit fails closed. Host initialization leaf numbers are architectural constants rather than capability claims. Returned RAX state is decomposed into the error bit, non-recoverable bit, status class and low detail without collapsing distinct semantics: entropy underflow is the only exact entropy retry indication, interrupted-resumable is resume evidence rather than a fresh retry, and class-0xff values are host-software instruction-entry failures because the architecture reserves that class from module output. The freestanding assembly entry executes the common six-register control-plane ABI, preserves caller cells unchanged on VMfailInvalid and returns that reserved-class software image; it deliberately contains no VMXON, retry, cache-flush, preemption, lifecycle or admission policy. Successful use still belongs to ordered TDX module composition outside this pre-module surface, so this primitive narrows the missing evidence rather than declaring TDX available.
        """#)

        DocText("Tests and composition use").docHeading(1).tocID("tests")

        DocText(#"""
        Host tests exercise feature and status decomposition, every representable six-bit C-bit position and reduction, encrypted physical-width edges, the exact SEV/SEV-ES/SEV-SNP dependency chain, SNP-dependent instruction evidence, control publication and machine-wide intersection including heterogeneous geometry. Intel tests exercise activation lock/enable state and KeyID-width extraction, reduced-width geometry endpoints, exact KeyID application to a real leaf without metadata loss, partition boundary arithmetic, global-only and guest-capable TDX ranges, exact owner-bitmap allocation, exhaustion, double-release refusal, full fifteen-bit-space recycling, composed admission refusals, processor intersection of the TME feature bit, flat encoding cost across the entire fifteen-bit architectural KeyID space, exact SEAMCALL selector round trips with reserved-bit refusal, lifecycle-leaf uniqueness, architectural status severity/class/detail decomposition, exact entropy/resume recognition and reserved-class instruction-entry failure separation. Translation tests exercise malformed encryption geometry, reduced-width endpoint behavior, encrypted ordinary/large/shadow-stack leaf bits, device-memory exclusion, insertion publication and flat leaf-encoding cost at machine scale. RMP host tests pin the exact sixteen-byte update and read image layouts, canonical shared ownership, guest-private alignment and ASID admission, malformed reserved fields, the read-only huge-page status bit, physical target geometry at width edges, PVALIDATE canonical target geometry and distinct status/carry evidence, RMPADJUST attribute admission and exact VMPL/permission/VMSA bit round trips, and flat serialization, target-validation and attribute-cost behavior at machine scale. The entry-assembly audit cross-assembles the real RMPUPDATE, RMPREAD, PSMASH, PVALIDATE, RMPADJUST and SEAMCALL opcode bytes and proves the Swift extern boundary is satisfied, including the SEAMCALL common-register writeback and VMfailInvalid carry branch. On the target, `x64ReadAMDMemoryEncryptionCPUID` performs only the safe CPUID portion of live discovery: it proves the AMD vendor leaf, proves extended leaf 0x8000001F exists before reading it, and returns no invented zero geometry for a non-AMD or leafless CPU. The fault-aware composition boundary still owns pairing SYSCFG and SEV-status MSR rows with that CPUID evidence because those MSRs are not read speculatively. `X64AMDConfidentialEvidenceSet` is the fixed-storage admission accumulator for the machine-wide edge: it folds one CPU at a time in constant work, never scans earlier processor history, preserves only common capabilities and enablement, keeps the wider physical-address reduction and poisons machine-wide evidence terminally if two online CPUs disagree about the C-bit position. Composition still owns cross-CPU enumeration, duplicate exclusion, activation-write serialization and the decision whether a heterogeneous CPU may remain online with confidential work confined away from it.
        """#)
    }
}
