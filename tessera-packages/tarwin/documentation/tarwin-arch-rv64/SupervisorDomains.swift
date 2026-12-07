import DocKit

/// Conceptual contract for rv64 supervisor-domain memory protection.
///
/// This page records how Tarwin consumes the optional processor evidence
/// historically named `smmtt` while keeping machine-mode control operations at
/// the correct privilege boundary.
@DocPage(title: "rv64 supervisor-domain memory protection", path: "tarwin/arch/rv64/supervisor-domains")
enum TarwinArchRv64SupervisorDomains {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's rv64 optional-processor evidence carries the supervisor-domain isolation family under the historical discovery name `smmtt`. The current architecture separates that family into `Smsd`, the machine-mode supervisor-domain control interface, and the page-based memory protection table formats `Smmpt43`, `Smmpt52` and `Smmpt64`. The architecture package consumes the machine-wide feature intersection before admitting those facts as usable memory-protection capabilities. A discovery bit alone is never enough: implemented physical-address width, implemented supervisor-domain identifier width and the exact supported modes are independent machine evidence.
        """#)

        DocText("Privilege boundary").docHeading(1).tocID("privilege-boundary")

        DocText(#"""
        The controlling operations are machine-mode operations. Tarwin's supervisor kernel does not write `mmpt`, does not execute `MFENCE.PA` or `MINVAL.PA` and does not pretend that a fence encoding invented in supervisor software has architectural force. Firmware or the root-domain security monitor owns those transitions. The rv64 package owns the portable evidence around them: exact table construction, exact intended `mmpt` publication, exact readback comparison and validated fence-scope operands.
        """#)

        DocText(#"""
        Publication is exact rather than WARL-normalized. `mmpt` carries the root physical page number, six architectural SDID bits and the mode in fixed positions with reserved zero fields. An implementation is allowed to implement fewer SDID bits or fewer modes, but a readback that drops part of the state Tarwin requested is not a valid narrower interpretation of the same machine. It is machine refusal evidence and the domain must not be entered.
        """#)

        DocText("Memory protection table shape").docHeading(1).tocID("table-shape")

        DocText(#"""
        An active table is a radix structure over supervisor physical addresses. `Smmpt43` has three levels and a 43-bit address space, `Smmpt52` four levels and a 52-bit space, and `Smmpt64` five levels and a 64-bit space. Non-root tables are one 4 KiB page; the `Smmpt64` root is eight contiguous pages and must be 32 KiB aligned. Entries are eight bytes. A non-leaf names the physical page number of the next table. A leaf carries sixteen independent three-bit X/W/R permission tuples, with write-without-read encodings reserved. Like the rest of Tarwin's rv64 port this image is little-endian; a machine using big-endian M-mode data accesses is outside the port's admitted machine shape rather than a mode this builder byte-swaps behind composition's back.
        """#)

        DocText(#"""
        The low sixteen address bits are the architecture's range offset. At level zero the four high bits of that offset select the permission tuple for one 4 KiB page. At a higher leaf the four high bits of the next lower radix index select a tuple. This yields the architectural permission granules: 4 KiB at level zero, then 2 MiB, 1 GiB, 512 GiB and 256 TiB. The package exposes those granules explicitly so composition cannot mistake a large permission slot for an ordinary translation large page merely because the sizes often agree.
        """#)

        DocText(#"""
        NAPOT leaves are decoded and validated because they are architectural input, but the sparse builder deliberately publishes ordinary sixteen-tuple leaves. The architectural G value counts adjacent same-valued MPTEs, not bytes: for the only RV64 encoding currently assigned, G=4, thirty-two MPTEs form one compactable permission group. The builder's choice costs table memory only when a branch is materialized and avoids splitting or merging compacted state behind a running domain. If a future composition chooses NAPOT publication it must prove uniform permissions across every MPTE in the architectural group before replacing ordinary state, and it must still reject reserved RV64 G values.
        """#)

        DocText("Construction and ownership").docHeading(1).tocID("construction-ownership")

        DocText(#"""
        Table construction uses caller-pinned physically contiguous backing and no heap allocation. The root starts invalid; when a sparse branch is materialized, newly created leaves deny every sibling by default and only the requested granule receives its permission. Updating one tuple preserves the other fifteen exactly. Publishing is refused when the address is outside the mode, misaligned for its granule, blocked by coarser or finer existing state, or requires table frames beyond the pinned backing. Refusal is non-mutating.
        """#)

        DocText(#"""
        Withdrawal is publication of the architectural no-access tuple, not removal of interior radix tables. This is intentional. A walker may have cached table structure as well as leaf permissions, and reclaiming radix memory requires the machine-mode invalidation sequence and a lifetime proof owned by the root-domain composition. The architecture package therefore makes the safe state transition exact and leaves reclamation to the owner that can finish the ordering protocol.
        """#)

        DocText(#"""
        Lookup is exposed as an independent architectural walk for tests and composition inspection. It distinguishes an address outside the mode, an invalid entry, malformed reserved state, corrupt table ownership and an ordinary permission denial. Hardware reports these cases as access faults of the original access, but Tarwin software must not confuse a broken protection table with a correct denial when diagnosing isolation failures.
        """#)

        DocText("Fences and identifier reuse").docHeading(1).tocID("fences-identifier-reuse")

        DocText(#"""
        `MFENCE.PA` and batched `MINVAL.PA` ordering are required when table state changes or a supervisor-domain identifier is reused. Their operand contract has an important zero rule: x0 in the address or SDID operand selects the global form, so neither physical address zero nor SDID zero can be named as a scoped operand. The package's fence-scope type rejects nonnil zero operands rather than silently widening them. Implemented SDID bits and physical-address width are validated before composition asks firmware for the operation.
        """#)

        DocText(#"""
        `SFENCE.W.INVAL`, `MINVAL.PA` and `SFENCE.INVAL.IR` have the same ordering effect as the corresponding `MFENCE.PA` only when executed in that order by one hart. The architecture package does not collapse them into a convenience boolean because cross-hart publication, SDID reuse and table-memory reclamation are different composition proofs. Choosing the weaker sequence without those proofs is a security bug, not an optimization.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host behavioral tests cover permission parity, MPTE malformed encodings, register layout and exact readback, operand-zero rules, mode address boundaries, large-granule behavior, independent tuple mutation, fixed-capacity and malformed-shape refusals without mutation, handcrafted NAPOT walks and sparse multi-branch scale. They prove the portable architecture contract. They do not claim execution on an implementation of supervisor domains: current QEMU evidence is missing hardware evidence, not a pass. A live probe becomes meaningful only when the emulator or reference machine implements the machine-mode interface and can prove readback, access denial and invalidation ordering.
        """#)
    }
}
