import SwiftUI
import CoreText
import EngramCore
#if os(macOS)
import AppKit
public typealias PlatformColor = NSColor
public typealias PlatformFont = NSFont
public typealias PlatformImage = NSImage
public typealias PlatformView = NSView
#else
import UIKit
import QuickLook
public typealias PlatformColor = UIColor
public typealias PlatformFont = UIFont
public typealias PlatformImage = UIImage
public typealias PlatformView = UIView
#endif

public extension PlatformColor {
    /// Parses `#RRGGBB` or `#RRGGBBAA` hex strings into calibrated sRGB color on macOS and iOS.
    static func fromHex(_ hex: String, fallback: PlatformColor? = nil) -> PlatformColor {
        let defaultColor: PlatformColor
        #if os(macOS)
        defaultColor = fallback ?? .labelColor
        #else
        defaultColor = fallback ?? .label
        #endif

        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        var value: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&value) else { return defaultColor }

        let r, g, b, a: CGFloat
        switch cleaned.count {
        case 6:
            r = CGFloat((value >> 16) & 0xFF) / 255.0
            g = CGFloat((value >> 8) & 0xFF) / 255.0
            b = CGFloat(value & 0xFF) / 255.0
            a = 1.0
        case 8:
            r = CGFloat((value >> 24) & 0xFF) / 255.0
            g = CGFloat((value >> 16) & 0xFF) / 255.0
            b = CGFloat((value >> 8) & 0xFF) / 255.0
            a = CGFloat(value & 0xFF) / 255.0
        default:
            return defaultColor
        }
        #if os(macOS)
        return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        #else
        return UIColor(red: r, green: g, blue: b, alpha: a)
        #endif
    }

    /// Returns `"#1A1A1A"` when perceptual luminance of `hex` exceeds `0.62`, else `"#FFFFFF"`,
    /// ensuring foreground icons/checkmarks remain legible over pale accent colors like Nord or Ayu Mirage.
    static func contrastingInkHex(forBackgroundHex hex: String) -> String {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        var value: UInt64 = 0
        guard Scanner(string: cleaned).scanHexInt64(&value), cleaned.count == 6 || cleaned.count == 8 else {
            return "#FFFFFF"
        }
        let shift = cleaned.count == 8 ? 8 : 0
        let r = Double((value >> (16 + shift)) & 0xFF) / 255.0
        let g = Double((value >> (8 + shift)) & 0xFF) / 255.0
        let b = Double((value >> shift) & 0xFF) / 255.0
        let luminance = 0.299 * r + 0.587 * g + 0.114 * b
        return luminance > 0.62 ? "#1A1A1A" : "#FFFFFF"
    }

    /// Convenience platform color matching `contrastingInkHex(forBackgroundHex:)`.
    static func contrastingInk(forBackgroundHex hex: String) -> PlatformColor {
        fromHex(contrastingInkHex(forBackgroundHex: hex))
    }
}

public extension Color {
    init(platformColor: PlatformColor) {
        #if os(macOS)
        self.init(nsColor: platformColor)
        #else
        self.init(uiColor: platformColor)
        #endif
    }

    init(engramHex hex: String) {
        self.init(platformColor: PlatformColor.fromHex(hex))
    }
}

public extension Image {
    init(platformImage: PlatformImage) {
        #if os(macOS)
        self.init(nsImage: platformImage)
        #else
        self.init(uiImage: platformImage)
        #endif
    }
}

public enum PlatformURLOpener {
    @MainActor
    public static func open(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        if url.isFileURL {
            IOSQuickLookPresenter.shared.preview(url: url)
        } else {
            UIApplication.shared.open(url)
        }
        #endif
    }

    /// Opens an untrusted link originating from Markdown note content or canvas link cards.
    /// Strictly allowlists `https`, `http`, and `mailto` so notes cannot silently launch `file://` or `smb://`.
    @MainActor
    public static func openExternalLink(_ url: URL) {
        guard EngramURLAction.isSafeMarkdownLinkURL(url) else { return }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }
}

#if os(iOS)
@MainActor
private final class IOSQuickLookPresenter: NSObject, QLPreviewControllerDataSource, @preconcurrency QLPreviewControllerDelegate {
    static let shared = IOSQuickLookPresenter()
    private var previewURL: URL?
    private weak var activeController: QLPreviewController?

