import Foundation

/// Prints `--json` output: any object `JSONSerialization` accepts
/// (dictionaries, arrays, strings, numbers, bools) as sorted, indented
/// JSON on stdout.
public enum JSON {
  /// The JSON string for `object`; throws `KCodeError.invalidArgument`
  /// when it is not a JSON object graph.
  public static func string(_ object: Any) throws -> String {
    let data = try JSONSerialization.data(
      withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    guard let string = String(data: data, encoding: .utf8) else {
      throw KCodeError.invalidArgument("could not encode the output as JSON")
    }
    return string
  }

  /// Prints `object`'s JSON to stdout.
  public static func write(_ object: Any, to stdout: Console) throws {
    stdout(try string(object))
  }
}
