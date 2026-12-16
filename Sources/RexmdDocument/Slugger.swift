/// Makes GitHub-style heading anchors: lowercase, each space becomes a hyphen, punctuation and symbols
/// are dropped, and a repeated slug gets a `-1`, `-2`, ... suffix. One slugger serves one document.
struct Slugger {
  /// For each base slug, the last suffix handed out (0 when only the bare slug is taken).
  private var occurrences: [String: Int] = [:]

  mutating func slug(_ text: String) -> String {
    let base = Self.baseSlug(text)
    var result = base
    while occurrences[result] != nil {
      let next = occurrences[base, default: 0] + 1
      occurrences[base] = next
      result = "\(base)-\(next)"
    }
    occurrences[result] = 0
    return result
  }

  static func baseSlug(_ text: String) -> String {
    var scalars = String.UnicodeScalarView()
    for scalar in text.lowercased().unicodeScalars {
      if scalar == " " {
        scalars.append("-")
      } else if scalar == "-" || isKept(scalar.properties.generalCategory) {
        scalars.append(scalar)
      }
    }
    return String(scalars)
  }

  private static func isKept(_ category: Unicode.GeneralCategory) -> Bool {
    switch category {
    case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
         .nonspacingMark, .spacingMark, .enclosingMark,
         .decimalNumber, .letterNumber, .otherNumber,
         .connectorPunctuation:
      true
    default:
      false
    }
  }
}
