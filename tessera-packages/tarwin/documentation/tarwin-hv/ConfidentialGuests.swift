import DocKit

/// Conceptual subsystem page for Tarwin's machine-independent confidential
/// guest lifecycle and attestation ordering.
@DocPage(title: "Tarwin confidential guest lifecycle and attestation", path: "tarwin/hv/confidential")
enum TarwinConfidentialGuests {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A confidential virtual machine is not merely a machine with encrypted backing memory. It is a lifecycle in which measurement, private-page ownership, activation, vCPU creation and evidence publication happen in an order the architecture can authenticate. Tarwin's hypervisor layer owns that lifecycle machine-independently. The platform adapter owns only the hardware-specific operation for Arm CCA, AMD SEV-SNP or Intel TDX; it is not free to reinterpret guest memory, ignore rollback or accept a malformed report destination.
        """#)

        DocText("Lifecycle contract").docHeading(1).tocID("lifecycle")

        DocText(#"""
        Construction begins before activation and is the only phase in which host-supplied page contents may be measured. A construction-time population takes the backing frame into confidential ownership before invoking hardware, and the hardware donation must succeed before metadata is committed. Failure of either half leaves the page absent and the frame unowned, so there is no state requiring best-effort cleanup. Reclaiming a construction page removes it and returns its frame. This is honest measurement, not ambiguity: the later repopulation is itself measured. After activation only zeroed pages may be populated; contents supplied then would be unmeasured host-controlled input. An active reclaim is a permanent tombstone because the architecture cannot measurably reintroduce that page.
        """#)

        DocText(#"""
        Confidential vCPUs are measured before activation and are immutable once the machine is active. Activation is a one-way transition: failure leaves the machine constructible, while success forbids further architectural measurement inputs. Destruction stops execution and future population but deliberately does not claim that private memory has become ordinary memory. Frames are released only when the platform proves each individual private page has been reclaimed. Destruction therefore makes reclamation explicit instead of hiding a data-loss or confidentiality failure behind object deletion.
        """#)

        DocText(#"""
        The private/shared split is exact range arithmetic at one half of the admitted address width, not a conversion boundary a VMM may approximate or reprogram. Private byte ranges end at or before `privateLimit`; ordinary stage-two mappings are valid only wholly at or after it and wholly inside the admitted guest address width. A range straddling the boundary is neither a confidential page nor shared memory and is refused. Frames donated from a contiguous machine range are tracked in a fixed bitmap shared across confidential guests: one reservation bit is one physical frame, so a frame cannot belong to two machines even when their private-page indexes are independent.
        """#)

        DocText("Sparse fixed-memory metadata").docHeading(1).tocID("metadata")

        DocText(#"""
        Guest physical addresses are sparse up to a 52-bit architectural address width. A dense array of page records would make metadata cost scale with the size of the address space rather than the number of populated pages. Tarwin instead uses a five-level, 512-entry radix index whose nodes come from a caller-provided fixed buffer. Insertion, lookup, state transition and exact removal are constant-depth operations bounded by five node visits; they never scan the guest's existing pages. Capacity is proved before a frame is donated to hardware, preventing the impossible rollback case in which the page exists architecturally but software has nowhere to record it.
        """#)

        DocText(#"""
        The radix stores the populated frame, the exact state and, for tombstones, the fact that the address may never be populated again. Recursive subtree release is exact rather than probabilistic: a child node disappears only after every encoded leaf or descendant node beneath it is absent. Destruction-time reclamation traverses the radix once. A platform refusal leaves that page populated and its ownership evidence intact, while independent sibling pages continue to be reclaimed. This matters at scale and under failure because one unavailable page cannot starve cleanup of the rest of the machine, and it cannot cause Tarwin to release a frame that hardware still treats as private.
        """#)

        DocText("Attestation transfer ordering").docHeading(1).tocID("attestation")

        DocText(#"""
        The guest attestation operation is a fixed-shape transfer: 32 challenge bytes are read from private memory, the 104-byte report destination is proved writable inside private memory, and only then is platform evidence requested. This ordering is security behavior. It prevents a report from being generated for a challenge the guest could not supply, prevents hardware evidence being minted merely to discover that the destination is public or malformed, and prevents an overlapping or shared-memory write from laundering host data through a confidential report operation.
        """#)

        DocText(#"""
        The report format carries the format tag, measurement, echoed challenge and authentication suffix in exactly one fixed-width object. The hypervisor does not parse, truncate, extend or reformat platform evidence. A publication failure after evidence generation is distinguished from a challenge fault, a bad destination and a platform that cannot supply evidence. Those outcomes have different remediation and must not be flattened into one generic error by the machine-independent layer.
        """#)

        DocText("Relationship to nested confidential virtualization").docHeading(1).tocID("nested")

        DocText(#"""
        Nested confidential attestation is intentionally separate. TVISA guests transfer the same fixed-width report through interpreted guest memory, but their evidence authority is the nested platform or outer hypervisor boundary. The lifecycle described here is the kernel machine boundary that owns construction, activation and private-frame reclamation for a directly hosted confidential machine. The two layers share ordering principles without conflating who owns the measurement or which memory translator is authoritative for a guest address.
        """#)

        DocText("Quarantine and fail-closed corruption handling").docHeading(1).tocID("quarantine")

        DocText(#"""
        Kernel metadata corruption is not recoverable by guessing. If hardware donation succeeds and metadata insertion nevertheless fails, or a proven reclaim cannot be reflected exactly in the radix, the lifecycle enters quarantine and refuses further state-changing operations. Tarwin never destroys evidence of a frame that may still be private, never donates the same frame twice because rollback ordering was convenient, and never rewrites a partial operation into success. Quarantine preserves the ambiguity explicitly for an operator or machine-specific recovery protocol rather than hiding it in a data structure.
        """#)
    }
}
