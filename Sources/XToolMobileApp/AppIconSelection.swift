import Foundation
import UIKit
import XToolMobileCore

@MainActor
enum AppIconSelection {
    enum Preset: String, CaseIterable, Identifiable {
        case xtool
        case terminal
        case source

        var id: String { rawValue }

        var title: String {
            switch self {
            case .xtool: return "XTool"
            case .terminal: return "Terminal"
            case .source: return "Source"
            }
        }

        var symbolName: String {
            switch self {
            case .xtool: return "hammer.fill"
            case .terminal: return "terminal"
            case .source: return "chevron.left.forwardslash.chevron.right"
            }
        }

        var backgroundColor: UIColor {
            switch self {
            case .xtool:
                return UIColor(red: 0.075, green: 0.075, blue: 0.09, alpha: 1)
            case .terminal:
                return UIColor(red: 0.10, green: 0.19, blue: 0.34, alpha: 1)
            case .source:
                return UIColor(red: 0.28, green: 0.16, blue: 0.46, alpha: 1)
            }
        }
    }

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

    static func prepare(data: Data, in directory: URL) throws -> (preview: UIImage, assets: MobileAppIconAssets) {
        guard data.count <= 25 * 1024 * 1024 else {
            throw AppIconSelectionError.imageTooLarge
        }
        guard let source = UIImage(data: data),
              let sourceCGImage = source.cgImage,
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

        let result = try writeAssets(normalized: normalized, normalizedData: normalizedData, in: directory)
        return (normalized, result)
    }

    static func presetData(for preset: Preset) throws -> Data {
        let configuration = UIImage.SymbolConfiguration(pointSize: 520, weight: .semibold)
        guard let glyph = UIImage(systemName: preset.symbolName, withConfiguration: configuration)?
            .withTintColor(.white, renderingMode: .alwaysOriginal),
              glyph.size.width > 0,
              glyph.size.height > 0 else {
            throw AppIconSelectionError.renderingFailed
        }

        let size = CGSize(width: 1024, height: 1024)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let image = renderer.image { context in
            preset.backgroundColor.setFill()
            context.cgContext.fill(CGRect(origin: .zero, size: size))

            let maximumGlyphDimension: CGFloat = 430
            let scale = min(
                maximumGlyphDimension / glyph.size.width,
                maximumGlyphDimension / glyph.size.height
            )
            let glyphSize = CGSize(
                width: glyph.size.width * scale,
                height: glyph.size.height * scale
            )
            let glyphRect = CGRect(
                x: (size.width - glyphSize.width) / 2,
                y: (size.height - glyphSize.height) / 2,
                width: glyphSize.width,
                height: glyphSize.height
            )
            glyph.draw(in: glyphRect)
        }

        guard let data = image.pngData() else {
            throw AppIconSelectionError.renderingFailed
        }
        return data
    }

    static func restore(from directory: URL) -> (preview: UIImage, assets: MobileAppIconAssets)? {
        let sourceURL = directory.appendingPathComponent("Source.png")
        guard let preview = UIImage(contentsOfFile: sourceURL.path),
              specifications.allSatisfy({
                  FileManager.default.fileExists(atPath: directory.appendingPathComponent($0.filename).path)
              }) else {
            return nil
        }
        return (preview, makeAssets(in: directory))
    }

    private static func writeAssets(
        normalized: UIImage,
        normalizedData: Data,
        in directory: URL
    ) throws -> MobileAppIconAssets {
        let fileManager = FileManager.default
        let parent = directory.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        let staging = parent.appendingPathComponent(
            ".XToolIcon-\\(UUID().uuidString)",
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
                to: staging.appendingPathComponent(specification.filename),
                options: .atomic
            )
        }

        let backup = parent.appendingPathComponent(
            ".XToolIconBackup-\\(UUID().uuidString)",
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

        return makeAssets(in: directory)
    }

    private static func makeAssets(in directory: URL) -> MobileAppIconAssets {
        let files = specifications.map { specification in
            MobileIPAFile(
                sourceURL: directory.appendingPathComponent(specification.filename),
                relativePath: specification.filename
            )
        }
        return MobileAppIconAssets(
            files: files,
            iconFileNames: specifications.map(\.filename)
        )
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

enum AppIconSelectionError: LocalizedError {
    case imageTooLarge
    case unsupportedImage
    case renderingFailed

    var errorDescription: String? {
        switch self {
        case .imageTooLarge:
            return "Choose an image smaller than 25 MB and no larger than 40 megapixels."
        case .unsupportedImage:
            return "This image could not be opened. Choose a PNG, JPEG, HEIC, or another supported image."
        case .renderingFailed:
            return "XTool could not prepare the app icon. Try another image."
        }
    }
}
