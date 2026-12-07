import DocKit

/// DocKit conversion of `PR-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-024 — Verification artifacts used by the compile/sign pipeline carry a 32-byte SHA-256…", path: "tarwin/decisions/pr/pr-024-verification-artifacts-used-by-the-compile-sign-pipeline-8467a15b")
enum DecisionPR024VerificationArtifactsUsedByTheCompile8467A15B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Verification artifacts used by the compile/sign pipeline carry a 32-byte SHA-256 compile-input binding after the canonical unbound TPVF term prefix. The digest covers a domain-separated preimage containing the exact canonical evidence prefix, hook family and identifier, architecture, train, hardening word, ordered map shapes, native-code length and entry offset, and every native code byte. The public artifact pipeline copies artifact and code input once, recomputes this binding over those exact bytes, and treats absence or mismatch as fatal before ELF emission, output publication or either private-key operation; the former in-memory unbound compile/sign state machine is module-internal.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires the compile service to compile the verified module, not merely to sign unrelated bytes next to a successful verification. PR-019 made malformed evidence invalid but left no cryptographic connection between the verified postorder DAG and the machine-code input, so an internal composition error or unstable accessor could pair one verified artifact with different native code. A binding inside the compiler-produced artifact is not authority and does not prove correct compilation; it is the exact consistency evidence the service can check before signing, while re-analysis remains mandatory and the final hybrid image signature remains the kernel-facing authentication. SHA-256 uses Tarwin's existing constant-shape kernel implementation and avoids adding another artifact format dependency.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 355, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
