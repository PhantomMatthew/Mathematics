import SwiftUI

// MARK: - 录入错题

struct ZYCapturePage: View {
    @EnvironmentObject private var s: ZYStore

    var body: some View {
        ZYScroll {
            VStack(alignment: .leading, spacing: 18) {
                steps
                switch s.cap.step {
                case 1: sources
                case 3: finished
                default: working
                }
            }
        }
        .onDisappear { if s.cap.step == 2 { s.resetCapture() } }
    }

    private var steps: some View {
        HStack(spacing: 8) {
            ForEach(Array(["选择来源", "识别与校对", "完成"].enumerated()), id: \.offset) { i, t in
                let n = i + 1
                HStack(spacing: 8) {
                    ZStack {
                        Circle().fill(n == s.cap.step ? ZY.blue : (n < s.cap.step ? ZY.greenSoft : Color(hex: 0xEEF0F4)))
                        if n < s.cap.step { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(ZY.greenInk) }
                        else { Text(verbatim: "\(n)").font(ZY.font(12)).foregroundStyle(n == s.cap.step ? .white : ZY.sub) }
                    }
                    .frame(width: 26, height: 26)
                    Text(verbatim: t).font(ZY.font(13, n == s.cap.step ? .semibold : .medium)).foregroundStyle(n == s.cap.step ? ZY.blueDark : ZY.sub)
                }
                .padding(.leading, 6).padding(.trailing, 16).padding(.vertical, 6)
                .background(Capsule().fill(.white))
            }
        }
    }

