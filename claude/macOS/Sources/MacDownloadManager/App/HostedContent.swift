import AppKit
import SwiftUI

/// Puts SwiftUI in a window without letting it change the window.
///
/// A hosting view that is itself the content of a window also sets the window's size, in the middle of laying it out. When
/// the two disagree by less than a point, macOS 27 goes round in circles and ends the app ("needing another Update
/// Constraints in Window pass"). Inside an ordinary view it leaves the window alone, and the app sets the size.
class HostedContent: NSViewController {
    fileprivate let hosting: NSHostingController<AnyView>

    init(_ content: some View) {
        hosting = NSHostingController(rootView: AnyView(content))
        hosting.sizingOptions = []
        hosting.sceneBridgingOptions = []
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        addChild(hosting)
        hosting.view.frame = view.bounds
        hosting.view.autoresizingMask = [.width, .height]
        view.addSubview(hosting.view)
    }
}

/// The content of a prompt's window, which is always as large as its content needs, in whole points.
/// A window with a zoom button keeps the size the user gives it, but never becomes too small for its content.
final class PromptContent: HostedContent {
    private let isResizable: Bool
    private var latest: ContentSizes?
    /// The size the window got because of its content. Another size means that the user has chosen one.
    private var given = NSSize.zero

    init(_ content: some View, isResizable: Bool) {
        self.isResizable = isResizable
        super.init(EmptyView())
        // An alert reaches up to the top of its window.
        hosting.safeAreaRegions = []
        hosting.rootView = AnyView(SizeReader(report: { [weak self] sizes in
            // Later, because this is said in the middle of a layout.
            Task { @MainActor in self?.follow(sizes) }
        }) {
            VStack(spacing: 0) { content }
        })
    }

    /// Before the window opens.
    func fit(_ window: NSWindow) {
        given = Self.whole(hosting.sizeThatFits(in: CGSize(width: CGFloat.infinity, height: .infinity)))
        window.setContentSize(given)
    }

    private func follow(_ sizes: ContentSizes) {
        // Nothing is left when the window is about to close.
        guard sizes != latest, sizes.ideal.width > 0, sizes.ideal.height > 0, let window = view.window else { return }
        latest = sizes
        let ideal = Self.whole(sizes.ideal), smallest = Self.whole(sizes.smallest)
        let now = window.contentRect(forFrameRect: window.frame).size
        var size = ideal
        if isResizable {
            window.contentMinSize = smallest
            if now != given { size = NSSize(width: max(now.width, smallest.width), height: max(now.height, smallest.height)) }
        }
        if size == ideal { given = ideal }
        guard size != now else { return }
        // The title bar stays where it is.
        var frame = window.frameRect(forContentRect: NSRect(origin: .zero, size: size))
        frame.origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
        window.setFrame(frame, display: true)
    }

    /// Rounded up, but not because of a calculation that ends in .0000001.
    private static func whole(_ size: CGSize) -> NSSize {
        NSSize(width: (size.width - 0.01).rounded(.up), height: (size.height - 0.01).rounded(.up))
    }
}

private struct ContentSizes: Equatable, Sendable {
    /// What the content would like, and the least it can do with.
    var ideal: CGSize, smallest: CGSize
}

/// Fills the space it gets, and tells the sizes of its content whenever they are worked out again.
private struct SizeReader: Layout {
    let report: @Sendable (ContentSizes) -> Void

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let ideal = subviews.first?.sizeThatFits(.unspecified) ?? .zero
        // Offered "as much as you like", it takes what the content would like.
        func side(_ offered: CGFloat?, _ ideal: CGFloat) -> CGFloat { offered.map { $0 < 10_000 ? $0 : ideal } ?? ideal }
        return CGSize(width: side(proposal.width, ideal.width), height: side(proposal.height, ideal.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let content = subviews.first else { return }
        content.place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
        report(ContentSizes(ideal: content.sizeThatFits(.unspecified), smallest: content.sizeThatFits(.zero)))
    }
}
