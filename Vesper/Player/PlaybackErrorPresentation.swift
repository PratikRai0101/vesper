import Foundation
import KSPlayer

/// Plain-language category for a failed playback open. Derived from FFmpeg's
/// `AVERROR` code so viewers never see engine jargon like "avformat can't open
/// input" as the headline.
public enum PlaybackErrorKind: String, Equatable, Sendable {
    case connectionRefused
    case timedOut
    case accessDenied
    case notFound
    case serverError
    case invalidData
    case hostUnavailable
    /// Nobody is sharing the torrent, so there is nothing to download.
    case noPeers
    /// People share the torrent, but no data has arrived.
    case stalledTorrent
    /// A direct link that leads to a web page.
    case webPage
    case other

    public var plainMessage: String {
        switch self {
        case .connectionRefused:
            return "The Stream's source refused the connection. Try again in a moment."
        case .timedOut:
            return "The Stream's source took too long to respond. Check your connection and try again."
        case .accessDenied:
            return "The Stream's source refused access to this video."
        case .notFound:
            return "This video isn't available from this Stream anymore."
        case .serverError:
            return "The Stream's source is having trouble right now. Try again in a moment."
        case .invalidData:
            return "This link doesn't contain playable video."
        case .hostUnavailable:
            return "Can't reach the Stream's source. Check your internet connection."
        case .noPeers:
            return "Nobody seems to be sharing this video right now. Try again later or choose another Stream."
        case .stalledTorrent:
            return "The people sharing this video aren't sending any data. Try again or choose another Stream."
        case .webPage:
            return "This link opens a web page, not a video. Choose another Stream."
        case .other:
            return "Something went wrong while playing this Stream."
        }
    }
}

/// Viewer-facing error copy plus the technical detail kept as small secondary
/// text for diagnosis (and for the local playback log).
public struct PlaybackErrorPresentation: Equatable, Sendable {
    public let kind: PlaybackErrorKind
    public let message: String
    public let technicalDetail: String?
    /// FFmpeg or system error number, when there is one.
    public let code: Int?

    public init(
        kind: PlaybackErrorKind,
        message: String? = nil,
        technicalDetail: String? = nil,
        code: Int? = nil
    ) {
        self.code = code
        self.kind = kind
        self.message = message ?? kind.plainMessage
        let trimmed = technicalDetail?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.technicalDetail = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }
}

/// Any error value that carries an underlying FFmpeg `AVERROR` code.
/// `AVError` (from KSPlayer) conforms; tests use their own stub conformance.
protocol AVErrorCodeProviding {
    var avErrorCode: Int32 { get }
    var avErrorMessage: String { get }
}

extension AVError: AVErrorCodeProviding {
    var avErrorCode: Int32 { code }
    var avErrorMessage: String { message }
}

/// Maps player failures to plain-language messages while preserving the raw
/// FFmpeg/technical detail separately.
public enum PlaybackErrorMapper {
    // MARK: - Public entry points

    public static func presentation(for error: Error) -> PlaybackErrorPresentation {
        let info = avErrorInfo(from: error)
        let nsError = error as NSError
        let resolvedKind: PlaybackErrorKind
        if let info {
            resolvedKind = Self.kind(forAVErrorCode: info.code)
        } else if nsError.domain == NSURLErrorDomain {
            resolvedKind = Self.kind(forURLErrorCode: nsError.code) ?? .other
        } else {
            resolvedKind = Self.kind(forTechnicalText: nsError.localizedDescription) ?? .other
        }
        return PlaybackErrorPresentation(
            kind: resolvedKind,
            technicalDetail: technicalDetail(for: error, avInfo: info),
            code: info.map { Int($0.code) } ?? nsError.code
        )
    }

    public static func presentation(forTechnicalMessage message: String) -> PlaybackErrorPresentation {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = kind(forTechnicalText: trimmed) ?? .other
        return PlaybackErrorPresentation(kind: kind, technicalDetail: trimmed)
    }

    // MARK: - FFmpeg code mapping

    /// Maps an FFmpeg `AVERROR` value (negative POSIX errno or `FFERRTAG`) to
    /// the viewer-facing category.
    public static func kind(forAVErrorCode code: Int32) -> PlaybackErrorKind {
        if code == -Int32(ECONNREFUSED) {
            return .connectionRefused
        }
        if code == -Int32(ETIMEDOUT) {
            return .timedOut
        }
        if code == httpForbidden
            || code == httpUnauthorized
            || code == -Int32(EACCES)
            || code == -Int32(EPERM) {
            return .accessDenied
        }
        if code == httpNotFound || code == httpOther4XX {
            return .notFound
        }
        if code == httpServerError {
            return .serverError
        }
        if code == invalidDataTag {
            return .invalidData
        }
        if code == -Int32(EHOSTUNREACH)
            || code == -Int32(EHOSTDOWN)
            || code == -Int32(ENETUNREACH)
            || code == -Int32(ENETDOWN)
            || code == -Int32(EIO) {
            // FFmpeg's TCP layer returns EIO when hostname resolution fails.
            return .hostUnavailable
        }
        return .other
    }

    // MARK: - Extraction

