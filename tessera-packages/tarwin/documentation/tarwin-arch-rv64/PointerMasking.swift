import DocKit

/// Conceptual contract for rv64 pointer masking and the user-copy boundary.
@DocPage(title: "rv64 pointer masking", path: "tarwin/arch/rv64/pointer-masking")
enum TarwinArchRv64PointerMasking {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        RVA23 requires pointer-masking support in two halves: Ssnpm is the supervisor implementation capability, and Supm means the application execution environment gives user code a way to select at least PMLEN=0 and PMLEN=7. Tarwin therefore cannot treat the feature as a hardware bit that is either globally on or globally absent. The architecture package models the exact PMM encodings, the architectural ignore transformation and the exact supervisor publication/readback transaction.
        """#)

        DocText("Boot state and per-thread policy").docHeading(1).tocID("boot-state")

        DocText(#"""
        Every hart entry starts user execution with masking disabled. That is a secure initialization fact, not a refusal to implement Supm: firmware-owned `senvcfg` state is not trustworthy application policy. Once composition has selected a thread policy, it publishes the mode in `senvcfg.PMM` through the architecture primitive. The write preserves cache-maintenance, control-flow and unrelated environment fields, and exact readback decides whether the WARL implementation accepted the legal encoding. A thread whose ABI requires a mode that did not read back is refused rather than run with a different address interpretation.
        """#)

        DocText(#"""
        The privileged architecture says a PMM change takes effect immediately and does not require `sfence.vma`. That is true even though implementations may use the mask in address matching: the transformation is part of the effective-address calculation, not a page-table edit. Ordering of the hart-local write with the return-to-user edge remains scheduler composition. The architecture package supplies the exact CSR transaction and proof, not a hidden global mode.
        """#)

        DocText("Transformation before validation").docHeading(1).tocID("transformation")

        DocText(#"""
        User pointer masking applies to explicit accesses performed in U-mode. Tarwin's syscall copies are supervisor accesses with `sstatus.SUM`, so hardware does not automatically untag the user pointer for the kernel. The copy boundary therefore applies the architectural transformation itself before canonical user-span validation. For a virtual address the upper PMLEN bits become the sign extension of the first bit below them; for a physical or guest-physical address those bits become zero. These are different operations and are exposed as different functions.
        """#)

        DocText(#"""
        The ordering is security-critical. Validate-first would reject legitimate tagged user pointers; copy-first would let tag bits choose kernel-visible aliases. Transform-first makes a low-half user object resolve to its untagged low-half address and makes an input whose sign bit selects the upper half fail the ordinary user-range proof. Tarwin does not impose Linux's extra most-significant-bit tagging ABI, because Tarwin's low-half user model already rejects transformed upper-half aliases exactly.
        """#)

        DocText("Hypervisor and guest forms").docHeading(1).tocID("hypervisor")

        DocText(#"""
        The same two-bit encoding appears in several architectural positions with different meanings. `senvcfg.PMM` controls U/VU-mode execution, `henvcfg.PMM` controls VS-mode execution, and `hstatus.HUPMM` controls the behavior of HLV/HSV accesses performed as though in VU-mode. The package decodes each position explicitly. Bits in one position are never interpreted as evidence about another, and encoding 01 is malformed rather than a smaller mask.
        """#)

        DocText(#"""
        Tarwin does not enable supervisor-mode pointer masking for kernel execution. The optional Sspm extension is separate machine evidence, and kernel addresses participate in exact canonical-half, exception and page-table proofs that do not benefit from masking their own pointers. User masking does not require kernel masking because the kernel only performs the arithmetic transformation on user-supplied operands.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host behavioral tests cover the ratified worked examples, the difference between virtual and physical transformations, reserved PMM encoding refusal, field replacement without collateral CSR mutation, exact span-end validation, upper-half alias refusal and transformed addresses for both copyin and copyout word paths. Embedded evidence additionally requires CSR write/readback before a mode is trusted. A live user-mode probe remains valuable emulator evidence, but passing it is not what makes the arithmetic correct; the portable architecture behavior is already specified and tested independent of a particular implementation's WARL choices.
        """#)
    }
}
