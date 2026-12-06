import DocKit

/// Conceptual documentation for the Tarwin conformance controller, its
/// evidence classes and the boundary between machine-checkable harness proof
/// and laboratory review.
@DocPage(title: "Tarwin conformance harness", path: "tarwin/conformance/harness")
enum ConformanceHarness {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The conformance package is a laboratory controller and evidence checker, not a kernel simulator. It plans every required section 34 case and section 34.2 measurement for the reference machines in an inventory, invokes a trusted adapter once per machine without a shell, seals the exact definitions and captures, and then scores the archive without trusting adapter prose. A green controller report is evidence that the archived records satisfy the machine-checkable contract; it is not a substitute for reviewing the raw captures and laboratory provenance.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        The controller can prove exact binding, completeness, freshness and immutability after sealing. It cannot prove that a laboratory operator measured the machine they claim to have measured. Physical collections therefore include a canonical reference-evidence record beside the samples. That record binds the collection identifier, architecture, serial number and Tarwin/Linux build identifiers to eight artifacts: the approved inventory, measured boot log, board configuration, reference-ISA feature inventory, platform capabilities, workload versions, workload configuration and compiler options. The record also binds the exact TVISA target for the architecture. The artifacts are regular files sealed into the same receipt as every planned capture. Hardware artifacts such as the measured boot log and board configuration remain review evidence; their absence, substitution or malformed binding is missing harness evidence. Four artifact families are machine-readable exceptions. The reference-ISA feature inventory enumerates the mandatory facilities section 5.1 names explicitly beyond the TVISA target identity and the exact x64 VMX or SVM backend. The inventory also states the machine's logical CPU population and requires every mandatory feature to be observed in that whole population, because section 5.1 does not count a feature present on only some cores. That population is the canonical machine width for the rest of the archive: physical limit concurrency rows and performance health rows must equal it exactly, so an all-processor limit run or a per-core benchmark cannot substitute a second invented processor count. A missing, partial or inconsistent facility cannot hide inside prose even though the measurements themselves still require review. The approved inventory is the first additional machine-readable artifact: it is byte-for-byte the complete canonical collection manifest, so one reference cannot archive a subset, reordering or per-machine variant of the approved fleet. The platform-capability artifact is the second: it makes section 5.2 machine facts exact and auditable, including firmware/table version pairings, secure or verified boot, all-DMA-capable IOMMU coverage, root-of-trust counters and sealed storage, memory bytes, storage generation and capacity, and hardware random source. UEFI at least 2.9 pairs with secure boot and ACPI at least 6.4; a verified SoC boot chain instead pairs with devicetree at least 0.4. Direct entropy evidence is bound to the ISA — FEAT_RNG only on aarch64, RDSEED only on x64 and Zkr only on rv64 — while TPM and SoC TRNG remain platform evidence on any architecture. The parser enforces absolute memory and storage floors immediately, then scoring applies the form-factor memory floor after the independently captured machine role is known. The workload-version, workload-configuration and compiler-options artifacts are the remaining exception: exact one-row-per-budget tables commit the measurement method in reviewable form, and every performance health prefix must agree with the rows sealed for its budget.
        """#)

        DocText(#"""
        QEMU evidence is deliberately narrower. The qemu-suite target exercises the functional catalog on emulator machines and records optional virtualization facilities exactly, but it has no battery, native-storage or physical form-factor inventory and no performance comparators. It never becomes physical acceptance. Its versioned transcript also proves machine population before any case frame is admitted: the guest states how many logical processors QEMU configured and how many entered the actor loop, and the adapter requires both counts to equal the machine width it requested. A secondary processor startup failure therefore invalidates the run rather than silently weakening every concurrency case. Hosted macOS runs are stronger development evidence because they execute production compositions, yet they remain user-mode hosted evidence and never satisfy a reference-ISA gate.
        """#)

        DocText("Collection invariants").docHeading(1).tocID("collection-invariants")

        DocText(#"""
        The inventory is copied into the collection manifest in canonical order. Each reference receives exact machine-readable definitions rather than a prose copy of the tables: case keys, object and syscall populations, relocation outcomes, diagnostic responses, section 32 limits, continuous-fuzz mutation surfaces, trace bounds, reference-evidence roles, exact artifact paths and bounds, exact reference-ISA all-core feature rows, exact performance method-artifact formats and performance method vocabulary including canonical workload identities, unique execution identity discipline and minimum percentile sample populations. After a clean adapter exit the controller writes a receipt containing the collection identifier, inventory row, exact definitions and SHA-256 hashes of every planned result, raw capture and reference artifact. Scoring recomputes that receipt before reading verdicts.
        """#)

        DocText(#"""
        Missing equipment is never a pass. A missing adapter result, malformed health prefix, absent artifact, symlink, stale collection identifier, altered capture or incompatible inventory is `NOT VERIFIED`. An executed measurement whose own method evidence contradicts the requirement is `FAIL`. This distinction keeps harness availability separate from a contradiction of Tarwin behavior.
        """#)

        DocText("Why strict health prefixes exist").docHeading(1).tocID("health-prefixes")

        DocText(#"""
        A bare `pass` row cannot distinguish an executed on-target case from a copied fixture, a one-off fuzz run from the required continuous fuzzer, a limit probe that merely printed the expected number from one that measured refusal and cleanup, or a benchmark number from an incomparable benchmark method. Each suite therefore owns a small machine-readable health prefix followed by raw observations. The checker validates exact population and binding before interpreting the row. Raw output remains available for audit, but control characters or prose in it cannot alter the evidence structure.

        The finite behavior vocabulary covers integration suites as well as kernel-object suites. Platform composition, train integrity, observability, virtual machines, Android integration and the full storage catalog each owe a completion row for the exact catalogued behavior; native-storage transport behavior names are derived from the machine-enrolled case suffix rather than duplicated into a handwritten table. The on-target trace image emits the same `tarwin-trace-health` rows for implemented cases, so a debug dump, debugger stop or counter/call-chain case cannot become green by printing raw observations without reaching the end of its finite sequence.
        """#)
    }
}
