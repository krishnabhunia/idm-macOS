import DownloadCore
import SwiftUI

/// Everything under the toolbar: categories, the list, and the status bar.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTarget = false
    @AppStorage("sidebarWidth") private var sidebarWidth = 200.0

    static let smallestSize = CGSize(width: 640, height: 360)

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                SidebarView().frame(width: sidebarWidth)
                SidebarEdge(width: $sidebarWidth)
                Group {
                    if model.manager.items.isEmpty { FirstRunView() } else { DownloadTable() }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            StatusBar()
        }
        .overlay {
            if isDropTarget { Rectangle().strokeBorder(Theme.accent, lineWidth: 3).allowsHitTesting(false) }
        }
        .dropDestination(for: URL.self) { urls, _ in
            let links = urls.filter { !$0.isFileURL }
            model.add(links)
            return !links.isEmpty
        } isTargeted: { isDropTarget = $0 }
        // Buttons work on the selection, so it may only hold files that can be seen.
        .onChange(of: model.sidebar) { keepVisibleSelection() }
        .onChange(of: model.searchText) { keepVisibleSelection() }
    }

    private func keepVisibleSelection() {
        let visible = model.sidebar.files(in: model.manager.items, matching: model.searchText)
        model.selection.formIntersection(visible.map(\.id))
    }
}

/// The line between the sidebar and the list. Dragging it changes the width of the sidebar.
/// `HSplitView` gives the sidebar its largest width, not the one on the board.
private struct SidebarEdge: View {
    @Binding var width: Double
    @State private var widthBefore: Double?

    private static let widths = 150.0...300.0

    var body: some View {
        Divider()
            .overlay {
                Color.clear.frame(width: 9).contentShape(.rect)
                    .pointerStyle(.columnResize)
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let before = widthBefore ?? width
                            widthBefore = before
                            set(before + drag.translation.width)
                        }
                        .onEnded { _ in widthBefore = nil })
            }
            // Its easy-to-grab part lies over the edges of both neighbours.
            .zIndex(1)
            .accessibilityElement()
            .accessibilityLabel("Width of the sidebar")
            .accessibilityValue("\(Int(width))")
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: set(width + 20)
                case .decrement: set(width - 20)
                @unknown default: break
                }
            }
    }

    private func set(_ new: Double) { width = min(max(new, Self.widths.lowerBound), Self.widths.upperBound).rounded() }
}

/// Board B3.
private struct FirstRunView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "tray.and.arrow.down").font(.system(size: 44, weight: .light)).foregroundStyle(Theme.accent)
                .accessibilityHidden(true)
            Text("Add your first download").font(.system(size: 22, weight: .bold)).accessibilityAddTraits(.isHeader)
            Text("Paste a URL, drop a link anywhere in this window, or connect a browser so its downloads come here automatically.")
                .font(.system(size: 14)).foregroundStyle(Theme.secondaryText).multilineTextAlignment(.center).lineSpacing(3)
                .frame(maxWidth: 420)
            HStack(spacing: 8) {
                Button { model.open(.addURL) } label: { Label("Add URL", systemImage: "plus") }
                    .buttonStyle(.borderedProminent).tint(Theme.accentFill)
                Button { model.open(.settings(.browsers)) } label: { Label("Connect a browser", systemImage: "link") }
                    .buttonStyle(.bordered)
            }
            .labelStyle(.titleAndIcon)
            .controlSize(.large)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
    }
}
