import Foundation
import UIKit
import WebKit
import XToolMobileCore

@MainActor
enum AppIconSelection {

    private struct IconSpecification {
        let filename: String
        let pixels: Int
    }

    private static let specifications = [
        IconSpecification(filename: "XToolCustomIcon60@2x.png", pixels: 120),
        IconSpecification(filename: "XToolCustomIcon60@3x.png", pixels: 180),
        IconSpecification(filename: "XToolCustomIcon76.png", pixels: 76),
        IconSpecification(filename: "XToolCustomIcon76@2x.png", pixels: 152),
        IconSpecification(filename: "XToolCustomIcon83.5@2x.png", pixels: 167),
        IconSpecification(filename: "XToolCustomIcon1024.png", pixels: 1024),
    ]

    static func prepare(data: Data, in directory: URL, prefix: String = "") async throws -> (preview: UIImage, assets: MobileAppIconAssets) {
        guard data.count <= 25 * 1024 * 1024 else {
            throw AppIconSelectionError.imageTooLarge
        }

        let source: UIImage
        if SVGImageRenderer.isSVG(data) {
            source = try await SVGImageRenderer.render(data)
        } else if let image = UIImage(data: data) {
            source = image
        } else {
            throw AppIconSelectionError.unsupportedImage
        }

        guard let sourceCGImage = source.cgImage,
              source.size.width.isFinite,
              source.size.height.isFinite,
              source.size.width > 0,
              source.size.height > 0 else {
            throw AppIconSelectionError.unsupportedImage
        }

        let pixelCount = Int64(sourceCGImage.width) * Int64(sourceCGImage.height)
        guard sourceCGImage.width <= 20_000,
              sourceCGImage.height <= 20_000,
              pixelCount <= 40_000_000 else {
            throw AppIconSelectionError.imageTooLarge
        }

        let normalized = renderSquare(source, pixels: 1024)
        guard let normalizedData = normalized.pngData() else {
            throw AppIconSelectionError.renderingFailed
        }

        let result = try writeAssets(normalized: normalized, normalizedData: normalizedData, in: directory, prefix: prefix)
        return (normalized, result)
    }


    static func restore(from directory: URL, prefix: String = "") -> (preview: UIImage, assets: MobileAppIconAssets)? {
        let sourceURL = directory.appendingPathComponent("Source.png")
        guard let preview = UIImage(contentsOfFile: sourceURL.path),
              specifications.allSatisfy({
                  FileManager.default.fileExists(atPath: directory.appendingPathComponent(prefixed($0.filename, prefix: prefix)).path)
              }) else {
            return nil
        }
        return (preview, makeAssets(in: directory, prefix: prefix))
    }

    private static func writeAssets(
        normalized: UIImage,
        normalizedData: Data,
        in directory: URL,
        prefix: String
    ) throws -> MobileAppIconAssets {
        let fileManager = FileManager.default
        let parent = directory.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        let staging = parent.appendingPathComponent(
            ".XToolIcon-\(UUID().uuidString)",
            isDirectory: true
        )
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: staging) }

        try normalizedData.write(
            to: staging.appendingPathComponent("Source.png"),
            options: .atomic
        )

        for specification in specifications {
            let rendered = renderSquare(normalized, pixels: specification.pixels)
            guard let data = rendered.pngData() else {
                throw AppIconSelectionError.renderingFailed
            }
            try data.write(
                to: staging.appendingPathComponent(prefixed(specification.filename, prefix: prefix)),
                options: .atomic
            )
        }

        let backup = parent.appendingPathComponent(
            ".XToolIconBackup-\(UUID().uuidString)",
            isDirectory: true
        )
        let hadPreviousAssets = fileManager.fileExists(atPath: directory.path)
        if hadPreviousAssets {
            try fileManager.moveItem(at: directory, to: backup)
        }

        do {
            try fileManager.moveItem(at: staging, to: directory)
            if hadPreviousAssets {
                try? fileManager.removeItem(at: backup)
            }
        } catch {
            if hadPreviousAssets {
                try? fileManager.moveItem(at: backup, to: directory)
            }
            throw error
        }

        return makeAssets(in: directory, prefix: prefix)
    }

    private static func makeAssets(in directory: URL, prefix: String) -> MobileAppIconAssets {
        let filenames = specifications.map { prefixed($0.filename, prefix: prefix) }
        let files = filenames.map { filename in
            MobileIPAFile(
                sourceURL: directory.appendingPathComponent(filename),
                relativePath: filename
            )
        }
        return MobileAppIconAssets(files: files, iconFileNames: filenames)
    }

    private static func prefixed(_ filename: String, prefix: String) -> String {
        prefix.isEmpty ? filename : prefix + filename
    }

    private static func renderSquare(_ image: UIImage, pixels: Int) -> UIImage {
        let size = CGSize(width: pixels, height: pixels)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: size, format: format)

        return renderer.image { context in
            UIColor.black.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: size))
            let scale = max(
                size.width / image.size.width,
                size.height / image.size.height
            )
            let drawnSize = CGSize(
                width: image.size.width * scale,
                height: image.size.height * scale
            )
            let rect = CGRect(
                x: (size.width - drawnSize.width) / 2,
                y: (size.height - drawnSize.height) / 2,
                width: drawnSize.width,
                height: drawnSize.height
            )
            image.draw(in: rect)
        }
    }
}


