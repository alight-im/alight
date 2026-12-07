import DocKit

/// DocKit conversion of `PR-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-060 — Live probe revocation trust uses a two-slot canonical-wire directory rather than…", path: "tarwin/decisions/pr/pr-060-live-probe-revocation-trust-uses-a-two-slot-b1661641")
enum DecisionPR060LiveProbeRevocationTrustUsesAB1661641 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Live probe revocation trust uses a two-slot canonical-wire directory rather than replacing PR-059's immutable view in place. The update path copies the authenticated member into the inactive fixed slot before validation, validates that exact copy, requires `revocationWireUpdatePermitted` against the currently published member, and publishes the slot atomically; each slot's open bit and reader count occupy one atomic word so a reader can enter only while open, and a writer closes then drains the inactive slot before rewriting it. Until a first train installs, trust lookups fail closed. `ProbeTrainVerificationTrust` joins this directory to pinned probe-role public key halves, the externally established device serial and secure-element/TPM locality, and derives the admission train from the installed revocation train; `copyProbeDeviceVerificationKeys` copies both public halves from the kernel keyring or zeroes both outputs.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 25.3 and 27.4 require train revocation and device-key probe verification but do not define how a live train update reaches concurrent attaches without allocation or mutable trust bytes. Copy-before-validation preserves the exact authenticated bytes being searched, while monotone-superset publication means a lookup racing an update can only become stricter. The single-word open/reader state closes the stale-reader race that separate open and count atomics would leave, without making attach verification scan update history. Tests: `TrainTrustTests` cover initial fail-closed state, canonical/monotone/malformed/oversize updates, exact key and image revocations, end-to-end signed-probe admission and keyring extraction; benchmark `liveTrainPublicationCostDoesNotGrowWithPublicationHistory`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3033, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
