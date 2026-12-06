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

        DocText("Processor inventory").docHeading(1).tocID("processor-inventory")

        DocText(#"""
        Every firmware-enabled CPU contributes its own mandatory evidence. Optional feature bits are intersected across the complete inventory, never unioned. The machine-wide optional set therefore means exactly what every CPU can execute, and a kernel or loader operation relying on one of those bits is not surprised by a secondary processor that lacks it.
        """#)

        DocText(#"""
        The inventory is fail closed. A CPU with missing mandatory evidence poisons admission rather than being silently ignored, because silently ignoring it would hide a machine shape firmware still enabled. The implementation supports up to 4,096 admitted processors; exceeding the bound is a refusal, not truncation. That bound is a protection against unbounded platform input, not a target machine size.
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
        Admission tests must damage evidence and observe behavior. They should not duplicate the rule table as a set of constants. Useful tests pair every rejected row with its exact refusal, prove precedence when several rows are missing, compare the boolean compatibility API with typed evidence, exercise the processor intersection at the complete 4,096-processor boundary, prove boot entropy comes from TPM commands even when no UEFI RNG protocol exists, and prove UEFI root-of-trust evidence survives a failed protected-slot read while sealed-storage evidence does not. Machine tests should additionally prove that the UEFI and raw forms produce the same admission decision for equivalent normalized evidence.
        """#)
    }
}
