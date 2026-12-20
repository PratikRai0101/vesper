import XCTest
@testable import Vesper

private struct StubAVError: Error, AVErrorCodeProviding {
    let avErrorCode: Int32
    let avErrorMessage: String

    init(_ code: Int32, _ message: String = "FFmpeg failure") {
        self.avErrorCode = code
        self.avErrorMessage = message
    }
}

final class PlaybackErrorPresentationTests: XCTestCase {
    // MARK: - FFmpeg code mapping

    func testMapsPOSIXErrnoCodesToPlainKinds() {
        XCTAssertEqual(PlaybackErrorMapper.kind(forAVErrorCode: -Int32(ECONNREFUSED)), .connectionRefused)
        XCTAssertEqual(PlaybackErrorMapper.kind(forAVErrorCode: -Int32(ETIMEDOUT)), .timedOut)
        XCTAssertEqual(PlaybackErrorMapper.kind(forAVErrorCode: -Int32(EACCES)), .accessDenied)
        XCTAssertEqual(PlaybackErrorMapper.kind(forAVErrorCode: -Int32(EPERM)), .accessDenied)
        XCTAssertEqual(PlaybackErrorMapper.kind(forAVErrorCode: -Int32(EIO)), .hostUnavailable)
        XCTAssertEqual(PlaybackErrorMapper.kind(forAVErrorCode: -Int32(ENETUNREACH)), .hostUnavailable)
        XCTAssertEqual(PlaybackErrorMapper.kind(forAVErrorCode: -Int32(EHOSTUNREACH)), .hostUnavailable)
        XCTAssertEqual(PlaybackErrorMapper.kind(forAVErrorCode: -Int32(ENOENT)), .other)
    }

    func testMapsFFmpegHTTPAndInvalidDataTags() {
        // AVERROR_HTTP_*: FFERRTAG(0xF8, ...)
        XCTAssertEqual(
            PlaybackErrorMapper.kind(forAVErrorCode: PlaybackErrorMapper.fferrTag(0xF8, 0x34, 0x30, 0x31)),
            .accessDenied
        )
        XCTAssertEqual(
            PlaybackErrorMapper.kind(forAVErrorCode: PlaybackErrorMapper.fferrTag(0xF8, 0x34, 0x30, 0x33)),
            .accessDenied
        )
        XCTAssertEqual(
            PlaybackErrorMapper.kind(forAVErrorCode: PlaybackErrorMapper.fferrTag(0xF8, 0x34, 0x30, 0x34)),
            .notFound
        )
        // 410 Gone arrives as AVERROR_HTTP_OTHER_4XX.
        XCTAssertEqual(
            PlaybackErrorMapper.kind(forAVErrorCode: PlaybackErrorMapper.fferrTag(0xF8, 0x34, 0x58, 0x58)),
            .notFound
        )
        XCTAssertEqual(
            PlaybackErrorMapper.kind(forAVErrorCode: PlaybackErrorMapper.fferrTag(0xF8, 0x35, 0x58, 0x58)),
            .serverError
        )
        // AVERROR_INVALIDDATA: FFERRTAG('I','N','D','A')
        XCTAssertEqual(
            PlaybackErrorMapper.kind(forAVErrorCode: PlaybackErrorMapper.fferrTag(0x49, 0x4E, 0x44, 0x41)),
            .invalidData
        )
        // 400 Bad Request is its own tag and stays generic.
        XCTAssertEqual(
            PlaybackErrorMapper.kind(forAVErrorCode: PlaybackErrorMapper.fferrTag(0xF8, 0x34, 0x30, 0x30)),
            .other
        )
    }

    // MARK: - Plain copy never leaks engine jargon

    func testEveryKindHasPlainHeadlineMessageWithoutEngineJargon() {
        let kinds: [PlaybackErrorKind] = [
            .connectionRefused, .timedOut, .accessDenied, .notFound,
            .serverError, .invalidData, .hostUnavailable, .other,
        ]
        for kind in kinds {
            let message = kind.plainMessage
            XCTAssertFalse(message.isEmpty)
            let lower = message.lowercased()
            XCTAssertFalse(lower.contains("avformat"), message)
            XCTAssertFalse(lower.contains("ffmpeg"), message)
            XCTAssertFalse(lower.contains("av_"), message)
            XCTAssertFalse(lower.contains("error"), message)
        }
        XCTAssertEqual(
            PlaybackErrorKind.connectionRefused.plainMessage,
            "The Stream's source refused the connection. Try again in a moment."
        )
        XCTAssertEqual(
            PlaybackErrorKind.invalidData.plainMessage,
            "This link doesn't contain playable video."
        )
    }

