import DocKit

/// DocKit conversion of `UP-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-031 — The kernel digest of a train manifest and of RunningSystem is the BLAKE3 digest the…", path: "tarwin/decisions/up/up-031-the-kernel-digest-of-a-train-manifest-and-65221e1b")
enum DecisionUP031TheKernelDigestOfATrain65221E1B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel digest of a train manifest and of `RunningSystem` is the BLAKE3 digest the boot set's archive records for its `kernel` member (`kernelImageDigest(ofBootSet:)`, 32 bytes read from the member table). `PlatformTrainAuthority` reports it in `BootSetClaims.kernel` after authenticating the archive, and the installer and soft reboot refuse a train whose manifest names another kernel than its boot set carries (`bootSetMismatch`). A running kernel reads it from the boot set it was started from, the range at offset 80 of its boot information block (`runningSystem`), with the generated table digest of UP-030. A `TrainAuthority` that does not read archive members reports no kernel and the comparison is not made.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-002 put a kernel digest in the manifest without saying what it is a digest of, so a kernel had no value to compare and nothing held the manifest's value to the boot set installed beside it. The member digest is already verified against the kernel's bytes by boot-set authentication (§6.3), at install and at boot, so the value costs one bounded read instead of a second hash of the image, and it is the same for a train's two boot sets, which differ only in the slot their configuration names (TW-035). The manifest is signed by the train key, so the comparison guards a release against a mismatched pair rather than against an attacker; it is optional in the protocol so that existing conformers of `TrainAuthority` keep compiling.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2117, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
