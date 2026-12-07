import DocKit

/// DocKit conversion of `PD-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-054 — An ACPI fan (PNP0C0B) is set as follows.", path: "tarwin/decisions/pd/pd-054-an-acpi-fan-pnp0c0b-is-set-as-follows-3f14f81b")
enum DecisionPD054AnAcpiFanPnp0c0bIsSet3F14F81B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An ACPI fan (`PNP0C0B`) is set as follows. With `_FSL` and fine-grained control (`_FIF`), the level is a percentage: the control value of the `_FPS` state naming the trip point reached if there is one, else `step/of` of full speed rounded up to the fan's step size; off is 0 and maximum 100. With `_FSL` and an `_FPS` curve only, the level is a state's control value: the state naming the trip point if there is one, else the state at `ceil(step × (states − 1) / of)` of the curve ordered by speed (by control value where a speed is unknown), never the slowest state once a trip point is reached; off is the slowest state and maximum the fastest. With no `_FSL`, the fan is switched through its node's power state (`on` for any request but off). The driver remembers the last request, applies it again on resume (and applies on resume what was asked while suspended), and on stop for any reason but removal sets maximum. `_FST` is read back after each set; a fan whose `_FST` fails reads as unknown and can still be set. At most 64 states and 64 devices per `_ALx` list are accepted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ACPI 6.4 11.3 defines the objects, not a policy for choosing a level; a trip point named in `_FPS` is firmware's own statement of the level for it and is used as it is. An ACPI 1.0 fan is on in D0 and off in D3 (11.3, power-resource fans), and device power transitions belong to the manager (DeviceKit.md 16), so the driver asks for the state and evaluates no `_PS0`/`_PS3` itself. A fan nobody is driving any more must not be left off under a hot processor. The bounds keep firmware from making the driver hold unbounded lists.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2505, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
