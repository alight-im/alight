import DocKit

/// DocKit conversion of `LT-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-061 — The stream enumeration record is DeviceInfo; the System.info device topic is…", path: "tarwin/decisions/lt/lt-061-the-stream-enumeration-record-is-deviceinfo-the-system-2865a908")
enum DecisionLT061TheStreamEnumerationRecordIsDeviceinfo2865A908 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The stream enumeration record is `DeviceInfo`; the System.info device topic is `DeviceInfoTopic`, the name section 20.3 gives it. `Device.list`'s output is decoded by `DeviceInfoList` in place: initialization validates the vector count's bound, iteration validates and decodes each variable record once as it is reached, and reaching the end validates exact length while name, vendor and capabilities borrow the caller's buffer. `SensorKind` carries the seventeen version-1 sensor kinds, but `DeviceInfo.subKind` remains the contract's raw `UInt32`, so a sensor subtype added by a newer train stays visible to an older library. Unknown device-class enumerants, invalid UTF-8 strings, truncation and trailing bytes are malformed wire; unknown flag bits are preserved in `DeviceInfoFlags` because flags are append-only. The diagnostic record's rename to `DeviceInfoTopic` is a conformance correction of the previously wrong Swift type name, not a second spelling.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.2 names the stream record `DeviceInfo` while section 20.3 names the diagnostic record `DeviceInfoTopic`; one module cannot give both records the unqualified name `DeviceInfo`. Section 2.5 makes flags append-only and keeps the raw subtype field forward-compatible, but does not say how a variable vector appears in the no-allocation Swift profile. A throwing sequential borrowing walk decodes every record exactly once, with no arrays or copies and no validation pass over records a caller did not consume; the cost stays linear in the records walked and is measured by the `DeviceInfo vector parse` benchmark at 16 and 1024 records. `DeviceInfoWireTests` uses an independent encoder to cover every field, empty listings, truncation at every byte, malformed enumerants and UTF-8, lying counts, trailing bytes and future sensor subtypes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2843, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
