import DocKit

/// Conceptual documentation for rv64 confidential-computing architecture support.
@DocPage(title: "rv64 confidential computing boundary", path: "tarwin/arch/rv64/confidential-computing")
enum TarwinArchRv64ConfidentialComputing {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's optional rv64 confidential-computing mode is evidence-first rather than device-emulation-first. The architecture package validates the CoVE supervisor-domain ABI, host calls, memory geometry, NACL disclosure boundary and AIA interrupt-file contract. It does not pretend that firmware support exists when probes fail, does not turn malformed operand ranges into implementation-defined behavior, and does not place virtual-machine scheduling or device policy inside the architecture primitive.
        """#)

        DocText("CoVE evidence and domain selectors").docHeading(1).tocID("evidence-domains")

        DocText(#"""
        A confidential VM is meaningful only after the machine has evidence for the CoVE host extension and the supervisor-domain extension. SUPD reports the active-domain bitmap, but bit zero is structural evidence: domain zero is the host's own hosting domain, so a bitmap without it is malformed even if other domain bits are set. COVH, COVI and COVG are separate extension probes and capabilities, not aliases of one another.
        """#)

        DocText(#"""
        CoVE selectors are packed exactly as the ABI specifies: the low sixteen bits are the function number, bits sixteen through twenty-five are reserved zero and bits twenty-six through thirty-one name the supervisor domain. Tarwin constructs those values with overflow and domain-width proofs and rejects input that has stray reserved bits. The base CoVE function namespace and CoVE-IO namespace remain distinct; one future extension cannot silently consume the other's numbers through arithmetic truncation.
        """#)

        DocText(#"""
        The resulting `RvCoveMachineSupport` value is deliberately separate from hart ISA feature bits. Confidential-computing support is firmware, security-manager and supervisor-domain evidence, not a property that can be intersected across `riscv,isa` strings. Admission requires an active hosting domain and a ready TSM with at least one usable vCPU. AIA and single-step promotion remain independent positive capabilities inside that evidence.
        """#)

        DocText("TSM information").docHeading(1).tocID("tsm-information")

        DocText(#"""
        The TSM information structure is machine evidence, not decorative firmware metadata. A ready TSM must identify a decoded implementation, currently Salus or ACE rather than zero or a reserved future identifier; state-page counts may be zero when static allocation is used, and a zero maximum vCPU count is valid negative capability evidence rather than a malformed structure. Reserved capability bits and padding bytes remain malformed evidence. Loaded but not ready is a valid lifecycle state only while those required operational facts are absent.
        """#)

        DocText(#"""
        The implementation serializes the complete forty-eight-byte ABI structure in one layout. That matters because confidential-computing integration failures often begin with a near miss: one implementation reads a version field at the wrong width or treats implementation-defined capability tails as portable. Tarwin keeps those bytes exact and refuse-first.
        """#)

        DocText("Memory conversion and confidential regions").docHeading(1).tocID("memory-conversion")

        DocText(#"""
        Page conversion is a machine-wide ordering operation. Successful convert calls accumulate into one serialized batch until a single global fence; another batch cannot begin while local invalidations are outstanding. The initiating logical processor is recorded and every other online logical processor has its own outstanding bit in a fixed 4096-bit evidence set. A local fence on the wrong processor, an offline processor or the same processor twice is not evidence for a hart that never invalidated. Local completion before the global fence does not count, conversion failure never mutates the batch and reuse after completion is an explicit new batch rather than a hidden reset.
        """#)

        DocText(#"""
        Confidential memory regions are tracked in caller-pinned fixed storage. There is no implicit allocation and no host-controlled pointer graph. Each node occupies five machine words in backing storage supplied by the composition, and insertion is an AVL operation so adversarial ascending or descending region order cannot turn lookup into a linear scan. Overlap is refused structurally. Containment queries are exact half-open range tests used by measured-page, zero-page and reclaim validation.
        """#)

        DocText("TVM construction").docHeading(1).tocID("tvm-construction")

        DocText(#"""
        Tarwin validates each construction call at the architectural boundary that can actually know the contract. TVM creation validates the physical parameter block itself and the two-word tvm_create_params contents copied there. The page directory is naturally aligned for its sixteen-KiB extent; TVM state is page aligned, its allocation count comes from decoded TSM information, arithmetic overflow is refused and the state extent may not overlap the directory. A zero-state-page implementation has no dynamic state extent and therefore uses a zero state address. Finalization validates instruction-address parity and authentication-address alignment. Measured and zero pages use exact 4 KiB, 2 MiB, 1 GiB and 512 GiB geometry: count zero is invalid, typed host and guest bases must be naturally aligned, extents cannot overflow, and confidential destinations must be fully inside declared confidential regions.
        """#)

        DocText(#"""
        Shared pages are deliberately not forced through the confidential-region table. Their guest placement is negotiated through the guest ABI and owned by the virtual-machine composition, so treating them as ordinary confidential input would be the wrong invariant. Conversely, invalidating, validating or removing guest physical memory remains page-granular because those operations are defined on page ranges, not on huge-page copy extents.
        """#)

        DocText("NACL disclosure").docHeading(1).tocID("nacl")

        DocText(#"""
        The Nested Acceleration shared-memory area is a controlled disclosure boundary. A confidential vCPU does not expose its whole register file to the host; the TSM writes the minimum CSRs and GPRs an exit requires, and the host writes only the completion registers the ABI permits. Tarwin clears the first scratch area before the first run and when processing each newly returned exit, so stale host or prior-exit data cannot be mistaken for fresh TSM evidence. It deliberately does not clear blindly immediately before a resume: a forwarded-ECALL result or MMIO load value is host-written input the TSM must consume. The correct order is classify the exit, clear stale scratch, write any required completion registers, then resume. CSR input outside that scratch area is preserved because single-step promotion uses it intentionally.
        """#)

        DocText(#"""
        NACL CSR addressing is the architectural ten-bit transform formed from CSR bits eleven and ten plus bits seven through zero. Supervisor and machine CSR numbers are rejected rather than aliased. Load and store guest-page-fault addresses are reconstructed as htval shifted by two plus the low stval bits, with overflow and guest-physical-width validation. Forwarded environment calls expose exactly a0 through a7 and are completed only through a0 and a1.
        """#)

        DocText("COVG guest ABI").docHeading(1).tocID("covg-guest-abi")

        DocText(#"""
        COVG is the confidential VM's side of the contract and is not merely COVH with reversed arguments. A guest ECALL first traps to the TSM, and the root-domain security manager binds it to the supervisor domain in which that TVM was created. The guest therefore emits only the low sixteen-bit base function selector with reserved and domain bits zero. Tarwin keeps that rule separate from the host interface's domain packing so a guest cannot even encode a request to cross into another confidential domain.
        """#)

        DocText(#"""
        Memory-assignment calls validate against three independent kinds of evidence. A shared-memory transition must be wholly inside one declared confidential region; an unshare transition must be wholly inside one live shared region; an MMIO addition must overlap neither confidential memory, shared memory nor another MMIO assignment. The architecture veneer does not mutate those region tables when it emits the ECALL. Assignment change is asynchronous: the TSM blocks the calling vCPU, exits to the host, removes populated pages and only then completes the transition. Treating a successful transport as completed ownership mutation would hide exactly the reordering attacks CoVE exists to prevent.
        """#)

        DocText(#"""
        Attestation capabilities have an exact rv64 byte layout, not an approximate field list. The fixed image is 336 bytes: descriptor entries are twelve bytes each, begin at byte twenty and use the counted initial prefix followed by the counted runtime prefix. C padding and entries after that counted prefix carry no ABI meaning, so decoding ignores those bytes and canonicalizes only the meaningful counted descriptor prefix. Descriptor-array position is the measurement index used by extend and read operations; the optional TCG PCR metadata is interoperability evidence only. Initial measurements cannot be extended. Digest lengths come from the advertised hash algorithm, certificate selection must be exactly one advertised format bit, and every input or output extent used by measurement, evidence or secret retrieval must be inside confidential memory before transport.
        """#)

        DocText(#"""
        Evidence generation checks the extents the ABI names without inventing extra prohibitions. The public-key input, challenge page and certificate output may be different sizes and each must be confidential memory. The ABI carries no challenge length, so Tarwin treats its containing page as the challenge extent rather than inventing a smaller length. Input/output overlap ordering is left to the TSM because the guest ABI does not forbid it.
        """#)

        DocText("COVI and confidential interrupt files").docHeading(1).tocID("covi-aia")

        DocText(#"""
        AIA support is optional evidence inside optional confidential computing. The TVM AIA parameter block is validated against the same IMSIC group, hart and guest index address layout used for host interrupt files; a virtual machine does not get a second, incompatible geometry. Nested guest interrupt files require implementation evidence. The configured guest file count also determines the minimum guest-index width, including the supervisor file position.
        """#)

        DocText(#"""
        COVI bind masks use the hgeie numbering rule: bit zero is zero and each remaining bit names a confidential interrupt file. The number of selected files must equal the supervisor file plus every guest file, although the physical files need not be contiguous. Rebinding is a sequence over physical CPUs, not a flag update. The begin call belongs to the destination logical processor; the old mask and bound processor remain visible while migration is pending. The TVM TLB fence must complete on the old source before cloning, cloning is accepted only from that source and must precede the end transition, and the end is accepted only from the same destination that began the rebind. Unbind begin and end likewise run only on the processor to which the vCPU is bound. IMSIC conversion joins the COVH conversion batch because the ABI requires the same global and hart-local fence sequence before assignment.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("composition-boundary")

        DocText(#"""
        This package intentionally stops below a full virtual-machine product. Attestation policy, measurement identity, migration trust, device assignment, scheduling, shared-memory lifecycles, service extension behavior and destruction sequencing are composition responsibilities. The rv64 architecture surface provides the part that must not vary by policy: fail-closed operand validation, exact ABI layout, correct ordering evidence and bounded data structures whose cost does not depend on uncontrolled history growth.
        """#)
    }
}
