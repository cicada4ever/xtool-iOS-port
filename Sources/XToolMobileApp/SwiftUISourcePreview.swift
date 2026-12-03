import Foundation
import SwiftUI
import UIKit
import XToolMobileCore

struct SwiftUIPreviewScreen: Identifiable {
    let id: String
    let title: String
    let filePath: String
    let bodySource: String
    var componentBodies: [String: String] = [:]
}

struct SwiftUIPreviewNode: Identifiable, Hashable {
    let id: String
    let kind: String
    let title: String
    let symbol: String
    let spacing: Double
    var children: [SwiftUIPreviewNode]
}

enum SwiftUISourcePreview {
    private static let ignoredDirectories: Set<String> = [
        ".git", ".build", ".swiftpm", ".xtool", "build", "dist",
        "deriveddata", "pods", "carthage", "node_modules", "tests", "uitests"
    ]

    static func discoverScreens(in root: URL) throws -> [SwiftUIPreviewScreen] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw MobileProjectBuildError.invalid("The project source folder could not be scanned.")
        }

        // Match concrete SwiftUI View type declarations. Raw-string regex escapes
        // must remain single so NSRegularExpression receives word/whitespace tokens.
        let viewPattern = #"(?m)^[ \t]*(?:(?:public|private|fileprivate|internal|final|open)[ \t]+)*(?:struct|class)[ \t]+([A-Za-z_][A-Za-z0-9_]*)[ \t]*:[^{\n]*\bView\b[^{\n]*\{"#
        let bodyPattern = #"\bvar[ \t]+body[ \t]*:[ \t]*some[ \t]+View[ \t]*\{"#
        let expression = try NSRegularExpression(pattern: viewPattern)
        let bodyExpression = try NSRegularExpression(pattern: bodyPattern)
        var screens: [SwiftUIPreviewScreen] = []

        for case let file as URL in enumerator {
            let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey])
            if values?.isDirectory == true {
                if ignoredDirectories.contains(file.lastPathComponent.lowercased()) {
                    enumerator.skipDescendants()
                }
                continue
            }
            guard values?.isRegularFile == true,
                  file.pathExtension == "swift",
                  file.lastPathComponent != "Package.swift",
                  let data = try? Data(contentsOf: file, options: .mappedIfSafe),
                  data.count <= 4_000_000,
                  let source = String(data: data, encoding: .utf8) else {
                continue
            }

            let sourceRange = NSRange(source.startIndex..., in: source)
            for match in expression.matches(in: source, range: sourceRange) {
                guard match.numberOfRanges > 1,
                      let nameRange = Range(match.range(at: 1), in: source),
                      let declarationRange = Range(match.range, in: source) else {
                    continue
                }

                let offset = declarationRange.upperBound.utf16Offset(in: source)
                let searchRange = NSRange(location: offset, length: source.utf16.count - offset)
                guard let bodyMatch = bodyExpression.firstMatch(in: source, range: searchRange),
                      let bodyRange = Range(bodyMatch.range, in: source) else {
                    continue
                }

                let bodyOpen = source.index(before: bodyRange.upperBound)
                guard let bodyClose = matchingBrace(in: source, openingAt: bodyOpen) else { continue }
                let bodySource = String(source[source.index(after: bodyOpen)..<bodyClose])
                let name = String(source[nameRange])
                let relative = String(file.path.dropFirst(root.path.count + 1))
                screens.append(
                    SwiftUIPreviewScreen(
                        id: relative + "#" + name,
                        title: name,
                        filePath: relative,
                        bodySource: bodySource
                    )
                )
            }
        }

        // Build a component registry so a screen can expand its custom subviews
        // into one composed page instead of showing a component inventory.
        let componentBodies = Dictionary(
            screens.map { ($0.title, $0.bodySource) },
            uniquingKeysWith: { first, _ in first }
        )
        screens = screens.map { screen in
            var composed = screen
            composed.componentBodies = componentBodies
            return composed
        }

        // Keep the preview focused on complete, navigable screens rather than
        // exposing every reusable row, card, section, or leaf component.
        let screenCandidates = screens.filter(isScreenLevel)
        let visibleScreens = screenCandidates.isEmpty ? screens : screenCandidates

        return visibleScreens.sorted {
            if $0.title == "ContentView" { return true }
            if $1.title == "ContentView" { return false }
            if $0.title.localizedCaseInsensitiveContains("home") &&
                !$1.title.localizedCaseInsensitiveContains("home") { return true }
            if $1.title.localizedCaseInsensitiveContains("home") &&
                !$0.title.localizedCaseInsensitiveContains("home") { return false }
            return $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    private static func isScreenLevel(_ screen: SwiftUIPreviewScreen) -> Bool {
        let name = screen.title.lowercased()
        let screenNameHints = [
            "contentview", "rootview", "home", "screen", "settings",
            "dashboard", "mainview", "tab"
        ]
        if screenNameHints.contains(where: name.contains) { return true }

        let body = screen.bodySource
        let navigationPatterns = [
            #"\bTabView\b"#,
            #"\bNavigationStack\b"#,
            #"\bNavigationSplitView\b"#,
            #"\bNavigationLink\b"#,
            #"\.navigationTitle\s*\("#,
            #"\.tabItem\s*\{"#,
            #"\bTab\s*\("#
        ]
        return navigationPatterns.contains { pattern in
            body.range(of: pattern, options: .regularExpression) != nil
        }
    }

    private static let containerKinds: Set<String> = [
        "VStack", "HStack", "ZStack", "LazyVStack", "LazyHStack",
        "ScrollView", "List", "Form", "Section", "Group", "NavigationStack",
        "NavigationView", "NavigationSplitView", "TabView", "Grid",
        "LazyVGrid", "LazyHGrid", "Menu", "DisclosureGroup", "GeometryReader",
        "ForEach", "Button"
    ]

    private static let leafKinds: Set<String> = [
        "Text", "Image", "Label", "TextField", "SecureField", "TextEditor",
        "Toggle", "Slider", "Stepper", "DatePicker", "ColorPicker",
        "ProgressView", "Spacer", "Divider", "Rectangle", "RoundedRectangle",
        "Circle", "Capsule", "Ellipse", "Color", "Link", "NavigationLink"
    ]

    static func parse(
        _ source: String,
        components: [String: String] = [:],
        expansionDepth: Int = 0
    ) -> SwiftUIPreviewNode {
        let lines = source.components(separatedBy: .newlines)
        var roots: [SwiftUIPreviewNode] = []
        var stack: [(indent: Int, path: [Int])] = []
        var serial = 0

        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard shouldParse(line) else { continue }
            let indent = rawLine.prefix(while: { $0 == " " || $0 == "\t" }).count
            while let last = stack.last, indent <= last.indent {
                stack.removeLast()
            }

            guard let kind = firstViewKind(in: line, kinds: containerKinds.union(leafKinds)) else {
                continue
            }
            serial += 1
            var node = makeNode(kind: kind, line: line, serial: serial)
            if !containerKinds.contains(kind),
               !leafKinds.contains(kind),
               expansionDepth < 6,
               let componentSource = components[kind] {
                node.children = parse(
                    componentSource,
                    components: components,
                    expansionDepth: expansionDepth + 1
                ).children
            }
            let parentPath = stack.last?.path ?? []
            let childIndex = childCount(of: parentPath, in: roots)
            append(node, at: parentPath, into: &roots)
            let nodePath = parentPath + [childIndex]

            if line.contains("{") && (containerKinds.contains(kind) || !leafKinds.contains(kind)) {
                stack.append((indent, nodePath))
            }
        }

        guard !roots.isEmpty else {
            return SwiftUIPreviewNode(
                id: "preview-empty",
                kind: "Empty",
                title: "No recognizable SwiftUI views were found in this body.",
                symbol: "rectangle.dashed",
                spacing: 8,
                children: []
            )
        }
        return SwiftUIPreviewNode(
            id: "preview-root",
            kind: "VStack",
            title: "",
            symbol: "",
            spacing: 12,
            children: roots
        )
    }

    private static func shouldParse(_ line: String) -> Bool {
        !line.isEmpty &&
        !line.hasPrefix("//") &&
        !line.hasPrefix(".") &&
        !line.hasPrefix("@") &&
        line != "}" &&
        !line.hasPrefix("else") &&
        !line.hasPrefix("if ") &&
        !line.hasPrefix("switch ") &&
        !line.hasPrefix("case ")
    }

    private static func makeNode(kind: String, line: String, serial: Int) -> SwiftUIPreviewNode {
        SwiftUIPreviewNode(
            id: "preview-node-\(serial)",
            kind: kind,
            title: firstStringLiteral(in: line) ?? fallbackTitle(kind),
            symbol: argument(after: "systemImage:", in: line) ?? "",
            spacing: number(after: "spacing:", in: line) ?? 12,
            children: []
        )
    }

    private static func childCount(of path: [Int], in nodes: [SwiftUIPreviewNode]) -> Int {
        guard let first = path.first else { return nodes.count }
        guard nodes.indices.contains(first) else { return 0 }
        if path.count == 1 { return nodes[first].children.count }
        return childCount(of: Array(path.dropFirst()), in: nodes[first].children)
    }

    private static func append(
        _ node: SwiftUIPreviewNode,
        at path: [Int],
        into nodes: inout [SwiftUIPreviewNode]
    ) {
        guard let first = path.first else {
            nodes.append(node)
            return
        }
        guard nodes.indices.contains(first) else { return }
        if path.count == 1 {
            nodes[first].children.append(node)
        } else {
            append(node, at: Array(path.dropFirst()), into: &nodes[first].children)
        }
    }

    private static func matchingBrace(in source: String, openingAt opening: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        var index = opening
        while index < source.endIndex {
            let character = source[index]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else {
                if character == "\"" {
                    inString = true
                } else if character == "{" {
                    depth += 1
                } else if character == "}" {
                    depth -= 1
                    if depth == 0 { return index }
                }
            }
            source.formIndex(after: &index)
        }
        return nil
    }

    private static func firstViewKind(in line: String, kinds: Set<String>) -> String? {
        for kind in kinds.sorted(by: { $0.count > $1.count }) {
            let pattern = #"\b"# + NSRegularExpression.escapedPattern(for: kind) + #"[ \t]*(?:\(|\{|$)"#
            if line.range(of: pattern, options: .regularExpression) != nil {
                return kind
            }
        }

        // Preserve custom SwiftUI subviews as named placeholder nodes instead of
        // silently dropping a body that delegates its entire layout to another View.
        let customViewPattern = #"\b([A-Z][A-Za-z0-9_]*)[ \t]*(?:\(|\{)"#
        guard let expression = try? NSRegularExpression(pattern: customViewPattern),
              let match = expression.firstMatch(
                in: line,
                range: NSRange(line.startIndex..., in: line)
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: line) else {
            return nil
        }
        return String(line[range])
    }

    private static func firstStringLiteral(in line: String) -> String? {
        let pattern = #""((?:\\.|[^"\\])*)""#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(
                in: line,
                range: NSRange(line.startIndex..., in: line)
              ),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: line) else {
            return nil
        }
        return String(line[range])
            .replacingOccurrences(of: "\\n", with: " ")
            .replacingOccurrences(of: "\\\"", with: "\"")
    }

    private static func argument(after key: String, in line: String) -> String? {
        guard let range = line.range(of: key) else { return nil }
        return firstStringLiteral(in: String(line[range.upperBound...]))
    }

    private static func number(after key: String, in line: String) -> Double? {
        guard let range = line.range(of: key) else { return nil }
        let suffix = line[range.upperBound...]
        let value = suffix.prefix { $0.isNumber || $0 == "." || $0 == "-" }
        return Double(value)
    }

    private static func fallbackTitle(_ kind: String) -> String {
        switch kind {
        case "Spacer", "Divider", "ProgressView", "Rectangle", "RoundedRectangle", "Circle", "Capsule", "Ellipse":
            return ""
        default:
            return kind
        }
    }
}

