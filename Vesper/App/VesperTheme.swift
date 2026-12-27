import SwiftUI

// MARK: - Palette & metrics

/// Design tokens taken from the Vesper boards. Colours are exact sRGB values.
enum VesperTheme {
    // Surfaces
    /// True-black canvas behind full-bleed artwork and playback.
    static let canvas = Color(red: 0, green: 0, blue: 0)
    /// Page background behind standard screens (#0B0C0F).
    static let pageBackground = Color(red: 11 / 255, green: 12 / 255, blue: 15 / 255)
    /// Card and sheet surface (#1B1C21).
    static let sheet = Color(red: 27 / 255, green: 28 / 255, blue: 33 / 255)
    /// Raised panel inside a sheet (#17181C).
    static let panel = Color(red: 23 / 255, green: 24 / 255, blue: 28 / 255)
    /// Centred confirmation dialog surface (#24262C).
    static let dialog = Color(red: 36 / 255, green: 38 / 255, blue: 44 / 255)

    // Legacy surface names kept so every screen shares one palette.
    static let surface = sheet
    static let surfaceElevated = dialog
    static let surfaceHighlight = Color(red: 46 / 255, green: 48 / 255, blue: 56 / 255)

    // Fills
    static let glassFill = Color(red: 38 / 255, green: 40 / 255, blue: 46 / 255).opacity(0.72)
    static let menuFill = Color(red: 44 / 255, green: 46 / 255, blue: 54 / 255).opacity(0.92)
    static let accountMenuFill = Color(red: 30 / 255, green: 32 / 255, blue: 38 / 255).opacity(0.96)
    static let fieldFill = Color.white.opacity(0.10)
    static let chipFill = Color.white.opacity(0.10)
    static let secondaryFill = Color.white.opacity(0.16)
    static let placeholderFill = Color.white.opacity(0.09)
    static let scrim = Color.black.opacity(0.55)

    // Lines
    static let border = Color.white.opacity(0.12)
    static let borderSubtle = Color.white.opacity(0.08)
    static let borderStrong = Color.white.opacity(0.24)
    static let divider = Color.white.opacity(0.12)

    // Brand & semantics
    /// Warm champagne accent (#E8B56A).
    static let accent = Color(red: 232 / 255, green: 181 / 255, blue: 106 / 255)
    static let accentForeground = Color(red: 20 / 255, green: 16 / 255, blue: 9 / 255)
    /// Danger text on cards and icons (#FF8A80).
    static let danger = Color(red: 255 / 255, green: 138 / 255, blue: 128 / 255)
    /// Destructive action label inside dialogs (#FFA79E).
    static let destructiveText = Color(red: 255 / 255, green: 167 / 255, blue: 158 / 255)
    /// Destructive action fill inside dialogs (rgba(255,112,100,.18)).
    static let destructiveFill = Color(red: 1, green: 112 / 255, blue: 100 / 255).opacity(0.18)

    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.72)
    static let textTertiary = Color.white.opacity(0.48)
    static let onDarkSecondary = Color.white.opacity(0.68)
    static let onDarkBody = Color.white.opacity(0.80)
    static let onDarkHero = Color.white.opacity(0.92)

    static let success = Color(red: 110 / 255, green: 211 / 255, blue: 154 / 255)
    static let warning = Color(red: 244 / 255, green: 189 / 255, blue: 108 / 255)
    static let info = Color(red: 128 / 255, green: 196 / 255, blue: 230 / 255)

    static let posterAspectRatio: CGFloat = 2.0 / 3.0
    static let backdropAspectRatio: CGFloat = 16.0 / 9.0

    static let cornerRadius: CGFloat = 14
    static let smallCornerRadius: CGFloat = 12
}

/// Corner radii measured on the boards.
enum VesperRadius {
    static let poster: CGFloat = 12
    static let card: CGFloat = 14
    static let field: CGFloat = 18
    static let chip: CGFloat = 22
    static let button: CGFloat = 27
    static let menu: CGFloat = 22
    static let sheet: CGFloat = 32
    static let dialog: CGFloat = 36
    static let thumb: CGFloat = 8
    static let circle: CGFloat = 999
}

