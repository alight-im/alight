import DocKit

/// Landed Tarwin evidence supplement for 17943–17965.
///
/// Converted from `tessera-packages/tarwin/docs/coverage.md` lines 2407-2471.
/// The markdown original remains the canonical ledger until the DocKit pipeline
/// renders this tree end-to-end; do not delete it yet.
@DocPage(title: "Tarwin coverage sequences 17943–17965", path: "tarwin/coverage/sequences-17943-17965")
enum CoverageSequence17943To17965 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Landed evidence supplement: sequences 17943–17965").docHeading(1).tocID("landed-evidence-supplement-sequences-17943-17965")

        DocText(#"""
        The table above remains the milestone summary; this supplement records the Tarwin implementation evidence landed after the previous audit fold without changing the release-blocked status.
        """#)

        DocText(#"""
        Boot, devices and conformance gates: the SCMI driver now implements pin control beside base, clock, voltage, reset and power in the versions of SCMI 1.0 to 3.2, with pin states selected, replaced and released and pins configured through small bounded command sequences rather than scans of every resource, and pin-group membership inverted once for per-pin answers. The PS/2 input driver supports ALPS protocol version 3 Pinnacle and Rushmore touchpads: generation detection from the command-mode firmware response, trackstick probing and DualPoint configuration, absolute-mode register programming at the zero base and c2c0, two-contact precision touchpad reports with the sticky opposite corner, firmware finger count and zero-pressure fluke filter, and the register conversation reapplied on resume. PCIe shared virtual addressing evidence represents a zero PRI outstanding-page-request capacity exactly, refusing only contradictory allocation state rather than the zero maximum itself. The root platform gate now wires the boot-composition host suites in: the kernel composition's firmware package walks the static ACPI tables of x64's processor enumeration and reset exactly as the linked kernel compiles them, and the stage-0 packager's suite proves the W0 image and boot-set production, as portable host integration of the boot chain.
        """#).docListItem()

        DocText(#"""
        Execution, memory and control-flow integrity: aarch64 user process PAC keys are separated from memory topology, with the final user-return gate binding the process PAC bank before publication of the frame; the aarch64 control-flow-integrity installation is exported as the global entry symbol `tarwin_aarch64_install_cfi`. rv64 initial thread state binds the validated shadow-stack proof — physical root, thread stack byte count and shadow pointer exactly at the extent's upper bound — instead of a bare user SSP. Linkage validation requires every TLS relocation slot to lie in the file-backed part of the image's PT_GNU_RELRO header at the same image displacement, since a load-time TLS slot is read-only after relocation sealing. The SMP scheduling probe proves hot-plug sleep timer evacuation: evacuating a processor moves every sleeping resident to the surviving processor with its armed sleep timer, so the original deadline arrives neither early nor from the evacuated queue. The hosted machine's per-CPU deadline comparator is bound to the deep timer lane's architectural hardware (TS-188): arming replaces the previous program exactly, disarming withdraws an already pending timer interrupt, and hosted validation delivers a boot timer exactly when the counter crosses the closing window with a two-CPU UTC step machine-complete only after the remote lane reprograms its own comparator.
        """#).docListItem()

        DocText(#"""
        Storage, packaging and virtualization: on zoned media every write, FUA write, write-zeroes or atomic write waits for earlier ones in the same zone however disjoint their blocks are, because they share the zone's one write pointer, while writes in different zones remain independent. The image verifier reports a complete segment census over every ELF program header — load classes, PT_TLS, PT_GNU_RELRO, PT_NOTE and all other header types — as reporting over bytes already admitted, never a second admission rule. The tarwin-ipc large-transfer copy-on-write composition is now gated as freestanding Embedded Swift for all three targets beside the core package. tarwin-hv proves aarch64 nested stage-one walks end to end over real radix tables, with a user read-only dirty-bit-managed leaf clearing AP[2] atomically before a write proceeds. tvmm's virtio-sound device retains the exact bytes of each waiting head command and re-presents them on retry rather than regathering memory the still-uncompleted driver could have overwritten. The Metal host completion check validates the exact TMC1 epoch, serial, surface and phase rather than merely a matching phase byte. These remain host, emulator, compile-gate and release-tooling development evidence, not release acceptance evidence.
        """#).docListItem()
    }
}
