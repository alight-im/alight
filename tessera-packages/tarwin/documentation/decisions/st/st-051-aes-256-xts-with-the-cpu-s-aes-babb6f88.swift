import DocKit

/// DocKit conversion of `ST-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-051 — AES-256-XTS with the CPU's AES instructions is TrfsCpuAesXtsCipher in its own module…", path: "tarwin/decisions/st/st-051-aes-256-xts-with-the-cpu-s-aes-babb6f88")
enum DecisionST051Aes256XtsWithTheCpuBABB6F88 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AES-256-XTS with the CPU's AES instructions is `TrfsCpuAesXtsCipher` in its own module `TRFSCpuAes`, over assembly routines in `TRFSAesAsm` (AES-NI, FEAT_AES, Zkne with Zknd). `XtsCipher` has a whole-unit requirement `unit(from:to:tweak:decrypt:)` with a per-block default, and `XtsSector` calls it. The cipher takes a `TrfsVectorBracket` and enters it around every routine; rv64 uses integer registers only. x64 and aarch64 detect the instructions from the processor (CPUID leaf 1 ECX bit 25, `ID_AA64ISAR0_EL1` AES field); rv64 takes the answer from the port, which reads the ISA string. The initializer returns nil without the instructions and the composition then uses the portable `TrfsAes256XtsCipher`. Key schedules are expanded with the instructions too (SubWord through the CPU, the inverse schedule through its InvMixColumns instruction). The routines erase every register and stack slot that held key, tweak or data before returning.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20.3 item 2 requires the CPU's AES instructions but does not say how the cipher reaches vector registers, which section 8.1 rule 2 and section 12.10 allow only inside the scheduler's bracket; making the bracket a parameter keeps the file system free of a scheduler dependency and makes a missing bracket a compile error. Swift has no intrinsics for these instructions in the kernel profile, so they are assembly behind a C-symbol boundary, and a separate module keeps packages that compile the `TRFS` sources alone linkable. The whole-unit call lets the routine interleave four blocks and keep the tweak in registers; measured on the host, a 4096-byte sector costs about 3 microseconds against about 1 millisecond for the portable cipher in the same debug build. rv64 has no unprivileged way to ask for Zkne and Zknd. A processor without the instructions keeps a correct kernel cipher, since inline encryption with raw keys is forbidden (section 20.3 item 3).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1658, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
