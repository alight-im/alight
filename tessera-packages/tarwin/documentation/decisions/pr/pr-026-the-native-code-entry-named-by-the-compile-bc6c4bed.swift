import DocKit

/// DocKit conversion of `PR-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-026 — The native code entry named by the compile input must begin with the target…", path: "tarwin/decisions/pr/pr-026-the-native-code-entry-named-by-the-compile-bc6c4bed")
enum DecisionPR026TheNativeCodeEntryNamedByBC6C4BED {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The native code entry named by the compile input must begin with the target architecture's forward-edge landing pad before verified ELF emission: ENDBR64 on x64, BTI c/PACIASP/PACIBSP at a four-byte-aligned entry on AArch64, and a four-byte-aligned Zicfilp LPAD with Tarwin's exported-entry label zero on rv64. The low-level ELF emitter remains a container primitive; the verified compile pipeline rejects a missing, wrong, unaligned or truncated entry pad before writing image bytes or invoking a signing key.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires compilation under the kernel code model and hardening, while section 25.2 makes forward-edge control-flow integrity mandatory on every target. A correct manifest word alone cannot show that the machine-code bytes paired with the verification artifact actually implement that model. Validating the exact entry pad is not a complete compiler-correctness proof, but it closes the otherwise unchecked first indirect control-flow target without rejecting valid leaf-function code; deeper return-authentication and instruction selection proofs remain compiler/backend evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 357, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
