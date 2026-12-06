import DocKit

/// Conceptual guide to train-specific kernel command-option admission.
@DocPage(title: "tarboot kernel command options", path: "tarwin/tarboot/kernel-command-options")
enum TarbootBootCommandOptionsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Kernel command options are authenticated boot policy, not a convenience channel for firmware or an operator. A bit reaches the boot information block only when the canonical boot-set configuration requests it, the kernel image's signature allows it, and the bit is assigned by the kernel's own train. tarboot is the producer-side boundary for those rules; the kernel independently decodes the finished handoff and refuses words that no conforming chain could have produced.
        """#)

        DocText("Train assignment, not translation").docHeading(1).tocID("train-assignment")

        DocText(#"""
        Train 26.11.1 assigns bits 0 through 4: suppress boot splash, suppress early console, keep early console, verbose bootstrap log and extended startup checks. Every higher bit is invalid rather than reserved for local invention. The assignment belongs to the kernel being booted. At a soft reboot the next boot set carries the next kernel's authenticated bitset, so there is never a cross-train translation table in tarboot.
        """#)

        DocText(#"""
        `tarwin-image/bootopts` is the kernel-side definition. tarboot cannot import that package without forming a package cycle, so `bootCommandOptionAssignmentMask` and the debug-only mask deliberately mirror it. The mirror is exact product behavior: if either side changes without the other, the handoff can be admitted by one component and refused by the other only through corruption or an incomplete update.
        """#)

        DocText("Allowance is not sufficient").docHeading(1).tocID("allowance-not-sufficient")

        DocText(#"""
        Release and user-platform signing keys may sign either a production image or a debug image. Their allowance mask therefore covers every assigned option, but that mask alone does not prove that a disclosure-bearing option is consistent with the security state of the same authenticated configuration. Keeping the early console and verbose bootstrap logging expose kernel internals; decision BO-095 makes those two bits valid only when the configuration also carries the authenticated `debug` flag.
        """#)

        DocText(#"""
        tarboot checks that relation after archive, member and configuration authentication and before rollback admission, measurement, placement or installation. A configuration that requests bit 2 or 3 without the debug-image flag is not silently masked. Masking would make a corrupted signed bitset appear valid and would hide exactly the discrepancy the handoff is supposed to expose. The boot set is refused with `.debugOnlyKernelOptionsOnNonDebugImage` and the attempt already recorded for the selected slot is consumed by that terminal refusal.
        """#)

        DocText(#"""
        Suppressing the early console is not debug-only. On a debug machine it selects serial-only early output rather than exposing more detail, and on a production image it has no early console to remove. Extended startup checks also remain valid outside debug images because they strengthen existing kernel self-checks rather than disclosing kernel internals.
        """#)

        DocText("Independent kernel proof").docHeading(1).tocID("independent-kernel-proof")

        DocText(#"""
        The kernel does not trust tarboot's private reasoning. It decodes the finished TBIB word against the assignment of its own train and the security-state bit carried by the same block. An unassigned bit, or a debug-only bit without the debug-image state, invalidates the handoff. This is deliberate defense in depth: tarboot refuses early so bad boot authority has no measurement or installation effect, while the kernel's independent check prevents a foreign or corrupted loader path from manufacturing the same state.
        """#)

        DocText("Producer parity").docHeading(1).tocID("producer-parity")

        DocText(#"""
        The complete boot-set packer applies the same train relation before it writes an archive, in both the in-memory and streaming file-backed paths. This does not replace boot-time authentication: packing is a build-time convenience and the signer may be chosen later. It prevents the tools from minting a complete artifact whose own loader must necessarily refuse it, while unknown payload members outside the fixed inventory remain signed payload rather than policy input.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing")

        DocText(#"""
        Unit tests should pin the exact bit numbers and masks because these values are a cross-package contract. Composition tests should use authenticated archive fixtures: one non-debug configuration requesting bit 2 or 3 must produce the exact typed refusal before measurement, while a debug configuration requesting the same bits must admit. Producer tests should cover both packing implementations and prove no output file is created for inconsistent file-backed input. Tests should also prove that suppress-only and self-check options remain valid without the debug flag. No test should infer validity from the signer allowance alone.
        """#)
    }
}