private enum PreviewDeviceLayout: String, CaseIterable, Identifiable {
    case phonePortrait
    case phoneLandscape
    case ipad

    var id: String { rawValue }

    var title: String {
        switch self {
        case .phonePortrait: "iPhone Portrait"
        case .phoneLandscape: "iPhone Landscape"
        case .ipad: "iPad"
        }
    }

    var symbol: String {
        switch self {
        case .phonePortrait: "iphone"
        case .phoneLandscape: "iphone.gen3.landscape"
        case .ipad: "ipad"
        }
    }

    // Representative logical-point canvases, not one exact device model.
    var logicalSize: CGSize {
        switch self {
        case .phonePortrait: CGSize(width: 393, height: 852)
        case .phoneLandscape: CGSize(width: 852, height: 393)
        case .ipad: CGSize(width: 820, height: 1180)
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .phonePortrait, .phoneLandscape: 48
        case .ipad: 28
        }
    }

    var statusBarHeight: CGFloat {
        switch self {
        case .phonePortrait: 54
        case .phoneLandscape: 30
        case .ipad: 48
        }
    }
}

struct SwiftUISourcePreviewView: View {
    let projectRoot: URL?

    @State private var screens: [SwiftUIPreviewScreen] = []
    @State private var selectedScreenID = ""
    @State private var deviceLayout: PreviewDeviceLayout = .phonePortrait
    @State private var appearance = "system"
    @State private var errorMessage = ""
    @State private var isScanning = false
    @State private var isShowingFullScreen = false

