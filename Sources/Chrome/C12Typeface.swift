import AppKit
import CoreText
import SwiftUI

/// c12: every chrome font is Ioskeley Mono; the terminals use
/// its terminal cut, Ioskeley Mono Term, by default
/// (`Resources/ghostty/c11-default.conf`).
///
/// Both are bundled under `Resources/fonts/IoskeleyMono` and registered
/// at launch through `ATSApplicationFontsPath`; `family` registers it again
/// itself if that did not happen (a test host, say). Without it the chrome
/// falls back to JetBrains Mono, then the system monospace.
///
/// Call sites use `Font.c12(size:weight:design:)` and `Font.c12(_:)` where
/// they once used `Font.system(...)`, and `NSFont.c12(ofSize:weight:)` where
/// they used `systemFont`/`monospacedSystemFont`. The `design` argument is
/// accepted for source compatibility and ignored: there is one face.
/// Icons are sized with `Font.c12Symbol(size:weight:)`.
enum C12Typeface {
    static let preferredFamilies = ["Ioskeley Mono", "JetBrains Mono"]

    /// The first preferred family available to this process, resolved once.
    static let family: String? = {
        if let found = firstAvailableFamily() { return found }
        registerBundledFonts()
        return firstAvailableFamily()
    }()

    private static func firstAvailableFamily() -> String? {
        let manager = NSFontManager.shared
        return preferredFamilies.first { manager.availableMembers(ofFontFamily: $0)?.isEmpty == false }
    }

    private static func registerBundledFonts() {
        guard let resources = Bundle.main.resourceURL else { return }
        let directories = [
            resources.appendingPathComponent("fonts/IoskeleyMono", isDirectory: true),
        ]
        for directory in directories {
            let urls = (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil
            )) ?? []
            for url in urls where ["otf", "ttf"].contains(url.pathExtension.lowercased()) {
                CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
            }
        }
        if let jetBrains = Bundle.main.resourceURL?.appendingPathComponent(
            "sidebar-graph/vendor/fonts/jetbrains-mono-regular.ttf"
        ) {
            CTFontManagerRegisterFontsForURL(jetBrains as CFURL, .process, nil)
        }
    }

    /// The typeface for pages c12 writes itself, as WebKit can't see the fonts
    /// the app registers: the weights those pages use, each with its WOFF2 file
    /// (the small web cut: Latin, punctuation, arrows, box drawing) in base64.
    static let webFonts: [(weight: Int, base64: String)] = [(400, "Regular"), (600, "SemiBold")].compactMap { weight, style in
        guard let file = Bundle.main.resourceURL?.appendingPathComponent("fonts/IoskeleyMono-Web/IoskeleyMono-\(style).woff2"),
              let data = try? Data(contentsOf: file) else { return nil }
        return (weight, data.base64EncodedString())
    }

    /// `webFonts` as `@font-face` rules. Name the font with `webFontStack`;
    /// empty (and the stack falls back) without the files.
    static let webFontFace: String = webFonts.map {
        "@font-face { font-family: 'Ioskeley Mono'; font-weight: \($0.weight); src: url(data:font/woff2;base64,\($0.base64)) format('woff2'); }"
    }.joined(separator: "\n")
    static let webFontStack = "\"Ioskeley Mono\", ui-monospace, Menlo, monospace"

    /// macOS text style metrics (points and weight), so `.c12(.caption)`
    /// keeps the size `.caption` had.
    static func metrics(for style: Font.TextStyle) -> (size: CGFloat, weight: Font.Weight) {
        switch style {
        case .largeTitle: return (26, .regular)
        case .title: return (22, .regular)
        case .title2: return (17, .regular)
        case .title3: return (15, .regular)
        case .headline: return (13, .bold)
        case .subheadline: return (11, .regular)
        case .body: return (13, .regular)
        case .callout: return (12, .regular)
        case .footnote: return (10, .regular)
        case .caption: return (10, .regular)
        case .caption2: return (10, .regular)
        @unknown default: return (13, .regular)
        }
    }

    /// NSFontManager's 0–15 weight scale for an `NSFont.Weight`.
    fileprivate static func managerWeight(_ weight: NSFont.Weight) -> Int {
        switch weight.rawValue {
        case ..<(-0.7): return 2   // ultraLight
        case ..<(-0.5): return 3   // thin
        case ..<(-0.2): return 4   // light
        case ..<(0.1): return 5    // regular
        case ..<(0.27): return 6   // medium
        case ..<(0.35): return 8   // semibold
        case ..<(0.5): return 9    // bold
        case ..<(0.6): return 10   // heavy
        default: return 11         // black
        }
    }

    fileprivate static let nsFontCache = NSCache<NSString, NSFont>()
}

extension Font {
    /// c12's typeface at a fixed point size; replaces `Font.system(size:...)`.
    static func c12(size: CGFloat, weight: Font.Weight = .regular, design: Font.Design? = nil) -> Font {
        guard let family = C12Typeface.family else {
            return .system(size: size, weight: weight, design: .monospaced)
        }
        return .custom(family, fixedSize: size).weight(weight)
    }

    /// The font that sizes an icon (`Image(c12Symbol:)`).
    static func c12Symbol(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }

    /// c12's typeface at a text style's macOS size; replaces `.caption`,
    /// `.headline`, `Font.system(.body, design:)` and the like.
    static func c12(_ style: Font.TextStyle, design: Font.Design? = nil, weight: Font.Weight? = nil) -> Font {
        let metrics = C12Typeface.metrics(for: style)
        return c12(size: metrics.size, weight: weight ?? metrics.weight)
    }
}

extension NSFont {
    /// c12's typeface; replaces `systemFont(ofSize:weight:)`,
    /// `monospacedSystemFont(ofSize:weight:)` and `menuFont(ofSize:)`.
    static func c12(ofSize size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let pointSize = size > 0 ? size : NSFont.systemFontSize
        let key = "\(pointSize)|\(weight.rawValue)" as NSString
        if let cached = C12Typeface.nsFontCache.object(forKey: key) { return cached }
        let font = C12Typeface.family.flatMap {
            NSFontManager.shared.font(
                withFamily: $0, traits: [], weight: C12Typeface.managerWeight(weight), size: pointSize
            )
        } ?? NSFont.monospacedSystemFont(ofSize: pointSize, weight: weight)
        C12Typeface.nsFontCache.setObject(font, forKey: key)
        return font
    }
}
