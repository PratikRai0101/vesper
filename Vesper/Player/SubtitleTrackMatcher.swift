import Foundation

/// A subtitle selection the viewer made by hand, remembered so it can be
/// carried across a Stream or Episode switch.
public enum SubtitleChoice: Equatable, Sendable {
    case off
    case language(String)
}

/// Matches subtitle tracks against a language preference and picks the best
/// default track. Handles ISO 639-1/2 codes (including bibliographic codes),
/// language names, regional variants, and free-form track names.
public enum SubtitleTrackMatcher {
    public static let offPreference = "off"

    private static let languageNames: [String: String] = [
        "english": "en", "hindi": "hi", "french": "fr", "francais": "fr",
        "german": "de", "deutsch": "de", "chinese": "zh", "mandarin": "zh",
        "cantonese": "zh", "spanish": "es", "espanol": "es", "castellano": "es",
        "italian": "it", "portuguese": "pt", "portugues": "pt", "japanese": "ja",
        "korean": "ko", "arabic": "ar", "russian": "ru", "dutch": "nl",
        "nederlands": "nl", "polish": "pl", "polski": "pl", "turkish": "tr",
        "swedish": "sv", "svenska": "sv", "norwegian": "no", "norsk": "no",
        "danish": "da", "dansk": "da", "finnish": "fi", "suomi": "fi",
        "czech": "cs", "cestina": "cs", "hungarian": "hu", "magyar": "hu",
        "romanian": "ro", "romana": "ro", "greek": "el", "ellinika": "el",
        "hebrew": "he", "thai": "th", "vietnamese": "vi", "indonesian": "id",
        "bahasa": "id", "ukrainian": "uk", "bulgarian": "bg", "croatian": "hr",
        "serbian": "sr", "slovak": "sk", "slovenian": "sl", "estonian": "et",
        "latvian": "lv", "lithuanian": "lt", "persian": "fa", "farsi": "fa",
        "urdu": "ur", "tamil": "ta", "telugu": "te", "malayalam": "ml",
        "bengali": "bn", "bangla": "bn", "gujarati": "gu", "marathi": "mr",
        "punjabi": "pa", "panjabi": "pa", "kannada": "kn", "malay": "ms",
        "tagalog": "tl", "filipino": "tl", "icelandic": "is", "catalan": "ca",
        "basque": "eu", "galician": "gl", "welsh": "cy", "irish": "ga",
        "albanian": "sq", "armenian": "hy", "georgian": "ka", "macedonian": "mk",
        "mongolian": "mn", "nepali": "ne", "sinhala": "si", "sinhalese": "si",
        "swahili": "sw", "afrikaans": "af", "latin": "la", "bosnian": "bs",
        "burmese": "my", "khmer": "km", "lao": "lo",
    ]

    private static let canonicalOverrides: [String: String] = [
        "nb": "no", "nn": "no", "no": "no", "nob": "no", "nno": "no",
        "nor": "no", "tl": "fil",
    ]

    private static let invalidCodes: Set<String> = ["und", "mul", "zxx", "mis", "unknown"]

    private static let knownThreeLetterCodes: Set<String> = Set("""
    eng hin fra fre deu ger zho chi cmn spa ita por jpn kor ara rus nld dut pol tur
    swe nor dan fin ces cze hun ron rum ell gre heb tha vie ind ukr bul hrv srp
    slk slo slv est lav lit fas per urd tam tel mal ben guj mar pan kan msa may
    tgl fil isl ice cat eus baq glg cym wel gle sqi alb hye arm kat geo mkd mac
    mon nep sin swa afr lat bos mya bur khm lao nob nno
    """.split(whereSeparator: { $0.isWhitespace }).map(String.init))

    public static func isOff(_ preference: String?) -> Bool {
        guard let preference else { return false }
        return preference
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() == offPreference
    }

