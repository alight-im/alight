import DocKit

/// DocKit conversion of `VM-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-009 — tvmm virtio-input exposes one serialized 136-byte configuration union whose static…", path: "tarwin/decisions/vm/vm-009-tvmm-virtio-input-exposes-one-serialized-136-byte-3f481580")
enum DecisionVM009TvmmVirtioInputExposesOneSerialized3F481580 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm virtio-input exposes one serialized 136-byte configuration union whose static content survives reset while its mutable selectors return to zero per input device instance. String bytes are not NUL-terminated, unsupported select/subsel pairs publish size zero with zeroed union bytes, and bitmap sizes trim only trailing zero bytes. Queue zero accepts only device-writable memory and fills a posted chain with complete 8-byte events, consuming a chain too small for one event with used length zero; the host input router drains only complete evdev update sequences that fit the writable capacity. Queue one accepts only driver-readable chains whose total length is a nonzero multiple of eight bytes, decodes the entire batch before an atomic host-status handoff, and uses length zero because the device writes no payload. In both directions a host-not-ready answer leaves the descriptor head unconsumed and is retried by the readiness continuation rather than a second guest kick.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Virtio 1.3 §5.8 fixes the wire records and configuration selectors but leaves batching, bitmap-size selection and starvation behavior to the device. Atomic update sequences follow the specification's requirement not to drop part of an input update. Trimming trailing zero bitmap bytes exposes exactly the meaningful configuration extent without inventing a fixed supported-code count. Whole-batch status acceptance is needed because a driver-to-device queue has no byte-count result with which partial consumption could be represented.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1207, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
