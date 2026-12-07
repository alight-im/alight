import DocKit

/// DocKit conversion of `AH-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-058 — The hosted machine's firmware tables (sections 5.2, 6.6, 19.1; FirmwareTree.swift) are…", path: "tarwin/decisions/ah/ah-058-the-hosted-machine-s-firmware-tables-sections-5-9e03ed74")
enum DecisionAH058TheHostedMachineSFirmwareTables9E03ED74 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The hosted machine's firmware tables (sections 5.2, 6.6, 19.1; `FirmwareTree.swift`) are a flattened device tree, format version 17, that `HostedMachine.firmwareTree` writes from what was installed on the machine (CPUs, idle tables, clusters and operating points, thermal zones, the counter's advertised frequency) and a `HostedFirmwareDescription` of the board (model, chassis, memory, reserved ranges, devices, console, entropy seed), so a test reads the same machine from firmware that it then runs on. It uses the bindings arm64 firmware uses, since those are the ones the kernel's readers know: `/cpus/cpu@N` with `reg` the CPU's index, `/cpus/idle-states` with `entry-method = "psci"` and `arm,idle-state` nodes, `operating-points-v2` tables with `opp-shared`, `capacity-dmips-mhz`, `/cpus/cpu-map`, `/thermal-zones`, `/reserved-memory`, a `simple-bus` `/soc` with an empty `ranges`, and three-cell interrupt specifiers (kind, line, trigger) toward a controller that is compatible with `tessera,hosted-interrupt-controller` and `arm,gic-v3` and has no registers, because the hosted controller has none. A CPU's first idle state is not a node when it is the architectural wait, which the binding implies; any other first state is. Equal states are one node whichever CPUs list them, and the suspend parameter is the node's ordinal with bit 16 set when context is lost. Latencies are microseconds rounded up, so the tree never understates one. The tree carries only the capacity of a cluster's fastest point: `capacity-dmips-mhz` is that capacity per hertz, scaled so the densest cluster reads 2^20, which keeps the proportions between clusters. `cpu-map` is written only when every CPU is in a cluster; a core with several hardware threads has `thread` children. The memory reservation block is empty and reservations are `no-map` children of `/reserved-memory`. There is no tree (nil) for a board that cannot be stated exactly: no memory, ranges that overlap, a reserved range outside memory, a device on a line the machine does not have, a name the format does not allow, a console that is absent or disabled, or a value that does not fit its cell. Writing reads the machine and changes nothing, and the same machine and board give the same bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2066, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
