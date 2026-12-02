extension LogField {
  /// A field holding an error as it is: its full reflection, such as
  /// `URLError(_nsError: …)` or `ACSCore.APIError(status: 503, …)`, never a
  /// summary of it.
  public init(_ name: String, error: any Error) {
    self.name = name
    self.value = .string(String(reflecting: error))
  }
}

/// Makes an error field in a capture closure: `"error" => error`.
public func => (name: String, error: any Error) -> LogField {
  LogField(name, error: error)
}