    private var selectedScreen: SwiftUIPreviewScreen? {
        screens.first(where: { $0.id == selectedScreenID }) ?? screens.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("SwiftUI source preview")
                        .font(.headline)
                    Text("Static source rendering · no IPA build")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Menu {
                    ForEach(PreviewDeviceLayout.allCases) { layout in
                        Button {
                            deviceLayout = layout
                        } label: {
                            if deviceLayout == layout {
                                Label(layout.title, systemImage: "checkmark")
                            } else {
                                Label(layout.title, systemImage: layout.symbol)
                            }
                        }
                    }
                } label: {
                    Label(deviceLayout.title, systemImage: deviceLayout.symbol)
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                }

                Menu {
                    ForEach(["system", "light", "dark"], id: \.self) { value in
                        Button {
                            appearance = value
                        } label: {
                            Label(
                                value.capitalized,
                                systemImage: appearance == value ? "checkmark" : (
                                    value == "dark" ? "moon" : value == "light" ? "sun.max" : "circle.lefthalf.filled"
                                )
                            )
                        }
                    }
                } label: {
                    Image(systemName: appearance == "dark" ? "moon" : appearance == "light" ? "sun.max" : "circle.lefthalf.filled")
                        .font(.caption.weight(.medium))
                        .frame(width: 34, height: 34)
                        .background(.thinMaterial, in: Circle())
                }
                .accessibilityLabel("Preview appearance")

                if selectedScreen != nil {
                    Button {
                        isShowingFullScreen = true
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption.weight(.semibold))
                            .frame(width: 34, height: 34)
                            .background(.thinMaterial, in: Circle())
                    }
                    .accessibilityLabel("Show preview full screen")
                }
            }

            if screens.count > 1 {
                Picker("Screen", selection: $selectedScreenID) {
                    ForEach(screens) { screen in
                        Text(screen.title).tag(screen.id)
                    }
                }
                .pickerStyle(.menu)
            }

            if isScanning {
                ProgressView("Discovering SwiftUI screens…")
                    .frame(maxWidth: .infinity, minHeight: 180)
            } else if let selectedScreen {
                PreviewDeviceFrame(
                    screen: selectedScreen,
                    deviceLayout: deviceLayout,
                    appearance: appearance
                )
                .frame(height: deviceLayout == .phoneLandscape ? 300 : 520)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "rectangle.dashed")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No SwiftUI screens found")
                        .font(.headline)
                    Text(
                        errorMessage.isEmpty
                            ? "No supported SwiftUI View declarations were found in this project’s Swift files."
                            : errorMessage
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)

                    Button {
                        Task { await scan() }
                    } label: {
                        Label("Scan project again", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .disabled(isScanning)
                    .padding(.top, 2)
                }
                .frame(maxWidth: .infinity, minHeight: 190)
                .padding(.vertical, 8)
            }

            HStack(spacing: 8) {
                Image(systemName: "info.circle")
                    .foregroundStyle(.secondary)
                Text(
                    "This is a best-effort static rendering of SwiftUI structure and common controls. " +
                    "It does not run project code, so dynamic state, navigation, and custom view logic are not interactive."
                )
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .task(id: projectRoot?.path) {
            await scan()
        }
        .fullScreenCover(isPresented: $isShowingFullScreen) {
            NavigationStack {
                ZStack {
                    Color(uiColor: .secondarySystemGroupedBackground).ignoresSafeArea()
                    if let selectedScreen {
                        PreviewDeviceFrame(
                            screen: selectedScreen,
                            deviceLayout: deviceLayout,
                            appearance: appearance
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Done") { isShowingFullScreen = false }
                    }
                    ToolbarItem(placement: .principal) {
                        Text(selectedScreen?.title ?? "Preview")
                            .font(.headline)
                            .lineLimit(1)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            ForEach(PreviewDeviceLayout.allCases) { layout in
                                Button {
                                    deviceLayout = layout
                                } label: {
                                    Label(layout.title, systemImage: deviceLayout == layout ? "checkmark" : layout.symbol)
                                }
                            }
                        } label: {
                            Image(systemName: deviceLayout.symbol)
                        }
                        .accessibilityLabel("Preview device")
                    }
                }
            }
        }
    }

    private func scan() async {
        guard let projectRoot else {
            screens = []
            selectedScreenID = ""
            errorMessage = "Open a project in the Project tab to preview its SwiftUI source."
            return
        }
        isScanning = true
        defer { isScanning = false }
        do {
            let discovered = try await Task.detached(priority: .utility) {
                try SwiftUISourcePreview.discoverScreens(in: projectRoot)
            }.value
            screens = discovered
            if !discovered.contains(where: { $0.id == selectedScreenID }) {
                selectedScreenID = discovered.first?.id ?? ""
            }
            errorMessage = ""
        } catch {
            screens = []
            errorMessage = error.localizedDescription
        }
    }
}

