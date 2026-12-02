import SwiftDiagnostics
import SwiftSyntax

/// Diagnostic emitted for malformed `#log` input.
struct LogMacroError: DiagnosticMessage {
  let message: String
  let diagnosticID: MessageID
  let severity: DiagnosticSeverity

  init(_ message: String) {
    self.message = message
    self.diagnosticID = MessageID(domain: "KwiftLogMacros", id: "log")
    self.severity = .error
  }
}

extension DiagnosticsError {
  init(_ message: String, node: some SyntaxProtocol) {
    self.init(diagnostics: [Diagnostic(node: node, message: LogMacroError(message))])
  }
}
