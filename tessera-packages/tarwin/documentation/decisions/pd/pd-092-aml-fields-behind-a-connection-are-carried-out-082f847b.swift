import DocKit

/// DocKit conversion of `PD-092` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-092 — AML fields behind a Connection are carried out through three host calls instead of being refused.", path: "tarwin/decisions/pd/pd-092-aml-fields-behind-a-connection-are-carried-out-082f847b")
enum DecisionPD092AmlFieldsBehindAConnectionAre082F847B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        AML fields behind a `Connection` are carried out through three host calls instead of being refused. A field of a `GeneralPurposeIo` region is the pins of its connection: its pin index is its bit offset from the `Connection` that precedes it (reserved gaps count), a field is at most 64 pins, and one without a connection is refused. A field of a `GenericSerialBus`, `SMBus`, `IPMI`, `PlatformRtMechanism` or `FFixedHW` region exchanges the two-way buffer: its size is ACPICA's for the space and access attribute (GenericSerialBus: 2 bytes of header plus 0 for quick, 1 for send/receive and byte, 2 for word and process call, 32 for block, the `AccessAs` length for the byte-count attributes; a field with no protocol attribute is refused), a stored buffer is copied into it (short ones padded with zeroes), anything stored that is not a buffer is a type error, and the value of the `Store` is the buffer after the transaction, so firmware reads the status the bus answered. The legacy attribute encoding in the top bits of the access type of `AccessField` is not interpreted, as in ACPICA. A connection given by name is read when the field is accessed. The host is handed the raw resource descriptor; `acpiConnection` decodes `GpioIo` and `I2cSerialBus`, other serial buses (SPI, UART) are left to a host that knows them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        ACPI 6.4 sections 5.5.2.4.5 and 5.5.2.4.6 define the fields; the spec is silent on buffer sizes for attributes without a fixed length and on whether a GPIO field's pin index counts bits or fields (ACPICA counts fields, Linux's handler and the ACPI text count bits). PD-013 keeps hardware behind a host that may refuse.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2588, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
