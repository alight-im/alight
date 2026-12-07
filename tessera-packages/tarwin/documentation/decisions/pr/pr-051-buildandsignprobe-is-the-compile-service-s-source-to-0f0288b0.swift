import DocKit

/// DocKit conversion of `PR-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-051 — buildAndSignProbe is the compile service's source-to-artifact entry point.", path: "tarwin/decisions/pr/pr-051-buildandsignprobe-is-the-compile-service-s-source-to-0f0288b0")
enum DecisionPR051BuildandsignprobeIsTheCompileServiceS0F0288B0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `buildAndSignProbe` is the compile service's source-to-artifact entry point. It compiles the source once to a module, verifies that module, compiles the same source to native code, links it, writes the verified terms as canonical TPVF evidence, binds that exact evidence prefix to every compile fact and the exact linked bytes, embeds evidence and text in the canonical ELF and invokes caller-supplied Ed25519/ML-DSA-65 device-key operations. It returns evidence, image, detached signature and verified bounds together; any evidence, binding, image or key-operation failure produces no partial success. Private keys remain behind signing operations and are never represented as bytes in the compiler.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires one service to verify, compile under the kernel target profile and sign the probe, but the pre-existing source builder stopped at unsigned linked text while the canonical artifact/signing pipeline accepted already-built bytes. Connecting the two removes the composition gap in which a service could sign text other than the text whose module was verified. Keeping cryptographic keys as operations preserves the secure-element/device-key boundary; the compiler pipeline's responsibility is exact evidence binding and fail-closed artifact assembly, not key custody.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 384, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