/// Screen margins, control heights and minimum tap targets.
enum VesperLayout {
    static let landscapeMargin: CGFloat = 48
    static let portraitMargin: CGFloat = 40
    static let compactMargin: CGFloat = 24
    static let sectionSpacing: CGFloat = 36
    static let heroTopBarHeight: CGFloat = 52
    static let topBarTop: CGFloat = 22
    static let profileButtonSize: CGFloat = 44
    static let primaryButtonHeight: CGFloat = 54
    static let glassButtonHeight: CGFloat = 54
    static let backButtonSize: CGFloat = 48
    static let iconButtonSize: CGFloat = 54
    static let rowButtonSize: CGFloat = 48
    static let minTapTarget: CGFloat = 44
    static let chipHeight: CGFloat = 44
    static let toggleWidth: CGFloat = 56
    static let toggleHeight: CGFloat = 34
    static let toggleThumb: CGFloat = 28
    static let toggleTapWidth: CGFloat = 60
    static let switchRowHeight: CGFloat = 78
    static let listRowMinHeight: CGFloat = 58
    static let dialogWidth: CGFloat = 500
    static let sheetWidth: CGFloat = 620
    static let menuWidth: CGFloat = 368
    static let progressHeight: CGFloat = 4
    static let storageBarHeight: CGFloat = 14

    static func margin(for layout: VesperLayoutClass) -> CGFloat {
        switch layout {
        case .landscape: return landscapeMargin
        case .portrait: return portraitMargin
        case .compact: return compactMargin
        }
    }
}

/// Width breakpoints from the rules: landscape board at >= 1000 pt, portrait
/// board from 700, single column below.
enum VesperLayoutClass: Equatable {
    case landscape
    case portrait
    case compact

    init(width: CGFloat) {
        if width >= 1000 {
            self = .landscape
        } else if width >= 700 {
            self = .portrait
        } else {
            self = .compact
        }
    }

    var horizontalMargin: CGFloat { VesperLayout.margin(for: self) }
    var isCompact: Bool { self == .compact }
}

// MARK: - Typography

/// Type scale from the boards. SF Pro through the system font.
enum VesperFont {
    // New board scale
    static let heroTitle = Font.system(size: 66, weight: .heavy)
    static let heroSubline = Font.system(size: 16, weight: .semibold)
    static let heroSentence = Font.system(size: 17, weight: .regular)
    static let sectionTitle = Font.system(size: 22, weight: .bold)
    static let cardTitle = Font.system(size: 17, weight: .bold)
    static let cardTitleSmall = Font.system(size: 16, weight: .semibold)
    static let cardLabel = Font.system(size: 14, weight: .regular)
    static let cardSub = Font.system(size: 14, weight: .regular)
    static let navLabel = Font.system(size: 16, weight: .semibold)
    static let primaryButton = Font.system(size: 18, weight: .bold)
    static let glassButton = Font.system(size: 17, weight: .bold)
    static let quietButton = Font.system(size: 15, weight: .semibold)
    static let chip = Font.system(size: 15, weight: .semibold)
    static let listTitle = Font.system(size: 18, weight: .semibold)
    static let listSub = Font.system(size: 15, weight: .regular)
    static let rowTitle = Font.system(size: 17, weight: .semibold)
    static let rowSub = Font.system(size: 14, weight: .regular)
    static let sheetTitle = Font.system(size: 34, weight: .heavy)
    static let dialogTitle = Font.system(size: 28, weight: .heavy)
    static let pageTitle = Font.system(size: 44, weight: .heavy)
    static let messageTitle = Font.system(size: 52, weight: .heavy)
    static let messageBody = Font.system(size: 19, weight: .regular)
    static let fieldLabel = Font.system(size: 15, weight: .regular)
    static let fieldText = Font.system(size: 18, weight: .medium)
    static let footnote = Font.system(size: 16, weight: .regular)
    static let captionSmall = Font.system(size: 13, weight: .regular)

    // Legacy names preserved for existing screens.
    static func hero(_ size: CGFloat = 52) -> Font {
        .system(size: size, weight: .heavy, design: .default)
    }

    static let display = Font.system(size: 32, weight: .bold)
    static let title = Font.system(size: 24, weight: .bold)
    static let section = Font.system(size: 20, weight: .bold)
    static let headline = Font.system(size: 16, weight: .semibold)
    static let body = Font.system(size: 15, weight: .regular)
    static let callout = Font.system(size: 13, weight: .medium)
    static let caption = Font.system(size: 12, weight: .medium)
    static let micro = Font.system(size: 11, weight: .semibold)
    static let code = Font.system(size: 15, weight: .semibold, design: .monospaced)
}

