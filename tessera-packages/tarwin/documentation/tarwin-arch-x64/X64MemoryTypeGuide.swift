import DocKit

/// Conceptual documentation for x64 page-attribute-table ownership and the
/// exact memory-type publication required before cache-policy leaves are used.
@DocPage(title: "x64 memory types and PAT publication", path: "tarwin/arch-x64/memory-types")
enum X64MemoryTypeGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        x64 memory-type control has two independent halves. Page-table leaf bits choose an index into the logical processor's page attribute table (PAT); the PAT MSR says which architectural memory type each index means. Encoding a write-combining or uncacheable leaf is therefore incomplete evidence until the executing CPU's PAT image has been proved. Tarwin's x64 port owns both halves of that boundary and treats a missing or unverified PAT as a machine-admission failure rather than as a performance detail.
        """#)

        DocText("Why publication is required").docHeading(1).tocID("why-publication-is-required")

        DocText(#"""
        Tarwin uses PAT index zero for write-back memory, index three for uncacheable ordinary memory and device MMIO, and index six for write-combining memory. The architectural reset table already supplies correct write-back and uncacheable entries, but its sixth entry is UC- rather than WC. A kernel that encoded index six without changing the PAT would silently produce uncacheable memory where a framebuffer or device aperture required write combining. Silent memory-type substitution is especially dangerous because the mapping remains readable and writable; only ordering and aggregation behavior are wrong.
        """#)

        DocText(#"""
        The exact Tarwin image is a complete eight-entry MSR value. Entries zero, one, two, three, four, five and seven retain the architectural WB, WT, UC-, UC, WB, WP and UC assignments; only entry six changes from UC- to WC. Publication is therefore not a permission to program arbitrary memory types. It is a small exact correction that makes the index assignment used by the leaf encoders true.
        """#)

        DocText("Evidence and publication order").docHeading(1).tocID("evidence-and-publication-order")

        DocText(#"""
        CPUID leaf 1 EDX bit sixteen is the only admission evidence for the PAT MSR. Processor feature decoding carries that bit as mandatory x64 evidence: cache-policy leaves are part of Tarwin's memory and device contract, so a processor without the mechanism is not a valid Tarwin x64 processor merely because it is otherwise x64.v3-capable.
        """#)

        DocCode(#"""
        validate CPUID PAT evidence
        read IA32_PAT
        if the live image is already exact -> alreadyExact
        otherwise write the complete image once
        read IA32_PAT again and require equality -> installed
        """#, language: "text")

        DocText(#"""
        The readback is semantic evidence, not a defensive retry. If the write does not publish exactly the Tarwin image there is no partial state to keep using: write-combining, uncacheable and device mappings cannot rely on their leaf encodings. The host model reports that as readback mismatch. The boot and secondary-CPU assembly paths fail the processor offline rather than entering composition on such a machine.
        """#)

        DocText("CPU-local replication").docHeading(1).tocID("cpu-local-replication")

        DocText(#"""
        IA32_PAT is per logical processor. Publishing it on the boot CPU proves nothing about an application processor. The x64 kernel entry path publishes and verifies the image before the boot CPU enters kernel composition, and the common secondary-entry tail performs the same write/readback before an AP reaches composition code. The operation is idempotent when firmware or an earlier transition left the exact image: exact readback is already evidence and no redundant write is needed in the model interface.
        """#)

        DocText(#"""
        Replication is deliberately not hidden behind a machine-wide convenience. Processor admission must already enumerate every CPU, and startup composition owns the point at which each CPU may first access memory encoded with these cache policies. The architecture port supplies the exact local operation at those points; it does not invent a cross-processor operation the hardware does not have.
        """#)

        DocText("MTRRs remain separate evidence").docHeading(1).tocID("mtrrs-remain-separate")

        DocText(#"""
        PAT publication proves what the leaf indices mean. It does not by itself prove the final effective memory type of every physical range, because memory-type range registers (MTRRs) describe physical memory underneath the mapping. The architecture port now owns both halves of that evidence. IA32_MTRRCAP supplies the implemented variable-pair count, fixed-register support and write-combining support; IA32_MTRR_DEF_TYPE supplies the default type and the fixed/global enables; the eleven fixed images and validated variable base/mask pairs supply range types. The architecture boundary reads them only through exact helpers: control evidence is read in capability-then-default order after positive CPU admission, fixed images are read in architectural register order and exactly VCNT variable base/mask pairs are read into caller-owned storage. Variable pair contents are validated before the first publication write, so malformed machine evidence cannot leave a partially updated map. Tarwin decodes them exactly, including the architectural bitwise mask relation rather than a contiguous-range approximation. Reserved bits, reserved encodings, missing register pairs and counts beyond the package's fixed evidence storage bound are malformed evidence rather than inputs to be partially scanned.
        """#)

        DocText(#"""
        Range resolution follows the architectural precedence exactly. Fixed ranges win only below one MiB and only when implemented and enabled. Identical variable overlaps are exact, UC dominates variable overlaps, and a write-through/write-back overlap resolves to write-through. Any other differing overlap is architectural undefined behavior, so Tarwin reports failure evidence instead of inventing a conservative answer. Disabled MTRRs make every physical address UC, while an enabled map falls back to the default type when no range matches. Frame-buffer apertures, device registers and ordinary RAM ownership still come from the memory map and device inventory; the architecture port must not guess that a range is write-combining merely because its PAT index says WC.
        """#)

        DocText("Effective types and multiprocessor consistency").docHeading(1).tocID("effective-types-and-consistency")

        DocText(#"""
        Effective memory type composition applies the complete architectural table for the MTRR type of the physical granule and the PAT type selected by the leaf, including every write-protected MTRR row. In Tarwin's ordinary rows, UC physical memory cannot be made cacheable except through a WC PAT request; WB RAM can be weakened to UC, WT or WC but remains WB only for a WB entry; WC from either side wins over cacheable WB/WT forms. UC- is a PAT encoding and never valid MTRR evidence, so presenting it as physical-range input remains fail-closed. When fixed ranges are implemented and enabled their exact images are mandatory inside the first MiB; above that domain an address answer need not inspect low-memory evidence. Large-page admission additionally requires one uniform MTRR type across every four-kilobyte granule, and processor admission compares exact raw control, fixed and variable images across CPUs because the architecture requires one identical machine map.
        """#)

        DocText(#"""
        Reprogramming MTRRs remains outside this decoding surface. It requires interrupt control, cache disable/flush, TLB invalidation and coordinated multiprocessor serialization owned by boot composition. The architecture package supplies exact evidence and composition behavior; boot composition owns the machine-wide transition and live hardware validation.
        """#)

        DocText("Evidence ladder").docHeading(1).tocID("evidence-ladder")

        DocText(#"""
        Host tests prove the index-to-memory-type behavior, the reset-table write-combining gap, exact write/readback ordering, idempotence, refusal before machine access, mismatch reporting and fixed-cost scale behavior. The privileged assembly conformance gate proves that the freestanding boot and application-processor paths contain the architectural MSR publication. `tests/MemoryTypeProbe` boots the production live CPUID evidence read and PAT publication under QEMU/KVM or TCG, requiring exact readback and an already-exact second publication on the real processor; a virtual machine without a usable exact PAT is explicit missing equipment evidence. Cache behavior of a particular physical memory controller and physical-reference acceptance remain separate release gates.
        """#)
    }
}

