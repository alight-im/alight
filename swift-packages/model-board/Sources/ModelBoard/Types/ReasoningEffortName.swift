/// What a reasoning effort is called: the catalog's `reasoningEfforts` are
/// provider strings such as `low` or `xhigh`, and every app showing one
/// names it from here, so a picker never says "XHigh" where another says
/// "Extra High".
public enum ReasoningEffortName {
  /// The name shown for `effort`; an unknown one is capitalized, with
  /// underscores as spaces.
  public static func displayName(of effort: String) -> String {
    switch effort {
    case "auto": "Default"
    case "none": "None"
    case "instant": "Instant"
    case "minimal": "Minimal"
    case "low": "Low"
    case "medium": "Medium"
    case "high": "High"
    case "xhigh": "Extra High"
    case "max": "Max"
    case "ultra": "Ultra"
    default: capitalized(effort.split(separator: "_").joined(separator: " "))
    }
  }

  private static func capitalized(_ words: String) -> String {
    words.prefix(1).uppercased() + words.dropFirst()
  }

  /// One line saying what `effort` does, for the known ones.
  public static func summary(of effort: String) -> String? {
    switch effort {
    case "auto": "The model sets its own reasoning"
    case "none", "instant": "Fast, no extra thinking"
    case "minimal": "Lightest reasoning"
    case "low": "Quick, light reasoning"
    case "medium": "Balanced depth and speed"
    case "high": "Deep reasoning for complex tasks"
    case "xhigh": "Deeper reasoning for hard problems"
    case "max": "Maximum reasoning budget"
    default: nil
    }
  }
}
