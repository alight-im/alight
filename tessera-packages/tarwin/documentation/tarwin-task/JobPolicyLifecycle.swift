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

        DocText(#"""
        Normalized zero has different meanings on different axes. A maximum-process count of zero is a real ceiling: the job object may exist, but process admission is always refused. Zero thread or handle width cannot represent a usable process in normalized policy because the public encoding uses zero there to select default width; the core lattice stores only the resolved nonzero width.
        """#)

        DocText("Version-one wire normalization").docHeading(1).tocID("version-one-wire-normalization")

        DocText(#"""
        `JobPolicyWire` is the canonical boundary decoder for the fixed 64-byte LibTessera policy input. It rejects short input, nonzero reserved space, unknown denial bits and counts or QoS classes outside the representable domain before any job mutation is considered. Its exact layout pairs maximum processes with maximum threads in the first word, maximum handles with a zero reserved word in the second, then memory, CPU share paired with QoS, denial flags and three zero reserved words.
        """#)

        DocText(#"""
        Normalization is owner-relative rather than global. A create request resolves zero thread or handle width to the system default lowered to the parent ceiling; `Job.setPolicy` resolves the same zero to the job's current width. Zero memory or CPU share inherits the exact offered policy on both edges, while zero maximum processes remains a strict prohibition. Axes missing from the public record — jetsam band, hard CPU limit and window, I/O ceiling, entitlement ceiling, kill-on-close and realtime ceiling — are inherited unchanged, so a version-one replacement cannot silently loosen internal authority it cannot even name.
        """#)

        DocText(#"""
        CPU share is represented in the normalized lattice as a positive relative weight alongside the hard windowed CPU limit. The two mechanisms answer different questions: share orders runnable members of the same scheduling domain, while the limit is execution-accounting authority over a measuring window. A child may lower its share but may not exceed its parent's; because public zero is inheritance, normalized zero is malformed rather than a scheduler weight.
        """#)

        DocText("Denials are additive authority withdrawal").docHeading(1).tocID("denials-are-additive-authority-withdrawal")

        DocText(#"""
        Launch, network and JIT denials do not behave like numeric ceilings. A lower integer is not a stricter policy because each bit is an independent prohibition. The correct lattice rule is therefore inverse to the ceiling rule: every denial already present in the effective ancestry must remain set, while a child or a later replacement may add bits. `inheritedDenials` is the union of the live ancestry, not the value of the nearest stored record. Unknown denial bits and out-of-domain QoS or jetsam values are malformed policies rather than loose implementation preferences. I/O remains an internal rank whose above-scale loose values are clamped by the block-QoS owner.
        """#)

        DocText(#"""
        Launch denial is enforced inside `addProcess`, in the same atomic admission edge as population and footprint validation. A composing launcher cannot validate those two ordinary ceilings and accidentally attach a process while forgetting the prohibition. Network and JIT denials instead filter effective entitlement authority after the stored ceiling has admitted the request; the entitlement bit layout remains owned by tarwin-object, so the job table exposes the exact filtering edge without duplicating that encoding authority.
        """#)

        DocText("Job information is derived fixed-slot truth").docHeading(1).tocID("job-information-is-derived-fixed-slot-truth")

        DocText(#"""
        The object-information snapshot is not a parallel object-registry copy. `JobTable` maintains direct process membership when a process attaches or detaches and direct child-job membership when a child links or unlinks, so `JobInfo.processCount` and `childJobCount` are exact fixed-slot facts rather than subtree scans. Resident bytes and CPU nanoseconds remain recursive accounting values because the job owns resource use beneath it. State is derived when read: active while no inherited terminal bit exists, killing while terminal standing still has recursive process population, and dead as soon as that population reaches zero even if empty child-job objects or exact-once death publications are still draining.
        """#)

        DocText(#"""
        Resident bytes include kernel memory owned by objects as well as process footprint, because both consume the same job memory ceiling. The table keeps one combined recursive total for enforcement and reporting plus a kind-specific recursive kernel-memory total for release validation. Process shrink and teardown validate the derived process-footprint kind and therefore subtract only process footprint; an object charge remains resident after its creator dies and is debited only by the object owner's exact destruction edge. A terminal job cannot gain new object memory, but terminal teardown can always release memory it already owns.

        The same distinction governs handles. Closing a handle already owned by a dying process is teardown and remains possible through the close edge, but duplicating a handle creates new object authority and is admission. Terminal standing therefore refuses duplication exactly as it refuses new process, job, thread, realtime or handle-slot admission, even while death publications and resource release are still draining.
        """#)

        DocText("Cumulative CPU accounting").docHeading(1).tocID("cumulative-cpu-accounting")

        DocText(#"""
        The windowed CPU accumulator is throttle evidence and rolls when its measuring window ends. It is not the job's user-visible CPU time. CPU execution is therefore a two-edge reservation protocol. `admitCPU` validates the whole live ancestry before dispatch and reserves budget in every ancestor without changing either visible CPU time or windowed consumption. Because reservations occupy the remaining ceiling immediately, simultaneous CPUs cannot each admit the same final slice of a job window. `settleCPU` consumes the noncopyable admission at the exact execution boundary, releases the full reservation and records only measured consumption in both the throttle window and monotonic CPU total; `cancelCPUAdmission` releases budget for execution that never began. Refusal before mutation is atomic across the ancestry, so one limit, busy window or overflow cannot publish a partially reserved tree.
        """#)

        DocText(#"""
        A reservation carries `validUntil`, the nearest saturated end of an ancestor window. The scheduler must split execution at that instant and admit the next interval separately rather than letting one ticket span a window boundary. If a window's nominal end passes while earlier reservations remain in flight, that window is closing: old tickets may settle exactly into it, but new admissions report `windowBusy` until the outstanding reservations drain. This avoids stretching wall-clock windows indefinitely without misattributing consumption that genuinely began before the boundary. An expired window with no reservations rolls normally at the next admission.
        """#)

        DocText(#"""
        Every settled charge is applied to the owning job and every ancestor exactly once, remains intact across window rollover and is exposed through `cpuTime(of:)` for the object-information owner. The unused part of a reservation never inflates either accumulator, and a zero-length settlement is exact for a thread descheduled before it ran. Charging is validated along the whole ancestry before any counter mutates, so an overflow at any level refuses the complete edge rather than publishing a wrapped or partially charged tree. The direct `consumeCPU` edge remains a compatibility composition for callers whose admission and measurement boundary are already the same serialized instant.
        """#)

        DocText(#"""
        Terminal standing does not erase this account. A condemned thread can still consume CPU while reaching its safe point, and that consumption belongs to the job ancestry that admitted it. The cumulative value is accounting evidence, not authority to run: admission to future execution remains controlled by terminal, freeze and throttling state.
        """#)

        DocText("Scale boundary").docHeading(1).tocID("scale-boundary")

        DocText(#"""
        Policy mutation, job-information production, denial evaluation and kernel-memory accounting are proportional to ancestry depth because ancestry is exactly the authority being validated. They do not scan descendants or spare table capacity; the scale evidence includes a 1,024-deep chain. Descendants with wider stored policies remain representable, but cannot offer those wider values to new children because creation validates the whole live ancestry. Enforcement cost therefore stays attached to the operation that changes policy or consumes a controlled resource rather than to total job-tree population.
        """#)
    }
}
