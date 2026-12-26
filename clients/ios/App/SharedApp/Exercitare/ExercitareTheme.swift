import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Exercitare macOS 界面的设计系统：颜色、卡片、按钮、标签、开关、环形图、换行布局。
/// 视觉参考 Dribbble「Online academy education dashboard」：淡紫外框、悬浮白色侧栏、亮蓝主色、胶囊图表。
enum ExercitareTheme {
    static let frame = Color(hex: 0xC6C9F3)
    static let window = Color(hex: 0xF1F2F0)
    static let ink = Color(hex: 0x25262B)
    static let sub = Color(hex: 0x6C707D)
    static let faint = Color(hex: 0xA3A6B2)
    static let line = Color(hex: 0xE5E6EA)
    static let blue = Color(hex: 0x2B6FF7)
    static let blueDark = Color(hex: 0x1C5AD9)
    static let blueSoft = Color(hex: 0xE3EEFE)
    static let cyan = Color(hex: 0x4EC9F5)
    static let navy = Color(hex: 0x16224F)
    static let yellow = Color(hex: 0xFDEAA9)
    static let yellowSoft = Color(hex: 0xFFF3CF)
    static let yellowInk = Color(hex: 0x855600)
    static let pink = Color(hex: 0xFF5A92)
    static let pinkSoft = Color(hex: 0xFFE7EF)
    static let pinkInk = Color(hex: 0xB51D55)
    static let green = Color(hex: 0x2FC06E)
    static let greenSoft = Color(hex: 0xDEF6E7)
    static let greenInk = Color(hex: 0x137A41)
    static let field = Color(hex: 0xF6F7F9)
    static let sidebar = Color.white

    static func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
    static let radius: CGFloat = 26
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 255) / 255,
                  green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255,
                  opacity: opacity)
    }
}

// MARK: - 状态色

enum ExercitareTone {
    case neutral, blue, pink, yellow, green

    var background: Color {
        switch self {
        case .neutral: Color(hex: 0xEEF0F4)
        case .blue: ExercitareTheme.blueSoft
        case .pink: ExercitareTheme.pinkSoft
        case .yellow: ExercitareTheme.yellowSoft
        case .green: ExercitareTheme.greenSoft
        }
    }
    var foreground: Color {
        switch self {
        case .neutral: Color(hex: 0x50545F)
        case .blue: ExercitareTheme.blueDark
        case .pink: ExercitareTheme.pinkInk
        case .yellow: ExercitareTheme.yellowInk
        case .green: ExercitareTheme.greenInk
        }
    }
    var solid: Color {
        switch self {
        case .neutral: ExercitareTheme.faint
        case .blue: ExercitareTheme.blue
        case .pink: ExercitareTheme.pink
        case .yellow: Color(hex: 0xF5B83D)
        case .green: ExercitareTheme.green
        }
    }
}

extension ExercitareStatus {
    var tone: ExercitareTone {
        switch self {
        case .u: .pink
        case .r: .yellow
        case .m: .green
        }
    }
}

// MARK: - 卡片

struct ExercitareCardModifier: ViewModifier {
    var padding: CGFloat = 20
    var fill: Color = .white
    var radius: CGFloat = ExercitareTheme.radius

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
    }
}

extension View {
    func exercitareCard(padding: CGFloat = 20, fill: Color = .white, radius: CGFloat = ExercitareTheme.radius) -> some View {
        modifier(ExercitareCardModifier(padding: padding, fill: fill, radius: radius))
    }

    /// 输入框外观（单行）
    func exercitareField() -> some View {
        textFieldStyle(.plain)
            .font(ExercitareTheme.font(14))
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(ExercitareTheme.line, lineWidth: 1))
    }

    /// 多行文本框外观
    func exercitareEditor(minHeight: CGFloat = 80) -> some View {
        scrollContentBackground(.hidden)
            .font(ExercitareTheme.font(14))
            .padding(8)
            .frame(minHeight: minHeight)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(ExercitareTheme.line, lineWidth: 1))
    }
}

// MARK: - 按钮

struct ExercitareButtonStyle: ButtonStyle {
    enum Kind { case normal, primary, soft, danger, ghost }
    var kind: Kind = .normal
    var small = false
    var wide = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .font(ExercitareTheme.font(small ? 12.5 : 13.5, .semibold))
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, small ? 13 : 18)
            .frame(height: small ? 32 : 40)
            .frame(maxWidth: wide ? .infinity : nil)
            .background(Capsule().fill(background(pressed)))
            .overlay(Capsule().stroke(border, lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(Capsule())
    }

    private var foreground: Color {
        switch kind {
        case .normal, .ghost: ExercitareTheme.ink
        case .primary: .white
        case .soft: ExercitareTheme.blueDark
        case .danger: ExercitareTheme.pinkInk
        }
    }
    private func background(_ pressed: Bool) -> Color {
        switch kind {
        case .normal: pressed ? Color(hex: 0xF0F2F6) : .white
        case .primary: pressed ? ExercitareTheme.blueDark : ExercitareTheme.blue
        case .soft: pressed ? Color(hex: 0xD3E4FD) : ExercitareTheme.blueSoft
        case .danger: pressed ? ExercitareTheme.pinkSoft : .white
        case .ghost: pressed ? Color(hex: 0xEEF0F4) : .clear
        }
    }
    private var border: Color {
        switch kind {
        case .normal: ExercitareTheme.line
        case .primary: ExercitareTheme.blue
        case .soft, .ghost: .clear
        case .danger: Color(hex: 0xF7C6D6)
        }
    }
}

