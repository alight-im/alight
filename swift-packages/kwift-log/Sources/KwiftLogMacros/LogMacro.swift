import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

/// Expands `#log` into nested compile-time and runtime checks.
///
/// The generated code keeps the original message expression and capture
/// closure inside both checks. It never stringifies or reorders the message;
/// interpolation remains ordinary Swift type-checked source.
public struct LogMacro: ExpressionMacro {
  public static var formatMode: FormatMode { .disabled }

  public static func expansion(
    of node: some FreestandingMacroExpansionSyntax,
    in context: some MacroExpansionContext
  ) throws -> ExprSyntax {
    var unlabeled: [ExprSyntax] = []
    var subsystem: ExprSyntax?
    var capture: ExprSyntax?

    for argument in node.arguments {
      if let label = argument.label?.text {
        switch label {
        case "in":
          subsystem = argument.expression
        case "capturing":
          capture = argument.expression
        default:
          throw DiagnosticsError("#log does not have a '\(label)' argument", node: argument)
        }
      } else {
        unlabeled.append(argument.expression)
      }
    }

    guard unlabeled.count == 2 else {
      throw DiagnosticsError("#log expects a literal level and a message", node: node)
    }
    let level = try literalLevel(unlabeled[0], node: unlabeled[0])
    let message = unlabeled[1].trimmed
    let subsystemSource = subsystem?.trimmedDescription ?? "KwiftLog.LogSubsystem.default"

    if let trailingClosure = node.trailingClosure {
      guard capture == nil else {
        throw DiagnosticsError("#log accepts either 'capturing:' or a trailing capture closure, not both", node: trailingClosure)
      }
      capture = ExprSyntax(trailingClosure)
    }

    let metadata: String
    if let capture {
      metadata = "KwiftLog.LogRuntime._evaluateCapture((\(capture.trimmedDescription)))"
    } else {
      metadata = "[]"
    }

    let gate = "allows" + level.prefix(1).uppercased() + level.dropFirst()
    return """
      {
        if KwiftLog.LogCompileTimeGate.\(raw: gate) {
          let subsystem: KwiftLog.LogSubsystem = \(raw: subsystemSource)
          if KwiftLog.LogRuntime.isEnabled(.\(raw: level), subsystem: subsystem) {
            KwiftLog.LogRuntime.emit(
              level: .\(raw: level),
              subsystem: subsystem,
              context: KwiftLog.LogContext(fileID: #fileID, filePath: #filePath, line: #line, function: #function),
              message: \(raw: message.trimmedDescription),
              metadata: \(raw: metadata)
            )
          }
        }
      }()
      """
  }

  private static func literalLevel(_ expression: ExprSyntax, node: some SyntaxProtocol) throws -> String {
    guard let member = expression.as(MemberAccessExprSyntax.self) else {
      throw DiagnosticsError("#log's level must be a literal such as .info", node: node)
    }
    let level = member.declName.baseName.text
    guard ["trace", "debug", "info", "notice", "warning", "error", "critical"].contains(level) else {
      throw DiagnosticsError("#log's level must be one of trace, debug, info, notice, warning, error or critical", node: node)
    }
    return level
  }
}
