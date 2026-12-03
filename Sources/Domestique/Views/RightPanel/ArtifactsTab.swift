import AppKit
import ServerKit
import SwiftUI
import WebKit

/// What agents showed with show_artifact: HTML pages, Markdown, SVG and images, and live URLs (the
/// dev server). The newest one opens here by itself; the strip on top switches between them.
struct ArtifactsTab: View {
    let model: WorkspaceModel

    private var selected: Proto_Artifact? {
        model.artifacts.first { $0.id == model.selectedArtifactID } ?? model.artifacts.last
    }

    var body: some View {
        if model.artifacts.isEmpty {
            PanelMessage(
                text: "Nothing to show yet",
                detail: "When an agent shows you a page, document, diagram or the running app, it opens here.")
        } else {
            VStack(spacing: 0) {
                if model.artifacts.count > 1 { strip }
                if let a = selected {
                    ArtifactBar(model: model, artifact: a)
                    Hairline()
                    ArtifactContentView(model: model, artifact: a)
                        .id("\(a.id)@\(a.version)")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }

    private var strip: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.artifacts.reversed(), id: \.id) { a in
                        PillTab(title: a.title, selected: a.id == selected?.id) {
                            model.selectedArtifactID = a.id
                        }
                    }
                }
                .padding(.horizontal, 8)
            }
            .frame(height: 34)
            Hairline()
        }
    }
}

/// Title, kind and actions for the artifact on screen.
private struct ArtifactBar: View {
    let model: WorkspaceModel
    let artifact: Proto_Artifact

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11))
                .foregroundStyle(Theme.toolIcon)
            Text(artifact.title)
                .font(Theme.uiMedium)
                .foregroundStyle(Theme.text)
                .lineLimit(1)
                .truncationMode(.middle)
            if artifact.version > 1 {
                Text("v\(artifact.version)")
                    .font(Theme.tiny)
                    .foregroundStyle(Theme.text3)
            }
            Spacer(minLength: 6)
            if artifact.format == .url {
                IconButton(symbol: "arrow.clockwise", help: "Reload") {
                    model.artifactReloads[artifact.id, default: 0] += 1
                }
            }
            IconButton(symbol: "arrow.up.forward.app", help: "Open in browser") { openExternally() }
            IconButton(symbol: "xmark", help: "Remove") { remove() }
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
    }

    private var symbol: String {
        switch artifact.format {
        case .html: "safari"
        case .markdown: "doc.richtext"
        case .svg, .image: "photo"
        case .url: "globe"
        default: "doc.plaintext"
        }
    }

    private func openExternally() {
        if artifact.format == .url, let url = URL(string: artifact.url) {
            NSWorkspace.shared.open(url)
            return
        }
        guard let data = model.artifactCache["\(artifact.id)@\(artifact.version)"] else { return }
        let ext: String
        switch artifact.format {
        case .html: ext = "html"
        case .markdown: ext = "md"
        case .svg: ext = "svg"
        case .image: ext = artifact.mediaType.split(separator: "/").last.map(String.init) ?? "png"
        default: ext = "txt"
        }
        let dir = FileManager.default.temporaryDirectory.appending(path: "domestique-artifacts", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = artifact.title.replacingOccurrences(of: "/", with: "-")
        let file = dir.appending(path: "\(safe).\(ext)")
        do {
            try data.write(to: file)
            NSWorkspace.shared.open(file)
        } catch {
            model.app.alert = AppAlert(title: "Couldn't open the artifact", message: error.localizedDescription)
        }
    }

    private func remove() {
        guard let link = model.app.link(for: model.workspace) else { return }
        let ws = model.id.protoID, id = artifact.id
        Task {
            do {
                try await link.ready().removeArtifact(workspaceID: ws, artifactID: id)
            } catch {
                model.app.alert = AppAlert(title: "Couldn't remove the artifact", message: error.localizedDescription)
            }
        }
    }
}

