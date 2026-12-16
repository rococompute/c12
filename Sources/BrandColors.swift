import AppKit
import SwiftUI

/// Stage 11 brand palette resolved at runtime.
///
/// Values are canonical (from `company/brand/visual-aesthetic.md`) and are
/// the single source of truth for accent / chrome colors across c11.
///
/// API scope: internal to the c11 app target. Out-of-process verification
/// goes through the `system.brand` socket method (see module 5 spec).
enum BrandColors {
    static let blackHex      = "#000000"
    /// c12: Everforest Dark Soft bg0 (c11: #0a0a0a).
    static let surfaceHex    = "#333c43"
    /// c12: bg4 (c11: #333333).
    static let ruleHex       = "#555f66"
    /// c12: grey1 (c11: #555555).
    static let dimHex        = "#859289"
    /// c12: fg (c11: #e8e8e8).
    static let whiteHex      = "#d3c6aa"
    /// c12: Everforest yellow (c11: #c9a84c brand gold).
    static let goldHex       = "#dbbc7f"
    static let goldFaintHex  = "#dbbc7f33"
    static let paperFillHex  = "#E8E2D0"
    /// c12's highlight colour (Everforest green): unread, flash, waiting,
    /// mail and the default workspace colour.
    static let accentHex      = "#a7c080"
    /// The highlight in the light appearance, where the pastel green would
    /// wash out: the same hue, 3:1 or better on white and on bg0 alike (the
    /// terminal background stays dark unless the user's Ghostty config says
    /// otherwise).
    static let accentLightHex = "#7a9148"
    /// The highlight for marks on a light terminal background.
    static let accentOnLightHex = "#5f7439"

    static let black: NSColor      = srgb(0x00, 0x00, 0x00)
    static let surface: NSColor    = srgb(0x33, 0x3c, 0x43)
    static let rule: NSColor       = srgb(0x55, 0x5f, 0x66)
    static let dim: NSColor        = srgb(0x85, 0x92, 0x89)
    static let white: NSColor      = srgb(0xd3, 0xc6, 0xaa)
    static let gold: NSColor       = srgb(0xdb, 0xbc, 0x7f)
    static let goldFaint: NSColor  = srgb(0xdb, 0xbc, 0x7f, alpha: 0x33)
    static let paperFill: NSColor  = srgb(0xE8, 0xE2, 0xD0)
    static let accentDark: NSColor  = srgb(0xa7, 0xc0, 0x80)
    static let accentLight: NSColor = srgb(0x7a, 0x91, 0x48)

    /// The highlight for the app's current appearance: a plain colour, so a
    /// layer that takes its `cgColor` outside drawing gets the right one.
    static var accent: NSColor { accent(for: NSApp?.effectiveAppearance) }

    static func accent(for appearance: NSAppearance?) -> NSColor {
        appearance?.bestMatch(from: [.darkAqua, .aqua]) == .aqua ? accentLight : accentDark
    }

    /// The same for SwiftUI, which resolves it in the view's own colour
    /// scheme (the sheets that are always dark set theirs).
    private static let accentDynamic = NSColor(name: nil) { accent(for: $0) }
    /// Text on the highlight: bg0 on the pastel green, white on the darker one.
    private static let accentInkDynamic = NSColor(name: nil) {
        accent(for: $0) == accentLight ? .white : surface
    }

    static var blackSwiftUI: Color     { Color(nsColor: black) }
    static var surfaceSwiftUI: Color   { Color(nsColor: surface) }
    static var ruleSwiftUI: Color      { Color(nsColor: rule) }
    static var dimSwiftUI: Color       { Color(nsColor: dim) }
    static var whiteSwiftUI: Color     { Color(nsColor: white) }
    static var goldSwiftUI: Color      { Color(nsColor: gold) }
    static var goldFaintSwiftUI: Color { Color(nsColor: goldFaint) }
    static var paperFillSwiftUI: Color { Color(nsColor: paperFill) }
    static var accentSwiftUI: Color      { Color(nsColor: accentDynamic) }
    static var accentFaintSwiftUI: Color { accentSwiftUI.opacity(0.2) }
    static var accentInkSwiftUI: Color   { Color(nsColor: accentInkDynamic) }

    private static func srgb(_ r: Int, _ g: Int, _ b: Int, alpha a: Int = 0xFF) -> NSColor {
        NSColor(
            srgbRed: CGFloat(r) / 255.0,
            green:   CGFloat(g) / 255.0,
            blue:    CGFloat(b) / 255.0,
            alpha:   CGFloat(a) / 255.0
        )
    }
}

extension BrandColors {
    /// Ordered palette tokens as emitted by `system.brand`.
    static let paletteHex: [(String, String)] = [
        ("black",      blackHex),
        ("surface",    surfaceHex),
        ("rule",       ruleHex),
        ("dim",        dimHex),
        ("white",      whiteHex),
        ("gold",       goldHex),
        ("gold_faint", goldFaintHex),
        ("paper_fill", paperFillHex),
    ]

    /// Font family c11 ships with. Terminal content is owned by the
    /// user's Ghostty config; this is for chrome only.
    static let fontFamily = "JetBrains Mono"
}
