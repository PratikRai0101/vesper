import Foundation

public enum SkipSegmentsError: Error, LocalizedError, Equatable {
    case invalidURL
    case httpStatus(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Could not build a Skip Segment lookup URL."
        case .httpStatus(let status):
            return "Skip Segment lookup failed with HTTP status \(status)."
        case .invalidResponse:
            return "Skip Segment service returned an unexpected response."
        }
    }
}