/// Fetches an artifact version once (cached on the model) and shows it by format.
private struct ArtifactContentView: View {
    let model: WorkspaceModel
    let artifact: Proto_Artifact
    @State private var data: Data?
    @State private var error: String?

    private var key: String { "\(artifact.id)@\(artifact.version)" }

    var body: some View {
        Group {
            if artifact.format == .url {
                if let url = URL(string: artifact.url) {
                    WebView(source: .url(url), reload: model.artifactReloads[artifact.id, default: 0])
                } else {
                    PanelMessage(text: "Not a valid URL: \(artifact.url)", isError: true)
                }
            } else if let error {
                PanelMessage(text: error, isError: true)
            } else if let data {
                rendered(data)
            } else {
                PanelMessage(text: "Loading…")
            }
        }
        .task(id: key) { await load() }
    }

    @ViewBuilder private func rendered(_ data: Data) -> some View {
        let text = String(decoding: data, as: UTF8.self)
        switch artifact.format {
        case .html:
            WebView(source: .html(text), reload: 0)
        case .svg:
            WebView(source: .html(Self.svgPage(text)), reload: 0)
        case .image:
            if let image = NSImage(data: data) {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: image.size.width)
                        .padding(12)
                }
            } else {
                PanelMessage(text: "Couldn't read this image.", isError: true)
            }
        case .markdown:
            ScrollView {
                MarkdownView(text: text)
                    .textSelection(.enabled)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        default:
            ScrollView {
                Text(text)
                    .font(Theme.mono)
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func load() async {
        if artifact.format == .url { return }
        if let cached = model.artifactCache[key] {
            data = cached
            return
        }
        guard let link = model.app.link(for: model.workspace) else {
            error = "This workspace isn't on a Domestique server."
            return
        }
        do {
            let content = try await link.ready().artifact(workspaceID: model.id.protoID, artifactID: artifact.id)
            model.artifactCache[key] = content.data
            data = content.data
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// An SVG centred on a page that follows the app's appearance, scaled down to fit. One with a
    /// fixed width and height but no viewBox would crop rather than scale, so it gets one.
    static func svgPage(_ svg: String) -> String {
        """
        <!doctype html><meta name="color-scheme" content="light dark">
        <style>html,body{margin:0;height:100%}body{display:flex;align-items:center;justify-content:center;padding:16px;box-sizing:border-box}svg{max-width:100%;max-height:100%;width:auto;height:auto}</style>
        \(svg)
        <script>
        const s = document.querySelector('svg');
        if (s && !s.hasAttribute('viewBox')) {
          const w = parseFloat(s.getAttribute('width')), h = parseFloat(s.getAttribute('height'));
          if (w > 0 && h > 0) { s.setAttribute('viewBox', `0 0 ${w} ${h}`); s.style.width = w + 'px'; }
        }
        </script>
        """
    }
}

/// A WKWebView for artifacts. Links that leave the page open in the browser.
struct WebView: NSViewRepresentable {
    enum Source: Equatable {
        case html(String)
        case url(URL)
    }

    let source: Source
    /// Bump to reload.
    let reload: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        load(view, context: context)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        if context.coordinator.loaded != source || context.coordinator.reloads != reload {
            load(view, context: context)
        }
    }

    private func load(_ view: WKWebView, context: Context) {
        context.coordinator.loaded = source
        context.coordinator.reloads = reload
        switch source {
        case .html(let html):
            context.coordinator.home = nil
            view.loadHTMLString(html, baseURL: nil)
        case .url(let url):
            context.coordinator.home = url
            view.load(URLRequest(url: url))
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: Source?
        var reloads = 0
        var home: URL?

        func webView(
            _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            // A clicked link to another site goes to the browser; a live app navigates within itself.
            if action.navigationType == .linkActivated, let url = action.request.url,
                home == nil || url.host != home?.host || url.port != home?.port
            {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }
    }
}
