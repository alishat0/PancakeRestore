import SwiftUI

struct ReadableWidth: ViewModifier {
    @Environment(\.horizontalSizeClass) private var sizeClass
    var background: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if sizeClass == .regular {
            content
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
                .background(background.ignoresSafeArea())
        } else {
            content
        }
    }
}

extension View {
    func readableWidth(background: Color = Color(.systemGroupedBackground)) -> some View {
        modifier(ReadableWidth(background: background))
    }
}

@MainActor
enum IconCache {
    private static let images = NSCache<NSURL, UIImage>()

    static func cached(_ url: URL) -> UIImage? {
        images.object(forKey: url as NSURL)
    }

    static func load(_ url: URL) async -> UIImage? {
        if let image = cached(url) { return image }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = UIImage(data: data) else { return nil }
        images.setObject(image, forKey: url as NSURL)
        return image
    }
}

struct AppIcon: View {
    var url: URL?
    var size: CGFloat
    @State private var image: UIImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
        ZStack {
            Color(.secondarySystemFill)
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "app.dashed")
                    .font(.system(size: size * 0.5))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color(.separator), lineWidth: 0.5))
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            image = IconCache.cached(url)
            if image == nil { image = await IconCache.load(url) }
        }
    }
}

@MainActor
func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

struct AppMenu: ViewModifier {
    @EnvironmentObject private var model: AppModel
    var app: AppSummary

    func body(content: Content) -> some View {
        content.contextMenu {
            Button {
                model.toggleFavourite(app)
            } label: {
                if model.isFavourite(app) {
                    Label("Remove from Favourites", systemImage: "star.slash")
                } else {
                    Label("Add to Favourites", systemImage: "star")
                }
            }
            if let url = app.storeURL {
                ShareLink(item: url) { Label("Share App Store Link", systemImage: "square.and.arrow.up") }
                Button {
                    UIPasteboard.general.string = String(app.id)
                } label: { Label("Copy App ID", systemImage: "number") }
            }
            if !app.bundleId.isEmpty {
                Button {
                    UIPasteboard.general.string = app.bundleId
                } label: { Label("Copy Bundle ID", systemImage: "doc.on.doc") }
            }
        }
    }
}

extension View {
    func appMenu(_ app: AppSummary) -> some View {
        modifier(AppMenu(app: app))
    }
}

struct AppRow: View {
    var app: AppSummary

    var body: some View {
        HStack(spacing: 12) {
            AppIcon(url: app.artworkURL, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.title)
                    .lineLimit(1)
                Text(app.developer.isEmpty ? app.bundleId : app.developer)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if !app.price.isEmpty {
                Text(app.price)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
