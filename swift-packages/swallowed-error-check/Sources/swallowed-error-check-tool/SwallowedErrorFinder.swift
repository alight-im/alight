import SwiftSyntax

/// Finds every place in one file where an error is swallowed (AGENTS.md,
/// Errors): `try?`, which turns any error into nil, and a `catch` whose body
/// does nothing with what it caught.
final class SwallowedErrorFinder: SyntaxVisitor {
  /// One swallowed error: where it is and what is wrong.
  struct Finding {
    let line: Int
    let column: Int
    let message: String
  }

  private let converter: SourceLocationConverter
  private(set) var findings: [Finding] = []

  init(converter: SourceLocationConverter) {
    self.converter = converter
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ node: TryExprSyntax) -> SyntaxVisitorContinueKind {
    if node.questionOrExclamationMark?.tokenKind == .postfixQuestionMark {
      report(
        node,
        "'try?' swallows the error: use 'try' and let it throw, or 'do'/'catch' and handle it (AGENTS.md, Errors)")
    }
    return .visitChildren
  }

  override func visit(_ node: CatchClauseSyntax) -> SyntaxVisitorContinueKind {
    if node.body.statements.isEmpty {
      report(
        node.catchKeyword,
        "empty 'catch' swallows the error: throw it on, log it, show it or answer it (AGENTS.md, Errors)")
    }
    return .visitChildren
  }

  private func report(_ node: some SyntaxProtocol, _ message: String) {
    let location = node.startLocation(converter: converter)
    findings.append(Finding(line: location.line, column: location.column, message: message))
  }
}