    private var sources: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 16) {
                card("camera", "拍照或导入图片", "识别单道题目，自动提取题干和公式", s.isLive ? "选择照片" : "使用示例照片", .photo)
                card("viewfinder", "整页试卷", "检测题目区域，一次导入多道题", "使用示例试卷", .page)
                card("keyboard", "手动录入", "直接输入题干、答案和解析", "开始输入", .manual)
            }
            Text(verbatim: s.isLive ? "照片会上传到后端识别；开发环境的识别模型是模拟的，请对照照片校对题干和答案。整页试卷导入暂未接入。"
                 : "演示原型使用内置的示例图片，识别结果为示例数据；正式版本通过相机、相册或拖入图片录入。").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
        }
    }

    private func card(_ symbol: String, _ title: String, _ sub: String, _ button: String, _ mode: ZYCapture.Mode) -> some View {
        Button { s.startCapture(mode) } label: {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: symbol).font(.system(size: 22)).foregroundStyle(ZY.blueDark)
                    .frame(width: 52, height: 52).background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(ZY.blueSoft))
                Text(verbatim: title).font(ZY.font(17, .semibold)).foregroundStyle(ZY.ink)
                Text(verbatim: sub).font(ZY.font(13)).foregroundStyle(ZY.sub).multilineTextAlignment(.leading).frame(minHeight: 40, alignment: .topLeading)
                Text(verbatim: button).font(ZY.font(12.5, .semibold)).foregroundStyle(ZY.blueDark)
                    .padding(.horizontal, 13).frame(height: 32).background(Capsule().fill(ZY.blueSoft))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .zyCard(padding: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var working: some View {
        switch s.cap.mode {
        case .manual:
            ZYCaptureFormView().frame(maxWidth: 720, alignment: .leading).zyCard(padding: 24)
        case .photo:
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 8) {
                    if let img = s.cap.image {
                        Image(nsImage: img).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .accessibilityLabel("你选择的照片")
                    } else {
                        ZYPhotoSample(kind: .photo, scanning: s.cap.progress < 100)
                    }
                    Text(verbatim: s.cap.image == nil ? "示例照片" : "你选择的照片").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                }
                .frame(maxWidth: .infinity).zyCard()
                Group {
                    if s.cap.progress < 100 { waiting("正在识别题干与公式…") } else { ZYCaptureFormView() }
                }
                .frame(maxWidth: .infinity, alignment: .leading).zyCard()
            }
        case .page:
            HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 8) {
                    ZYPhotoSample(kind: .page, scanning: s.cap.progress < 100)
                    Text(verbatim: "示例试卷 · 点击右侧题目可以取消或重新选中").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
                }
                .frame(maxWidth: .infinity).zyCard()
                Group {
                    if s.cap.progress < 100 { waiting("正在检测题目区域…") } else { pageList }
                }
                .frame(maxWidth: .infinity, alignment: .leading).zyCard()
            }
        }
    }

    private func waiting(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: text).font(ZY.font(15, .semibold))
            ZYBar(value: s.cap.progress / 100, height: 6)
            Text(verbatim: s.isLive ? "照片会上传到后端识别，需要几秒" : "演示：识别结果为示例数据").font(ZY.font(12.5)).foregroundStyle(ZY.sub)
        }
        .frame(maxWidth: .infinity, minHeight: 200, alignment: .center)
    }

    private var pageList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "检测到 \(ZYSeed.pageSample.count) 道题").font(ZY.font(15.5, .semibold))
            ForEach(Array(ZYSeed.pageSample.enumerated()), id: \.offset) { i, q in
                Button { s.cap.regions[i].toggle() } label: {
                    HStack(alignment: .top, spacing: 12) {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(s.cap.regions[i] ? ZY.blue : .white)
                            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(s.cap.regions[i] ? ZY.blue : Color(hex: 0xC1C6D1), lineWidth: 1.5))
                            .overlay { if s.cap.regions[i] { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white) } }
                            .frame(width: 22, height: 22).padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            ZYMathText(q.stem, size: 14)
                            HStack(spacing: 4) {
                                Text(verbatim: "\(s.kp(q.kp).name) · 正确答案")
                                ZYMathText(q.answer, size: 12.5, color: ZY.sub).fixedSize()
                            }
                            .font(ZY.font(12)).foregroundStyle(ZY.sub)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(s.cap.regions[i] ? ZY.blueSoft : ZY.field))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(s.cap.regions[i] ? .isSelected : [])
            }
            HStack {
                Spacer()
                Button("重新选择来源") { s.resetCapture() }.buttonStyle(.zy)
                Button("导入所选 \(s.cap.regions.filter { $0 }.count) 题") { s.importCaptureRegions() }
                    .buttonStyle(.zy(.primary)).disabled(!s.cap.regions.contains(true))
            }
            .padding(.top, 6)
        }
    }

    private var finished: some View {
        VStack(spacing: 14) {
            Image(systemName: "checkmark").font(.system(size: 28, weight: .bold)).foregroundStyle(ZY.greenInk)
                .frame(width: 64, height: 64).background(Circle().fill(ZY.greenSoft))
            Text(verbatim: "已保存 \(s.cap.saved.count) 道错题").font(ZY.font(20, .semibold))
            Text(verbatim: "已排入今日复习，稍后会在复习队列中出现。").font(ZY.font(14)).foregroundStyle(ZY.sub)
            HStack(spacing: 10) {
                Button("查看错题") { if let id = s.cap.saved.first { s.openMistake(id) } }.buttonStyle(.zy(.primary))
                Button("去复习") { s.go(.review) }.buttonStyle(.zy)
                Button("继续录入") { s.resetCapture() }.buttonStyle(.zy)
            }
        }
        .padding(.vertical, 38).padding(.horizontal, 30)
        .frame(maxWidth: 620).zyCard(padding: 0).frame(maxWidth: .infinity).padding(.top, 20)
    }
}

/// 题干、答案、知识点、错因、标签表单（录入与校对共用）
struct ZYCaptureFormView: View {
    @EnvironmentObject private var s: ZYStore
    @State private var error = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ZYLabeled(title: "题干（公式写在 $ $ 之间，如 $x^2$）") {
                TextEditor(text: $s.cap.form.stem).zyEditor(minHeight: 70).frame(height: 86)
            }
            VStack(alignment: .leading) {
                if s.cap.form.stem.isEmpty { Text(verbatim: "题干预览").foregroundStyle(ZY.faint).font(ZY.font(13)) }
                else { ZYMathText(s.cap.form.stem, size: 15) }
            }
            .padding(.horizontal, 14).padding(.vertical, 12).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color(hex: 0xD5D9E2), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            HStack(spacing: 12) {
                ZYLabeled(title: "我的答案") { TextField("", text: $s.cap.form.mine).zyField() }
                ZYLabeled(title: "正确答案") { TextField("", text: $s.cap.form.answer).zyField() }
            }
            ZYLabeled(title: "解析（可选）") { TextEditor(text: $s.cap.form.solution).zyEditor(minHeight: 50).frame(height: 62) }
            HStack(spacing: 12) {
                ZYLabeled(title: "知识点") { ZYSelect(options: s.captureKPs.map { ($0.id, $0.name) }, selection: $s.cap.form.kp) }
                ZYLabeled(title: "难度") { ZYSelect(options: [1, 2, 3].map { ($0, String(repeating: "★", count: $0)) }, selection: $s.cap.form.difficulty) }
            }
            ZYLabeled(title: "错因") {
                ZYFlow { ForEach(s.causes, id: \.self) { c in
                    ZYChipButton(text: c, isOn: s.cap.form.causes.contains(c)) {
                        if let k = s.cap.form.causes.firstIndex(of: c) { s.cap.form.causes.remove(at: k) } else { s.cap.form.causes.append(c) }
                    }
                } }
            }
            ZYLabeled(title: "标签") {
                ZYFlow { ForEach(s.tags) { t in
                    ZYChipButton(text: t.name, isOn: s.cap.form.tags.contains(t.id)) {
                        if let k = s.cap.form.tags.firstIndex(of: t.id) { s.cap.form.tags.remove(at: k) } else { s.cap.form.tags.append(t.id) }
                    }
                } }
            }
            if !error.isEmpty { Text(verbatim: error).font(ZY.font(12.5)).foregroundStyle(ZY.pinkInk) }
            HStack {
                Spacer()
                Button("重新选择来源") { s.resetCapture() }.buttonStyle(.zy)
                Button("保存到错题本") { if !s.saveCapture() { error = "请填写题干和正确答案。" } }.buttonStyle(.zy(.primary))
            }
        }
    }
}