// MARK: - Formatting

enum VesperFormat {
    static func durationText(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded())
        guard total > 0 else { return "0m" }
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(max(1, minutes))m"
    }

    static func timecode(_ seconds: TimeInterval) -> String {
        let total = Int(max(0, seconds).rounded(.down))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }

    static func bytes(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: max(0, bytes))
    }

    static func speed(_ bytesPerSecond: Int64) -> String {
        "\(bytes(max(0, bytesPerSecond)))/s"
    }

    static func year(from releaseDate: String?) -> String? {
        guard let releaseDate, releaseDate.count >= 4 else { return nil }
        let prefix = String(releaseDate.prefix(4))
        return Int(prefix) != nil ? prefix : nil
    }

    static func shortDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    static func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    static func runtime(minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        return "\(minutes)m"
    }

    /// Board wording for a duration: "12 min" (not "12m").
    static func minutesText(_ minutes: Int?) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        return "\(minutes) min"
    }
}

// MARK: - Cached artwork

extension VerticalAlignment {
    private enum PosterFocus: AlignmentID {
        /// Posters carry their faces in the upper part and the title low down.
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context.height * 0.2
        }
    }

    /// Lines up the upper part of a tall picture with the frame it is cut to.
    static let posterFocus = VerticalAlignment(PosterFocus.self)
}

/// What a picture does in a frame of another shape.
enum ArtworkShape {
    case crop
    /// Stands there whole over a blurred copy of itself when a crop would cost
    /// too much: a poster in a wide card, a still in a tall one.
    case whole(Alignment)
    /// Only the blurred copy.
    case blurred
}

/// Artwork view backed by `VesperImageCache.shared`.
///
/// L1 memory-cache hits render synchronously on the very first frame (zero placeholder
/// flash when scrolling back or switching tabs). Uncached artwork loads through the
/// two-tier cache and fades in over 0.18s while the dark placeholder stays visible.
struct VesperCachedImage<Placeholder: View>: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var alignment: Alignment = .center
    var shape: ArtworkShape = .crop
    private let placeholder: Placeholder
    @State private var loadedImage: UIImage?
    @State private var loadedURL: URL?

    init(
        url: URL?,
        contentMode: ContentMode = .fill,
        alignment: Alignment = .center,
        shape: ArtworkShape = .crop,
        @ViewBuilder placeholder: () -> Placeholder
    ) {
        self.url = url
        self.contentMode = contentMode
        self.alignment = alignment
        self.shape = shape
        self.placeholder = placeholder()
        if let url, let cached = VesperImageCache.shared.cachedImage(for: url) {
            _loadedImage = State(initialValue: cached)
            _loadedURL = State(initialValue: url)
        } else {
            _loadedImage = State(initialValue: nil)
            _loadedURL = State(initialValue: nil)
        }
    }

    /// Prefers the state-bound image for the current URL, falling back to a synchronous
    /// L1 lookup so first-frame renders never flash a placeholder for cached artwork.
    private var currentImage: UIImage? {
        guard let url else { return nil }
        if let loadedImage, loadedURL == url {
            return loadedImage
        }
        return VesperImageCache.shared.cachedImage(for: url)
    }

    var body: some View {
        Color.clear
            .overlay {
                ZStack {
                    if let image = currentImage {
                        shaped(image)
                            .transition(.opacity)
                    } else {
                        placeholder
                            .transition(.opacity)
                    }
                }
            }
            .clipped()
            .task(id: url) {
                await load(url)
            }
    }

    @ViewBuilder
    private func shaped(_ image: UIImage) -> some View {
        switch shape {
        case .crop:
            filling(image)
        case .blurred:
            blurred(image)
        case .whole(let place):
            GeometryReader { proxy in
                if SoftFill.isNeeded(picture: image.size, frame: proxy.size) {
                    blurred(image)
                        .overlay(alignment: place) {
                            Image(uiImage: image)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                        }
                } else {
                    filling(image)
                }
            }
        }
    }

    private func filling(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: contentMode)
            .frame(
                minWidth: isCutPoster(image) ? 0 : nil,
                maxWidth: .infinity,
                minHeight: isCutPoster(image) ? 0 : nil,
                maxHeight: .infinity,
                alignment: isCutPoster(image) ? posterAlignment : alignment
            )
    }

    private func blurred(_ image: UIImage) -> some View {
        Color.clear
            .overlay {
                Image(uiImage: SoftFill.picture(for: image))
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            }
            .overlay(Color.black.opacity(0.55))
            .clipped()
    }

    /// Titles without a wide still fall back to their poster. Cut from the
    /// middle, a poster in a wide frame loses the heads of the people on it.
    /// The minimum of 0 keeps the frame from growing to the picture's size,
    /// which would centre it whatever the alignment.
    private func isCutPoster(_ image: UIImage) -> Bool {
        contentMode == .fill && image.size.height > image.size.width
    }

    private var posterAlignment: Alignment {
        Alignment(
            horizontal: alignment.horizontal,
            vertical: alignment.vertical == .center ? .posterFocus : alignment.vertical
        )
    }

    @MainActor
    private func load(_ targetURL: URL?) async {
        guard let targetURL else {
            loadedImage = nil
            loadedURL = nil
            return
        }

        let cache = VesperImageCache.shared
        if let cached = cache.cachedImage(for: targetURL) {
            if loadedURL != targetURL || loadedImage !== cached {
                loadedImage = cached
                loadedURL = targetURL
            }
            return
        }

        if loadedURL != targetURL {
            loadedImage = nil
            loadedURL = nil
        }

        // Artwork that failed on a weak connection is tried again while it is
        // on screen; a row does not load a second time by itself.
        var image = await cache.image(for: targetURL)
        for delay in VesperImageCache.laterAttempts where image == nil {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            image = await cache.image(for: targetURL)
        }
        guard !Task.isCancelled else { return }

        guard let image else {
            if loadedURL == targetURL {
                loadedImage = nil
                loadedURL = nil
            }
            return
        }

        withAnimation(.easeOut(duration: 0.18)) {
            loadedImage = image
            loadedURL = targetURL
        }
    }
}