    func preview(url: URL) {
        guard let presenter = Self.topMostViewController() else { return }
        self.previewURL = url
        if let existing = presenter as? QLPreviewController {
            existing.dataSource = self
            existing.delegate = self
            existing.reloadData()
            activeController = existing
            return
        }
        let controller = QLPreviewController()
        controller.dataSource = self
        controller.delegate = self
        controller.currentPreviewItemIndex = 0
        activeController = controller
        presenter.present(controller, animated: true)
    }

    private static func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .sorted { lhs, rhs in
                (lhs.activationState == .foregroundActive ? 0 : 1) < (rhs.activationState == .foregroundActive ? 0 : 1)
            }
        let root = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)?.rootViewController
            ?? scenes.first?.windows.first?.rootViewController
        guard var top = root else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int {
        previewURL == nil ? 0 : 1
    }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
        (previewURL ?? URL(fileURLWithPath: "/")) as NSURL
    }

    func previewControllerDidDismiss(_ controller: QLPreviewController) {
        if activeController === controller {
            previewURL = nil
            activeController = nil
        }
    }
}
#endif

public enum PlatformPasteboard {
    @MainActor
    public static func copyString(_ string: String) {
        #if os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(string, forType: .string)
        #else
        UIPasteboard.general.string = string
        #endif
    }
}

public enum EngramFonts {
    private static let registeredLock = NSLock()
    private nonisolated(unsafe) static var didRegisterBundledFonts = false

