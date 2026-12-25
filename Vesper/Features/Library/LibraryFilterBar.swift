import SwiftUI

/// Pill-shaped menu label matching the board's dropdown chips.
struct LibraryDropdownLabel: View {
    let title: String
    var isActive: Bool = false
    var showsChevron: Bool = true

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .lineLimit(1)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .bold))
            }
        }
        .foregroundStyle(.white)
        .padding(.leading, 18)
        .padding(.trailing, showsChevron ? 14 : 18)
        .frame(minHeight: VesperLayout.chipHeight)
        .background(
            Capsule(style: .continuous)
                .fill(isActive ? VesperTheme.accent.opacity(0.22) : VesperTheme.chipFill)
        )
        .contentShape(Capsule(style: .continuous))
    }
}

/// The quiet "Surprise me" pill from the Library boards.
struct LibrarySurpriseButton: View {
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Surprise me")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 20)
                .frame(minHeight: 44)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.16))
                )
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel("Surprise me, pick a random unwatched Title")
    }
}

/// Search field used in the Library bars.
struct LibrarySearchField: View {
    @Binding var text: String
    @FocusState.Binding var isFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(VesperTheme.textSecondary)
            TextField(
                "",
                text: $text,
                prompt: Text("Search your Library").foregroundStyle(VesperTheme.textSecondary)
            )
            .font(.system(size: 17))
            .foregroundStyle(VesperTheme.textPrimary)
            .tint(VesperTheme.accent)
            .focused($isFocused)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel("Search your Library")
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Library search")
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 4)
        .frame(minHeight: 48)
        .background(
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.10))
        )
    }
}

// MARK: - Landscape bar

struct LibraryLandscapeBar: View {
    @Binding var kindFilter: LibraryFilter
    @Binding var statusFilter: LibraryStatusFilter
    @Binding var genreFilter: String?
    @Binding var sort: LibrarySort
    let genreOptions: [String]
    let hasActiveFilters: Bool
    let showsSearchField: Bool
    let canSurprise: Bool
    let onToggleSearch: () -> Void
    let onReset: () -> Void
    let onSurprise: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(LibraryFilter.allCases) { option in
                VesperFilterChip(title: option.title, isSelected: kindFilter == option) {
                    kindFilter = option
                }
            }

            Spacer().frame(width: 12)

            Menu {
                ForEach(LibraryStatusFilter.allCases) { option in
                    Button {
                        statusFilter = option
                    } label: {
                        if statusFilter == option {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                LibraryDropdownLabel(
                    title: statusFilter.title,
                    isActive: statusFilter != .all
                )
            }
            .accessibilityLabel("Status: \(statusFilter.title)")

            Menu {
                Button {
                    genreFilter = nil
                } label: {
                    if genreFilter == nil {
                        Label("All genres", systemImage: "checkmark")
                    } else {
                        Text("All genres")
                    }
                }
                if !genreOptions.isEmpty {
                    Divider()
                    ForEach(genreOptions, id: \.self) { genre in
                        Button {
                            genreFilter = genre
                        } label: {
                            if genreFilter == genre {
                                Label(genre, systemImage: "checkmark")
                            } else {
                                Text(genre)
                            }
                        }
                    }
                }
            } label: {
                LibraryDropdownLabel(
                    title: genreFilter ?? "All genres",
                    isActive: genreFilter != nil
                )
            }
            .accessibilityLabel("Genre: \(genreFilter ?? "All genres")")

            Menu {
                ForEach(LibrarySort.allCases) { option in
                    Button {
                        sort = option
                    } label: {
                        if sort == option {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                LibraryDropdownLabel(title: sort.shortTitle)
            }
            .accessibilityLabel("Sort: \(sort.title)")

            Spacer(minLength: 8)

            Button(action: onToggleSearch) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(showsSearchField ? Color.black : Color.white)
                    .frame(width: 44, height: 44)
                    .background(
                        Circle().fill(showsSearchField ? Color.white : Color.white.opacity(0.10))
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Search your Library")

            if hasActiveFilters && !showsSearchField {
                VesperQuietButton(title: "Reset", action: onReset)
            }

            LibrarySurpriseButton(isEnabled: canSurprise, action: onSurprise)
        }
    }
}

// MARK: - Portrait bar and filter sheet

struct LibraryPortraitBar: View {
    @Binding var kindFilter: LibraryFilter
    let hasActiveFilters: Bool
    let canSurprise: Bool
    let onOpenFilters: () -> Void
    let onSurprise: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                kinds
                Spacer(minLength: 8)
                actions
            }
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) { kinds }
                HStack(spacing: 8) { actions }
            }
        }
    }

    private var kinds: some View {
        ForEach(LibraryFilter.allCases) { option in
            VesperFilterChip(title: option.title, isSelected: kindFilter == option) {
                kindFilter = option
            }
        }
    }

    @ViewBuilder
    private var actions: some View {
            Button(action: onOpenFilters) {
                HStack(spacing: 6) {
                    Text("Filter")
                        .font(.system(size: 15, weight: .semibold))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .background(
                    Capsule(style: .continuous)
                        .fill(hasActiveFilters ? VesperTheme.accent.opacity(0.30) : VesperTheme.chipFill)
                )
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filter and sort your Library")

            LibrarySurpriseButton(isEnabled: canSurprise, action: onSurprise)
    }
}

/// Sheet opened by "Filter" in portrait and compact layouts: status, genre,
/// sorting and a Library search field.
struct LibraryFilterSheet: View {
    @Binding var statusFilter: LibraryStatusFilter
    @Binding var genreFilter: String?
    @Binding var sort: LibrarySort
    @Binding var searchText: String
    let genreOptions: [String]
    let onReset: () -> Void
    let onClose: () -> Void
    @FocusState private var searchFocused: Bool

    var body: some View {
        ZStack {
            VesperTheme.pageBackground.ignoresSafeArea()
            ScrollView {
                VesperSheetCard(title: "Filter", onClose: onClose) {
                    VStack(alignment: .leading, spacing: 22) {
                        LibrarySearchField(text: $searchText, isFocused: $searchFocused)

                        VStack(alignment: .leading, spacing: 10) {
                            Text("Status")
                                .font(.system(size: 15))
                                .foregroundStyle(VesperTheme.textSecondary)
                            chips {
                                ForEach(LibraryStatusFilter.allCases) { option in
                                    VesperFilterChip(title: option.title, isSelected: statusFilter == option) {
                                        statusFilter = option
                                    }
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("Genre")
                                .font(.system(size: 15))
                                .foregroundStyle(VesperTheme.textSecondary)
                            chips {
                                VesperFilterChip(title: "All genres", isSelected: genreFilter == nil) {
                                    genreFilter = nil
                                }
                                ForEach(genreOptions, id: \.self) { genre in
                                    VesperFilterChip(title: genre, isSelected: genreFilter == genre) {
                                        genreFilter = genre
                                    }
                                }
                            }
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("Sort")
                                .font(.system(size: 15))
                                .foregroundStyle(VesperTheme.textSecondary)
                            chips {
                                ForEach(LibrarySort.allCases) { option in
                                    VesperFilterChip(title: option.title, isSelected: sort == option) {
                                        sort = option
                                    }
                                }
                            }
                        }

                        Button {
                            onReset()
                        } label: {
                            Text("Reset filters")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(VesperTheme.textSecondary)
                                .frame(minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Reset Library filters")
                    }
                }
                .padding(24)
            }
        }
        .presentationBackground(VesperTheme.pageBackground)
    }

    private func chips<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                content()
            }
        }
        .scrollClipDisabled()
    }
}
