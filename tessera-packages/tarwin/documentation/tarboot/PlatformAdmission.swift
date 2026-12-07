import DocKit

/// Operator and implementation guide to Tarwin's machine-wide admission
/// boundary and its exact failure evidence.
@DocPage(title: "tarboot platform admission", path: "tarwin/tarboot/platform-admission")
enum TarbootPlatformAdmissionGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Platform admission is the point where tarboot decides whether the machine itself may boot Tarwin at all. It is not boot-set authentication and it is not kernel acceptance. It consumes section 5.1 processor evidence and section 5.2 platform evidence, then issues a small `PlatformAdmission` token used by later composition. No token means no Tarwin boot on that machine, regardless of how well formed a boot set may be.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Admission is evidence evaluation, not a configuration check. On UEFI, evidence comes from Secure Boot state, firmware and ACPI revisions, DMA-remapping tables, the memory inventory, the TPM or equivalent firmware root, entropy and the boot-storage device. The entropy row is satisfied only by drawing TPM2_GetRandom bytes through the same protected TCG transport that proves the root of trust; UEFI RNG protocol output is not admission evidence because that protocol does not establish the provenance of its source. On a raw SoC payload, the verified chain supplies a narrow set of declarations while the payload observes memory banks, processors, the root of trust, its monotonic rollback counter, sealed protected-slot storage and hardware entropy itself.
        """#)

        DocText(#"""
        This distinction matters because section 5.2 has independent rows. A TPM transport that starts is not yet proof that the pinned rollback counter exists or that protected-slot storage answers. On UEFI the protected-root row is therefore the answering protected TCG transport itself, while the sealed-storage row is a complete non-mutating read of the exact pinned protected-slot object under its provisioned authorization. Opening a store object is not evidence: it copies policy parameters, but the object may never have existed in the TPM. A device-tree node that names a secure element is not proof that the element implements the counters Tarwin needs. tarboot reads the exact objects before issuing the platform token, so later slot and rollback code is not the first discovery of missing mandatory hardware capability.
        """#)

        DocText("Raw SoC IOMMU corroboration").docHeading(1).tocID("soc-iommu-corroboration")

        DocText(#"""
        A raw flattened device tree cannot universally prove that every DMA-capable device is behind an IOMMU: there is no architectural property or compatible-string rule that enumerates all DMA masters. Tarwin therefore keeps `tarwin,iommu-covers-all` as an authenticated declaration of the verified chain rather than pretending the payload can replace it. What the payload can and must do is refuse positive contradictions. Before composing platform facts it walks the complete immutable tree into exact-sized caller-owned records and validates the explicit standard binding evidence: phandles are unique, `iommus` cell sequences resolve through enabled nodes carrying `#iommu-cells`, cell tails are not reinterpreted as further references, `iommu-map` rows are complete fixed four-cell translations whose targets are enabled one-cell translation units and whose nonzero input coverage is disjoint after sorting, and `iommu-map-mask` has the binding's single-cell shape and sixteen-bit PCI requester bound. Every enabled node that positively declares DMA capability with `dma-coherent` or `dma-noncoherent` must then have a direct `iommus` binding or be below a nearest nexus whose validated rows cover the complete masked child-requester domain.
        """#)

        DocText(#"""
        This observation is deliberately honest about its boundary. `.consistent` is corroboration, not universal proof, because a DMA-capable device with no positive DMA marker still depends on the chain's declaration. `.noObservableDMAMasters` likewise neither proves nor disproves coverage. By contrast `.unboundDMAMaster`, malformed binding evidence, malformed tree input and insufficient observation scratch all contradict a positive coverage declaration and refuse admission before root-of-trust side effects. Scratch is counted from the actual tree rather than fixed at a small machine-specific node limit, and phandle lookup uses sorted fixed ordering storage so the check does not become quadratic as platform descriptions grow.
        """#)

        DocText("Processor inventory").docHeading(1).tocID("processor-inventory")

        DocText(#"""
        Every firmware-enabled CPU contributes its own mandatory evidence. Optional feature bits are intersected across the complete inventory, never unioned. The machine-wide optional set therefore means exactly what every CPU can execute, and a kernel or loader operation relying on one of those bits is not surprised by a secondary processor that lacks it.
        """#)

        DocText(#"""
        The inventory is fail closed. A CPU with missing mandatory evidence poisons admission rather than being silently ignored, because silently ignoring it would hide a machine shape firmware still enabled. The implementation supports up to 4,096 admitted processors; exceeding the bound is a refusal, not truncation. That bound is a protection against unbounded platform input, not a target machine size. Both raw SoC processor-inventory scratch arrays are sized for the complete normative bound: a smaller loader-local capacity would turn a valid large inventory into discovery failure before section 5.1 could evaluate it.
        """#)

        DocText(#"""
        Feature evidence and inventory identity are separate proofs. The processor that executes tarboot reads its own architectural evidence, but that does not by itself prove firmware enabled it as part of the machine being inventoried. `admitBootProcessorInventory` binds the observed boot hardware identity to exactly one immutable inventory entry, distinguishing an empty inventory, an absent boot processor, duplicated boot identity and input beyond the supported bound. The aarch64 and x64 UEFI paths and both raw payloads use that binding before enumerating secondaries; the rv64 UEFI path performs the same inventory identity proof inside its verified boot-hart evidence, which additionally proves through SBI HSM that no other hart is running. Without it a tree that omitted the boot CPU could be accepted merely because every listed secondary admitted cleanly while the boot CPU was skipped by the `hardwareID != bootHardwareID` enumeration.
        """#)

        DocText(#"""
        Shortfall reporting is derived from the retained mandatory-evidence rows, not from a second parser or a generic failure string. `aarch64ProcessorShortfall` distinguishes entry at the wrong exception level, absent EL2, VHE, the 16 KiB granule, PAN2, the GICv3 system-register interface, the timer and the remaining `aarch64.base` closure; `x64ProcessorShortfall` distinguishes CET, vector carryless multiply, the remaining x64.v3 closure, supervisor memory protections, local-APIC, timestamp-counter, model-specific-register, x2APIC, invariant-TSC, deadline-timer and virtualization-control evidence; `rv64ProcessorShortfall` does the same for the individual RVA23, control-flow-integrity, interrupt, SBI and vector-length rows. Both raw payloads use the same shared mapping as the UEFI application. The x64 and rv64 mappings deliberately test individually named rows before broad baseline closures because those closures contain several of them; putting an aggregate first would make the more precise evidence unreachable.
        """#)

        DocText(#"""
        x64 AVX10 evidence is intersected at vector-length granularity before the `x64.avx10_2` publication closure is trusted. CPUID leaf 7 subleaf 1 supplies the architecture bit, while leaf 0x24 supplies the version and the implemented 128-bit, 256-bit and 512-bit rows. The independent encodings must agree when both rows are architecturally visible: a version with no implemented vector length, vector lengths without a version, or leaf-0x24 facts without the architecture bit refuse that CPU rather than becoming a narrower grant. On a heterogeneous machine the widths themselves participate in the intersection: two processors can each publish AVX10.2 and still have no machine-wide closure when one implements only 128-bit vectors and the other only 512-bit vectors. Width rows are machine evidence and are never emitted as TVISA feature names; they exist so target admission cannot execute a vector-length-specific image on a CPU where that width is absent.
        """#)

        DocText(#"""
        Firmware answers are accepted only in their architectural encodings. On AArch64 CurrentEL may carry only its two architectural exception-level bits and CNTFRQ is a zero-extended 32-bit frequency; reserved capture bits are malformed evidence rather than a slower or lower-privileged CPU. On x64 every CPUID capture row is a zero-extended 32-bit register: upper bits are malformed evidence rather than implementation-defined feature space, while VMX capability rows remain the genuine 64-bit MSRs the architecture defines. On rv64 version one of the admitted snapshot is exactly seven words and carries the successful 32-bit SBI specification-version value zero-extended into a machine word: a trailing word, bit 31 or any upper bit is malformed evidence rather than harmless padding. The same fail-closed rule applies to the fixed nine-word supervisor-integrity record and to SBI firmware-feature state: a truncated or overlong record is malformed evidence, a nonzero probe answer is architectural presence evidence, but a feature-state value outside the architectural off/on pair cannot make control-flow integrity grantable. Future versions pass by ordering when the architecture defines them; malformed bits never do.
        """#)

        DocText("Exact refusal evidence").docHeading(1).tocID("exact-refusals")

        DocText(#"""
        `platformRequirementRefusal` names the first missing platform row as a typed enum value. `tarwinPlatformAdmissionRefusal` extends that evidence to processor inventory failure. The legacy boolean predicates remain compatibility wrappers, but new composition code should keep the typed result instead of evaluating the rules twice or pattern-matching operator text.
        """#)

        DocText(#"""
        The order of platform rows is stable diagnostic order: boot authority, interface versions, isolation, root-of-trust capability, entropy and capacity. It is not a statement that one requirement is more important normatively; all are mandatory. The order exists so a machine missing several rows produces one deterministic explanation.
        """#)

        DocText(#"""
        Operator prose is derived from the typed refusal in one shared mapping. The UEFI application and raw payload both use that mapping for TARWIN-B0004. This prevents the historical drift in which one form said a machine lacked a TPM while the rule actually failed because sealed storage or the monotonic counter was missing.
        """#)

        DocText("Version and capacity floors").docHeading(1).tocID("floors")

        DocText(#"""
        UEFI admission requires UEFI 2.9 or newer and ACPI 6.4 or newer. Raw mobile admission requires device-tree specification 0.4 or newer and is scoped to phones and tablets. Storage must be at least 256 GB and must satisfy NVMe 1.4 or UFS 4.0 according to its actual kind. Memory floors differ by form factor: 16 GiB for non-mobile machines and 8 GiB for mobile machines.
        """#)

        DocText(#"""
        Absence is never a passing zero. Missing storage discovery becomes zero bytes or zero version evidence and fails exactly. Missing root-of-trust rows are independent boolean evidence and fail as their own cases: a machine with a working TPM but a missing, wrongly named, wrong-sized or unreadable protected-slot object has a protected root yet refuses `sealedStorageMissing`. The evidence read does not require those bytes to decode as a valid selection state; malformed selection contents are a later protected-slot refusal, while admission proves that sealed storage itself exists and answers. A failed or partial TPM entropy draw clears the whole candidate seed and fails the entropy row rather than letting firmware substitute an unproven RNG stream. DMA isolation evidence is generation evidence as well as coverage evidence: an IORT mapping whose destination is an SMMUv1/v2 node is not the mandatory SMMUv3, even when it covers every requester. IORT coverage is evaluated as a set of requester IDs, not as a requirement that firmware serialize its mapping records in address order; its Number of IDs field remains the architecture's inclusive-end encoding. Higher versions pass by ordering rather than by equality to the current floor.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing")

        DocText(#"""
        Admission tests must damage evidence and observe behavior. They should not duplicate the rule table as a set of constants. Useful tests pair every rejected row with its exact refusal, prove precedence when several rows are missing, compare the boolean compatibility API with typed evidence, exercise the processor intersection and boot-processor inventory binding at the complete 4,096-processor boundary, prove absent and duplicated boot-processor identities are distinct evidence, prove shortfall diagnostics separate independently damaged mandatory rows rather than collapsing into a baseline aggregate, prove boot entropy comes from TPM commands even when no UEFI RNG protocol exists, and prove UEFI root-of-trust evidence survives a failed protected-slot read while sealed-storage evidence does not, and damage raw device-tree DMA/IOMMU bindings to prove positive contradictions refuse a covers-all declaration. Machine tests should additionally prove that the UEFI and raw forms produce the same admission decision for equivalent normalized evidence.
        """#)
    }
}
