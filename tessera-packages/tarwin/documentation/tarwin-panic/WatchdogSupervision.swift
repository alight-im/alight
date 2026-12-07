import DocKit

/// Conceptual architecture of Tarwin's two liveness defences of section 30.2:
/// hardware-watchdog servicing bound to scheduling evidence, and the soft and
/// hard lockup detectors with their linked-kernel entry contract.
@DocPage(title: "Tarwin watchdog and lockup supervision", path: "tarwin/panic/watchdog-supervision")
enum WatchdogSupervision {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Section 30.2 gives a kernel that stops making progress two independent defences. The first is the platform's hardware watchdog: the kernel services it, so a kernel that stops scheduling is reset by hardware the kernel cannot disable after death. The second is software: the lockup detectors flag a processor that has stopped scheduling or stopped taking interrupts, and a release image panics on the report, which is what leaves a panic record instead of a silent reset. This page covers how the two are supervised, why neither may collapse into the other and what the linked kernel's fixed entry contract requires of a composition. The proof discipline of the three watchdog drivers themselves is part of the panic architecture page.
        """#)

        DocText("Two defences that stand alone").docHeading(1).tocID("two-defences")

        DocText(#"""
        Lockup detection installs whether or not the machine has usable watchdog hardware. A machine whose watchdog is absent, owned by firmware or unable to count the policy timeout still panics on a lockup rather than running on unguarded; a machine with perfect watchdog hardware still runs the detectors, because only a lockup panic produces the record. `tarwin_watchdog_hardware_present` means usable hardware with an installed servicer, a narrower statement than the platform having watchdog hardware at all: hardware that cannot count the policy timeout can still carry a once-per-boot reset indication worth reading as boot evidence.
        """#)

        DocText(#"""
        The ordering between the two is a policy invariant, not a tuning choice. The watchdog timeout must exceed the hard-lockup interval, so a locked-up kernel panics and writes its record before hardware resets the machine without one. At least two service intervals must fit inside the timeout, so one late service does not reset a healthy kernel. The train's policy is a thirty-second timeout serviced every five seconds; `WatchdogPolicy`'s refusing initializer is what keeps a composition from arming a guard whose numbers contradict the detectors'.
        """#)

        DocText("Scheduling evidence, not time").docHeading(1).tocID("scheduling-evidence")

        DocText(#"""
        `WatchdogServicer` restarts the countdown only on evidence that the scheduler is making decisions. The evidence is the machine-wide count of completed scheduling decisions passed by the caller, not the clock: a timer interrupt keeps firing in a kernel that no longer schedules, and a service driven by time alone would feed the watchdog of a dead kernel forever. When the service interval is due and the dispatch count has not advanced since the last service, the hardware is deliberately not touched; if the freeze persists, the reset is the hardware's doing, exactly as section 30.2 rule 1 intends. A service answer is evidence for the caller, never a panic trigger in itself: no answer panics, because when service stops the hardware is what resets the machine.
        """#)

        DocText(#"""
        The same evidence rule governs the panic path. Once the kernel panics the watchdog is never fed again, so a panic sequence that hangs in storage or firmware is reset too. `tarwin_watchdog_extend` exists for exactly one gesture: the panic sequence gives the hardware a single last service as it starts, buying one full timeout for the record write, and only when the watchdog had been armed. After that gesture the servicer is closed to every caller.
        """#)

        DocText("Suspend and resume").docHeading(1).tocID("suspend-resume")

        DocText(#"""
        A sleeping machine is not a frozen kernel. The servicer stops the hardware watchdog for suspend through the platform's stop operation; hardware that cannot be stopped is evidence the composition must weigh before sleeping at all. Lockup detection is paused separately through `tarwin_watchdog_pause`, and `tarwin_watchdog_resume_detection` raises the detector's floor so the time spent suspended counts against no processor. A stall measured across a sleep would be a false positive manufactured by the power transition, and the floor is what makes that impossible rather than unlikely.
        """#)

        DocText("Lockup detection mechanics").docHeading(1).tocID("lockup-mechanics")

        DocText(#"""
        Each processor owns two heartbeats in its own cache-line-padded slot. The scheduler stamps one after every scheduling decision; the timer interrupt stamps the other. Stamping is one relaxed store to the processor's own line, so the hot path of a healthy kernel pays no shared-cache cost for being supervised. The soft-lockup check runs in a processor's own timer interrupt against its scheduling heartbeat, because interrupts still arrive in a soft lockup. The hard-lockup check runs against the interrupt heartbeat from NMI or pseudo-NMI context on the processor itself, and from the nearest monitored processor before it, whose timer still runs when this one's does not. The intervals are the specification's own: ten seconds without scheduling is a soft lockup, twenty seconds without interrupts a hard one.
        """#)

        DocText(#"""
        Not every quiet processor is a stalled one. Offline processors, processors idle without a tick, suspended time and debugger holds are all modes of the slot, not heartbeats that happen to be late: the detector's verdict for them is healthy because no scheduling obligation exists. On a release image a genuine stall is a panic with the lockup's cause, carrying the stalled processor, the observing processor and the measured stall. On a debug image the same evidence is logged once per stall through the platform's lockup-report operation and the kernel keeps running, so a kernel stopped under a debugger or a slow instrumented build is not reset; the once-per-stall stamp is what keeps a debug log from repeating the same episode every tick.
        """#)

        DocText("Hard-lockup interrupt attribution").docHeading(1).tocID("hard-attribution")

        DocText(#"""
        On real machines one interrupt entry can serve an architectural performance-counter overflow, a pseudo-NMI, a profiler and the panic-stop NMI. Attribution is therefore part of the composition contract rather than an assumption inside the detector. `tarwin_watchdog_hard_interrupt` is reached only after the architecture handler has excluded the panic-stop cause, and the entry then asks the platform whether the overflow is the watchdog source's heartbeat. An interrupt that belongs to a profiler or another owner runs no lockup check and stays available to its owner. One the watchdog owns is consumed even when the counter cannot be restarted for the next period: losing later heartbeats must never conceal a processor that is already stopped. Once the platform claims an interrupt for the watchdog, no other owner may consume it, and an impossible attribution answer is treated as the consumed-but-not-rearmed case because composition damage must fail towards supervision, not towards silence.
        """#)

        DocText(#"""
        The hard-lockup source is armed and disarmed on the processor itself, with interrupts masked, as part of CPU bring-up and teardown. A processor whose source cannot arm is not a failure of the installation: it keeps only its neighbour's timer observation, and the composition never claims NMI coverage it does not have. Disarm before offlining, before a power state that loses the source and before a debugger hold is what keeps those transitions from manufacturing hard-lockup evidence against a processor that was deliberately stopped. The source's event programming may remain as ownership evidence; its interrupt must not continue to fire.
        """#)

        DocText("The linked-kernel entry surface").docHeading(1).tocID("entry-surface")

        DocText(#"""
        Boot installs one supervision installation in pinned memory through `installWatchdogEntry`; `watchdogEntryBytesRequired` says how much the processor count needs, and the installation header, the servicer region, the detector's slots and the monitored-CPU bitmap are placed in that one storage. From then on the composition's call sites are fixed symbols rather than protocol witnesses: CPU hotplug through `tarwin_watchdog_cpu_online` and `tarwin_watchdog_cpu_offline`, idle transitions through `tarwin_watchdog_cpu_enter_idle` and `tarwin_watchdog_cpu_exit_idle`, the scheduler's heartbeat through `tarwin_watchdog_note_scheduled`, the timer path through `tarwin_watchdog_timer_interrupt` and the hard-interrupt path through `tarwin_watchdog_hard_interrupt`. The timer and hard-interrupt entries take the interrupted frame and hand it untouched to the panic capture, because the frame of a stopped processor is the most useful evidence the record can carry.
        """#)

        DocText(#"""
        The machine behind the entries is a small leaf-context boundary. The platform symbols report the maximum timeout (zero when no watchdog hardware exists), start, service and stop the hardware, take the once-per-boot reset indication, report a debug-image lockup and arm, disarm and attribute the hard-lockup source. Each must be callable with interrupts masked and must not block or allocate, because the call sites include NMI context and the panic neighbourhood. The reset indication is exactly once per boot and three-valued: yes, no or unknown, where unknown is semantically different from no. Losing that distinction would make the one reset with no panic record indistinguishable from an ordinary reboot, which is why the boot composition must preserve a known answer for recovery rather than treating absence of evidence as evidence of absence.
        """#)

        DocText(#"""
        Release-image lockup panics go directly into `tarwinPanic`; they do not pass through the debug report operation, because a release kernel that stops scheduling has already exhausted every lesser remedy. Conversely, nothing in the service path panics on a hardware refusal: a watchdog that refuses a service is hardware in the process of resetting the machine, and inventing a panic there would race the reset with a capture that may not finish. The composition of the two rules is deliberate. Where evidence can still be produced, supervision produces it; where it cannot, supervision stays out of the hardware's way.
        """#)
    }
}
