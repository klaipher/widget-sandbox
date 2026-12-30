import Foundation

/// A constant pattern of this package. Each one compiles; were one ever not to, its callers refuse what they check.
func compiledPattern(_ pattern: String) -> NSRegularExpression? {
    do {
        return try NSRegularExpression(pattern: pattern)
    } catch {
        assertionFailure("a constant pattern does not compile")
        return nil
    }
}