// MARK: - Async artwork

struct AsyncPosterImage: View {
    let url: URL?
    var cornerRadius: CGFloat = VesperTheme.smallCornerRadius

    init(path: String?, size: String = "w500", cornerRadius: CGFloat = VesperTheme.smallCornerRadius) {
        self.url = TMDBImageURL.poster(path, size: size)
        self.cornerRadius = cornerRadius
    }

    init(url: URL?, cornerRadius: CGFloat = VesperTheme.smallCornerRadius) {
        self.url = url
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        Color.clear
            .aspectRatio(VesperTheme.posterAspectRatio, contentMode: .fit)
            .overlay {
                ZStack {
                    VesperTheme.surfaceElevated
                    VesperCachedImage(url: url) {
                        placeholder
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [VesperTheme.surfaceElevated, VesperTheme.surface],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "film")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(VesperTheme.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AsyncBackdropImage: View {
    let url: URL?
    var cornerRadius: CGFloat = VesperTheme.smallCornerRadius

    init(path: String?, size: String = "w780", cornerRadius: CGFloat = VesperTheme.smallCornerRadius) {
        self.url = TMDBImageURL.backdrop(path, size: size)
        self.cornerRadius = cornerRadius
    }

    init(url: URL?, cornerRadius: CGFloat = VesperTheme.smallCornerRadius) {
        self.url = url
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        Color.clear
            .aspectRatio(VesperTheme.backdropAspectRatio, contentMode: .fit)
            .overlay {
                ZStack {
                    VesperTheme.surfaceElevated
                    VesperCachedImage(url: url) {
                        placeholder
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [VesperTheme.surfaceElevated, VesperTheme.surface],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(VesperTheme.textTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Shared controls

struct VesperCard<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                    .fill(VesperTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: VesperTheme.cornerRadius, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )
    }
}

struct VesperBadge: View {
    let text: String
    var systemImage: String? = nil
    var tint: Color = VesperTheme.textSecondary
    var filled: Bool = false
    /// Adds a dark backing so the text stays readable over posters and stills.
    var onArtwork: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .bold))
            }
            Text(text)
                .font(VesperFont.micro)
                .lineLimit(1)
        }
        .foregroundStyle(filled ? VesperTheme.accentForeground : tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(filled ? tint : tint.opacity(0.14))
        )
        .background(.black.opacity(onArtwork ? 0.65 : 0), in: Capsule(style: .continuous))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(tint.opacity(filled ? 0 : 0.28), lineWidth: 1)
        )
    }
}

struct VesperPrimaryButtonStyle: ButtonStyle {
    var fullWidth: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(VesperFont.headline)
            .foregroundStyle(VesperTheme.accentForeground)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(VesperTheme.accent.opacity(configuration.isPressed ? 0.82 : 1))
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct VesperSecondaryButtonStyle: ButtonStyle {
    var fullWidth: Bool = false
    var tint: Color = VesperTheme.textPrimary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(VesperFont.callout)
            .foregroundStyle(tint)
            .padding(.horizontal, 15)
            .padding(.vertical, 10)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.white.opacity(configuration.isPressed ? 0.16 : 0.09))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(VesperTheme.border, lineWidth: 1)
            )
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct VesperDestructiveButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(VesperFont.callout)
            .foregroundStyle(VesperTheme.danger)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(VesperTheme.danger.opacity(configuration.isPressed ? 0.25 : 0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(VesperTheme.danger.opacity(0.3), lineWidth: 1)
            )
    }
}

struct VesperIconButtonStyle: ButtonStyle {
    var tint: Color = VesperTheme.textPrimary

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 34, height: 34)
            .background(
                Circle().fill(Color.white.opacity(configuration.isPressed ? 0.18 : 0.09))
            )
            .overlay(Circle().strokeBorder(VesperTheme.border, lineWidth: 1))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct VesperProgressBar: View {
    let value: Double
    var tint: Color = VesperTheme.accent
    var height: CGFloat = 4

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.28))
                Capsule(style: .continuous)
                    .fill(tint)
                    .frame(width: max(0, min(1, value)) * proxy.size.width)
            }
        }
        .frame(height: height)
    }
}