    func testWrappedKSPlayerErrorUsesUnderlyingAVErrorAndKeepsTechnicalDetailSeparate() {
        let underlying = StubAVError(-Int32(ECONNREFUSED), "Connection refused")
        let wrapped = NSError(
            domain: "KSPlayerErrorDomain",
            code: 2,
            userInfo: [
                NSLocalizedDescriptionKey: "avformat can't open input",
                NSUnderlyingErrorKey: underlying,
            ]
        )

        let presentation = PlaybackErrorMapper.presentation(for: wrapped)
        XCTAssertEqual(presentation.kind, .connectionRefused)
        XCTAssertEqual(presentation.message, PlaybackErrorKind.connectionRefused.plainMessage)
        XCTAssertFalse(presentation.message.contains("avformat"))
        let detail = presentation.technicalDetail ?? ""
        XCTAssertTrue(detail.contains("avformat can't open input"), detail)
        XCTAssertTrue(detail.contains("Connection refused"), detail)
        XCTAssertTrue(detail.contains("-61"), detail)
    }

    func testNestedUnderlyingErrorStillFindsAVError() {
        let underlying = StubAVError(-Int32(ETIMEDOUT), "Operation timed out")
        let middle = NSError(
            domain: "NSPOSIXErrorDomain",
            code: 60,
            userInfo: [NSUnderlyingErrorKey: underlying]
        )
        let outer = NSError(
            domain: "KSPlayerErrorDomain",
            code: 2,
            userInfo: [
                NSLocalizedDescriptionKey: "avformat can't open input",
                NSUnderlyingErrorKey: middle,
            ]
        )
        let presentation = PlaybackErrorMapper.presentation(for: outer)
        XCTAssertEqual(presentation.kind, .timedOut)
        XCTAssertEqual(presentation.message, PlaybackErrorKind.timedOut.plainMessage)
    }

    func testDirectAVErrorUsesPlainMessageAndKeepsCodeInDetail() {
        let code = PlaybackErrorMapper.fferrTag(0xF8, 0x34, 0x30, 0x34)
        let presentation = PlaybackErrorMapper.presentation(
            for: StubAVError(code, "Server returned 404 Not Found")
        )
        XCTAssertEqual(presentation.kind, .notFound)
        XCTAssertEqual(presentation.message, PlaybackErrorKind.notFound.plainMessage)
        XCTAssertFalse(presentation.message.contains("operation couldn"))
        XCTAssertEqual(
            presentation.technicalDetail,
            "Server returned 404 Not Found (FFmpeg \(code))"
        )
    }

    // MARK: - Non-FFmpeg fallbacks

    func testURLErrorCodesMapWhenNoFFmpegErrorIsPresent() {
        let timedOut = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorTimedOut,
            userInfo: [NSLocalizedDescriptionKey: "The request timed out."]
        )
        let presentation = PlaybackErrorMapper.presentation(for: timedOut)
        XCTAssertEqual(presentation.kind, .timedOut)
        XCTAssertEqual(presentation.message, PlaybackErrorKind.timedOut.plainMessage)
        XCTAssertEqual(presentation.technicalDetail, "The request timed out.")

        XCTAssertEqual(
            PlaybackErrorMapper.presentation(
                for: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)
            ).kind,
            .hostUnavailable
        )
        XCTAssertEqual(
            PlaybackErrorMapper.presentation(
                for: NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotConnectToHost)
            ).kind,
            .connectionRefused
        )
        XCTAssertEqual(
            PlaybackErrorMapper.presentation(
                for: NSError(domain: NSURLErrorDomain, code: NSURLErrorUserAuthenticationRequired)
            ).kind,
            .accessDenied
        )
    }

    func testTechnicalMessageFallbackNeverShowsRawEngineTextAsHeadline() {
        let unknown = PlaybackErrorMapper.presentation(forTechnicalMessage: "avformat can't open input")
        XCTAssertEqual(unknown.kind, .other)
        XCTAssertEqual(unknown.message, PlaybackErrorKind.other.plainMessage)
        XCTAssertEqual(unknown.technicalDetail, "avformat can't open input")
        XCTAssertFalse(unknown.message.contains("avformat"))

        XCTAssertEqual(
            PlaybackErrorMapper.presentation(forTechnicalMessage: "Connection refused").kind,
            .connectionRefused
        )
        XCTAssertEqual(
            PlaybackErrorMapper.presentation(forTechnicalMessage: "Server returned 503 Service Unavailable").kind,
            .serverError
        )
        XCTAssertEqual(
            PlaybackErrorMapper.presentation(forTechnicalMessage: "Server returned 410 Gone").kind,
            .notFound
        )
        XCTAssertEqual(
            PlaybackErrorMapper.presentation(forTechnicalMessage: "HTTP error 403").kind,
            .accessDenied
        )
        XCTAssertEqual(
            PlaybackErrorMapper.presentation(forTechnicalMessage: "Failed to resolve hostname example.invalid").kind,
            .hostUnavailable
        )
        XCTAssertEqual(
            PlaybackErrorMapper.presentation(forTechnicalMessage: "Invalid data found when processing input").kind,
            .invalidData
        )
        XCTAssertNil(
            PlaybackErrorMapper.presentation(forTechnicalMessage: "   ").technicalDetail
        )
    }
}
