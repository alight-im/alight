import DocKit

/// DocKit conversion of `LD-117` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-117 — Complete execution admission reports the cause of a refusal…", path: "tarwin/decisions/ld/ld-117-complete-execution-admission-reports-the-cause-of-a-f7ff3297")
enum DecisionLD117CompleteExecutionAdmissionReportsTheCauseF7FF3297 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Complete execution admission reports the cause of a refusal (`nativeImageExecutionAdmission`), and judges the signature before every other section 7.2 check: train expiry (`TIR-RT-0400`), train mismatch (`TIR-RT-0402`), CPU features (`TVISA-RT-0004`) and `svec` (`TVISA-RT-0002`) are reported only from notes that have already authenticated. An untrusted root, a revoked build identifier or certificate, an expired certificate, a failing signature, and a signer class the installation does not accept for the image's profile are all `TIR-RT-0401`. Malformed images, malformed or undersized caller evidence, and an entitlement claim outside the signer's policy carry no runtime report. The image-or-nil entry point is the same code path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.2 names the reports but not their precedence. Reporting a train or target cause from an unauthenticated note would let an altered image choose which report the kernel raises; signature-first is the order the section lists and the only one in which every reported cause is true of signed content. The admitted set is unchanged, and a refusal still stops at its first failed check. Deciding workspace sufficiency from the chain's exact sizes before judging evidence keeps a short caller buffer from being reported as a bad signature.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1637, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
