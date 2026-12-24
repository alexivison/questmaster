import Foundation

/// `raw` without its surrounding whitespace and newlines; nil when nothing is left.
func trimmedOrNil(_ raw: String?) -> String? {
    let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? nil : trimmed
}

/// Normalizes a raw session identifier, so session ids are cleaned the same way everywhere.
public func cleanSessionID(_ raw: String?) -> String? {
    trimmedOrNil(raw)
}
