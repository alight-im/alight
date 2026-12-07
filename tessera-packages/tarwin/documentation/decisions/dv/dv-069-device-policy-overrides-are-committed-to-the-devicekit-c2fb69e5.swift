import DocKit

/// DocKit conversion of `DV-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-069 — Device-policy overrides are committed to the DeviceKit registry as one complete…", path: "tarwin/decisions/dv/dv-069-device-policy-overrides-are-committed-to-the-devicekit-c2fb69e5")
enum DecisionDV069DevicePolicyOverridesAreCommittedToC2FB69E5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-policy overrides are committed to the DeviceKit registry as one complete per-node replacement carrying their exact origin (`certifiedDevicePolicy` or `developerModeUser`). A set holds at most sixteen entries, pin/exclude package and driver identities are nonempty and at most 128 UTF-8 bytes each, exact duplicates and multiple pins are malformed, and a pin cannot coexist with an exclusion of the same driver. An empty replacement clears the active record; byte-identical replay is an idempotent no-op. During matching a pin is an exact binding rather than a preference: if the pinned driver is absent, excluded or non-matching, no other candidate may silently take the node. Every committed change, including clearing, emits one typed category-`match` `matchOverrideChange` event with both policies. The active record is keyed by boot node and is dropped when the node physically leaves the registry; persistent cross-boot or stable-identity policy belongs to the external device-policy store, which reinstalls it for replacement nodes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §6.5 requires pin, exclude and prefer-generic overrides to be recorded in the registry and logged, but does not define mutation, persistence or conflict semantics. Complete atomic replacement prevents a partially applied policy from being matched, while carrying the origin makes certified and developer policy auditable instead of anonymous. Small fixed bounds keep registry memory proportional to live devices rather than policy input size or hot-plug history, in line with Tarwin's scale rule. Dropping the record with physical removal avoids unbounded stale-node accumulation; stable persistence is the policy owner's existing responsibility because the registry node identifier itself is boot-local. Treating a pin as exact rather than a preference prevents a policy refusal or missing driver from becoming silent authority for a different driver. Logging both the old and new bounded sets makes clearing as visible as installation without depending on transport text.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1177, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
