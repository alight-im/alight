/// Precedence for the structured-field capture operator.
///
/// Below the ternary operator, so below every arithmetic, comparison,
/// range, nil-coalescing and logical operator: `"count" => count + 1`,
/// `"tls" => certificate != nil` and `"elapsed" => now - start` capture the
/// whole expression.
precedencegroup LogCapturePrecedence {
  higherThan: AssignmentPrecedence
  lowerThan: TernaryPrecedence
}
