import DocKit

/// Conceptual documentation for monotonic job-policy replacement, inherited
/// ceilings and the enforcement consequences that follow a real tightening.
@DocPage(title: "Job policy lifecycle", path: "tarwin/task/job-policy-lifecycle")
enum JobPolicyLifecycleGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A Tarwin job policy is a ceiling, not a quota reservation and not a description of current use. `JobTable` enforces every live ancestor on each admission and charge, so the effective ceiling offered to a job is the conjunction of its whole ancestry. `Job.setPolicy` narrows that future offer monotonically: it can make memory, CPU, realtime, QoS, I/O, population, thread, handle or entitlement ceilings stricter and can turn kill-on-close protection on, but it cannot widen any axis or turn that protection back off.
        """#)

        DocText("Atomic monotonic replacement").docHeading(1).tocID("atomic-monotonic-replacement")

        DocText(#"""
        `tightenPolicy` validates the complete replacement against the job's current stored policy and every live ancestor before publishing it. The comparison uses the effective ancestry because tightening a root below a child's older stored record must not let that child continue offering the old wider ceiling to new grandchildren. Validation either accepts the whole replacement or leaves the old policy bit-for-bit intact; there is no order in which concurrent accounting can observe some axes tightened and others still loose.
        """#)

        DocText(#"""
        An unchanged replacement returns `unchanged`. A real replacement returns `tightened`, which is the signal for the composing object, scheduler, memory and I/O owners to republish the standing consequence for member processes. The table itself does not walk process membership: process identity and object lifetime are separate ownership domains, and scanning unrelated process populations inside the job table would violate the fixed-work ownership boundary.
        """#)

        DocText("Existing usage after tightening").docHeading(1).tocID("existing-usage-after-tightening")

        DocText(#"""
        Tightening is not retroactive proof that past usage fit inside the new ceiling. A job may already use more memory, realtime time or population than its replacement permits. The correct enforcement edge is fail-closed future admission: footprint growth, process creation, thread or handle creation beyond the narrowed per-process maximum, realtime acquisition and entitlement use are refused while the job remains outside the applicable ceiling. Existing memory is not discarded and existing processes are not killed merely because the ceiling moved.
        """#)

        DocText(#"""
        killOnClose is deliberately one-way in the core policy lattice. Replacing `false` with `true` tightens future object-close behavior, while replacing `true` with `false` would expose member processes after dependents may already have relied on the stronger lifetime rule. The close behavior itself remains an object-lifetime edge; the policy table only refuses the forbidden widening and records the accepted monotonic value.
        """#)

        DocText("Scale boundary").docHeading(1).tocID("scale-boundary")

        DocText(#"""
        Policy mutation is proportional to ancestry depth because ancestry is exactly the authority being validated. It does not scan descendants. Descendants with wider stored policies remain representable, but cannot offer those wider values to new children because creation validates the whole live ancestry. Enforcement cost therefore stays attached to the operation that changes policy or consumes a controlled resource rather than to total job-tree population.
        """#)
    }
}
