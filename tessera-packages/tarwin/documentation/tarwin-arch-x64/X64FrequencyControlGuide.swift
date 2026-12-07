import DocKit

/// Conceptual documentation for x64 frequency-control register evidence and
/// exact CPU-local publication.
@DocPage(title: "x64 frequency control", path: "tarwin/arch-x64/frequency-control")
enum X64FrequencyControlGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        x64 frequency control is not one architecture-wide register interface. Intel machines may expose legacy IA32_PERF_CTL control, hardware-controlled performance states through IA32_HWP_REQUEST, and APERF/MPERF feedback; AMD machines expose P-state control and collaborative performance registers with different CPUID evidence. The architecture package owns discovery of those machine facts, exact bitfield validation and CPU-local publication. ACPI table decoding, certified performance points, cluster policy, scheduler placement and energy accounting remain power-package composition.
        """#)

        DocText("Evidence is vendor exact and machine wide only by intersection").docHeading(1).tocID("evidence")

        DocText(#"""
        Vendor-defined CPUID bits are interpreted only for the vendor family that defines them. Intel SpeedStep and HWP evidence never imply an AMD control register, and AMD P-state evidence never implies Intel control. Leaf-six APERF/MPERF hardware-coordination feedback is architectural measurement evidence when either vendor enumerates it, but it still never implies a writable control register. `X64FrequencyControlFeatures` preserves those facts independently and intersects two processors by keeping only mechanisms both enumerate. That intersection is an input to machine-wide policy, not permission to treat a heterogeneous machine as homogeneous when composition chooses per-CPU mechanisms.
        """#)

        DocText(#"""
        Register admission is deliberately narrower than numeric recognition. IA32_PERF_STATUS, APERF, MPERF and status registers may exist architecturally, but they are not writable request destinations. Firmware naming them as control fields is refused before any MSR access. Only the exact legacy Intel, HWP, AMD P-state, AMD collaborative-performance request and separately evidenced AMD floor-priority request addresses can become `X64FrequencyControlRegister` values, and only when positive CPU evidence says they exist.
        """#)

        DocText("Writes are ordered and proven").docHeading(1).tocID("ordered-writes")

        DocText(#"""
        Firmware describes control destinations as bitfields. The architecture validates width, offset, overlap and value range before the first machine access. Fields in one register are merged into one write. Fields in separate registers write the maximum first, so the machine is never asked to exceed a ceiling that is about to fall. Readback compares only owned field bits because neighboring control bits can be mutable hardware or firmware state.
        """#)

        DocText(#"""
        Failure results distinguish a validation refusal before access from partial machine publication. A rollback is deliberately not invented after a failed readback: writing an old value through the same unproven register boundary would be another mutation, not evidence of recovery. Power composition receives the exact outcome and owns escalation, CPU exclusion or policy failure.
        """#)

        DocText("HWP, CPPC and feedback remain mechanism, not policy").docHeading(1).tocID("hwp-cppc-feedback")

        DocText(#"""
        IA32_HWP_CAPABILITIES is decoded as four machine levels without inventing a policy ordering or frequency table. IA32_HWP_REQUEST preserves upper control state while replacing the four architectural per-processor request bytes. Legacy SpeedStep enablement preserves unrelated IA32_MISC_ENABLE bits and treats firmware's locked-off shape as terminal boot evidence. AMD core-performance boost is a separate inverted HWCR.CpbDis control: positive CPUID evidence is required, every unrelated hardware-configuration bit is preserved, and a proven clear or set bit is only control publication, never proof that thermal or power limits permit boost.
        """#)

        DocText(#"""
        AMD collaborative performance has its own exact encoding rather than a renamed HWP interface. MSRC001_02B0 exposes lowest, lowest-nonlinear, nominal and highest performance in that order, with the floor-entry count above them. MSRC001_02B3 orders its request bytes as maximum, minimum, desired and energy-performance preference; confusing this with HWP's minimum, maximum, desired order would program the wrong machine bounds. MSRC001_02B1 bit zero is enabled as a separate CPU-local transition, unrelated enable bits are preserved and readback proves only the owned bit. The MSRC001_02B5 floor-performance byte requires both primary CPPC evidence and the separate floor-priority CPUID bit; the architecture preserves upper state, proves the owned byte and does not treat the value as an index into the floor-entry count.
        """#)

        DocText(#"""
        The architecture deliberately does not clamp CPPC requests or convert performance levels into frequencies. Zero desired performance is autonomous-selection encoding, while the meaning of zero minimum and maximum bounds depends on firmware's CPPC profile. Power composition owns `_CPC` comparison, certified ordering, floor-priority evidence and the policy choice. The port's obligation is narrower and stronger: valid machine geometry, exact byte order, no access without positive CPU evidence and no claimed publication without readback.
        """#)

        DocText(#"""
        APERF/MPERF snapshots use wrapping subtraction because both are free-running architectural counters. Frequency ratios are computed with exact integer arithmetic at a caller-selected scale; overflow, a zero scale or an interval with no reference advancement is missing evidence rather than a clamped zero. This keeps power and energy accounting free of floating point and prevents an unobserved interval from masquerading as an idle or full-speed measurement.
        """#)

        DocText(#"""
        Host tests cover vendor-specific decode, cross-vendor feedback evidence, machine-wide intersection, exact MSR admission, bitfield geometry, combined and separate-write ordering, validation-before-access, readback failure distinctions, SpeedStep lockout, HWP upper-bit preservation, inverted AMD core-boost publication, AMD CPPC capability decode, enablement, AMD-specific request byte order and separately evidenced floor publication, wrapping ratios, overflow refusal and a 4,096-processor scale shape. They do not prove a physical machine changes frequency correctly; that remains target and power-composition evidence.
        """#)
    }
}