private struct PreviewDeviceFrame: View {
    let screen: SwiftUIPreviewScreen
    let deviceLayout: PreviewDeviceLayout
    let appearance: String

    @Environment(\.colorScheme) private var systemColorScheme

    private var previewColorScheme: ColorScheme {
        switch appearance {
        case "dark": .dark
        case "light": .light
        default: systemColorScheme
        }
    }

    private var node: SwiftUIPreviewNode {
        SwiftUISourcePreview.parse(
            screen.bodySource,
            components: screen.componentBodies
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let logicalSize = deviceLayout.logicalSize
            let availableWidth = max(1, geometry.size.width - 32)
            let availableHeight = max(1, geometry.size.height - 32)
            let scale = min(
                availableWidth / logicalSize.width,
                availableHeight / logicalSize.height
            )
            let renderedSize = CGSize(
                width: logicalSize.width * scale,
                height: logicalSize.height * scale
            )

            deviceSurface(logicalSize: logicalSize)
                .frame(width: logicalSize.width, height: logicalSize.height)
                .scaleEffect(scale, anchor: .topLeading)
                .frame(width: renderedSize.width, height: renderedSize.height, alignment: .topLeading)
                .clipShape(
                    RoundedRectangle(
                        cornerRadius: deviceLayout.cornerRadius * scale,
                        style: .continuous
                    )
                )
                .overlay {
                    RoundedRectangle(
                        cornerRadius: deviceLayout.cornerRadius * scale,
                        style: .continuous
                    )
                    .stroke(Color.primary.opacity(0.18), lineWidth: max(0.7, scale))
                }
                .shadow(color: .black.opacity(0.17), radius: 16 * scale, y: 7 * scale)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func deviceSurface(logicalSize: CGSize) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("9:41")
                    .font(.system(size: 17, weight: .semibold))
                Spacer()
                Image(systemName: "wifi")
                Image(systemName: "battery.100")
            }
            .font(.system(size: 15))
            .padding(.horizontal, 24)
            .frame(height: deviceLayout.statusBarHeight)

            Divider()

            ScrollView {
                StaticSwiftUIView(node: node)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(20)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Capsule()
                .fill(Color.primary.opacity(0.7))
                .frame(width: 108, height: 5)
                .padding(.vertical, 12)
        }
        .frame(width: logicalSize.width, height: logicalSize.height)
        .background(Color(uiColor: .systemBackground))
        .clipShape(
            RoundedRectangle(cornerRadius: deviceLayout.cornerRadius, style: .continuous)
        )
        .environment(\.colorScheme, previewColorScheme)
    }
}

