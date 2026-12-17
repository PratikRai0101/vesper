import SwiftUI

// MARK: - Palette & metrics

enum VesperTheme {
    /// True-black canvas for mini-LED / OLED displays.
    static let canvas = Color(red: 0, green: 0, blue: 0)
    /// Elevated card surface (#0E0F12).
    static let surface = Color(red: 14 / 255, green: 15 / 255, blue: 18 / 255)
    /// Nested / raised surface.
    static let surfaceElevated = Color(red: 22 / 255, green: 24 / 255, blue: 29 / 255)
    static let surfaceHighlight = Color(red: 30 / 255, green: 33 / 255, blue: 40 / 255)

    static let border = Color.white.opacity(0.10)
    static let borderSubtle = Color.white.opacity(0.06)
    static let borderStrong = Color.white.opacity(0.18)

    /// Warm cinematic champagne accent (no neon gradients).
    static let accent = Color(red: 232 / 255, green: 181 / 255, blue: 106 / 255)
    static let accentForeground = Color(red: 20 / 255, green: 16 / 255, blue: 9 / 255)

    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.68)
    static let textTertiary = Color.white.opacity(0.42)

    static let success = Color(red: 110 / 255, green: 211 / 255, blue: 154 / 255)
    static let warning = Color(red: 244 / 255, green: 189 / 255, blue: 108 / 255)
    static let danger = Color(red: 240 / 255, green: 118 / 255, blue: 118 / 255)
    static let info = Color(red: 128 / 255, green: 196 / 255, blue: 230 / 255)

    static let posterAspectRatio: CGFloat = 2.0 / 3.0
    static let backdropAspectRatio: CGFloat = 16.0 / 9.0

    static let cornerRadius: CGFloat = 14
    static let smallCornerRadius: CGFloat = 10
}

// MARK: - Typography

enum VesperFont {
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
}

// MARK: - Cached artwork

/// Artwork view backed by `VesperImageCache.shared`.
///
/// L1 memory-cache hits render synchronously on the very first frame (zero placeholder
/// flash when scrolling back or switching tabs). Uncached artwork loads through the
/// two-tier cache and fades in over 0.18s while the dark placeholder stays visible.
struct VesperCachedImage<Placeholder: View>: View {
    let url: URL?
    private let placeholder: Placeholder
    @State private var loadedImage: UIImage?
    @State private var loadedURL: URL?

    init(url: URL?, @ViewBuilder placeholder: () -> Placeholder) {
        self.url = url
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
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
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

        let image = await cache.image(for: targetURL)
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

struct VesperFilterChip: View {
    let title: String
    var count: Int? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(title)
                    .font(VesperFont.callout)
                if let count {
                    Text("\(count)")
                        .font(VesperFont.micro.monospacedDigit())
                        .opacity(0.7)
                }
            }
            .foregroundStyle(isSelected ? VesperTheme.accentForeground : VesperTheme.textSecondary)
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? VesperTheme.accent : Color.white.opacity(0.07))
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(isSelected ? Color.clear : VesperTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: isSelected)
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
                    .fill(Color.white.opacity(0.14))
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
