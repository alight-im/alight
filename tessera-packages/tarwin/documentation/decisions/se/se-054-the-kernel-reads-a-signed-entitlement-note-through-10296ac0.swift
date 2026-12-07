import DocKit

/// DocKit conversion of `SE-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-054 — The kernel reads a signed entitlement note through one table…", path: "tarwin/decisions/se/se-054-the-kernel-reads-a-signed-entitlement-note-through-10296ac0")
enum DecisionSE054TheKernelReadsASignedEntitlement10296AC0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel reads a signed entitlement note through one table, `kernelEntitlementTranslation` in `tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift`: the nine section 25.4 names, `tessera.thread.realtime` as a second spelling of `tessera.scheduling.realtime` (TW-025), `tessera.driver` at bit 8 (MM-068) and `tessera.network.raw` at bit 9 (EX-114, TW-029). The image's note 7 profile is an input: a note that names `tessera.network.raw` outside a system-profile image is refused whole (`notPermittedForProfile`), not read with the name dropped. Driver- and kernel-profile images are not system images for this rule. `tessera.driver` is not tied to a profile; the signer's authorized policy decides who carries it. The translation is a single merge of the canonical (sorted) array against the sorted table and allocates nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.4 says `.raw` "is granted only to system images" without saying what happens to another image that claims it, or which profiles count. Dropping the name would run an image with less authority than its signature states and hide a mis-signed image; refusing it is the fail-closed reading. Reading "system images" as profile `system` only is the narrowest reading. The spec gives `tessera.driver` no profile rule, so none is invented.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2391, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