/// Rasterizes self-contained SVG artwork through WebKit's native snapshot API.
/// Scripts and external resource references are rejected before rendering.
@MainActor
private final class SVGImageRenderer: NSObject, WKNavigationDelegate {
    private let webView: WKWebView
    private var continuation: CheckedContinuation<UIImage, Error>?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.preferences.javaScriptEnabled = false
        webView = WKWebView(
            frame: CGRect(x: 0, y: 0, width: 1024, height: 1024),
            configuration: configuration
        )
        super.init()
        webView.navigationDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.backgroundColor = .clear
    }

    static func isSVG(_ data: Data) -> Bool {
        guard let prefix = String(data: data.prefix(4096), encoding: .utf8)?.lowercased() else {
            return false
        }
        return prefix.contains("<svg")
    }

    static func render(_ data: Data) async throws -> UIImage {
        guard let svg = String(data: data, encoding: .utf8),
              svg.range(of: #"<\\s*svg\\b"#, options: .regularExpression) != nil else {
            throw AppIconSelectionError.unsupportedImage
        }
        try validate(svg)
        let renderer = SVGImageRenderer()
        return try await renderer.load(svg)
    }

    private static func validate(_ svg: String) throws {
        let forbiddenPatterns = [
            #"<\\s*script\\b"#,
            #"<\\s*foreignObject\\b"#,
            #"(?:href|xlink:href)\\s*=\\s*["']\\s*(?!#|data:image/)[^"']+["']"#,
            #"url\\(\\s*["']?\\s*(?!#|data:image/)[^)]+\\)"#
        ]
        for pattern in forbiddenPatterns {
            if svg.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil {
                throw AppIconSelectionError.unsafeSVG
            }
        }

        let parser = XMLParser(data: Data(svg.utf8))
        parser.shouldResolveExternalEntities = false
        guard parser.parse() else {
            throw AppIconSelectionError.unsupportedImage
        }
    }

    private func load(_ svg: String) async throws -> UIImage {
        try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
            let escaped = svg
                .replacingOccurrences(of: "</body", with: "<\\/body", options: .caseInsensitive)
                .replacingOccurrences(of: "</html", with: "<\\/html", options: .caseInsensitive)
            let html = """
            <!doctype html>
            <html>
            <head>
              <meta name="viewport" content="width=device-width, initial-scale=1">
              <style>
                html, body { margin: 0; padding: 0; width: 1024px; height: 1024px; overflow: hidden; background: transparent; }
                svg { display: block; width: 1024px; height: 1024px; }
              </style>
            </head>
            <body>\(escaped)</body>
            </html>
            """
            webView.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let snapshot = WKSnapshotConfiguration()
        snapshot.rect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
        snapshot.snapshotWidth = 1024
        snapshot.afterScreenUpdates = true
        webView.takeSnapshot(with: snapshot) { [weak self] image, error in
            guard let self, let continuation = self.continuation else { return }
            self.continuation = nil
            if let image {
                continuation.resume(returning: image)
            } else {
                continuation.resume(throwing: error ?? AppIconSelectionError.renderingFailed)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(with: .failure(error))
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        finish(with: .failure(error))
    }

    private func finish(with result: Result<UIImage, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        continuation.resume(with: result)
    }
}

enum AppIconSelectionError: LocalizedError {
    case imageTooLarge
    case unsupportedImage
    case renderingFailed
    case unsafeSVG

    var errorDescription: String? {
        switch self {
        case .imageTooLarge:
            return "Choose a PNG, JPEG, HEIC, or SVG logo smaller than 25 MB and no larger than 40 megapixels."
        case .unsupportedImage:
            return "This image could not be opened. Choose a PNG, JPEG, HEIC, or SVG file."
        case .renderingFailed:
            return "XTool could not prepare the app icon. Try another image."
        case .unsafeSVG:
            return "This SVG contains scripts or external resources. Export a self-contained SVG logo and try again."
        }
    }
}
