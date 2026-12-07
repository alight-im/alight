import DocKit

/// Conceptual guide to boot options, physical kernel placement and validation
/// of the Appendix A.1 kernel handoff.
@DocPage(title: "Boot options and kernel handoff", path: "tarwin/image/boot-options")
enum BootOptionsHandoffGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The boot chain hands the kernel two different kinds of facts. Command options are a small policy word describing early behavior. The Appendix A.1 handoff is physical evidence: where the kernel image is, where the boot set is, what memory exists, which firmware tables are reachable, whether graphics and logging were established and how startup may recover or panic safely. `tarwin-image/bootopts` is the kernel-side authority for validating that evidence against the exact image geometry the boot chain claims to have used.
        """#)

        DocText("Command options").docHeading(1).tocID("command-options")

        DocText(#"""
        Train 26.11.1 assigns bits zero through four. In order they suppress the boot splash, suppress the early console, keep the early console, request verbose bootstrap logging and request extended startup checks. Bits five through 63 are unassigned. An unassigned bit is malformed input, not a forward-compatible hint, because the handoff is exact evidence for the current train rather than an open vendor extension word.
        """#)

        DocText(#"""
        Keeping the early console and verbose bootstrap logging reveal internal boot state, so they are debug-image-only options. The kernel decodes the handoff together with the authenticated image's debug flag. It rejects debug-only bits on a non-debug image instead of silently masking them, because masking would turn policy corruption into a different observable boot policy.
        """#)

        DocText(#"""
        Tarboot has a signer-class mirror of the assignment. Boot sets signed by a Tessera release or user-platform signer may request any assigned bit; device, developer and unsigned configurations receive no allowance. The mirror exists only because importing the kernel boot-option package would create a package cycle. Parity tests compare every bit position, every subset admissible under the full signer allowance and the kernel's debug-only decode behavior across the public surfaces.
        """#)

        DocText(#"""
        The producer side is closed through the same consumer contract. `produceBootConfiguration` constructs the canonical `boot.json` member only after validating exact flag spellings, signer authorization, assigned option bits, signer allowance and the debug-image/security relation, then reparses the emitted bytes with tarboot's parser under that same policy. `tarwin-image-bootconfig` exposes that boundary to release automation without holding a key. Thus a boot option is never merely a bit a pipeline happened to write: it is measured configuration whose canonical meaning the eventual consumer has already re-proven.
        """#)

        DocText(#"""
        The unsigned producer case is narrower than an unsigned archive in the middle of a release pipeline. Composition before detached signing checks the train's maximum release-signer allowance because the archive is a candidate for a signature whose class is not yet attached. `--unsigned` instead means the artifact will be staged or inspected without any detached boot-set signature at all, so no flag or option has authenticated authority and the allowance is exactly zero. Confusing those two states would let bring-up convenience manufacture boot authority; keeping them explicit keeps the evidence honest.
        """#)

        DocText(#"""
        Admission does not leave the slot, security byte and options as three independent raw fields for later stages to reinterpret. `KernelHandoffAdmission` carries one `KernelBootPolicy`: the closed Appendix A.1 slot inventory (`a`, `b` or recovery), TarwinSecurity's canonical `BootSecurityState`, and the closed decoded option word. The policy makes behavior explicit. The early console exists only on a debug image and only when it is not suppressed; keeping it applies only after it was established, so suppressing and keeping together is coherent causal evidence rather than a hidden conflict. Recovery, soft reboot, developer mode, installation kind and secure-boot state remain facts rather than being collapsed into the option bits.
        """#)

        DocText(#"""
        Extended startup checks are coverage evidence rather than a vague request to “check more”. `KernelBootPolicy.startupSelfChecks` carries a `KernelStartupSelfCheckPlan`: one fixed-capacity checklist over the composition-heap, memory, scheduler and object domains. Every domain owes its required production pass on every boot; the option adds each domain's extended slow pass without replacing or weakening required coverage. `KernelStartupSelfCheckCompletion` records that exact checklist in a fixed bitset: foreign or duplicate passes are rejected, missing obligations remain enumerable and startup validation is complete only when every owed bit has been recorded once. The checklist deliberately does not impose subsystem execution order — kernel composition owns that causal order — and fixed inline storage keeps admission evidence allocation-free.
        """#)

        DocText("Exact kernel placement").docHeading(1).tocID("exact-kernel-placement")

        DocText(#"""
        Kernel physical placement is not a best-effort loader hint. The architecture defines exactly 2^18 uniformly possible virtual position indices in its fixed position lattice. Physical placement is independent: it is uniform over every start in ordinary RAM that satisfies the image's strictest load alignment and fits the exact measured extent. On 4 KiB architectures a load alignment need not exceed the page, but larger authenticated PT_LOAD alignments are placement evidence rather than hints. The implementation derives positions from uniform random bits with rejection only for out-of-range or excluded values, never by modulo reduction.
        """#)

        DocText(#"""
        The complete proof has three parts. First the architecture geometry is exact: image bytes, page/alignment facts and position count match the architecture position table. Second the physical interval is memory-map backed, aligned and disjoint from all non-owned extents. Third the handoff's measured kernel extent, entry base and geometry values agree bit-for-bit with the image verification boundary. `verifyKernelImagePlacementGeometry` recomputes that extent and strictest alignment from verified PT_LOAD bytes and returns the same `KernelImagePlacementGeometry` type consumed by placement and handoff validation; `kernelPhysicalPositionCount` and `kernelPhysicalBase` are the shared contiguous-range position arithmetic behind both the boot-options memory-map scan and flat staging. The ELF file length is never a substitute. The kernel-side validator composes those facts rather than trusting a physical address because it appears in a memory-map region.
        """#)


        DocText(#"""
        Boot ownership evidence is rarely born as one sorted exclusion stream. Firmware memory nodes, the incoming boot set, handoff block and map, firmware-table prefixes, framebuffer memory, panic storage, trampolines and update slots are discovered independently. `mergeKernelPhysicalSpans` is the canonical allocation-free union for independently normalized inventories, `subtractKernelPhysicalSpans` is the matching canonical free-extent transformation when a boot path must publish residual memory itself, and `kernelHandoffExclusionInventory` derives the exact handoff-owned exclusion plane from the same boundary rules used by depth validation, with the memory-map overload supplying the panic-record length that revision 1 carries only as ownership evidence. These are evidence transformations, not convenience sorting: malformed input or exhausted fixed capacity fails closed, overlaps across distinct exclusion inventories are unioned, overlaps among handoff-owned extents are rejected as ownership corruption and fixed caller-owned storage means the boot path never allocates while choosing memory.
        """#)

        DocText("Handoff shape").docHeading(1).tocID("handoff-shape")

        DocText(#"""
        A boot-information block begins with its magic, revision, size and architecture fields, then carries physical addresses and sizes for the kernel image, boot-set archive, memory map, firmware tables, event log, framebuffer, entropy, panic record and recovery data. The block itself must be in memory reserved to the handoff and must not overlap the memory-map array it names. Revision facts and reserved bytes are consumed exactly; unknown or nonzero reserved state is rejected before deeper validation.
        """#)

        DocText(#"""
        The memory map is a sorted, non-overlapping array of physical regions with a base, length, ownership kind and attributes. Kernel memory, tarboot memory, loader-reserved memory, boot data, firmware runtime code and unusable memory are not backing for firmware tables or boot-owned byte ranges. Reserved memory, firmware runtime data, ACPI-reclaimable memory, ACPI NVS and persistent memory can back firmware tables only when the bytes are readable.
        """#)

        DocText(#"""
        EFI read-protected memory (`EFI_MEMORY_RP`, attribute bit 0x2000) is therefore not firmware-table backing even if the region kind nominally is. This is an ownership fact shared with TarwinBoot's deep admission: an RSDP, device-tree header or fixed UEFI system-table prefix is covered only when every required byte lies in readable backing. The kernel does not partially accept a table, infer alignment or continue with a table it cannot read.
        """#)

        DocText("Ownership validation").docHeading(1).tocID("ownership-validation")

        DocText(#"""
        `validateKernelHandoffStructure` validates the complete handoff in one pass over the memory map after arithmetic-independent structural checks. It proves containment and ownership for the exact kernel extent, boot-set archive, handoff block, memory-map array, event log, framebuffer pixels and panic record, and proves the structural prefixes of firmware tables are backed and readable. It rejects overlap between every pair of owned extents, including firmware tables, logs, the kernel and framebuffer memory.
        """#)

        DocText(#"""
        Entropy is structural evidence as well. The handoff carries eight 64-bit seed words, 64 bytes in total, and the depth validator rejects the all-zero state because a conforming platform source cannot be distinguished there from memory that was never filled. This prevents an attacker-controlled or accidentally zeroed seed from masquerading as randomness evidence.
        """#)

        DocText(#"""
        Validation is intentionally fail-closed and non-cryptographic. Cryptographic authenticity belongs to the boot-set verification boundary; ownership validation proves that authentic metadata cannot describe impossible or unsafe machine state. A boot chain that emits correct signatures but corrupt or mutually contradictory physical evidence still must not enter the kernel.
        """#)

        DocText("Consumer parity").docHeading(1).tocID("consumer-parity")

        DocText(#"""
        The kernel-side reader first uses TarwinBoot's checked `admitHandoff`, then applies exact image geometry and ownership depth. `admitKernelHandoff` preserves the two evidence planes separately: `.wire` is the fixed-block, train-window, memory-map or shallow ownership cause TarwinBoot proved, while `.kernel` is the exact measured-image, entropy, command-option or deep ownership cause the boot-options validator proved. `readKernelHandoff` remains only the compatibility form for a composition already committed to collapsing every wire-level structural refusal into the terminal bad-boot path.
        """#)

        DocText(#"""
        TarwinBoot's ownership admission and the kernel-side validator must agree on readable firmware backing for the same wire bytes. Tests exercise that agreement directly for accepted readable backing and for EFI read-protected backing, and exercise exact checked failure evidence for reserved-byte damage, producer-train refusal, uncovered boot-set ownership and kernel-only command-option depth rather than comparing source text or duplicating a list of numeric facts. In wire evidence, a malformed-block byte offset is the byte at which the checked little-endian word decoder proved the word malformed; because validation happens when an eight-byte word completes, damage in an earlier byte of that word is reported at the completing byte rather than collapsed into a nil handoff or guessed backward as provenance the decoder does not have.
        """#)
    }
}
