import SwiftUI

/// 空态占位组件（系统 ContentUnavailableView 需 iOS 17 / macOS 14，
/// 本工程部署目标 iOS 16 / macOS 13，故自实现等效样式）。
struct EmptyStateView<Actions: View>: View {
    let title: String
    let systemImage: String
    let description: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: systemImage)
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text(title)
                .font(.title3.bold())
            Text(description)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            actions()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension EmptyStateView where Actions == EmptyView {
    init(title: String, systemImage: String, description: String) {
        self.title = title
        self.systemImage = systemImage
        self.description = description
        self.actions = { EmptyView() }
    }
}

/// 宽屏布局常量（iPad 横屏 / macOS 窗口适配）。
enum WideLayout {
    /// 错题屏切 NavigationSplitView 双栏的最小宽度（左列表 + 右详情）
    static let splitViewMinWidth: CGFloat = 840
    /// 其余屏宽屏下内容最大宽度（居中，避免全宽拉伸）
    static let contentMaxWidth: CGFloat = 840
}

/// 宽屏内容限宽居中：内层 cap 最大宽度，外层占满并居中。
/// 对 List / ScrollView 内容 / 表单均适用（宽屏下不拉伸，窄屏下不受影响）。
struct WideContentModifier: ViewModifier {
    var maxWidth: CGFloat = WideLayout.contentMaxWidth

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
    }
}

extension View {
    /// 宽屏限宽居中（见 WideContentModifier）
    func wideContentMaxWidth(_ maxWidth: CGFloat = WideLayout.contentMaxWidth) -> some View {
        modifier(WideContentModifier(maxWidth: maxWidth))
    }
}