extension ButtonStyle where Self == ExercitareButtonStyle {
    static var exercitare: ExercitareButtonStyle { ExercitareButtonStyle() }
    static func exercitare(_ kind: ExercitareButtonStyle.Kind, small: Bool = false, wide: Bool = false) -> ExercitareButtonStyle {
        ExercitareButtonStyle(kind: kind, small: small, wide: wide)
    }
}

/// 圆形图标按钮（顶栏、卡片角落）
struct ExercitareIconButtonStyle: ButtonStyle {
    var size: CGFloat = 48
    var active = false
    var bordered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: size > 40 ? 17 : 14, weight: .medium))
            .foregroundStyle(active ? Color.white : ExercitareTheme.ink)
            .frame(width: size, height: size)
            .background(Circle().fill(active ? ExercitareTheme.blue : (configuration.isPressed ? Color(hex: 0xF1F5FD) : .white)))
            .overlay(Circle().stroke(bordered ? ExercitareTheme.line : .clear, lineWidth: 1))
            .shadow(color: bordered ? .clear : Color(hex: 0x1B2A5A, opacity: 0.06), radius: 8, y: 4)
            .contentShape(Circle())
    }
}

struct ExercitareIconButton: View {
    let symbol: String
    let label: String
    var size: CGFloat = 48
    var active = false
    var bordered = false
    var dot = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .overlay(alignment: .topTrailing) {
                    if dot {
                        Circle().fill(ExercitareTheme.blue).frame(width: 9, height: 9)
                            .overlay(Circle().stroke(.white, lineWidth: 2))
                            .offset(x: 5, y: -4)
                    }
                }
        }
        .buttonStyle(ExercitareIconButtonStyle(size: size, active: active, bordered: bordered))
        .accessibilityLabel(label)
        .help(label)
    }
}

// MARK: - 标签、分段控件、开关

struct ExercitareChip: View {
    let text: String
    var symbol: String?
    var tone: ExercitareTone = .neutral
    var selected = false

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)) }
            Text(verbatim: text).lineLimit(1)
        }
        .font(ExercitareTheme.font(12.5, .medium))
        .foregroundStyle(selected ? Color.white : tone.foreground)
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Capsule().fill(selected ? ExercitareTheme.blue : tone.background))
    }
}

struct ExercitareChipButton: View {
    let text: String
    var symbol: String?
    var tone: ExercitareTone = .neutral
    var isOn = false
    var showsToggle = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ExercitareChip(text: text, symbol: symbol, tone: tone, selected: isOn && showsToggle)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct ExercitareSegmented<T: Hashable>: View {
    let items: [(T, String)]
    @Binding var selection: T
    var small = false

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items.indices, id: \.self) { i in
                let item = items[i]
                Button {
                    selection = item.0
                } label: {
                    Text(verbatim: item.1)
                        .font(ExercitareTheme.font(small ? 12 : 13, .semibold))
                        .foregroundStyle(selection == item.0 ? ExercitareTheme.ink : ExercitareTheme.sub)
                        .padding(.horizontal, small ? 12 : 16)
                        .frame(height: small ? 26 : 32)
                        .background(
                            Capsule().fill(selection == item.0 ? Color.white : .clear)
                                .shadow(color: selection == item.0 ? .black.opacity(0.1) : .clear, radius: 3, y: 1)
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == item.0 ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Capsule().fill(Color(hex: 0xE6E8ED)))
        .fixedSize()
    }
}

struct ExercitareSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? ExercitareTheme.blue : Color(hex: 0xCFD3DC)).frame(width: 42, height: 24)
                Circle().fill(.white).frame(width: 18, height: 18).padding(3).shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)
            }
            .animation(.easeOut(duration: 0.15), value: configuration.isOn)
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

/// 弹出选择（等价于下拉框，外观与输入框一致）
struct ExercitareSelect<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var selection: T
    var placeholder = ""
    var small = false

    var body: some View {
        Menu {
            ForEach(options.indices, id: \.self) { i in
                Button(options[i].1) { selection = options[i].0 }
            }
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: options.first { $0.0 == selection }?.1 ?? placeholder)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(ExercitareTheme.sub)
            }
            .font(ExercitareTheme.font(small ? 12.5 : 14))
            .foregroundStyle(ExercitareTheme.ink)
            .padding(.horizontal, small ? 12 : 14)
            .frame(height: small ? 32 : 42)
            .background(RoundedRectangle(cornerRadius: small ? 16 : 14, style: .continuous).fill(.white))
            .overlay(RoundedRectangle(cornerRadius: small ? 16 : 14, style: .continuous).stroke(ExercitareTheme.line, lineWidth: 1))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
    }
}

