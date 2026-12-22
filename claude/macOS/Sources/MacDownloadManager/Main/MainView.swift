import DownloadCore
import SwiftUI

/// Everything under the toolbar: categories, the list, and the status bar.
struct MainView: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTarget = false

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                SidebarView()
                    .frame(minWidth: 150, idealWidth: 200, maxWidth: 340)
                Group {
                    if model.manager.items.isEmpty { FirstRunView() } else { DownloadTable() }
                }
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            StatusBar()
        }
        .frame(minWidth: 640, minHeight: 360)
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
