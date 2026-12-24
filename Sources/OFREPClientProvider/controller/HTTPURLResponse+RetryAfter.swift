import Foundation

extension HTTPURLResponse {
    /// The `Retry-After` header as a date: either a delay in seconds or an HTTP-date.
    var retryAfterDate: Date? {
        // value(forHTTPHeaderField:) is case-insensitive; HTTP/2 servers send `retry-after`.
        guard let retryAfterValue = value(forHTTPHeaderField: "Retry-After") else {
            return nil
        }

        // Try to parse Retry-After as an interval in seconds
        if let retryAfterInterval = TimeInterval(retryAfterValue) {
            return Date().addingTimeInterval(retryAfterInterval)
        }

        // Try to parse Retry-After as an HTTP-date
        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "E, dd MMM yyyy HH:mm:ss z"  // Common HTTP-date format
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)

        return dateFormatter.date(from: retryAfterValue)
    }
}
