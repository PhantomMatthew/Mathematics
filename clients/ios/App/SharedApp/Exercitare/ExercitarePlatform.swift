import SwiftUI

#if os(macOS)
import AppKit
typealias ExercitareImage = NSImage
typealias ExercitareNativeColor = NSColor
typealias ExercitareNativeFont = NSFont
#else
import UIKit
typealias ExercitareImage = UIImage
typealias ExercitareNativeColor = UIColor
typealias ExercitareNativeFont = UIFont
#endif

extension Image {
    init(exercitareImage: ExercitareImage) {
        #if os(macOS)
        self.init(nsImage: exercitareImage)
        #else
        self.init(uiImage: exercitareImage)
        #endif
    }
}

func exercitareColorKey(_ color: Color) -> String {
    #if os(macOS)
    let c = ExercitareNativeColor(color).usingColorSpace(.sRGB) ?? .black
    return "\(c.redComponent),\(c.greenComponent),\(c.blueComponent)"
    #else
    let c = ExercitareNativeColor(color)
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    c.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    return "\(red),\(green),\(blue)"
    #endif
}

private struct ExercitareCompactKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    var exercitareCompact: Bool {
        get { self[ExercitareCompactKey.self] }
        set { self[ExercitareCompactKey.self] = newValue }
    }
}
