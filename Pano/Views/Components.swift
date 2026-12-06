// Small views shared by several screens.

import SwiftUI

struct RoundIconButton: View {
    let symbol: String
    let label: LocalizedStringKey
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 44

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .frame(width: size, height: size)
                .background(Theme.Scrim.light, in: Circle())
                .foregroundStyle(.white)
        }
        .accessibilityLabel(label)
    }
}

struct PillButtonStyle: ButtonStyle {
    var foreground: Color = .white
    var background: Color = Theme.panelRaised

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 12)
            .frame(minHeight: 32)
            .background(background, in: Capsule())
            .foregroundStyle(foreground)
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct ProjectThumbnail: View {
    let projectID: UUID
    /// Changes after an edit, which reloads the thumbnail.
    let version: Date
    @State private var image: UIImage?

    var body: some View {
        // The flexible background sets the size and the image is an overlay: otherwise `.scaledToFill()`
        // reports the wide panorama's natural width to layout and the card overflows the screen.
        Theme.panel
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                }
            }
            .clipped()
            .task(id: version) {
                let url = ProjectStore.thumbnailURL(for: projectID)
                image = await Task.detached(priority: .utility) { UIImage(contentsOfFile: url.path) }.value
            }
    }
}

/// `holding` is true while a finger is on the preview. Fires only after 0.25 s so ordinary taps
/// (fragment selection) are not intercepted.
struct HoldToCompare: ViewModifier {
    @GestureState private var pressed = false
    let onChange: (Bool) -> Void

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.25)
                    .sequenced(before: DragGesture(minimumDistance: 0))
                    .updating($pressed) { value, state, _ in
                        if case .second(true, _) = value { state = true }
                    }
            )
            .onChange(of: pressed) { _, value in onChange(value) }
    }
}

extension View {
    func holdToCompare(_ onChange: @escaping (Bool) -> Void) -> some View {
        modifier(HoldToCompare(onChange: onChange))
    }
}

struct CompareBadge: View {
    let showingBefore: Bool

    var body: some View {
        Group {
            if showingBefore { Text("Before") } else { Text("Hold to compare") }
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Theme.Scrim.strong, in: Capsule())
        .foregroundStyle(.white)
        .allowsHitTesting(false)
    }
}

/// System share sheet for a file that exists only once sharing starts; `ShareLink` needs its item up front.
struct ActivityView: UIViewControllerRepresentable {
    let url: URL
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in onFinish() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct SeamOverlay: View {
    let seams: [[Int]]
    let sourceSize: CGSize

    var body: some View {
        Canvas { context, size in
            guard sourceSize.width > 0, sourceSize.height > 0 else { return }
            let sx = size.width / sourceSize.width, sy = size.height / sourceSize.height
            for seam in seams where !seam.isEmpty {
                var path = Path()
                for y in stride(from: 0, to: seam.count, by: 6) {
                    let p = CGPoint(x: CGFloat(seam[y]) * sx, y: CGFloat(y) * sy)
                    if y == 0 { path.move(to: p) } else { path.addLine(to: p) }
                }
                path.addLine(to: CGPoint(x: CGFloat(seam[seam.count - 1]) * sx, y: size.height))
                context.stroke(path, with: .color(Theme.accent.opacity(0.9)), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
            }
        }
        .allowsHitTesting(false)
    }
}
