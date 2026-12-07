import DocKit

/// DocKit conversion of `DV-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-060 — CameraSensor and ImageSignalProcessor endpoints have exactly the camera service as…", path: "tarwin/decisions/dv/dv-060-camerasensor-and-imagesignalprocessor-endpoints-have-b246754c")
enum DecisionDV060CamerasensorAndImagesignalprocessorEndpointsHaveB246754C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `CameraSensor` and `ImageSignalProcessor` endpoints have exactly the camera service as their client, the same system-service authority as the service-facing `Camera` family. They are not application device-access families and no driver-to-driver shortcut is implied by their names.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §12.5 makes the camera service the only path through which camera statistics and frames are consumed and says drivers cannot deliver frames elsewhere, while §18.4 names only the service-facing `Camera` spelling in its table. Because DV-042 keeps the hardware-family spellings distinct, leaving them out of the authority table would make the mandated camera pipeline unusable; giving them any broader authority would violate the privacy boundary. The narrowest consistent reading is camera-service-only access for all three camera families.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1168, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
