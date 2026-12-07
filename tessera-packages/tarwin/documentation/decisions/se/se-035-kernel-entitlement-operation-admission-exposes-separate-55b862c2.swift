import DocKit

/// DocKit conversion of `SE-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-035 — Kernel entitlement operation admission exposes separate exact decision functions for…", path: "tarwin/decisions/se/se-035-kernel-entitlement-operation-admission-exposes-separate-55b862c2")
enum DecisionSE035KernelEntitlementOperationAdmissionExposesSeparate55B862C2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel entitlement operation admission exposes separate exact decision functions for Deadline scheduling, virtual-machine creation and the extended memory-footprint limit. Virtual-machine creation admits either the effective `tessera.hypervisor` grant or object-layer evidence that the presented handle is the exact live Hypervisor resource; the resource does not widen the process mask. Deadline and extended-limit admission have no resource substitute.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §§12.3, 13.10, 23.1 and 25.4 assign the governed operations and the signed-image/job-ceiling intersection but do not name the portable decision boundary. Operation-specific functions keep one bit test from being reused for another object, while making the hypervisor resource an explicit second input preserves its capability nature instead of turning service identity or a process-wide flag into ambient authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1555, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
