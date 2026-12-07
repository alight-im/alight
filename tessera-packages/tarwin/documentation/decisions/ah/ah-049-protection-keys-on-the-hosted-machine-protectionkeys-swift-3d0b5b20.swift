import DocKit

/// DocKit conversion of `AH-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-049 — Protection keys on the hosted machine (ProtectionKeys.swift; sections 25.2 and 25.2.1…", path: "tarwin/decisions/ah/ah-049-protection-keys-on-the-hosted-machine-protectionkeys-swift-3d0b5b20")
enum DecisionAH049ProtectionKeysOnTheHostedMachine3D0B5B20 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Protection keys on the hosted machine (`ProtectionKeys.swift`; sections 25.2 and 25.2.1: "with FEAT_S1POE permission overlays where present", "with PKS where present"). A machine has none until `installProtectionKeys(count:)` gives it 2 to 16, once; each CPU then has a register of two bits a key (read-write, read-only, no access) that only it loads and only it obeys. `HostedKeyedMemory` is pages under one key with two host views: `base`, always read-only, and a writable one that only `store` uses after it has checked the calling CPU's register. A refused access returns false, is counted and is kept as the CPU's last key fault rather than raised as an exception. The register is every-key-open when a CPU comes online and after an idle state that loses context. A load that restricts key zero, or a key the machine does not have, is refused and changes nothing. Loading the register needs no masked interrupts, unlike opening the alias (AH-025): the hardware has no such condition, and `HostedProtectionKey.writesOpen` is what a handler reads to prove the writer masked. `HostedProtectionKey` matches `ProtectionKeyHardware` in tarwin-security member for member.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The host this runs on has no user protection keys to borrow (and macOS has none at all), and changing the host protection of the pages on every open would cost in proportion to the memory under the key and would open them to every host thread, so the per-CPU scope, which is the property a key has and an `mprotect` has not, is kept exact by checking the register in `store`, at a cost that does not depend on the memory or the machine (benchmark `testGatedKeyWriteDoesNotGrowWithKeyedMemoryOrMachineSize`); the read-only view still makes a stray store a host fault. Every-key-open is the reset value of IA32_PKRS, and it is the dangerous default: a kernel that forgets the register on a secondary CPU or on the way out of a power-down state leaves protected data writable there, which a test can now see. A kernel that closed key zero would fault on its next access to its own stack, which the hosted machine cannot stage, so the load is refused instead. A fault is returned rather than delivered because the kernel's answer to it is a panic (section 25.2), which the caller composes with `takeException` as it does for the other hosted faults
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2057, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