    struct AVErrorInfo: Equatable {
        let code: Int32
        let message: String?
    }

    static func avErrorInfo(from error: Error, depth: Int = 0) -> AVErrorInfo? {
        if let provider = error as? any AVErrorCodeProviding {
            let message = provider.avErrorMessage
            return AVErrorInfo(
                code: provider.avErrorCode,
                message: message.isEmpty ? nil : message
            )
        }
        guard depth < 2 else { return nil }
        let nsError = error as NSError
        guard nsError.domain != NSURLErrorDomain else { return nil }
        guard let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error else {
            return nil
        }
        return avErrorInfo(from: underlying, depth: depth + 1)
    }

    static func technicalDetail(for error: Error, avInfo: AVErrorInfo?) -> String? {
        let nsError = error as NSError
        let localized = nsError.localizedDescription
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let isAVErrorItself = error is any AVErrorCodeProviding
        let genericBridged = localized.hasPrefix("The operation couldn’t be completed.")
            || localized.hasPrefix("The operation couldn't be completed.")
        let headline = (isAVErrorItself || genericBridged) ? "" : localized
        let avMessage = avInfo?.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var pieces: [String] = []
        if !headline.isEmpty {
            pieces.append(headline)
        }
        if !avMessage.isEmpty, !headline.localizedCaseInsensitiveContains(avMessage) {
            pieces.append(avMessage)
        }
        var detail = pieces.joined(separator: " — ")
        if let code = avInfo?.code {
            detail = detail.isEmpty ? "FFmpeg error \(code)" : "\(detail) (FFmpeg \(code))"
        }
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: - Non-FFmpeg fallbacks

    static func kind(forURLErrorCode code: Int) -> PlaybackErrorKind? {
        switch code {
        case NSURLErrorTimedOut:
            return .timedOut
        case NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost:
            return .connectionRefused
        case NSURLErrorCannotFindHost,
             NSURLErrorDNSLookupFailed,
             NSURLErrorNotConnectedToInternet,
             NSURLErrorDataNotAllowed,
             NSURLErrorInternationalRoamingOff:
            return .hostUnavailable
        case NSURLErrorUserAuthenticationRequired,
             NSURLErrorUserCancelledAuthentication:
            return .accessDenied
        default:
            return nil
        }
    }

    static func kind(forTechnicalText text: String) -> PlaybackErrorKind? {
        let lower = text.lowercased()
        guard !lower.isEmpty else { return nil }
        if lower.contains("no peers") { return .noPeers }
        if lower.contains("connection refused") { return .connectionRefused }
        if lower.contains("timed out") || lower.contains("timeout") { return .timedOut }
        if let status = httpStatusCode(in: lower) {
            switch status {
            case 401, 403, 407:
                return .accessDenied
            case 404, 410:
                return .notFound
            case 500...599:
                return .serverError
            default:
                break
            }
        }
        if lower.contains("forbidden")
            || lower.contains("unauthorized") {
            return .accessDenied
        }
        if lower.contains("410 gone") {
            return .notFound
        }
        if lower.contains("server error") {
            return .serverError
        }
        if lower.contains("invalid data") { return .invalidData }
        if lower.contains("failed to resolve")
            || lower.contains("resolve hostname")
            || lower.contains("no route to host")
            || lower.contains("network is unreachable")
            || lower.contains("host is down")
            || lower.contains("not connected to the internet") {
            return .hostUnavailable
        }
        return nil
    }

    /// Extracts the HTTP status from FFmpeg-style text such as
    /// "Server returned 403 Forbidden" or "HTTP error 503".
    private static func httpStatusCode(in lower: String) -> Int? {
        for marker in ["server returned ", "http error "] {
            guard let range = lower.range(of: marker) else { continue }
            let digits = lower[range.upperBound...].prefix(3)
            if digits.count == 3, digits.allSatisfy(\.isNumber), let code = Int(digits) {
                return code
            }
        }
        return nil
    }

    // MARK: - FFmpeg error tag helpers

    /// Mirrors `FFERRTAG(a, b, c, d)` from libavutil/error.h.
    static func fferrTag(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) -> Int32 {
        let value = UInt32(a)
            | (UInt32(b) << 8)
            | (UInt32(c) << 16)
            | (UInt32(d) << 24)
        return -Int32(value)
    }

    // AVERROR_HTTP_UNAUTHORIZED / FORBIDDEN / NOT_FOUND / OTHER_4XX / SERVER_ERROR
    private static let httpUnauthorized = fferrTag(0xF8, 0x34, 0x30, 0x31)
    private static let httpForbidden = fferrTag(0xF8, 0x34, 0x30, 0x33)
    private static let httpNotFound = fferrTag(0xF8, 0x34, 0x30, 0x34)
    private static let httpOther4XX = fferrTag(0xF8, 0x34, 0x58, 0x58)
    private static let httpServerError = fferrTag(0xF8, 0x35, 0x58, 0x58)
    // AVERROR_INVALIDDATA: FFERRTAG('I','N','D','A')
    private static let invalidDataTag = fferrTag(0x49, 0x4E, 0x44, 0x41)
}
