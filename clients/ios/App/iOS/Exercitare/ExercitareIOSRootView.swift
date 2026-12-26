import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import UIKit

struct ExercitareIOSRootView: View {
    @EnvironmentObject private var s: ExercitareStore
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var showMore = false
    @State private var showPhotoLibrary = false
    @State private var showCamera = false
    @State private var photoSelection: PhotosPickerItem?

    private let primaryPages: [ExercitarePage] = [.home, .review, .mistakes, .capture, .tutor]

    var body: some View {
        GeometryReader { geometry in
            let compact = horizontalSizeClass == .compact || geometry.size.width < 700
            let pageCompact = compact || geometry.size.width < 1050
            content(compact: compact, width: geometry.size.width)
                .environment(\.exercitareCompact, pageCompact)
                .environment(\.exercitareWide, !compact && geometry.size.width >= 1180)
                .environment(\.exercitareContentWidth, geometry.size.width - (compact ? 32 : 330))
                .background(ExercitareTheme.frame.ignoresSafeArea())
                .overlay(alignment: .bottom) { ExercitareToast() }
                .sheet(item: $s.modal) { modal in
                    ExercitareModalHost(modal: modal)
                        .environmentObject(s)
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                }
                .sheet(isPresented: $showMore) { moreSheet }
                .confirmationDialog("选择错题照片来源", isPresented: $s.showCaptureSourcePicker) {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button("拍照") { showCamera = true }
                    }
                    Button("从相册选择") { showPhotoLibrary = true }
                    Button("从文件选择") { s.fileRequest = .capture }
                    Button("取消", role: .cancel) { }
                }
                .photosPicker(isPresented: $showPhotoLibrary, selection: $photoSelection, matching: .images)
                .sheet(isPresented: $showCamera) {
                    ExercitareCameraPicker { data in s.liveCapture(photo: data, name: "相机拍摄") }
                        .ignoresSafeArea()
                }
                .fileImporter(isPresented: fileImporterPresented, allowedContentTypes: fileTypes, allowsMultipleSelection: s.fileRequest == .library || s.fileRequest == .textbook) { result in
                    s.handleImportedFiles(result)
                }
                .onChange(of: photoSelection) { item in
                    guard let item else { return }
                    Task {
                        if let data = try? await item.loadTransferable(type: Data.self) {
                            s.liveCapture(photo: data, name: "相册照片")
                        } else {
                            s.toast("没有读到所选照片")
                        }
                        photoSelection = nil
                    }
                }
        }
        .task { await s.bootstrapLive() }
        .preferredColorScheme(.light)
    }

    @ViewBuilder
    private func content(compact: Bool, width: CGFloat) -> some View {
        if s.liveBusy && !s.loggedIn {
            ProgressView("正在载入学习数据…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !s.loggedIn {
            ExercitareLoginView().environmentObject(s)
        } else if compact {
            iPhone
        } else {
            iPad(showRail: width >= 1180)
        }
    }

    private var iPhone: some View {
        VStack(spacing: 0) {
            ExercitareiPhoneHeader()
            ExercitarePageBody()
        }
        .background(ExercitareTheme.window)
        .safeAreaInset(edge: .bottom, spacing: 0) { tabBar }
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(primaryPages) { page in
                tabItem(page)
            }
            Button { showMore = true } label: {
                VStack(spacing: 4) {
                    Image(systemName: "ellipsis.circle")
                    Text("更多")
                }
                .font(ExercitareTheme.font(10.5, .medium))
                .foregroundStyle(ExercitareTheme.sub)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("更多页面")
        }
        .padding(.horizontal, 6)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Rectangle().fill(ExercitareTheme.line).frame(height: 1) }
    }

    private func tabItem(_ page: ExercitarePage) -> some View {
        Button { s.go(page) } label: {
            VStack(spacing: 4) {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: page.symbol).font(.system(size: 18, weight: s.page == page ? .semibold : .regular))
                    if page == .review && s.dueCount > 0 {
                        Text("\(min(s.dueCount, 99))")
                            .font(ExercitareTheme.font(8, .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 15, minHeight: 15)
                            .background(Capsule().fill(ExercitareTheme.blue))
                            .offset(x: 10, y: -7)
                    }
                }
                Text(page == .capture ? "录入" : page == .mistakes ? "错题" : page == .review ? "复习" : page == .home ? "首页" : "AI 导师")
            }
            .font(ExercitareTheme.font(10.5, s.page == page ? .semibold : .medium))
            .foregroundStyle(s.page == page ? ExercitareTheme.blueDark : ExercitareTheme.sub)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 12).fill(s.page == page ? ExercitareTheme.blueSoft : .clear))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(page.title)
        .accessibilityAddTraits(s.page == page ? .isSelected : [])
    }

    private func iPad(showRail: Bool) -> some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ExercitareLogo(size: 38)
                    Text("Exercitare").font(ExercitareTheme.font(23, .medium)).foregroundStyle(ExercitareTheme.blue).tracking(1.4)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 12)
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(ExercitarePage.navigation) { page in ExercitareNavRow(page: page, mini: false) }
                    }
                }
                Divider()
                ExercitareNavRow(page: .settings, mini: false)
                ExercitareActionRow(symbol: "rectangle.portrait.and.arrow.right", title: "退出登录", mini: false) { s.logout() }
                ExercitareFocusCard(mini: false).padding(.top, 6)
            }
            .padding(12)
            .background(Color.white)
        } detail: {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    ExercitareHeader()
                    ExercitarePageBody()
                }
                .background(ExercitareTheme.window)
                if showRail && s.page == .home {
                    ExercitareRail().frame(width: 300)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private var moreSheet: some View {
        NavigationStack {
            List {
                Section("学习工具") {
                    ForEach(ExercitarePage.navigation.filter { !primaryPages.contains($0) }) { page in
                        moreRow(page)
                    }
                }
                Section("账号与偏好") {
                    moreRow(.settings)
                    moreRow(.models)
                }
                Section("专注模式") {
                    ExercitareFocusCard(mini: false).listRowInsets(EdgeInsets())
                }
                Section {
                    Button(role: .destructive) { s.logout(); showMore = false } label: {
                        Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
            .navigationTitle("更多")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showMore = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func moreRow(_ page: ExercitarePage) -> some View {
        Button {
            s.go(page)
            showMore = false
        } label: {
            Label(page.title, systemImage: page.symbol).foregroundStyle(ExercitareTheme.ink)
        }
    }

    private var fileImporterPresented: Binding<Bool> {
        Binding(get: { s.fileRequest != nil }, set: { if !$0 { s.fileRequest = nil } })
    }

    private var fileTypes: [UTType] {
        switch s.fileRequest {
        case .avatar, .capture: [.image]
        case .captureFolder: [.folder]
        case .library, .textbook: ExercitareLibraryTextExtractor.supportedContentTypes
        case .backup: [.json]
        case nil: [.data]
        }
    }
}

private struct ExercitareiPhoneHeader: View {
    @EnvironmentObject private var s: ExercitareStore

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            ExercitareLogo(size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(s.page == .home ? "\(s.greeting)，\(s.user.name)" : s.page.title)
                    .font(.system(size: 23, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                if s.page == .home {
                    Text(s.dueCount > 0 ? "今天有 \(s.dueCount) 道错题待复习" : "今日复习已完成")
                        .font(ExercitareTheme.font(12)).foregroundStyle(ExercitareTheme.sub)
                } else if let sub = s.subtitle {
                    Text(sub).font(ExercitareTheme.font(11)).foregroundStyle(ExercitareTheme.sub).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if s.pageIsDemo { ExercitareChip(text: "演示", tone: .yellow) }
            ExercitareIconButton(symbol: "bell", label: s.unreadCount > 0 ? "通知，有未读" : "通知", size: 38, dot: s.unreadCount > 0) {
                s.showNotices.toggle()
            }
            .popover(isPresented: $s.showNotices, arrowEdge: .bottom) {
                ExercitareNoticesView().frame(maxWidth: 360)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(ExercitareTheme.window)
    }
}

private struct ExercitareCameraPicker: UIViewControllerRepresentable {
    let onImage: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) { }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: ExercitareCameraPicker
        init(_ parent: ExercitareCameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage, let data = image.jpegData(compressionQuality: 0.92) {
                parent.onImage(data)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
