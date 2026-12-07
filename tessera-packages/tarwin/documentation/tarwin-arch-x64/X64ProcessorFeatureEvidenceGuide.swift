import DocKit

/// Conceptual guide to x64 processor feature snapshots: the stable boot
/// contract, the runtime extension, exact optional-state evidence and the
/// ownership boundary between architecture decode and machine composition.
@DocPage(title: "x64 processor feature evidence", path: "tarwin/arch-x64/processor-feature-evidence")
enum X64ProcessorFeatureEvidenceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        x64 processor admission begins with architectural evidence, not with a list of feature names the kernel hopes to use. Every admitted CPU contributes one fixed snapshot of CPUID rows and virtualization capability evidence. The architecture port decodes that snapshot without allocation, separates absent evidence from zero-valued architectural evidence and refuses ambiguous formats rather than guessing which row a producer moved.
        """#)

        DocText("The boot contract and runtime extension").docHeading(1).tocID("snapshot-layouts")

        DocText(#"""
        Tarboot's stable x64 evidence snapshot is 44 words. It carries four zero-extended register words for CPUID leaves 0, 0x80000000, 1, 7:0, 0x80000001, 0x80000007, 0xD:0, 0x8000000A, 7:1 and 0x24:0. Words 40 and 41 carry the boot-contract VMX pin-based and secondary-control capability values when VMX implements them; words 42 and 43 remain zero. This contract is deliberately stable because boot admission, firmware probing and target publication all consume it before the kernel exists.
        """#)

        DocText(#"""
        Runtime x64 composition needs two rows the boot contract omits. CPUID leaf 0x80000008 supplies physical and linear address widths together with AMD's extended IBPB evidence, and CPUID leaf 0xD:1 supplies the XSAVE feature-control evidence that includes XFD. The architecture runtime snapshot therefore extends the same first 44 words to exactly 52 words: leaf 0x80000008 occupies words 44...47 and leaf 0xD:1 occupies words 48...51. The extension changes no boot row and cannot be confused with the original stage-0 32/36/40-word layout, which the decoder still accepts for compatibility.
        """#)

        DocText(#"""
        Counts between recognized layouts are not version negotiation. A 45-word or 51-word input is malformed evidence because the decoder cannot know whether a producer omitted a row, inserted a row or moved the VMX capability words. Refusing the input is what prevents a well-meant extension from silently turning unrelated registers into address widths or optional-feature evidence.
        """#)

        DocText("Coverage gates every row").docHeading(1).tocID("coverage-gates")

        DocText(#"""
        CPUID rows are copied exactly because CPUID is non-faulting for leaves outside a processor's coverage. The snapshot itself then proves whether a row exists: word 0 is the maximum basic leaf, word 4 is the maximum extended leaf and word 12 is the maximum leaf-7 subleaf. Leaf 7:1 evidence is interpreted only when that subleaf maximum covers it; leaf 0x24 evidence is interpreted only when the maximum basic leaf covers it; address-width evidence is interpreted only when the extended maximum covers leaf 0x80000008. Nonzero bytes in an uncovered row are residue or aliased leaf data, never features.
        """#)

        DocText(#"""
        This distinction is essential for heterogeneous machines and older processors. A short or partial snapshot fails closed, but an exact snapshot also fails closed when the processor itself says a leaf does not exist. Neither case is mistaken for a newer architectural zero bit, and neither case is repaired by guessing from a neighboring leaf.
        """#)

        DocText("Stateful optional evidence stays exact").docHeading(1).tocID("stateful-optional-evidence")

        DocText(#"""
        APX, AMX, AVX-512 and AVX10 are not simple feature bits. Their instruction evidence and XSAVE state evidence are independent architectural facts: APX pairs its leaf-7:1 foundation bit with XSAVE component 19, lazy AMX pairs tile instructions and both tile-state components with XFD control, and the AVX10.2 publication closure combines versioned leaf-0x24 evidence, the extended AVX-512 instruction subsets and the wide-vector state image. Collapsing those facts into one boolean would let composition expose instructions whose register state the kernel cannot switch.
        """#)

        DocText(#"""
        The decoded target therefore carries the exact optional machine evidence beside the smaller optional-feature bit set. Simple machine-control capabilities such as LASS and FRED appear as summary bits because they have no XSAVE component closure. Stateful units remain in the exact evidence value, and the processor-set accumulator intersects that value across CPUs. A machine-wide answer exists only after the mandatory admission closure and address-width evidence also succeed; an empty or unsupported machine publishes no optional evidence at all.
        """#)

        DocText("Live reads and virtualization capability evidence").docHeading(1).tocID("live-reads")

        DocText(#"""
        The runtime reader fills the 52-word snapshot on the processor being described using caller-owned fixed storage. Its first rows follow the same probe order as tarboot, so one architectural contract connects firmware admission to kernel composition. The reader does not allocate, does not invent zero rows after a privileged-access failure and does not claim that a CPU is deficient when the storage contract itself is wrong.
        """#)

        DocText(#"""
        VMX admission needs more capability MSRs than the two boot-contract words can carry. Runtime evidence reads IA32_VMX_BASIC and selects the TRUE pin-based and primary-control capability MSRs when bit 55 enumerates them, falling back to the legacy forms otherwise. Secondary controls are read only when primary controls may activate them, and the EPT/VPID capability MSR is read only when the secondary-control chain implements VPID or EPT. Pairing that result with the target decode in one return value prevents composition from accidentally combining CPUID read on one processor with control MSRs read on another.
        """#)

        DocText("Ownership boundary").docHeading(1).tocID("ownership")

        DocText(#"""
        The architecture port owns row order, coverage gating, malformed-width diagnosis, exact intersection and the live probe primitives. It does not own CPU enumeration, duplicate APIC identity exclusion, XCR0 publication, CR4 or FRED/LASS control transitions, user-image admission or the decision to bring a deficient processor online. Those remain machine-composition obligations. Keeping the boundary exact is what lets a feature be used when present without turning hardware evidence into hidden policy.
        """#)
    }
}
