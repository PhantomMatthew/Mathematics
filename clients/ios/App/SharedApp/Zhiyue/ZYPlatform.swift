import SwiftUI

#if os(macOS)
import AppKit
typealias ZYImage = NSImage
typealias ZYNativeColor = NSColor
typealias ZYNativeFont = NSFont
#else
import UIKit
typealias ZYImage = UIImage
typealias ZYNativeColor = UIColor
typealias ZYNativeFont = UIFont
#endif

extension Image {
    init(zyImage: ZYImage) {
        #if os(macOS)
        self.init(nsImage: zyImage)
        #else
        self.init(uiImage: zyImage)
        #endif
    }
}

func zyColorKey(_ color: Color) -> String {
    #if os(macOS)
    let c = ZYNativeColor(color).usingColorSpace(.sRGB) ?? .black
    return "\(c.redComponent),\(c.greenComponent),\(c.blueComponent)"
    #else
    let c = ZYNativeColor(color)
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    c.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    return "\(red),\(green),\(blue)"
    #endif
}

private struct ZYCompactKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var zyCompact: Bool {
        get { self[ZYCompactKey.self] }
        set { self[ZYCompactKey.self] = newValue }
    }
}
