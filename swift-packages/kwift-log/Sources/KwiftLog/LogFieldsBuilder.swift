/// Result builder for typed metadata capture closures.
///
/// Each expression in the closure contributes one ``LogField`` or an array of
/// fields. Optional, conditional and looped content is supported, so capture
/// lists can reflect runtime structure while every individual value remains
/// statically typed at its use site.
@resultBuilder
public enum LogFieldsBuilder {
  /// Builds one field expression.
  public static func buildExpression(_ expression: LogField) -> [LogField] {
    [expression]
  }

  /// Builds an expression that already contains several fields.
  public static func buildExpression(_ expression: [LogField]) -> [LogField] {
    expression
  }

  /// Combines the fields in one closure.
  public static func buildBlock(_ components: [LogField]...) -> [LogField] {
    components.flatMap { $0 }
  }

  /// Builds the content of an `if` without an `else`.
  public static func buildOptional(_ component: [LogField]?) -> [LogField] {
    component ?? []
  }

  /// Builds the first branch of a conditional.
  public static func buildEither(first component: [LogField]) -> [LogField] {
    component
  }

  /// Builds the second branch of a conditional.
  public static func buildEither(second component: [LogField]) -> [LogField] {
    component
  }

  /// Builds fields produced inside a `for` loop.
  public static func buildArray(_ components: [[LogField]]) -> [LogField] {
    components.flatMap { $0 }
  }
}