    public static func canonicalLanguage(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let normalized = normalize(raw)
        let tokens = tokens(normalized)
        guard !tokens.isEmpty else { return nil }
        if tokens.count == 1, let code = canonicalCode(tokens[0]) {
            return code
        }
        for token in tokens {
            if let mapped = languageNames[token], let code = canonicalCode(mapped) {
                return code
            }
        }
        for token in tokens {
            if token.count == 2 || knownThreeLetterCodes.contains(token) {
                if let code = canonicalCode(token) { return code }
            }
        }
        return nil
    }

    public static func isForced(name: String) -> Bool {
        tokens(normalize(name)).contains("forced")
    }

    public static func isHearingImpaired(name: String) -> Bool {
        let normalized = normalize(name)
        if normalized.contains("hearing impaired")
            || normalized.contains("hearing-impaired")
            || normalized.contains("closed captions")
            || normalized.contains("closed caption") {
            return true
        }
        let tokens = tokens(normalized)
        return tokens.contains("sdh") || tokens.contains("cc")
    }

    public static func targetLanguages(preference: String?, deviceLanguages: [String]) -> [String] {
        if let preference {
            let trimmed = preference.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if isOff(trimmed) { return [] }
                if let canonical = canonicalLanguage(trimmed) {
                    return [canonical]
                }
                return [normalize(trimmed)]
            }
        }
        var result: [String] = []
        for language in deviceLanguages {
            guard let canonical = canonicalLanguage(language), !result.contains(canonical) else {
                continue
            }
            result.append(canonical)
        }
        return result
    }

    /// Returns the best default subtitle track for the preference, or nil when
    /// the preference is Off or nothing matches.
    public static func preferredTrack(
        from tracks: [PlayerTrack],
        preference: String?,
        deviceLanguages: [String]
    ) -> PlayerTrack? {
        if isOff(preference) { return nil }
        let targets = targetLanguages(preference: preference, deviceLanguages: deviceLanguages)
        guard !targets.isEmpty else { return nil }
        for target in targets {
            let matching = tracks.enumerated().filter { _, track in
                trackMatches(track, canonical: target)
            }
            guard !matching.isEmpty else { continue }
            let ranked = matching.sorted { lhs, rhs in
                let lhsRank = rank(lhs.element)
                let rhsRank = rank(rhs.element)
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                return lhs.offset < rhs.offset
            }
            return ranked.first?.element
        }
        return nil
    }

    public static func matches(track: PlayerTrack, language: String) -> Bool {
        guard let canonical = canonicalLanguage(language) else { return false }
        return trackMatches(track, canonical: canonical)
    }

    // MARK: - Internals

    private static func trackMatches(_ track: PlayerTrack, canonical: String) -> Bool {
        if let explicit = canonicalLanguage(track.language) {
            if explicit == canonical { return true }
            return false
        }
        return canonicalLanguage(track.name) == canonical
    }

    /// Lower is better: embedded text, embedded image, then external, each
    /// preferring dialogue-only over hearing-impaired. Forced tracks come last
    /// because they leave most dialogue without subtitles.
    private static func rank(_ track: PlayerTrack) -> Int {
        let category: Int
        if !track.isEmbedded {
            category = 2
        } else if track.isImage {
            category = 1
        } else {
            category = 0
        }
        return category * 2 + (track.isHearingImpaired ? 1 : 0) + (track.isForced ? 10 : 0)
    }

    private static func canonicalCode(_ raw: String) -> String? {
        let lower = raw.lowercased()
        guard lower.count >= 2, lower.count <= 3 else { return nil }
        guard lower.allSatisfy(\.isLetter) else { return nil }
        let code = Locale(identifier: lower).language.languageCode?.identifier ?? lower
        guard code.count == 2 || code.count == 3 else { return nil }
        guard !invalidCodes.contains(code) else { return nil }
        return canonicalOverrides[code] ?? code
    }

    private static func normalize(_ raw: String) -> String {
        raw.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        .replacingOccurrences(of: "_", with: "-")
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased()
    }

    private static func tokens(_ value: String) -> [String] {
        value
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