struct VesperEmptyState: View {
    let systemImage: String
    let title: String
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: 30, weight: .medium))
                .foregroundStyle(VesperTheme.textTertiary)
            Text(title)
                .font(VesperFont.headline)
                .foregroundStyle(VesperTheme.textPrimary)
            Text(message)
                .font(VesperFont.callout)
                .foregroundStyle(VesperTheme.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(VesperSecondaryButtonStyle())
                    .padding(.top, 4)
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }
}

struct VesperMessageBanner: View {
    enum Tone {
        case info
        case success
        case warning
        case error

        var color: Color {
            switch self {
            case .info: return VesperTheme.info
            case .success: return VesperTheme.success
            case .warning: return VesperTheme.warning
            case .error: return VesperTheme.danger
            }
        }

        var icon: String {
            switch self {
            case .info: return "info.circle.fill"
            case .success: return "checkmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .error: return "xmark.octagon.fill"
            }
        }
    }

    let tone: Tone
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: tone.icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tone.color)
                .padding(.top, 1)
            Text(message)
                .font(VesperFont.callout)
                .foregroundStyle(VesperTheme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(VesperSecondaryButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(tone.color.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(tone.color.opacity(0.32), lineWidth: 1)
        )
    }
}

struct TitlePosterCard: View {
    let title: Title
    var width: CGFloat? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                AsyncPosterImage(path: title.posterPath, size: "w342", cornerRadius: 12)
                if let rating = title.rating, rating > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8, weight: .bold))
                        Text(String(format: "%.1f", rating))
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .padding(6)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if title.kind == .series {
                    VesperBadge(text: "Series", tint: VesperTheme.info, onArtwork: true)
                        .padding(7)
                }
            }
            // A fixed size keeps posters equal next to cards with longer text.
            .frame(width: width, height: width.map { $0 / VesperTheme.posterAspectRatio })

            Text(title.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(VesperTheme.textPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            if let year = VesperFormat.year(from: title.releaseDate) {
                Text(year)
                    .font(VesperFont.caption)
                    .foregroundStyle(VesperTheme.textSecondary)
            }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(Rectangle())
    }
}

// MARK: - Environment-less fallback helper

extension View {
    /// Applies the true-black Vesper canvas behind a scrolling screen.
    func vesperCanvas() -> some View {
        background(VesperTheme.canvas.ignoresSafeArea())
    }
}

extension VesperLayoutClass {
    /// The hero height in landscape that leaves room for the whole row of three
    /// below it: 16:9 pictures with their titles.
    func heroHeightAboveThreeRow(in size: CGSize) -> CGFloat {
        let card = (size.width - horizontalMargin * 2 - 42) / 3
        return max(430, size.height - 146 - card / VesperTheme.backdropAspectRatio)
    }
}
