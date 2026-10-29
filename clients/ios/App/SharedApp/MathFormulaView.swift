import SwiftUI
import SwiftMath

struct MathFormulaView: View {
    let latex: String
    var fontSize: CGFloat = 17

    var body: some View {
        if !latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            ScrollView(.horizontal) {
                MathFormulaRepresentable(latex: latex, fontSize: fontSize)
                    .accessibilityLabel("公式：\(latex)")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

#if os(iOS)
import UIKit

private struct MathFormulaRepresentable: UIViewRepresentable {
    let latex: String
    let fontSize: CGFloat

    func makeUIView(context: Context) -> MTMathUILabel {
        let label = MTMathUILabel()
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }

    func updateUIView(_ label: MTMathUILabel, context: Context) {
        configure(label)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MTMathUILabel, context: Context) -> CGSize? {
        uiView.intrinsicContentSize
    }

    private func configure(_ label: MTMathUILabel) {
        label.latex = latex
        let font = MTFontManager().font(withName: MathFont.latinModernFont.rawValue, size: fontSize)
        label.font = font
        label.textAlignment = .left
        label.labelMode = .display
        label.textColor = MTColor(Color.primary)
        label.invalidateIntrinsicContentSize()
    }
}
#else
import AppKit

private struct MathFormulaRepresentable: NSViewRepresentable {
    let latex: String
    let fontSize: CGFloat

    func makeNSView(context: Context) -> MTMathUILabel {
        let label = MTMathUILabel()
        label.setContentHuggingPriority(.required, for: .vertical)
        label.setContentCompressionResistancePriority(.required, for: .vertical)
        return label
    }

    func updateNSView(_ label: MTMathUILabel, context: Context) {
        configure(label)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MTMathUILabel, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    private func configure(_ label: MTMathUILabel) {
        label.latex = latex
        let font = MTFontManager().font(withName: MathFont.latinModernFont.rawValue, size: fontSize)
        label.font = font
        label.textAlignment = .left
        label.labelMode = .display
        label.textColor = MTColor(Color.primary)
        label.invalidateIntrinsicContentSize()
    }
}
#endif
