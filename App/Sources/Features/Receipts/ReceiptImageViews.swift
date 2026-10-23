import SwiftUI
import UIKit

/// Small receipt thumbnail loaded off the main thread from `ReceiptStore`.
/// Not `@MainActor` at type level: under Swift 5.9 that makes the memberwise init main-actor
/// isolated, and callers build it from nonisolated View helpers. Only `load()` needs the main actor.
struct ReceiptThumbnail: View {
    let fileName: String
    var size = CGSize(width: 56, height: 72)

    @State private var thumbnail: UIImage?
    @State private var didLoad = false

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(Color.secondary.opacity(0.15))
            .frame(width: size.width, height: size.height)
            .overlay {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else if didLoad {
                    Image(systemName: "doc.questionmark")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView()
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .accessibilityHidden(true)
            .task(id: fileName) { await load() }
    }

    @MainActor
    private func load() async {
        // `.task(id:)` re-runs when the row is reused for another file; don't show the old image.
        thumbnail = nil
        didLoad = false
        let name = fileName
        // 3x for Retina; aspect-fill so `scaledToFill` has enough pixels.
        let box = CGSize(width: size.width * 3, height: size.height * 3)
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let full = ReceiptStore.loadImage(fileName: name), full.size.width > 0, full.size.height > 0 else {
                return nil
            }
            let scale = max(box.width / full.size.width, box.height / full.size.height)
            let target = CGSize(width: full.size.width * scale, height: full.size.height * scale)
            return full.preparingThumbnail(of: target) ?? full
        }.value
        thumbnail = image
        didLoad = true
    }
}

/// Full-screen receipt viewer with pinch / double-tap zoom. (Not type-level `@MainActor`; see
/// `ReceiptThumbnail`.)
struct ReceiptImageViewer: View {
    let fileName: String

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var didLoad = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if let image {
                    ZoomableImageView(image: image)
                        .ignoresSafeArea(edges: .bottom)
                        .accessibilityLabel("Receipt image")
                        .accessibilityAddTraits(.isImage)
                } else if didLoad {
                    ContentUnavailableView(
                        "Receipt Image Missing",
                        systemImage: "doc.questionmark",
                        description: Text("The image file for this receipt couldn't be found on this iPhone.")
                    )
                } else {
                    ProgressView()
                }
            }
            .environment(\.colorScheme, .dark)
            .navigationTitle("Receipt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task(id: fileName) { await load() }
    }

    @MainActor
    private func load() async {
        let name = fileName
        image = await Task.detached(priority: .userInitiated) { ReceiptStore.loadImage(fileName: name) }.value
        didLoad = true
    }
}

/// `UIScrollView`-backed zoom: pinch 1x-5x, double-tap to zoom in / reset.
struct ZoomableImageView: UIViewRepresentable {
    let image: UIImage

    func makeUIView(context: Context) -> ZoomingImageScrollView {
        ZoomingImageScrollView(image: image)
    }

    func updateUIView(_ uiView: ZoomingImageScrollView, context: Context) {
        if uiView.imageView.image !== image {
            uiView.imageView.image = image
            uiView.setZoomScale(uiView.minimumZoomScale, animated: false)
            uiView.setNeedsLayout()
        }
    }
}

final class ZoomingImageScrollView: UIScrollView, UIScrollViewDelegate {
    let imageView = UIImageView()

    init(image: UIImage) {
        super.init(frame: .zero)
        imageView.image = image
        imageView.contentMode = .scaleAspectFit
        imageView.isUserInteractionEnabled = true
        addSubview(imageView)
        delegate = self
        minimumZoomScale = 1
        maximumZoomScale = 5
        bouncesZoom = true
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        backgroundColor = .black

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // At 1x the image view fills the visible area (aspect-fit); zooming scales it via transform.
        if zoomScale == minimumZoomScale {
            // `bounds.origin` is the content offset; the image view lives at the content origin.
            imageView.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        imageView
    }

    @objc private func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale {
            setZoomScale(minimumZoomScale, animated: true)
        } else {
            let point = gesture.location(in: imageView)
            let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
            let rect = CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                              width: size.width, height: size.height)
            zoom(to: rect, animated: true)
        }
    }
}
