import DocKit

/// Conceptual documentation for rv64 hardware debug triggers.
@DocPage(title: "rv64 debug triggers", path: "tarwin/arch/rv64/debug-triggers")
enum TarwinArchRv64DebugTriggers {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Kernel debugging on rv64 crosses a privilege boundary that does not exist in the same form on aarch64 or x64. Trigger CSRs are machine-mode resources. A supervisor kernel can classify the breakpoint exception those triggers produce, but it cannot own or replicate the trigger state by writing debug registers locally. Tarwin therefore treats the ratified SBI Debug Triggers extension (DBTR) as the architecture boundary: machine evidence first, exact Sdtrig programs second, firmware ownership always explicit.
        """#)

        DocText("Architectural boundary").docHeading(1).tocID("architectural-boundary")

        DocText(#"""
        DBTR abstracts hart-local hardware triggers as logical indices while their real CSRs remain machine-mode state. The architecture package does not use the optional machine-mode external debugger control transfer and does not pretend that `dmode` gives supervisor software ownership. Every operation is an SBI call on the hart whose session is being manipulated, using the package's exact six-argument ECALL transport. Firmware refusals, malformed error words and impossible discovery counts are evidence failures rather than conditions to repair by retrying different encodings.
        """#)

        DocText(#"""
        Shared memory is part of the ABI, not an optional convenience. Records are four little-endian rv64 words and thirty-two bytes: the logical index or state word followed by tdata1, tdata2 and tdata3. The composition pins physical memory, proves its accessibility and publishes it once per hart. Tarwin validates the architectural geometry it can know — nonzero count, eight-byte alignment, exact multiplication and no address arithmetic overflow — but deliberately does not fabricate physical-memory ownership evidence from alignment alone.
        """#)

        DocText("Kernel-only trigger programs").docHeading(1).tocID("kernel-only-programs")

        DocText(#"""
        Tarwin publishes only two Sdtrig shapes. An icount trigger with count one is the single-step mechanism. An mcontrol6 trigger implements execution breakpoints and memory watchpoints. Both forms use native breakpoint-exception action, select address comparison, supervisor privilege only and zero machine, user and virtual-mode enables. Data-value comparison, chaining, implementation-defined actions, nonzero size qualifications and machine-debug mode are refused. This keeps a debug session from becoming a covert machine-mode or user-mode hook merely because the composition supplied a privileged address.
        """#)

        DocText(#"""
        Execution breakpoints are exact instruction-address matches. Two-byte alignment is required because rv64 admits compressed instructions. The address must be in the valid canonical kernel half for the admitted sv48 or sv57 translation shape. Low memory, noncanonical holes and user-half addresses are refused before any firmware call.
        """#)

        DocText(#"""
        Watchpoints cover canonical kernel byte ranges. One byte uses exact address equality. Larger ranges must be naturally aligned powers of two and use the architectural NAPOT encoding. Tarwin does not emulate a byte-granular watch mask that the architecture does not provide. It also does not claim x64-perfect overlap observability: Sdtrig permits implementations latitude in which byte of a wide access becomes the compare value. The package models the requested range exactly and reports architectural observability boundaries honestly; firmware that cannot support the encoding refuses installation rather than silently widening the watch.
        """#)

        DocText("Machine evidence").docHeading(1).tocID("machine-evidence")

        DocText(#"""
        Trigger resources are per hart. Discovery asks how many triggers exist in total and how many can support the canonical execution, NAPOT-watch and icount control shapes. Those are not additive resource classes: they are queries over the same logical trigger pool. A machine-wide replicated session therefore intersects each answer across online harts, just as other rv64 machine evidence is intersected. The largest count on one hart can never program a session on another hart.
        """#)

        DocText(#"""
        The session has fixed storage for sixteen programs. This is an implementation bound, not an architectural maximum and not a dynamic resource that grows with machine size. Composition intersects it with the machine-wide usable trigger count. Ratified DBTR rejects an install or update count equal to trig_max, so that usable count is one less than the discovery count even though the final logical index can still appear in a smaller batch. Because every slot is fixed storage, insertion, duplicate detection, publication and teardown have bounded cost and no allocation. Filling all sixteen slots does not make later operations scan history or allocate a larger table.
        """#)

        DocText("Ownership and failure closure").docHeading(1).tocID("ownership")

        DocText(#"""
        Installation is a complete immutable image. The session emits its programs in deterministic order, firmware assigns logical indices and Tarwin validates that every index is inside trig_max and pairwise distinct. Duplicate logical indices are malformed evidence even when each is numerically in range. A zero logical index is valid, so the implementation never uses zero as a sentinel; the successful install call is the contract that every output word was written.
        """#)

        DocText(#"""
        Failure ownership is exact. If install fails after firmware reports that it processed earlier records, Tarwin decodes those logical indices and uninstalls them before returning the refusal. An implementation may already have rolled a partial installation back; DBTR's invalid-parameter uninstall refusal is explicit not-mapped evidence and therefore also closes ownership for that index. Only after every earlier index is either uninstalled or proved unmapped may the operation be called refused. If the failing index itself is impossible, an earlier index cannot be decoded or cleanup produces any other failure, the result is uncertain rather than a comforting but false success/failure split. Debugger composition must treat that hart's debug state as unknown until reset or a complete audited teardown succeeds.
        """#)

        DocText(#"""
        Disable and enable preserve the installed logical indices. Disable uses the DBTR privilege-save behavior; enable restores the saved privilege state instead of reconstructing it from memory. Uninstall retires ownership ordinal by ordinal and marks each successful index dead immediately, so a partial failure leaves exact remaining ownership. Trigger edits are modeled as a complete new image in debugger composition rather than mutation of live installation records; hit consumption can use the update operation to restore the canonical control words without giving up logical ownership.
        """#)

        DocText("Hit evidence").docHeading(1).tocID("hit-evidence")

        DocText(#"""
        Readback is validated with a different invariant from installation. Hit, uncertain and icount pending bits are mutable hardware evidence and may be nonzero in a read, while an icount count that began at one may have decremented to zero, but those states are invalid in an install image because software must not erase or imitate firing evidence. Tarwin compares readback configuration after excluding exactly those mutable states. The immutable bits must still match the program that was installed, the state word must have zero reserved bits, and the privilege state must remain supervisor-only.
        """#)

        DocText(#"""
        The mcontrol6 hit bits form one two-bit value split across hit1 and hit0. Tarwin preserves the architectural meanings — no hit, before the instruction, after the instruction or immediately after — together with the uncertain bit rather than collapsing them into a Boolean. Icount readback distinguishes the pending count state from implemented hit evidence. This precision matters to resumption policy: a debugger cannot choose the correct program-counter adjustment or consume a hit reliably from a compressed `fired` flag.
        """#)

        DocText("Relation to exception classification").docHeading(1).tocID("exception-relation")

        DocText(#"""
        DBTR publication does not replace trap-frame classification. Both environment-break instruction encodings still classify by their architectural instruction bits at the exception program counter. Cause three without an architectural break instruction remains trigger evidence. The trigger subsystem explains how such a trigger can be created, owned and observed; the exception classifier remains the place where a trap frame is attributed to a hart and where resumption or debugger frame mutation occurs.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("composition-boundary")

        DocText(#"""
        This package stops below the debugger product. It does not stop remote harts, choose when a machine-wide session may be published, coordinate nonretentive suspend resume policy, implement the remote debug protocol or decide whether breakpoints survive kernel reset. Those decisions belong to the kernel-debug composition. The rv64 architecture surface provides the invariant machinery that must not vary by policy: machine-wide evidence intersection, kernel-only Sdtrig encodings, exact DBTR shared-memory layout, fail-closed validation, bounded fixed storage and explicit ownership closure after partial firmware failure.
        """#)
    }
}
