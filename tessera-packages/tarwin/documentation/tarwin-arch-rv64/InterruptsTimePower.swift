import DocKit

/// Conceptual documentation for rv64 AIA, timers, power, entropy and
/// diagnostics surfaces.
@DocPage(title: "rv64 interrupts, time and power", path: "tarwin/arch/rv64/interrupts-time-power")
enum TarwinArchRv64InterruptsTimePower {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The rv64 interrupt architecture is built around the Advanced Interrupt Architecture. Tarwin uses supervisor IMSIC interrupt files as the production delivery mechanism, with APLIC domains translating wired device signals into MSIs. Direct APLIC delivery exists in the architecture surface for diagnostics and early investigation, but it is not the production device path. The kernel reserves the lowest IMSIC identities for stop, remote-call and reschedule interprocessor interrupts so no device interrupt can be ranked ahead of them.
        """#)

        DocText(#"""
        This package owns exact architecture operations: indirect-register selects and widths, interrupt-file address construction, kernel IPI programming order, claim validation, MSI target encoding, wired-source routing, MSI and MSI-X retargeting and threshold-based interrupt masks. It does not own policy decisions such as which device receives which identity, which hart services a device or when power management may offline a hart.
        """#)

        DocText("IMSIC evidence").docHeading(1).tocID("imsic-evidence")

        DocText(#"""
        IMSIC indirect access is a per-hart two-register window, not an atomic indirect bus. Composition must already exclude interrupt handlers and other indirect-window users on the hart before the architecture primitive reads or writes through siselect and sireg. On rv64 the even-numbered pending and enable registers are 64 bits wide and each covers two architectural 32-bit units. Odd-numbered selects are architecturally illegal for XLEN 64 and are never admitted as a workaround.
        """#)

        DocText(#"""
        Interrupt-file addresses are constructed from validated platform facts. The base must not already overlap the guest, hart or group fields; overlapping facts are malformed platform evidence rather than bits to be masked away. The same fail-closed rule applies to claims. A nonzero top-external-interrupt value carries the interrupt identity in bits 26:16 and, because an IMSIC's priority is its identity, the same value in bits 10:0. All other bits are zero. The kernel dispatches the identity only after that whole architectural shape agrees.
        """#)

        DocText("Kernel IPIs and masking").docHeading(1).tocID("kernel-ipis")

        DocText(#"""
        Stop is identity one, remote call identity two and reschedule identity three. The first device identity is therefore four. Identity order matters because an IMSIC treats a lower identity as higher priority. The stop request has a second role: it forms a pseudo-nonmaskable band. Long kernel sections can hold back ordinary external interrupts with a threshold that still admits stop, while local timer and software interrupt enables are cleared because those sources do not pass through the interrupt file.
        """#)

        DocText(#"""
        The mask token is nestable. It records the prior threshold, the held timer and software enables and the global interrupt state. Restoring a mask never opens interrupts that an outer hard mask had closed. Programming the kernel IPI band is ordered: stop delivery, drop stale kernel-IPI pending state without disturbing other identities, enable the kernel identities, open the threshold and only then start delivery.
        """#)

        DocText("APLIC and device messages").docHeading(1).tocID("aplic-device-msi")

        DocText(#"""
        APLIC MSI targets carry hart index, guest index and external interrupt identity in one register. The host drivers use guest file zero, the supervisor interrupt file. The architecture surface validates field widths and identity zero rather than assuming composition passed sensible values. A route is not just a target word: wired sources have edge or level input modes, MSI-capable devices have exact message address and data ownership, and MSI-X table entries have retarget and mask state. Retargeting is designed to keep either the old or the new route serviceable during movement; it is never a tear-down-first operation.
        """#)

        DocText(#"""
        The extempore genmsi operation is the architecture's synchronization mechanism for MSI ordering. After its dedicated identity becomes pending, earlier MSIs from the same APLIC to the same hart are visible at the IMSIC. The composition owns the genmsi lock and choice of reserved identity; the package supplies exact encoding, decode and Busy-bit inspection.
        """#)

        DocText("Time").docHeading(1).tocID("time")

        DocText(#"""
        Sstc gives the supervisor direct control of the next timer comparison without an SBI call for ordinary scheduling. The architecture surface handles exact comparator arithmetic, conversion between machine time and scheduler periods, timer masking and live QEMU evidence that an interrupt reaches the kernel entry path. SBI time remains important as platform evidence and fallback knowledge, but production preemption does not depend on a firmware call in every scheduling quantum when Sstc is admitted.
        """#)

        DocText(#"""
        The hard-lockup detector uses a machine-discovered overflow-capable performance counter. Counter choice, width, exact period arithmetic, ownership claiming, re-arming and refusal after disarm are validated on the host. The live probe goes further: a spike machine with Sscofpmf programs the counter through SBI PMU evidence, starts it, receives the local counter-overflow interrupt in the supervisor, re-arms and disarms it. That probe is evidence of interrupt delivery, not merely evidence that arithmetic produced a plausible count.
        """#)

        DocText("Shared counter-overflow routing").docHeading(1).tocID("counter-overflow-routing")

        DocText(#"""
        hpmcounter overflow ownership is exact and per hart because Sscofpmf exposes one scountovf bit per counter but only one shared sip.LCOFIP pending bit. Tarwin has independent watchdog, instruction-meter and profiling owners. The architecture owns a fixed three-mask ownership value rather than an allocating table: the watchdog and meter reservations are singular lifetime facts, while profiling bits may be acquired and released as sessions are scheduled. Overlap is refused rather than masked away, and neither lifetime owner can be released through the profiling operation.
        """#)

        DocText(#"""
        Interrupt routing starts with one snapshot of raw sip and scountovf taken before any owner is invoked. The snapshot is fail-closed: bits outside hpmcounter3...31 or outside the register's 32-bit width are malformed machine evidence, not noise. Valid overflow bits are then split disjointly into watchdog, profiling, instruction-meter and foreign classes. Instruction-meter and foreign bits are never sold to a profiling session as samples. A pending interrupt with no valid counter bit is spurious evidence; valid bits without LCOFIP are quiescent sticky state rather than a new interrupt.
        """#)

        DocText(#"""
        Ordering is architectural even though composition performs the writes. If the watchdog bit is present, the hard-lockup claim runs first because it must stop its still-overflowing counter before acknowledging and re-arming; the pre-claim snapshot preserves simultaneous profiling bits. The profiling owner then drains exactly those bits in the same interrupt invocation. When no watchdog bit is present, the profiling owner owns the shared acknowledge after stopping its overflowing counters and before restarting them. The mask iterator consumes only set bits in ascending order, so hot-path cost scales with simultaneous overflows rather than with the architectural counter namespace.
        """#)

        DocText("Probe instruction meter").docHeading(1).tocID("probe-instruction-meter")

        DocText(#"""
        Native-probe enforcement has a different performance-counter owner from the lockup heartbeat. Each hart reserves one programmable hpmcounter for the retired-instruction meter, configures it for SBI hardware event 2 and counts supervisor mode while user, virtual and machine modes are inhibited. The fixed instret CSR is not a substitute: it counts instructions without the required privilege filter and cannot be claimed as a configurable profiling counter. A composition with no exact programmable meter must not attach probes, because two frozen zero readings would make the signed worst-case bound vacuous.
        """#)

        DocText(#"""
        SBI's mode-inhibit bits are only hints unless the platform firmware contract makes them exact, so configuration carries that contract as explicit evidence together with mcounteren admission for the counter read. Discovery scans the complete sparse logical-counter namespace, rejects reserved counter-info bits and duplicate hardware CSR aliases, prefers the highest unreserved hpmcounter and configures every candidate through a one-bit logical mask. Firmware that answers with another counter is malformed evidence; the wrongly configured counter is stopped with reset and no fallback meter is invented.
        """#)

        DocText(#"""
        The meter free-runs without using a counter-overflow interrupt. Because hpmcounters may be narrower than 64 bits, the per-hart object widens sequential readings by the architectural forward distance at the discovered width. An exact multiple of the counter modulus is inherently indistinguishable from zero, so the enforcement contract keeps a hit's two ordered same-hart readings far inside half the width rather than pretending finite counter readings can exclude that alias. A read that loses counter-access evidence returns no measurement and leaves both checkpoints unchanged; it never advances a hit as zero cost. The hot path performs one direct hpmcounter read, with ownership enforced by boot-time reservation rather than a firmware transaction around every probe hit.
        """#)

        DocText(#"""
        Logical SBI numbering is windowed rather than a counter number in disguise: logical counter 70 is bit 6 of a start or stop mask at base 64. The architecture object carries that translation through configuration, arming and reset so sparse firmware namespaces cannot silently address the wrong counter. Host scale tests cover narrow-width wrapping and dense discovery; the live instruction-meter probe runs the production implementation under machine-mode firmware on QEMU, reads hpmcounter31 through the dynamic-CSR primitive and compares a long user-mode workload with an empty user trip. Pass means supervisor work advances the meter while user retirement is inhibited by the hart's real event filtering, not by software arithmetic.
        """#)

        DocText("Entropy").docHeading(1).tocID("entropy")

        DocText(#"""
        Zkr seed entropy is sampled as architectural evidence with explicit retry and malformed-state refusal. A seed is not stretched or whitened inside the architecture package. Tarwin's randomness composition owns mixing, health policy and consumption. Keeping those duties separate prevents a hardware entropy failure from being hidden behind deterministic expansion and keeps the architecture primitive small enough for early boot.
        """#)

        DocText("Power and firmware idle").docHeading(1).tocID("power-firmware-idle")

        DocText(#"""
        SBI SRST is the terminal power-off and reset primitive. The architecture surface validates the exact reason and type arguments and treats refusal as terminal firmware evidence rather than falling back to a hidden platform write. QEMU system-reset probes execute both reset and power-off forms.
        """#)

        DocText(#"""
        Firmware idle states are explicit architectural transactions. A retentive suspend wakes with register context intact. A non-retentive suspend reports context loss, including floating-point and vector state; Tarwin does not pretend those registers survived firmware. The context-save area layout is fixed, exact and large enough for the architecturally required integer and control state, while composition decides when entering a deep state is worth its latency and cache effects. The package also treats malformed suspend outcomes as failure evidence instead of classifying every nonzero return as success.
        """#)

        DocText("RAS error records").docHeading(1).tocID("ras-error-records")

        DocText(#"""
        RISC-V does not give every platform one architectural machine-check format. Where firmware or hardware exposes the RAS Error-record Register Interface, however, a bank has one exact shape: a 64-byte header followed by 64-byte records, at most 63 records in a 4 KiB bank. Tarwin's RERI surface validates the version, layout, instance identity, record count and valid-record summary as evidence before using any syndrome. A malformed or unreadable header fails closed; it is never treated as an empty bank.
        """#)

        DocText(#"""
        Each record separates syndrome evidence from reporting control. Publishing corrected, deferred and uncorrected signaling is a WARL transaction: the package writes the requested configuration while preserving implementation-specific bits and reads back the exact admitted bits. The result distinguishes exact acceptance from narrowed control and from write or access failure. No requested priority that hardware declined is reported as active policy.
        """#)

        DocText(#"""
        Status overwrite is modeled with the architecture's class ordering rather than a host convenience merge. A higher severity replaces syndrome and clears multiple-occurrence evidence. An equal severity sets multiple occurrence and replaces syndrome only for a higher priority. Lower-priority repetitions do not erase the original syndrome. Sticky corrected, deferred and uncorrected class bits survive replacement, while the corrected-event counter and overflow bit continue across old and new syndrome. That model is host-testable because it is exact register semantics, independent of any real error injector.
        """#)

        DocText(#"""
        Consumption follows the read-in-progress and invalidate contract. A consumer reads the whole record after rdip evidence was already published, issues sinv with the record control preserved, and rereads status. A final valid record with rdip still set is a newly arrived error; a final valid record with rdip clear means hardware overwrote the record while it was being consumed and the snapshot is discarded as ambiguous. Re-arming rdip after an overwrite is explicit, never hidden inside the consuming read. Full-bank scans are bounded by the architectural 63 records and do not allocate a queue or loop on errors arriving during the pass.
        """#)

        DocText(#"""
        RERI itself is component-neutral. The architecture package therefore normalizes only portable memory evidence into Tarwin's memory-error action: severity, containment, address type, granularity and ownership. A supervisor physical address can name a retirable page; guest-physical, virtual and component-specific locations are not reverse-translated by guesswork. Noncontainable uncorrected errors, or sticky evidence that an uncorrected error was lost to overwrite, are forced down the panic path even when the address appears user-owned. Platform-specific component classification remains composition evidence rather than an invented RERI property.
        """#)

        DocText("Diagnostics").docHeading(1).tocID("diagnostics")

        DocText(#"""
        Kernel debug evidence must work without ordinary allocator or scheduler assumptions. The rv64 debug surface therefore distinguishes architecture state capture, hart-local output and machine-wide halt discipline. Probes cover both uniprocessor and multiprocessor forms because a second hart that keeps running can invalidate the interpretation of a perfectly good uniprocessor debug print.
        """#)

        DocText(#"""
        As with every architecture surface, a passing host test is not evidence that a live interrupt, overflow, reset or wake happened. The conformance gate keeps those evidence classes separate. When extending this package, update the host behavior tests, wire or amend the live probe if privilege or hardware ordering is involved, and keep missing harness output visibly different from success.
        """#)
    }
}
