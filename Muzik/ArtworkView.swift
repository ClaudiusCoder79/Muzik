import SwiftUI
import UIKit

/// Loads cover pictures and keeps recent ones in memory.
enum ArtworkStore {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 80
        return cache
    }()

    static func image(_ name: String) -> UIImage? {
        if let saved = cache.object(forKey: name as NSString) { return saved }
        guard let image = UIImage(contentsOfFile: Folders.artwork.appendingPathComponent(name).path) else { return nil }
        cache.setObject(image, forKey: name as NSString)
        return image
    }
}

struct ArtworkView: View {
    let name: String?
    var isBook = false
    var corner: CGFloat = 10

    @State private var image: UIImage?

    var body: some View {
        Color(.secondarySystemBackground)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image, image.size.width < image.size.height * 0.9 {
                    // Book covers are tall. Show all of it on a blurred background.
                    ZStack {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .blur(radius: 20)
                            .opacity(0.6)
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                    }
                } else if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: isBook ? "book.closed.fill" : "music.note")
                        .resizable()
                        .scaledToFit()
                        .padding()
                        .frame(maxWidth: 110, maxHeight: 110)
                        .foregroundStyle(.tertiary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
            .accessibilityHidden(true)
            .task(id: name) {
                guard let name else {
                    image = nil
                    return
                }
                image = await Task.detached { ArtworkStore.image(name) }.value
            }
    }
}
