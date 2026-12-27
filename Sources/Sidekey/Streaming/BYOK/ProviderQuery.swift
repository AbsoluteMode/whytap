import Foundation

extension URLComponents {
    /// Sets `items` with `+` percent-encoded. `queryItems` leaves a literal `+`
    /// as is (it is legal in a query), and providers read it as a space, so
    /// the Vocab term "C++" would arrive as "C  ".
    // WHY: .project-docs/decisions/2026-11-23-vocabulary-route-budget.md
    mutating func setProviderQuery(_ items: [URLQueryItem]) {
        queryItems = items
        percentEncodedQuery = percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
}
