import DocKit

/// DocKit conversion of `PR-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-059 — Probe verification trust is composed directly over validated canonical train revocation…", path: "tarwin/decisions/pr/pr-059-probe-verification-trust-is-composed-directly-over-4f56d00c")
enum DecisionPR059ProbeVerificationTrustIsComposedDirectly4F56D00C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Probe verification trust is composed directly over validated canonical train revocation bytes: the adapter borrows pinned device public-key halves, external secure-element/TPM this-device evidence and the exact device-key certificate serial, binary-searches build identifiers in the `RevocationWireList`, and checks the serial in the device signer namespace. It never parses revocations into a heap representation and never derives provenance or revocation from bytes in the signed probe.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.3 requires train revocation and section 27.4 device-key probe authentication, but neither defines how probe verification reaches those facts without allocation. Keeping the canonical wire as the lookup representation makes verification cost logarithmic in the current train's entries and independent of probe history, while externally supplied provenance preserves the rule that signatures and certificates are evidence, not self-authenticating policy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2996, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
