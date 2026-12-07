import DocKit

/// DocKit conversion of `FZ-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-032 — The hardening target's policy input compares the security package with an independent…", path: "tarwin/decisions/fz/fz-032-the-hardening-target-s-policy-input-compares-the-341a4831")
enum DecisionFZ032TheHardeningTargetSPolicyInput341A4831 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `hardening` target's policy input compares the security package with an independent restatement of three exact rules: user-executable provenance and protection changes (section 7.4 with the mapping table of section 25.2), speculative-index masking, mitigation completeness, predictor-barrier and sibling scheduling decisions (section 25.8), and once-only stack-guard installation (section 25.2). The input carries every role, rights triplet and producer case rather than only valid examples; a mitigation model is arbitrary bits, including bits no train row uses; an entropy word's top bit denotes a failed draw and the next three words bound installation to three attempts. Because these policies are total scalar functions, the oracle compares the exact verdict and not merely invariant preservation; the only temporal behavior judged beyond the verdict is the guard store, which must happen once with the nonzero value whose low byte is zero and never after installation has closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 7.4, 25.2 and 25.8 give exact policy but no malformed-input shape, since CPU evidence, entropy failure and protection requests reach the kernel through several different paths. One packed input keeps mutation inside the policy space, while exact comparison is appropriate here because these are decision functions rather than parsers free to refuse anything doubtful. The low-byte-zero guard rule comes from the implementation's C-string overwrite behavior and is security-critical: guessing a guard or re-installing it would make stack protectors either useless or falsely trip live frames.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2710, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