struct ExercitareLabeled<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(ExercitareTheme.font(12.5, .medium)).foregroundStyle(ExercitareTheme.sub)
            content()
        }
    }
}

// MARK: - 进度与图表基础件

struct ExercitareRing: View {
    let value: Int
    var color: Color = ExercitareTheme.blue
    var size: CGFloat = 54

    var body: some View {
        ZStack {
            Circle().stroke(Color(hex: 0xE9EDF4), lineWidth: 5)
            Circle().trim(from: 0, to: CGFloat(value) / 100)
                .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(verbatim: "\(value)%").font(ExercitareTheme.font(size > 60 ? 14 : 11.5, .semibold)).foregroundStyle(ExercitareTheme.ink)
        }
        .frame(width: size, height: size)
        .padding(3)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value)%")
    }
}

struct ExercitareBar: View {
    let value: Double
    var tone: ExercitareTone = .blue
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color(hex: 0xECEEF3))
                Capsule().fill(tone.solid).frame(width: max(height, g.size.width * min(max(value, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

struct ExercitareEmpty: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light))
            Text(verbatim: text).font(ExercitareTheme.font(13)).multilineTextAlignment(.center)
        }
        .foregroundStyle(ExercitareTheme.faint)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }
}

// MARK: - 换行布局

struct ExercitareFlow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, width: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth { y += rowHeight + lineSpacing; x = 0; rowHeight = 0 }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            width = max(width, x - spacing)
        }
        return CGSize(width: proposal.width ?? width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX { y += rowHeight + lineSpacing; x = bounds.minX; rowHeight = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - 品牌标志

struct ExercitareLogo: View {
    var size: CGFloat = 36
    var inverted = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
                .fill(inverted ? AnyShapeStyle(.white) : AnyShapeStyle(LinearGradient(colors: [ExercitareTheme.cyan, ExercitareTheme.blue], startPoint: .topLeading, endPoint: .bottomTrailing)))
            Path { p in
                p.move(to: CGPoint(x: size * 0.22, y: size * 0.28))
                p.addQuadCurve(to: CGPoint(x: size * 0.78, y: size * 0.28), control: CGPoint(x: size * 0.5, y: size * 1.02))
            }
            .stroke(inverted ? ExercitareTheme.blue : .white, style: StrokeStyle(lineWidth: size * 0.075, lineCap: .round))
            Circle().fill(inverted ? Color(hex: 0xF5B83D) : Color(hex: 0xFDE28A))
                .frame(width: size * 0.16, height: size * 0.16)
                .offset(y: size * 0.1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 窗口配置

#if os(macOS)
/// 取得宿主 NSWindow 并配置为无标题栏、可拖动背景的无边框外观。
struct ExercitareWindowConfigurator: NSViewRepresentable {
    var minSize = NSSize(width: 980, height: 660)

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configure(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { configure(nsView.window) }
    }

    private func configure(_ window: NSWindow?) {
        guard let window else { return }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.backgroundColor = NSColor(ExercitareTheme.frame)
        window.appearance = NSAppearance(named: .aqua)
        window.minSize = minSize
    }
}
#endif

// MARK: - 头像

private let exercitareAvatarGradients: [[Color]] = [
    [Color(hex: 0x4EC9F5), ExercitareTheme.blue], [Color(hex: 0xFFB3CC), ExercitareTheme.pink], [Color(hex: 0xFDE28A), Color(hex: 0xF0A81C)],
    [Color(hex: 0x9BE8B8), Color(hex: 0x1FAA5C)], [Color(hex: 0xB9BCF5), Color(hex: 0x5A5FD6)]
]

struct ExercitareAvatar: View {
    @EnvironmentObject private var s: ExercitareStore
    var size: CGFloat = 60
    var border: CGFloat = 0

    var body: some View {
        ZStack {
            if let img = s.user.image {
                Image(exercitareImage: img).resizable().scaledToFill()
            } else {
                LinearGradient(colors: exercitareAvatarGradients[s.user.avatar % exercitareAvatarGradients.count], startPoint: .topLeading, endPoint: .bottomTrailing)
                Text(verbatim: String(s.user.name.prefix(1))).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color(hex: 0xF3F4F2), lineWidth: border))
        .accessibilityHidden(true)
    }

    static var gradientCount: Int { exercitareAvatarGradients.count }
    static func gradient(_ i: Int) -> [Color] { exercitareAvatarGradients[i % exercitareAvatarGradients.count] }
}