private struct StaticSwiftUIView: View {
    let node: SwiftUIPreviewNode

    var body: some View {
        render(node)
    }

    @ViewBuilder
    private func render(_ node: SwiftUIPreviewNode) -> some View {
        switch node.kind {
        case "VStack", "HStack", "LazyVStack", "LazyHStack", "ZStack",
             "ScrollView", "List", "Form", "Section", "NavigationStack",
             "NavigationView", "NavigationSplitView", "Group", "GeometryReader",
             "Grid", "LazyVGrid", "LazyHGrid", "ForEach", "TabView":
            renderContainer(node)
        case "Text", "Image", "Label", "Empty":
            renderBasic(node)
        case "Button", "NavigationLink", "Link", "Menu", "Toggle", "TextField",
             "SecureField", "Slider", "Stepper", "ProgressView", "DisclosureGroup":
            renderControl(node)
        case "Spacer", "Divider", "Rectangle", "RoundedRectangle", "Circle",
             "Capsule", "Ellipse", "Color":
            renderShape(node)
        default:
            renderUnknown(node)
        }
    }

    @ViewBuilder
    private func renderContainer(_ node: SwiftUIPreviewNode) -> some View {
        switch node.kind {
        case "VStack", "LazyVStack", "Form":
            VStack(alignment: .leading, spacing: node.spacing) { children(node) }
        case "HStack", "LazyHStack":
            HStack(spacing: node.spacing) { children(node) }
        case "ZStack":
            ZStack { children(node) }
        case "ScrollView", "List":
            VStack(alignment: .leading, spacing: 8) { children(node) }
        case "Section":
            VStack(alignment: .leading, spacing: 7) {
                if !node.title.isEmpty {
                    Text(node.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                children(node)
            }
            .padding(.vertical, 5)
        case "TabView":
            tabContainer(node)
        default:
            VStack(alignment: .leading, spacing: 10) { children(node) }
        }
    }

    private func tabContainer(_ node: SwiftUIPreviewNode) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            children(node)
            Divider()
            HStack {
                ForEach(Array(node.children.enumerated()), id: \.offset) { row in
                    VStack(spacing: 3) {
                        Image(systemName: "circle")
                        Text(row.element.title.isEmpty ? "Tab \(row.offset + 1)" : row.element.title)
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func renderBasic(_ node: SwiftUIPreviewNode) -> some View {
        switch node.kind {
        case "Text":
            Text(node.title)
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
        case "Image":
            Image(systemName: node.symbol.isEmpty ? "photo" : node.symbol)
                .font(.title2)
                .foregroundStyle(.tint)
        case "Label":
            Label(node.title, systemImage: node.symbol.isEmpty ? "circle" : node.symbol)
                .font(.body)
        default:
            Label(node.title, systemImage: node.symbol)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func renderControl(_ node: SwiftUIPreviewNode) -> some View {
        switch node.kind {
        case "Button", "NavigationLink", "Link":
            Button {} label: {
                HStack(spacing: 7) {
                    if !node.symbol.isEmpty { Image(systemName: node.symbol) }
                    Text(node.title.isEmpty ? "Button" : node.title)
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(true)
        case "Menu":
            Menu {
                children(node)
            } label: {
                Label(
                    node.title.isEmpty ? "Menu" : node.title,
                    systemImage: node.symbol.isEmpty ? "ellipsis" : node.symbol
                )
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        case "Toggle":
            Toggle(node.title.isEmpty ? "Toggle" : node.title, isOn: .constant(false))
                .disabled(true)
        case "TextField", "SecureField":
            TextField(node.title.isEmpty ? "Text field" : node.title, text: .constant(""))
                .textFieldStyle(.roundedBorder)
                .disabled(true)
        case "Slider":
            Slider(value: .constant(0.45))
                .disabled(true)
        case "Stepper":
            Stepper(node.title.isEmpty ? "Stepper" : node.title, value: .constant(1))
                .disabled(true)
        case "ProgressView":
            ProgressView()
        default:
            DisclosureGroup(node.title.isEmpty ? "Details" : node.title) {
                children(node)
            }
        }
    }

    @ViewBuilder
    private func renderShape(_ node: SwiftUIPreviewNode) -> some View {
        switch node.kind {
        case "Spacer":
            Spacer(minLength: 10)
        case "Divider":
            Divider()
        case "Rectangle":
            Rectangle().fill(Color.secondary.opacity(0.15)).frame(height: 32)
        case "RoundedRectangle":
            RoundedRectangle(cornerRadius: 12)
                .fill(Color.secondary.opacity(0.15))
                .frame(height: 48)
        case "Circle":
            Circle().fill(Color.accentColor.opacity(0.18)).frame(width: 42, height: 42)
        case "Capsule":
            Capsule().fill(Color.accentColor.opacity(0.18)).frame(height: 24)
        case "Ellipse":
            Ellipse().fill(Color.accentColor.opacity(0.18)).frame(width: 58, height: 34)
        default:
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.accentColor.opacity(0.18))
                .frame(height: 32)
        }
    }

    private func renderUnknown(_ node: SwiftUIPreviewNode) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(node.title.isEmpty ? node.kind : node.title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            children(node)
        }
        .padding(8)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder
    private func children(_ node: SwiftUIPreviewNode) -> some View {
        ForEach(node.children) { child in
            StaticSwiftUIView(node: child)
        }
    }
}
