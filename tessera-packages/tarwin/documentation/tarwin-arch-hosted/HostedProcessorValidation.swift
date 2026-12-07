import DocKit

/// Conceptual contract of hosted processor startup and idle validation:
/// tarwin-boot and tarwin-power production paths over the hosted machine's
/// real firmware boundaries.
@DocPage(title: "Hosted processor validation", path: "tarwin/arch-hosted/processors")
enum HostedProcessorValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Processor control is where a hosted machine most easily becomes circular evidence. If a test fabricates the processor inventory, starts a virtual CPU by writing a flag, or answers an idle call from a closure, it has tested the test. Sections 6.6, 6.7, 12.7 and 26.1 instead put three different owners in the chain: firmware describes and starts processors, boot code validates and orders startup, and power policy chooses and accounts idle entry. The hosted validation ports keep those owners separate. `TarwinArchHostedBoot` feeds the hosted machine's real ACPI bytes through tarwin-boot's discovery and startup controller before using the machine's start firmware; `TarwinArchHostedPower` makes tarwin-power's production idle path call the machine's real idle firmware.
        """#)

        DocText("Startup begins with immutable ACPI evidence").docHeading(1).tocID("startup-acpi-evidence")

        DocText(#"""
        The hosted machine's MADT is not a convenience object passed to the test. `HostedACPIPhysicalSource` re-indexes the exact table image by physical address, after which tarwin-boot's production root-chain validator follows the RSDP to the XSDT, proves both checksum forms, locates exactly one checksummed MADT and parses its GICC records. The hosted processor UID and MPIDR are the machine CPU index, with firmware's boot processor first. A successful test therefore proves that the inventory order and boot-processor identity come from the same immutable bytes a UEFI boot would consume.
        """#)

        DocText(#"""
        `HostedCPUStartupPort` then supplies only the architecture edge of tarwin-boot's one-at-a-time drive. Issue goes through the production PSCI CPU_ON transaction, so MPIDR and entry validation, the release fence and the exactly-once doorbell shape remain tarwin-boot's code; the hosted half is only the SMC primitive that maps the validated MPIDR to a machine CPU and returns the real `startCPU` answer in PSCI's signed return space. The declared secondary entry observes the bare section 6.6 state — interrupts masked, no per-CPU base and no execution controls — installs the hosted controls corresponding to PAN, BTI and signed pointers, and publishes the security word before the entry word in fixed slots indexed by inventory position. Release/acquire ordering across those two words is the correctness rule: an observer that can see kernel entry has the earlier complete security publication in its happens-before evidence. Neither the drive nor an evidence read scans the processor population or allocates after startup begins.
        """#)

        DocText("Startup failure is terminal machine evidence").docHeading(1).tocID("startup-failure")

        DocText(#"""
        The port does not translate a firmware refusal into success, a retry or a generic error. `denied`, `internalFailure`, an invalid entry, a duplicate start and the other hosted answers remain the exact nested issue evidence inside tarwin-boot's `startupIssueFailure`. Because the production drive owns the one-shot state machine, a refusal starts nothing and is terminal rather than being retried into a possible double-start. On success the test publishes the complete CPU population through the same startup controller, proving boot and secondary roles in immutable firmware order before any scheduler composition consumes them.
        """#)

        DocText("Idle admission and fallback belong to tarwin-power").docHeading(1).tocID("idle-production-path")

        DocText(#"""
        The hosted machine already models the firmware side of idle exactly: tables name either the architectural wait or a firmware call by power state, a call can be invalid for the calling CPU, a described state can be rejected by firmware, a transient denial changes nothing, a pending wake answers without waiting, and a power-down stay reports context loss. `TarwinArchHostedPower` adds no second policy layer. Its conformance converts the four target-independent entry mechanisms member for member and forwards the answer member for member.
        """#)

        DocText(#"""
        tarwin-power's production `CPUIdleStateSet` therefore performs the real admission and fallback behavior. `withdrawUnenterable` asks the hosted port once for each state at boot, so an x64-only MONITOR/MWAIT entry is withdrawn while the machine's own firmware power state remains usable. When the machine is told that firmware rejects a described state, `enterIdle` receives the rejection, withdraws the state and still waits through the architectural fallback rather than returning without waiting. Firmware counters and production residency bookkeeping show which path was taken; no test reaches into the port to restate that policy.
        """#)

        DocText("Hosted conformance execution").docHeading(1).tocID("hosted-conformance-execution")

        DocText(#"""
        The hosted conformance runner carries two supplemental rows for this boundary because neither one is a native acceptance key. `hosted.boot.cpu-startup` boots a fresh multi-processor hosted machine on the host counter, installs its start firmware, runs the production ACPI admission and security-first startup drive, and records inventory admission, drive completion, entered-processor publication, bare-entry controls and firmware accounting as separate evidence rows. `hosted.power.idle-entry` uses a fresh two-processor manual-time machine to prove production admission of the x64-only unsupported state, ordinary entry through hosted firmware, and rejection-driven withdrawal with architectural fallback. Their `hosted.` prefixes keep the evidence out of acceptance while making registry drift visible: a port that is not linked into the conformance composition fails rather than silently remaining package-test-only evidence.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        These are hosted development proofs. They close the composition gap between real hosted firmware models and production boot/power code, including exact refusal propagation, ordering and fixed-cost evidence lookup. They do not execute a bare-metal PSCI or SBI instruction stream, measure a physical CPU's wake latency, or substitute for the architecture probes and acceptance captures required on hardware. Their value is narrower and important: when the hosted kernel composition starts CPUs or idles them, it is no longer using an unexercised machine-only mechanism or a mock that can accidentally agree with the test.
        """#)
    }
}
