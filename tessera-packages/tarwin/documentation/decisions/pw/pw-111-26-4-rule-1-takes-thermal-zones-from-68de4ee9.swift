import DocKit

/// DocKit conversion of `PW-111` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-111 — §26.4 rule 1 takes thermal zones \"from firmware tables and from sensor drivers\" and…", path: "tarwin/decisions/pw/pw-111-26-4-rule-1-takes-thermal-zones-from-68de4ee9")
enum DecisionPW111264Rule1TakesThermal68DE4EE9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        §26.4 rule 1 takes thermal zones "from firmware tables and from sensor drivers" and rule 2 has processes see the thermal state; DeviceKit.md section 14.2 has the policy consume the `Thermal` family through the power service, and 16-libtessera.md has the service publish the power page. Neither says how a driver's zone and its samples reach the kernel or how the service learns the state. Four calls on the `Power` resource do it, bank `0x10610` of the private index (a bank of its own so that PW-110's numbers did not move): `Power.registerThermalZone(power, role, fair, serious, critical, staleAfter)` answers a zone identifier (role 0 a platform zone, 1 a skin zone; thresholds in signed millidegrees Celsius that fit 32 bits, strictly rising; the freshness window in Boot-clock nanoseconds, neither zero nor all ones, which is a firmware event channel's); `Power.recordThermalSample(power, zone, millidegrees)` records one sample, stamped by the kernel with the Boot clock read under the zone lock; `Power.removeThermalZone(power, zone)` ends the zone; `Power.thermalState(power)` answers the state in force. A zone is owned by the process that registered it: another holder of the resource is answered `NotFound` for it, and `KernelThermalSpace.processExited` removes a dead service's zones, after which the kernel has less input and, with none, is Critical (PW-010). The kernel's thermal poll calls `KernelThermalSpace.evaluate(now:)`, gives the answer to the cluster governors and the space keeps it; `Power.thermalState` reads that stored answer and never walks the zones. Its first word is the state (bits 0 to 7: 0 nominal, 1 fair, 2 serious, 3 critical), bit 8 set when every applicable zone had a fresh sample, the number of applicable zones without one in bits 16 to 31 and the number of applicable zones in bits 32 to 63; the second word is the Boot-clock time of the evaluation, zero before the first, when the state is Critical with bit 8 clear. Errors: `InvalidArgument` for a role, threshold order, window or temperature outside the above and for a zero zone; `NoMemory` when the zone table is full; `NotFound` for a zone that does not exist or is not the caller's; the handle is checked as in PW-110. Firmware zones are registered by the kernel itself through `KernelThermalSpace.withZones` under an owner that is no process's koid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel side (the zone registry, the evaluation, the governors) existed with firmware as its only source outside tests, and nothing gave the service the state it must publish. The sample time is the kernel's because a time the service states could make an old reading look fresh; read under the lock, two reports of one zone are recorded in the order of their times. The state the service reads is the one the governors were given, not a second evaluation at the time of the call: what is published is what is enforced, and the call costs the same with 16 zones as with 4,096 (measured). 32-bit millidegrees is what a devicetree trip states and bounds every later comparison.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        An evaluation at each `Power.thermalState` (rejected: a pass over every zone per call, and an answer the governors may not have yet). The service stating the sample time (rejected: freshness would be the reporter's claim). One owner for all service zones (rejected: a restarted service would inherit zones whose drivers it has not bound). Numbers in bank `0x10600` (rejected: the index sorts a bank by name, so `Power.revokeWakeLock` would have moved).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1895, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
