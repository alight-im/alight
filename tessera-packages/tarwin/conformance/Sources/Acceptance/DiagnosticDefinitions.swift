// Normative section 35 diagnostic population and required response vocabulary.
// A diagnostic case is evidence for the response, not merely for a printed
// label. Build-error diagnostics are still valid target evidence: the adapter
// cross-compiles the negative kernel fixture for the exact target build and
// archives the compiler's refusal in the collection-bound capture.
struct DiagnosticDefinition: Equatable {
  let code: String
  let response: String

  var key: String { "diagnostic." + code }

  var row: String {
    ["diagnostic", code, response].joined(separator: "\t")
  }
}

let diagnosticDefinitions = [
  DiagnosticDefinition(code: "TARWIN-K0001", response: "build-error"),
  DiagnosticDefinition(code: "TARWIN-K0002", response: "build-error"),
  DiagnosticDefinition(code: "TARWIN-K0003", response: "build-error"),
  DiagnosticDefinition(code: "TARWIN-S0001", response: "terminate-process"),
  DiagnosticDefinition(code: "TARWIN-S0002", response: "terminate-process"),
  DiagnosticDefinition(code: "TARWIN-S0003", response: "refuse-operation"),
  DiagnosticDefinition(code: "TARWIN-S0004", response: "refuse-operation"),
  DiagnosticDefinition(code: "TARWIN-S0010", response: "jetsam-process"),
  DiagnosticDefinition(code: "TARWIN-B0001", response: "reject-boot-set"),
  DiagnosticDefinition(code: "TARWIN-B0002", response: "reject-boot-set"),
  DiagnosticDefinition(code: "TARWIN-B0003", response: "fall-back-to-other-slot"),
  DiagnosticDefinition(code: "TARWIN-B0004", response: "refuse-boot"),
  DiagnosticDefinition(code: "TARWIN-D0001", response: "refuse-device-grant"),
  DiagnosticDefinition(code: "TARWIN-D0002", response: "restart-driver"),
  DiagnosticDefinition(code: "TARWIN-D0003", response: "restart-driver"),
  DiagnosticDefinition(code: "TARWIN-H0001", response: "report-feature-unavailable"),
  DiagnosticDefinition(code: "TARWIN-P0001", response: "panic-kernel"),
  DiagnosticDefinition(code: "TARWIN-P0002", response: "panic-kernel"),
  DiagnosticDefinition(code: "TARWIN-P0003", response: "panic-kernel"),
  DiagnosticDefinition(code: "TARWIN-P0004", response: "panic-kernel"),
  DiagnosticDefinition(code: "TARWIN-P0005", response: "panic-kernel"),
  DiagnosticDefinition(code: "TARWIN-P0006", response: "panic-kernel"),
  DiagnosticDefinition(code: "TARWIN-P0007", response: "panic-kernel"),
]

func diagnosticDefinition(forKey key: String) -> DiagnosticDefinition? {
  diagnosticDefinitions.first { $0.key == key }
}
