import SwiftUI

/// The round face of a Profile, at any size.
struct VesperProfileAvatar: View {
    let picture: ProfilePicture?
    var size: CGFloat = 44

    var body: some View {
        ZStack {
            Circle().fill(VesperTheme.surfaceElevated)
            face
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var face: some View {
        switch picture {
        case .builtIn(let name):
            Image("face-\(name)").resizable().scaledToFill()
        case .person(let path, _):
            VesperCachedImage(url: TMDBImageURL.profile(path, size: "h632"), alignment: .top) { symbol }
        case .photo(let data):
            if let image = UIImage(data: data) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                symbol
            }
        case nil:
            symbol
        }
    }

    private var symbol: some View {
        Image(systemName: "person")
            .font(.system(size: size * 0.4, weight: .medium))
            .foregroundStyle(VesperTheme.textSecondary)
    }
}