    /// Programmatically registers any bundled `.ttf`/`.otf` fonts inside `Bundle.main/Resources/Fonts`
    /// so custom fonts (`Inter`, `Source Serif 4`, `JetBrains Mono`) always load on macOS and iOS.
    public static func registerBundledFonts(from directory: URL? = nil) {
        registeredLock.lock()
        defer { registeredLock.unlock() }
        if directory == nil && didRegisterBundledFonts { return }

        let targetDir = directory ?? Bundle.main.resourceURL?.appendingPathComponent("Fonts", isDirectory: true)
        guard let targetDir,
              let urls = try? FileManager.default.contentsOfDirectory(at: targetDir, includingPropertiesForKeys: nil) else {
            return
        }
        for url in urls where ["ttf", "otf", "ttc"].contains(url.pathExtension.lowercased()) {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
        if directory == nil {
            didRegisterBundledFonts = true
        }
    }

    public static var availableFontFamilies: [String] {
        let bundled = ["Inter", "Source Serif 4", "JetBrains Mono", "System"]
        #if os(macOS)
        let system = NSFontManager.shared.availableFontFamilies.sorted()
        #else
        let system = UIFont.familyNames.sorted()
        #endif
        return bundled + system.filter { !bundled.contains($0) }
    }

    /// Applies bold and/or italic traits cleanly to any font on macOS or iOS, explicitly resolving
    /// bundled `Inter` and `Source Serif 4` PostScript faces so bold/italic never silently fail.
    public static func applyingTraits(to font: PlatformFont, bold: Bool, italic: Bool) -> PlatformFont {
        let size = font.pointSize
        let nameLower = font.fontName.lowercased()
        #if os(macOS)
        let famLower = (font.familyName ?? "").lowercased()
        #else
        let famLower = font.familyName.lowercased()
        #endif

        #if os(macOS)
        let existingTraits = NSFontManager.shared.traits(of: font)
        let wantBold = bold || existingTraits.contains(.boldFontMask)
        let wantItalic = italic || existingTraits.contains(.italicFontMask)
        #else
        let existingSym = font.fontDescriptor.symbolicTraits
        let wantBold = bold || existingSym.contains(.traitBold)
        let wantItalic = italic || existingSym.contains(.traitItalic)
        #endif

        if famLower == "inter" || nameLower.hasPrefix("inter") {
            let psName: String
            switch (wantBold, wantItalic) {
            case (true, true): psName = "Inter-BoldItalic"
            case (true, false): psName = "Inter-Bold"
            case (false, true): psName = "Inter-Italic"
            case (false, false): psName = "Inter-Regular"
            }
            if let exact = PlatformFont(name: psName, size: size) {
                return exact
            }
        } else if famLower.contains("source serif") || nameLower.hasPrefix("sourceserif") {
            let psName: String
            switch (wantBold, wantItalic) {
            case (true, true): psName = "SourceSerif4-BoldIt"
            case (true, false): psName = "SourceSerif4-Bold"
            case (false, true): psName = "SourceSerif4-It"
            case (false, false): psName = "SourceSerif4-Regular"
            }
            if let exact = PlatformFont(name: psName, size: size) {
                return exact
            }
        }

        #if os(macOS)
        var symTraits = font.fontDescriptor.symbolicTraits
        if wantBold { symTraits.insert(.bold) }
        if wantItalic { symTraits.insert(.italic) }
        let descriptor = font.fontDescriptor.withSymbolicTraits(symTraits)
        if let resolved = NSFont(descriptor: descriptor, size: size) {
            return resolved
        }
        var result = font
        let manager = NSFontManager.shared
        if wantBold { result = manager.convert(result, toHaveTrait: .boldFontMask) }
        if wantItalic { result = manager.convert(result, toHaveTrait: .italicFontMask) }
        return result
        #else
        var symTraits = font.fontDescriptor.symbolicTraits
        if wantBold { symTraits.insert(.traitBold) }
        if wantItalic { symTraits.insert(.traitItalic) }
        if let descriptor = font.fontDescriptor.withSymbolicTraits(symTraits) {
            return UIFont(descriptor: descriptor, size: size)
        }
        return font
        #endif
    }

    public static func font(named family: String, size: CGFloat, weight: PlatformFont.Weight = .regular, italic: Bool = false) -> PlatformFont {
        let base: PlatformFont
        let lower = family.lowercased()
        if lower == "system" || lower == "sf pro" || lower.isEmpty {
            base = PlatformFont.systemFont(ofSize: size, weight: weight)
        } else if lower == "inter" {
            let psName: String
            switch (weight, italic) {
            case (.bold, true), (.heavy, true): psName = "Inter-BoldItalic"
            case (.bold, false), (.heavy, false): psName = "Inter-Bold"
            case (.semibold, false), (.medium, false): psName = "Inter-SemiBold"
            case (_, true): psName = "Inter-Italic"
            default: psName = "Inter-Regular"
            }
            base = PlatformFont(name: psName, size: size)
                ?? PlatformFont(name: "Inter", size: size)
                ?? PlatformFont.systemFont(ofSize: size, weight: weight)
        } else if lower.contains("source serif") {
            let psName: String
            switch (weight, italic) {
            case (.bold, true), (.semibold, true): psName = "SourceSerif4-BoldIt"
            case (.bold, false), (.semibold, false): psName = "SourceSerif4-Bold"
            case (_, true): psName = "SourceSerif4-It"
            default: psName = "SourceSerif4-Regular"
            }
            base = PlatformFont(name: psName, size: size)
                ?? PlatformFont(name: family, size: size)
                ?? PlatformFont.systemFont(ofSize: size, weight: weight)
        } else if lower.contains("jetbrains") {
            base = PlatformFont(name: "JetBrainsMono-Regular", size: size)
                ?? PlatformFont(name: family, size: size)
                ?? PlatformFont.monospacedSystemFont(ofSize: size, weight: weight)
        } else {
            #if os(macOS)
            let manager = NSFontManager.shared
            var traits: NSFontTraitMask = []
            if weight == .bold || weight == .semibold || weight == .heavy { traits.insert(.boldFontMask) }
            if italic { traits.insert(.italicFontMask) }
            let weightNum = weight == .bold ? 9 : (weight == .semibold ? 8 : 5)
            base = manager.font(withFamily: family, traits: traits, weight: weightNum, size: size)
                ?? NSFont(name: family, size: size)
                ?? NSFont.systemFont(ofSize: size, weight: weight)
            #else
            let raw = UIFont(name: family, size: size) ?? UIFont.systemFont(ofSize: size, weight: weight)
            base = applyingTraits(
                to: raw,
                bold: weight == .bold || weight == .semibold || weight == .heavy,
                italic: italic
            )
            #endif
        }

        return applyingTraits(
            to: base,
            bold: weight == .bold || weight == .semibold || weight == .heavy,
            italic: italic
        )
    }

    public static func monoFont(named family: String, size: CGFloat, weight: PlatformFont.Weight = .regular) -> PlatformFont {
        if family.lowercased().contains("jetbrains"),
           let f = PlatformFont(name: "JetBrainsMono-Regular", size: size) {
            return f
        }
        if !family.isEmpty, let f = PlatformFont(name: family, size: size) {
            return f
        }
        return PlatformFont.monospacedSystemFont(ofSize: size, weight: weight)
    }
}
