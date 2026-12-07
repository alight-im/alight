import DocKit

/// DocKit conversion of `DV-138` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-138 — ACPI _DSD device properties enter the section 19.1 inventory as typed values: integers…", path: "tarwin/decisions/dv/dv-138-acpi-dsd-device-properties-enter-the-section-19-72f9cd8d")
enum DecisionDV138AcpiDsdDevicePropertiesEnterThe72F9CD8D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        ACPI `_DSD` device properties enter the section 19.1 inventory as typed values: integers, strings, buffers, nested packages and namespace references, preserving key bytes and order. The result object is read as the specification's alternating UUID-buffer/data-package pairs; only the Device Properties UUID is decoded here, other well-formed UUIDs are ignored for the subsystem that owns them, and a malformed outer shape, odd key/value list, empty or duplicate key, unresolvable reference or nesting past the interpreter's depth limit faults the device description.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 19.1 requires the firmware-described device registry to carry the evidence drivers match on, and ACPI's `_DSD` is the namespace's typed-property mechanism. Treating unknown UUIDs as fatal would make standard hierarchical data unusable, while treating malformed property data as absent would let a driver bind on a partial description; ignoring the unknown and failing the malformed closed are the exact separation. References stay namespace references rather than being dereferenced because a reference is itself a property value in ACPI's model. `AcpiDeviceTests` covers exact scalar, nested, reference and ignored-UUID decoding plus malformed-input faulting against AML compiled by ACPICA.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2915, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