/// 示例照片与示例试卷（用矢量绘制，不依赖图片文件）
struct ZYPhotoSample: View {
    enum Kind { case photo, page }
    let kind: Kind
    let scanning: Bool
    @State private var phase = false

    var body: some View {
        ZStack {
            Rectangle().fill(kind == .photo ? Color(hex: 0xE9E4D8) : Color(hex: 0xFFFDF7))
            if kind == .photo {
                RoundedRectangle(cornerRadius: 3).fill(Color(hex: 0xFFFDF7)).overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(hex: 0xDDD6C4)))
                    .padding(22).rotationEffect(.degrees(-2))
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: "7. 已知函数 f(x)=2x²−8x+5，\n    求 f(x) 的最小值。").font(.system(size: 15, design: .serif)).lineSpacing(8)
                    Text(verbatim: "解：最小值为 5").font(.custom("Kaiti SC", size: 19)).foregroundStyle(Color(hex: 0x2948A8)).rotationEffect(.degrees(-3))
                    HStack(spacing: 16) {
                        Image(systemName: "xmark").font(.system(size: 26, weight: .bold)).foregroundStyle(Color(hex: 0xE0393F))
                        Text(verbatim: "−3 分").font(.custom("Kaiti SC", size: 15)).foregroundStyle(Color(hex: 0xE0393F))
                    }
                    .padding(.leading, 150)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(48)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "高二数学 · 周测（节选）").font(.system(size: 17, weight: .semibold, design: .serif)).frame(maxWidth: .infinity).padding(.top, 26)
                    ForEach(Array(["1. 函数 y=−x²+4x 的最大值是多少？|答：2", "2. 已知 tan α=2，求 sin α·cos α 的值。|答：2", "3. 求曲线 y=x² 在点 (1,1) 处的切线方程。|答：y=x"].enumerated()), id: \.offset) { i, t in
                        let p = t.components(separatedBy: "|")
                        VStack(alignment: .leading, spacing: 22) {
                            Text(verbatim: p[0]).font(.system(size: 14, design: .serif))
                            HStack(spacing: 40) {
                                Text(verbatim: p[1]).font(.custom("Kaiti SC", size: 17)).foregroundStyle(Color(hex: 0x2948A8))
                                Image(systemName: "xmark").font(.system(size: 20, weight: .bold)).foregroundStyle(Color(hex: 0xE0393F))
                            }
                        }
                        .padding(.top, i == 0 ? 54 : 70).padding(.horizontal, 34)
                    }
                    Spacer()
                }
            }
            if scanning {
                GeometryReader { g in
                    Rectangle().fill(ZY.blue).frame(height: 3).shadow(color: ZY.blue.opacity(0.5), radius: 9)
                        .offset(y: phase ? g.size.height * 0.94 : g.size.height * 0.04)
                }
            }
        }
        .aspectRatio(kind == .photo ? 1.4 : 0.81, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(ZY.line))
        .onAppear { withAnimation(.easeInOut(duration: 1.3).repeatForever()) { phase = true } }
        .accessibilityLabel(kind == .photo ? "示例照片：一道二次函数最小值的题目和手写的错误答案" : "示例试卷：三道题目")
    }
}
