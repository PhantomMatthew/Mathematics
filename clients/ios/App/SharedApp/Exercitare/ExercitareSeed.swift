import Foundation

/// 演示数据（与 HTML 原型一致）。公式写在 `$ $` 之间，内容为 LaTeX。
enum ExercitareSeed {
    static let kps: [ExercitareKP] = [
        ExercitareKP(id: "kp1", name: "集合与逻辑", mastery: 92, x: 70, y: 235),
        ExercitareKP(id: "kp2", name: "函数概念与性质", mastery: 78, x: 220, y: 190),
        ExercitareKP(id: "kp3", name: "二次函数", mastery: 64, x: 385, y: 70),
        ExercitareKP(id: "kp4", name: "指数与对数", mastery: 71, x: 385, y: 180),
        ExercitareKP(id: "kp5", name: "三角函数", mastery: 48, x: 385, y: 290),
        ExercitareKP(id: "kp6", name: "导数及其应用", mastery: 35, x: 555, y: 180),
        ExercitareKP(id: "kp7", name: "数列", mastery: 58, x: 385, y: 400),
        ExercitareKP(id: "kp8", name: "平面向量", mastery: 82, x: 555, y: 300),
        ExercitareKP(id: "kp9", name: "立体几何", mastery: 66, x: 725, y: 360),
        ExercitareKP(id: "kp10", name: "圆锥曲线", mastery: 41, x: 725, y: 240),
        ExercitareKP(id: "kp11", name: "概率与统计", mastery: 74, x: 220, y: 385),
        ExercitareKP(id: "kp12", name: "不等式", mastery: 69, x: 555, y: 60)
    ]

    static let edges: [(String, String)] = [
        ("kp1", "kp2"), ("kp1", "kp11"), ("kp2", "kp3"), ("kp2", "kp4"), ("kp2", "kp5"), ("kp2", "kp7"),
        ("kp3", "kp12"), ("kp3", "kp6"), ("kp4", "kp6"), ("kp5", "kp8"), ("kp8", "kp9"), ("kp8", "kp10")
    ]

    static let tags: [ExercitareTag] = [
        ExercitareTag(id: "tg1", name: "易错"), ExercitareTag(id: "tg2", name: "期中"), ExercitareTag(id: "tg3", name: "单元测验"),
        ExercitareTag(id: "tg4", name: "作业"), ExercitareTag(id: "tg5", name: "压轴"), ExercitareTag(id: "tg6", name: "竞赛")
    ]

    static let causes = ["概念不清", "计算错误", "审题失误", "方法不当", "粗心"]

    private static func mk(_ id: String, _ kp: String, _ stem: String, _ mine: String, _ ans: String, _ sol: String,
                           _ hints: [String], _ causes: [String], _ tags: [String], _ diff: Int, _ src: String, _ at: Int,
                           _ st: ExercitareStatus, _ due: Bool, _ iv: Int, _ hist: [(Int, String, String)]) -> ExercitareMistake {
        ExercitareMistake(id: id, kp: kp, stem: stem, mine: mine, answer: ans, solution: sol, hints: hints, causes: causes, tags: tags,
                  difficulty: diff, source: src, createdAt: ExercitareDate.md(at), status: st, due: due, interval: iv,
                  history: hist.map { ExercitareHistory(date: ExercitareDate.md($0.0), type: $0.1, result: $0.2) })
    }

    static func mistakes() -> [ExercitareMistake] {
        [
            mk("m1", "kp3", #"函数 $y=(x+3)^2-4$ 的图像的顶点坐标是什么？"#, #"$(3,-4)$"#, #"$(-3,-4)$"#,
               #"令 $x+3=0$，得 $x=-3$；此时平方项为 0，$y=-4$。所以顶点是 $(-3,-4)$。"#,
               [#"找一个 $x$，让括号里的 $x+3$ 恰好等于 0。"#, #"$x=-3$ 时平方项为 0，这时 $y$ 等于多少？这个点就是顶点。"#],
               ["概念不清"], ["tg1", "tg3"], 1, "第三章单元测验", -9, .u, true, 0, [(-3, "复习", "忘记了"), (-9, "录入", "来自单元测验")]),
            mk("m2", "kp3", #"求函数 $f(x)=x^2-4x+3$ 在区间 $[0,3]$ 上的最大值与最小值。"#, "最大值 3，最小值 0", "最大值 3，最小值 $-1$",
               #"配方得 $f(x)=(x-2)^2-1$，对称轴 $x=2$ 在区间内，最小值为 $f(2)=-1$。比较端点：$f(0)=3$，$f(3)=0$，所以最大值为 3。"#,
               [#"先把 $f(x)$ 配方，看看对称轴在不在区间 $[0,3]$ 里。"#, #"对称轴 $x=2$ 在区间内，所以最小值在顶点取得；最大值要比较两个端点 $f(0)$ 和 $f(3)$。"#],
               ["方法不当"], ["tg2"], 2, "期中复习卷", -7, .u, true, 1, [(-2, "复习", "有点模糊"), (-7, "录入", "来自期中复习卷")]),
            mk("m3", "kp5", #"已知 $\sin\alpha=\frac{3}{5}$，且 $\alpha$ 是第二象限角，求 $\cos\alpha$ 的值。"#, #"$\frac{4}{5}$"#, #"$-\frac{4}{5}$"#,
               #"由 $\sin^2\alpha+\cos^2\alpha=1$ 得 $\cos^2\alpha=1-\frac{9}{25}=\frac{16}{25}$。第二象限角的余弦为负，所以 $\cos\alpha=-\frac{4}{5}$。"#,
               [#"由 $\sin^2\alpha+\cos^2\alpha=1$ 可以先求出 $\cos^2\alpha$。"#, #"$\cos^2\alpha=\frac{16}{25}$。再想想：第二象限里，余弦值是正还是负？"#],
               ["审题失误"], ["tg1"], 1, "课后作业", -6, .u, true, 0, [(-6, "录入", "来自课后作业")]),
            mk("m4", "kp6", #"求函数 $f(x)=x^3-3x$ 的单调递减区间。"#, #"$(-\infty,-1)$"#, #"$(-1,1)$"#,
               #"$f'(x)=3x^2-3=3(x-1)(x+1)$。令 $f'(x)<0$，解得 $-1<x<1$，所以单调递减区间是 $(-1,1)$。"#,
               [#"先求导数 $f'(x)$，再解不等式 $f'(x)<0$。"#, #"$f'(x)=3(x-1)(x+1)$，它在哪个区间上为负？"#],
               ["计算错误"], [], 2, "导数预习题", -5, .u, true, 1, [(-5, "录入", "来自导数预习题")]),
            mk("m5", "kp7", #"在等差数列 $\{a_n\}$ 中，$a_1=2$，公差 $d=3$，求前 10 项和 $S_{10}$。"#, "145", "155",
               #"$S_{10}=10\times 2+\frac{10\times 9}{2}\times 3=20+135=155$。"#,
               [#"等差数列前 $n$ 项和：$S_n=na_1+\frac{n(n-1)}{2}d$。"#, #"代入 $n=10$：$10\times 2+45\times 3$，仔细算一遍。"#],
               ["计算错误", "粗心"], ["tg4"], 1, "课后作业", -12, .r, true, 2, [(-4, "复习", "想起来了"), (-12, "录入", "来自课后作业")]),
            mk("m6", "kp10", #"椭圆 $\frac{x^2}{25}+\frac{y^2}{9}=1$ 的离心率是多少？"#, #"$\frac{3}{5}$"#, #"$\frac{4}{5}$"#,
               #"由方程得 $a=5$，$b=3$，所以 $c=\sqrt{25-9}=4$，离心率 $e=\frac{c}{a}=\frac{4}{5}$。"#,
               [#"先从方程读出 $a^2$ 和 $b^2$，再用 $c^2=a^2-b^2$。"#, #"$a=5$，$b=3$，所以 $c=4$。离心率 $e=\frac{c}{a}$。"#],
               ["概念不清"], ["tg2"], 2, "期中复习卷", -14, .r, false, 3, [(-1, "复习", "想起来了"), (-14, "录入", "来自期中复习卷")]),
            mk("m7", "kp11", "同时掷两枚均匀的骰子，点数之和为 7 的概率是多少？", #"$\frac{1}{12}$"#, #"$\frac{1}{6}$"#,
               #"共有 $6\times 6=36$ 种等可能的结果，其中和为 7 的有 $(1,6)$、$(2,5)$、$(3,4)$、$(4,3)$、$(5,2)$、$(6,1)$ 共 6 种，所以概率为 $\frac{6}{36}=\frac{1}{6}$。"#,
               ["两枚骰子一共有多少种等可能的结果？", #"列出和为 7 的所有情况：$(1,6)$、$(2,5)$……一共几种？"#],
               ["方法不当"], [], 1, "课堂练习", -20, .m, false, 9, [(-6, "复习", "很熟练"), (-20, "录入", "来自课堂练习")]),
            mk("m8", "kp4", #"计算 $\log_2 8+\log_3\frac{1}{9}$ 的值。"#, "5", "1",
               #"$\log_2 8=3$，$\log_3\frac{1}{9}=-2$，所以原式等于 $3+(-2)=1$。"#,
               [#"把 8 写成 2 的幂，把 $\frac{1}{9}$ 写成 3 的幂。"#, #"$8=2^3$，$\frac{1}{9}=3^{-2}$，所以两个对数分别是 3 和 $-2$。"#],
               ["计算错误"], [], 1, "课后作业", -11, .r, false, 2, [(-11, "录入", "来自课后作业")]),
            mk("m9", "kp12", #"解不等式 $x^2-5x+6<0$。"#, #"$x<2$ 或 $x>3$"#, #"$2<x<3$"#,
               #"因式分解得 $(x-2)(x-3)<0$。两个因式异号时乘积为负，所以 $2<x<3$。"#,
               ["先把左边因式分解。", #"$(x-2)(x-3)<0$：两个因式异号时乘积为负，$x$ 应该在两根之间还是两根之外？"#],
               ["概念不清"], ["tg1"], 1, "周测", -10, .r, false, 4, [(-10, "录入", "来自周测")]),
            mk("m10", "kp8", #"已知向量 $a=(1,2)$，$b=(3,-1)$，求 $a\cdot b$ 的值。"#, "5", "1",
               #"$a\cdot b=1\times 3+2\times(-1)=3-2=1$。"#,
               ["数量积的坐标公式：对应坐标相乘再相加。", #"$1\times 3+2\times(-1)$，注意第二项是负的。"#],
               ["粗心"], [], 1, "课堂练习", -25, .m, false, 12, [(-8, "复习", "很熟练"), (-25, "录入", "来自课堂练习")])
        ]
    }

    private static func q(_ id: String, _ kp: String, _ s: String, _ o: [String], _ e: String) -> ExercitareQuestion {
        ExercitareQuestion(id: id, kp: kp, stem: s, options: o, explanation: e)
    }

    static let bank: [ExercitareQuestion] = [
        q("q1", "kp3", #"函数 $y=(x-1)^2+2$ 的图像的顶点坐标是？"#, ["$(1,2)$", "$(-1,2)$", "$(1,-2)$", "$(-1,-2)$"], #"令 $x-1=0$ 得 $x=1$，此时 $y=2$，顶点为 $(1,2)$。"#),
        q("q2", "kp3", #"抛物线 $y=x^2-6x+5$ 的对称轴是？"#, ["$x=3$", "$x=-3$", "$x=6$", "$x=5$"], #"对称轴为 $x=-\frac{b}{2a}=\frac{6}{2}=3$。"#),
        q("q3", "kp3", #"函数 $f(x)=-x^2+2x+3$ 的最大值是？"#, ["4", "3", "2", "5"], #"配方得 $f(x)=-(x-1)^2+4$，当 $x=1$ 时取得最大值 4。"#),
        q("q4", "kp3", #"函数 $f(x)=x^2-2x$ 在区间 $[2,4]$ 上的最小值是？"#, ["0", "$-1$", "8", "2"], #"对称轴 $x=1$ 在区间左侧，函数在 $[2,4]$ 上单调递增，最小值为 $f(2)=0$。"#),
        q("q5", "kp3", #"二次函数 $y=x^2+bx+4$ 的图像与 $x$ 轴只有一个交点，且 $b>0$，则 $b$ 的值是？"#, ["4", "2", "8", "16"], #"只有一个交点说明判别式为 0：$b^2-16=0$，又 $b>0$，所以 $b=4$。"#),
        q("q6", "kp5", #"$\sin 30^\circ+\cos 60^\circ$ 的值是？"#, ["1", #"$\frac{1}{2}$"#, #"$\sqrt{3}$"#, #"$\frac{\sqrt{3}}{2}$"#], #"$\sin 30^\circ=\frac{1}{2}$，$\cos 60^\circ=\frac{1}{2}$，和为 1。"#),
        q("q7", "kp5", #"函数 $y=\sin 2x$ 的最小正周期是？"#, [#"$\pi$"#, #"$2\pi$"#, #"$\frac{\pi}{2}$"#, #"$4\pi$"#], #"$y=\sin\omega x$ 的最小正周期为 $\frac{2\pi}{\omega}$，这里 $\omega=2$，所以周期为 $\pi$。"#),
        q("q8", "kp6", #"函数 $f(x)=x^2$ 在 $x=3$ 处的导数值是？"#, ["6", "9", "3", "2"], #"$f'(x)=2x$，所以 $f'(3)=6$。"#),
        q("q9", "kp6", #"函数 $f(x)=x^3-12x$ 的极小值点是？"#, ["$x=2$", "$x=-2$", "$x=0$", "$x=4$"], #"$f'(x)=3x^2-12=3(x-2)(x+2)$。在 $x=2$ 两侧，导数由负变正，所以 $x=2$ 是极小值点。"#),
        q("q10", "kp7", "等比数列的首项为 1，公比为 2，它的第 6 项是？", ["32", "64", "16", "12"], #"$a_6=a_1\cdot q^5=1\times 2^5=32$。"#),
        q("q11", "kp10", #"圆 $x^2+y^2-4x=0$ 的半径是？"#, ["2", "4", "1", #"$\sqrt{2}$"#], #"配方得 $(x-2)^2+y^2=4$，所以半径为 2。"#),
        q("q12", "kp11", "从 5 名同学中任选 2 人参加活动，共有多少种不同的选法？", ["10", "20", "25", "5"], #"与顺序无关，是组合问题：$\frac{5\times 4}{2}=10$ 种。"#),
        q("q13", "kp4", #"若 $2^x=16$，则 $x$ 的值是？"#, ["4", "8", "2", "3"], #"$16=2^4$，所以 $x=4$。"#),
        q("q14", "kp12", #"不等式 $|x-1|<2$ 的解集是？"#, ["$-1<x<3$", "$x<3$", "$-3<x<1$", "$x>-1$"], #"$|x-1|<2$ 等价于 $-2<x-1<2$，即 $-1<x<3$。"#),
        q("q15", "kp8", #"向量 $a=(3,4)$ 的模是？"#, ["5", "7", "25", "1"], #"$|a|=\sqrt{3^2+4^2}=\sqrt{25}=5$。"#),
        q("q16", "kp9", "棱长为 2 的正方体，它的体对角线长是？", [#"$2\sqrt{3}$"#, #"$2\sqrt{2}$"#, "4", #"$\sqrt{6}$"#], #"体对角线长为 $\sqrt{2^2+2^2+2^2}=\sqrt{12}=2\sqrt{3}$。"#),
        q("q17", "kp2", #"函数 $f(x)=\sqrt{x-1}$ 的定义域是？"#, [#"$x\geq 1$"#, "$x>1$", #"$x\leq 1$"#, "全体实数"], #"被开方数非负：$x-1\geq 0$，即 $x\geq 1$。"#),
        q("q18", "kp1", #"已知集合 $A=\{1,2,3\}$，$B=\{2,3,4\}$，则 $A\cap B$ 等于？"#, [#"$\{2,3\}$"#, #"$\{1,2,3,4\}$"#, #"$\{1\}$"#, #"$\{4\}$"#], #"交集由两个集合的公共元素组成，所以 $A\cap B=\{2,3\}$。"#)
    ]

    static func sections() -> [ExercitareSection] {
        [
            ExercitareSection(id: "s31", no: "3.1", title: "二次函数的概念", page: 82, read: true,
                      lead: "先认识二次函数的样子：一个式子，一条抛物线。",
                      paras: [#"形如 $y=ax^2+bx+c$（$a\neq 0$）的函数叫做二次函数，其中 $a$、$b$、$c$ 是常数。"#,
                              #"[[二次函数的图像是一条抛物线：$a>0$ 时开口向上，$a<0$ 时开口向下。]]$|a|$ 越大，开口越窄。"#,
                              #"抛物线与 $y$ 轴的交点是 $(0,c)$；它是轴对称图形，对称轴是直线 $x=-\frac{b}{2a}$。"#],
                      figure: false, asks: ["a 的正负怎样影响图像？"],
                      coach: #"试着说说：如果 $a<0$，函数会有最大值还是最小值？为什么？"#),
            ExercitareSection(id: "s32", no: "3.2", title: "读懂二次函数的顶点式", page: 86, read: true,
                      lead: #"把函数写成 $y=(x-2)^2-1$，不用列出每一个点，也能看出抛物线的顶点和对称轴。"#,
                      paras: [#"对任意实数 $x$，都有 $(x-2)^2\geq 0$。[[当 $x=2$ 时，平方项取到最小值 0，此时函数值为 $-1$。]]因此，顶点坐标是 $(2,-1)$。"#,
                              #"一般地，$y=a(x-h)^2+k$ 的顶点是 $(h,k)$，对称轴是直线 $x=h$。"#,
                              "离对称轴同样远的两个 $x$，代入后平方项相等，所以图像左右对称。"],
                      figure: true, asks: ["括号里是减 2，为什么顶点却在右边？", "为什么图像左右对称？", "把减 2 改成加 2 呢？"],
                      coach: "先找一个数，让括号里的值恰好为零。这时函数值是多少？"),
            ExercitareSection(id: "s33", no: "3.3", title: "图像的平移", page: 90, read: false,
                      lead: #"顶点式里的 $h$ 和 $k$，记录了抛物线从 $y=x^2$ 出发移动了多远。"#,
                      paras: [#"把 $y=x^2$ 的图像向右平移 $h$ 个单位、向上平移 $k$ 个单位，就得到 $y=(x-h)^2+k$ 的图像。"#,
                              #"[[判断平移方向时，先找出让括号等于零的 $x$：它就是新顶点的横坐标。]]"#,
                              #"例如 $y=(x+3)^2-4$：令 $x+3=0$ 得 $x=-3$，所以顶点是 $(-3,-4)$，图像由 $y=x^2$ 向左平移 3 个单位、向下平移 4 个单位得到。"#],
                      figure: false, asks: ["怎样判断向左还是向右平移？"],
                      coach: #"你来试一个：$y=(x-1)^2+2$ 的顶点在哪里？它是由 $y=x^2$ 怎样平移得到的？"#),
            ExercitareSection(id: "s34", no: "3.4", title: "闭区间上的最值", page: 94, read: false,
                      lead: #"在一段区间上求最值，关键是先看对称轴在不在区间里。"#,
                      paras: [#"设 $f(x)=a(x-h)^2+k$（$a>0$），考察闭区间 $[m,n]$。"#,
                              #"[[若对称轴 $x=h$ 在区间内，最小值在顶点取得，最大值在离对称轴较远的端点取得。]]"#,
                              "若对称轴不在区间内，函数在该区间上单调，最大值和最小值都在端点取得。",
                              #"例如 $f(x)=x^2-4x+3=(x-2)^2-1$ 在 $[0,3]$ 上：对称轴 $x=2$ 在区间内，最小值为 $f(2)=-1$；$f(0)=3$，$f(3)=0$，最大值为 3。"#],
                      figure: false, asks: ["对称轴不在区间里怎么办？"],
                      coach: #"换一个区间试试：同一个函数在 $[3,5]$ 上，对称轴还在区间里吗？最小值会在哪里取得？"#)
        ]
    }

    static func notes() -> [ExercitareNote] {
        [
            ExercitareNote(id: "n1", title: "配方法随记", body: "读顶点时，先让括号里的式子等于零。\n离这个位置同样远的两个数，代入后平方项相等，所以图像左右对称。\n" + #"例：$y=(x-2)^2-1$ 的顶点是 $(2,-1)$。"#,
                   at: ExercitareDate.md(-2), link: ExercitareLink(kind: .section, id: "s32")),
            ExercitareNote(id: "n2", title: "象限与符号", body: "一全正，二正弦，三正切，四余弦。\n" + #"第二象限：$\sin\alpha>0$，$\cos\alpha<0$。求值之前先看角在第几象限。"#,
                   at: ExercitareDate.md(-6), link: ExercitareLink(kind: .mistake, id: "m3")),
            ExercitareNote(id: "n3", title: "导数与单调性", body: #"$f'(x)>0$ 的区间上函数递增，$f'(x)<0$ 的区间上函数递减。"# + "\n求单调区间三步：求导、解不等式、写区间。",
                   at: ExercitareDate.md(-5), link: nil)
        ]
    }

    static func files() -> [ExercitareFile] {
        [ExercitareFile(id: "f1", name: "高二上学期期中试卷.pdf", isImage: false, size: "2.4 MB", progress: 100),
         ExercitareFile(id: "f2", name: "函数专题讲义.pdf", isImage: false, size: "5.1 MB", progress: 100),
         ExercitareFile(id: "f3", name: "课堂板书-三角函数.jpg", isImage: true, size: "1.2 MB", progress: 100)]
    }

    /// 内置示例资料里可检索的段落
    static let chunks: [String: [String]] = [
        "f1": ["第 12 题：已知椭圆 x²/25 + y²/9 = 1，求它的离心率。", "第 15 题：求函数 f(x)=x²−4x+3 在区间 [0,3] 上的最大值与最小值。", "第 18 题：已知 sin α = 3/5，α 为第二象限角，求 cos α 的值。"],
        "f2": ["二次函数 y=ax²+bx+c（a≠0）的对称轴是直线 x=−b/(2a)。", "求二次函数在闭区间上的最值，先判断对称轴与区间的位置关系，再比较顶点和端点处的函数值。", "函数的单调性：在区间上任取 x₁<x₂，如果总有 f(x₁)<f(x₂)，函数在这个区间上单调递增。"],
        "f3": ["诱导公式口诀：奇变偶不变，符号看象限。", "各象限三角函数的符号：一全正，二正弦，三正切，四余弦。"]
    ]

    static func sessions() -> [ExercitareSession] {
        [ExercitareSession(id: "t1", title: "顶点为什么在右边",
                   sources: [ExercitareLink(kind: .section, id: "s32"), ExercitareLink(kind: .note, id: "n1")],
                   messages: [
                       ExercitareMessage(role: .user, text: "括号里是减 2，为什么顶点却在右边？"),
                       ExercitareMessage(role: .assistant,
                                 text: "先别急着记「左加右减」。试着找一个数，让括号里的 $x-2$ 恰好为零。\n$x-2=0$，所以 $x=2$。这时平方项最小，函数值也最小：顶点在原点右侧 2 个单位、下方 1 个单位。",
                                 cites: [ExercitareLink(kind: .section, id: "s32"), ExercitareLink(kind: .note, id: "n1")])
                   ])]
    }

    static func events() -> [ExercitareEvent] {
        func e(_ id: String, _ d: Int, _ s: String, _ en: String, _ t: String, _ ty: ExercitareEventType, _ done: Bool, _ sec: String? = nil) -> ExercitareEvent {
            ExercitareEvent(id: id, day: d, start: s, end: en, title: t, type: ty, done: done, sectionID: sec)
        }
        return [
            e("e1", 0, "19:00", "19:40", "复习今日错题", .review, false), e("e2", 0, "19:50", "20:30", "二次函数专项练习", .practice, false),
            e("e3", 0, "20:40", "21:10", "研读 3.4 闭区间上的最值", .read, false, "s34"), e("e4", 0, "21:20", "21:40", "整理配方法笔记", .note, false),
            e("e5", -1, "19:00", "19:30", "复习错题", .review, true), e("e6", -1, "19:40", "20:20", "导数专项练习", .practice, true),
            e("e7", -2, "19:30", "20:15", "数列专项练习", .practice, true), e("e8", 1, "19:00", "19:30", "复习错题", .review, false),
            e("e9", 1, "19:40", "20:20", "三角函数：象限与符号", .practice, false), e("e10", 2, "20:00", "20:40", "班级作业：二次函数专项", .class, false),
            e("e11", 3, "15:00", "16:00", "竞赛训练：数论入门", .compete, false)
        ]
    }

    /// [本周, 上周]，周一起
    static func time() -> [[ExercitareDayTime]] {
        func d(_ r: Int, _ p: Int, _ b: Int) -> ExercitareDayTime { ExercitareDayTime(review: r, practice: p, read: b) }
        var week = [d(20, 35, 15), d(25, 20, 30), d(15, 40, 10), d(30, 25, 20), d(20, 30, 25), d(35, 45, 30), d(25, 20, 40)]
        for i in week.indices where i > ExercitareDate.todayIndex { week[i] = d(0, 0, 0) }
        return [week, [d(15, 30, 20), d(20, 25, 15), d(30, 20, 25), d(10, 35, 20), d(25, 30, 10), d(40, 35, 35), d(20, 25, 30)]]
    }

    static func practiceHistory() -> [ExercitarePracticeRecord] {
        [ExercitarePracticeRecord(id: "p1", title: "二次函数专项", kp: "kp3", count: 5, correct: 3, date: ExercitareDate.md(-6)),
         ExercitarePracticeRecord(id: "p2", title: "三角函数专项", kp: "kp5", count: 5, correct: 2, date: ExercitareDate.md(-5)),
         ExercitarePracticeRecord(id: "p3", title: "数列专项", kp: "kp7", count: 5, correct: 4, date: ExercitareDate.md(-3)),
         ExercitarePracticeRecord(id: "p4", title: "导数及其应用专项", kp: "kp6", count: 5, correct: 2, date: ExercitareDate.md(-2)),
         ExercitarePracticeRecord(id: "p5", title: "二次函数专项", kp: "kp3", count: 5, correct: 4, date: ExercitareDate.md(-1))]
    }

    static func focusLog() -> [ExercitareFocusRecord] {
        [ExercitareFocusRecord(seconds: 1500, at: "\(ExercitareDate.md(-1)) 20:10"), ExercitareFocusRecord(seconds: 2700, at: "\(ExercitareDate.md(-2)) 19:30")]
    }

    static func notices() -> [ExercitareNotice] {
        [ExercitareNotice(id: "x1", symbol: "checkmark.circle", title: "今日复习提醒", body: "有错题今天到期，现在复习效果最好。", time: "10 分钟前", page: .review, unread: true),
         ExercitareNotice(id: "x2", symbol: "person.2", title: "班级作业即将截止", body: "「二次函数专项」明天 22:00 截止。", time: "1 小时前", page: .groups, unread: true),
         ExercitareNotice(id: "x3", symbol: "arrow.triangle.2.circlepath", title: "同步完成", body: "本机的修改已同步到云端。", time: "今天 08:12", page: .settings, unread: false)]
    }

    static func comps() -> [ExercitareComp] {
        [ExercitareComp(id: "c1", category: "数论", level: 2, title: "整除与余数", question: #"求所有正整数 $n$，使得 $n^2+1$ 能被 $n+1$ 整除。"#,
                hints: [#"试着把 $n^2+1$ 写成「$n+1$ 的倍数加上一个常数」。"#, #"$n^2+1=(n+1)(n-1)+2$。"#, #"于是 $n+1$ 必须整除 2。正整数 $n$ 满足 $n+1\geq 2$，剩下哪些可能？"#],
                solution: #"因为 $n^2+1=(n+1)(n-1)+2$，所以 $n+1$ 整除 $n^2+1$ 当且仅当 $n+1$ 整除 2。$n$ 为正整数时 $n+1\geq 2$，故 $n+1=2$，即 $n=1$。"#, done: false),
         ExercitareComp(id: "c2", category: "不等式", level: 1, title: "基本不等式", question: #"证明：对任意正实数 $a$、$b$，都有 $\frac{a}{b}+\frac{b}{a}\geq 2$。"#,
                hints: ["两个正数互为倒数时，它们的和有什么特点？", #"令 $t=\frac{a}{b}>0$，问题变成证明 $t+\frac{1}{t}\geq 2$。"#, "把 $t+\\frac{1}{t}-2$ 通分，看看分子能不能写成完全平方。"],
                solution: #"令 $t=\frac{a}{b}>0$，则 $\frac{a}{b}+\frac{b}{a}-2=t+\frac{1}{t}-2=\frac{(t-1)^2}{t}\geq 0$，当且仅当 $a=b$ 时取等号。"#, done: true),
         ExercitareComp(id: "c3", category: "计数", level: 2, title: "容斥原理", question: "在 1 到 100 的整数中，既不能被 2 整除、也不能被 3 整除的数有多少个？",
                hints: ["先数「能被 2 或 3 整除」的数，再用总数去减。", "能被 2 整除的有 50 个，能被 3 整除的有 33 个，但有些数被数了两次。", "被数了两次的是 6 的倍数，共 16 个。"],
                solution: #"能被 2 整除的有 50 个，能被 3 整除的有 33 个，能被 6 整除的有 16 个。由容斥原理，能被 2 或 3 整除的有 $50+33-16=67$ 个，所以所求为 $100-67=33$ 个。"#, done: false),
         ExercitareComp(id: "c4", category: "组合", level: 1, title: "组合计数", question: "平面上有 5 个点，其中任意三点不共线。以这些点为顶点，可以连成多少个三角形？",
                hints: ["一个三角形由几个点确定？和选点的顺序有关吗？", "从 5 个点中任选 3 个，每一种选法恰好对应一个三角形。"],
                solution: #"任意三点不共线，所以每 3 个点确定一个三角形，共 $\frac{5\times 4\times 3}{3\times 2\times 1}=10$ 个。"#, done: false)]
    }

    static func classes() -> [ExercitareClass] { [ExercitareClass(id: "cl1", name: "高二（3）班 · 数学", teacher: "王老师", count: 42)] }

    static func assignments() -> [ExercitareAssignment] {
        [ExercitareAssignment(id: "a1", classID: "cl1", title: "二次函数专项", due: "\(ExercitareDate.md(1)) 22:00", state: .todo, questions: ["q2", "q3", "q4"]),
         ExercitareAssignment(id: "a2", classID: "cl1", title: "三角函数周测订正", due: ExercitareDate.md(-2), state: .submitted, note: "象限符号要先判断再计算，订正得很认真。"),
         ExercitareAssignment(id: "a3", classID: "cl1", title: "导数预习题", due: ExercitareDate.md(-5), state: .graded, score: "8 / 10", note: "第 6 题单调区间写反了，注意不等号方向。")]
    }

    static func family() -> ExercitareFamily {
        ExercitareFamily(members: [ExercitareFamilyMember(id: "fm1", name: "妈妈", role: "家长", since: "今年 9 月加入")],
                 share: ["report": true, "mistakes": false, "focus": true, "plan": true],
                 proposals: [ExercitareProposal(id: "fp1", from: "妈妈", text: "期末前每天做一组导数专项练习", title: "导数专项练习", minutes: 30)],
                 username: "matthew01")
    }

    static func teaching() -> [ExercitareTeachAssignment] {
        [ExercitareTeachAssignment(id: "ta1", title: "集合与函数基础", due: ExercitareDate.md(2), questions: ["q18", "q17", "q13"], subs: [
            ExercitareTeachSub(name: "陈一鸣", state: .submitted, picks: [0, 0, 0]), ExercitareTeachSub(name: "林晓雨", state: .submitted, picks: [0, 1, 0]),
            ExercitareTeachSub(name: "周子涵", state: .graded, picks: [0, 0, 2], score: "2 / 3", note: "第 3 题把指数算错了，再练两道同类题。"),
            ExercitareTeachSub(name: "赵思远", state: .todo), ExercitareTeachSub(name: "吴可欣", state: .todo)])]
    }

    static func books() -> [ExercitareBook] {
        [ExercitareBook(id: "b1", name: "期中冲刺", smart: false, ids: ["m2", "m6"]),
         ExercitareBook(id: "b2", name: "未掌握的二次函数", smart: true, ruleStatus: .u, ruleKP: "kp3")]
    }

    static func papers() -> [ExercitarePaper] {
        [ExercitarePaper(id: "pp1", name: "高二上 · 期中复习卷", kind: "测验", at: ExercitareDate.md(-7), items: [
            ExercitarePaperItem(q: "q2", mark: .ok), ExercitarePaperItem(q: "q4", mark: .no), ExercitarePaperItem(q: "q7", mark: .ok),
            ExercitarePaperItem(q: "q9", mark: .no), ExercitarePaperItem(q: "q11", mark: .skip), ExercitarePaperItem(q: "q12", mark: .ok)])]
    }

    /// 错因分析（示例）
    static let diagnoses: [String: ExercitareDiag] = [
        "m1": ExercitareDiag(cause: "概念不清", text: #"你的答案和正确答案只差横坐标的符号。很可能直接把括号里的 $+3$ 当成了顶点的横坐标；顶点的横坐标其实是让 $x+3=0$ 的那个数，也就是 $-3$。"#),
        "m2": ExercitareDiag(cause: "方法不当", text: #"最大值是对的。最小值取了端点 $f(3)=0$，漏掉了区间内的顶点 $f(2)=-1$。只比较了两个端点，没有先判断对称轴在不在区间里。"#),
        "m3": ExercitareDiag(cause: "审题失误", text: #"数值是对的，符号错了。求出 $\cos^2\alpha$ 之后直接开方取了正值，没有用上「第二象限」这个条件来判断符号。"#),
        "m4": ExercitareDiag(cause: "概念不清", text: #"导数的零点 $\pm 1$ 找对了，不等号的方向取反了：$f'(x)<0$ 的解在两个零点之间。你写的 $(-\infty,-1)$ 上导数为正，函数是递增的。"#),
        "m5": ExercitareDiag(cause: "计算错误", text: #"正确结果是 155，你的答案少了 10。一种可能：把第 10 项算成了 27（正确是 $a_{10}=2+9\times 3=29$），于是 $\frac{(2+27)\times 10}{2}=145$。"#),
        "m6": ExercitareDiag(cause: "概念不清", text: #"$\frac{3}{5}$ 是 $\frac{b}{a}$。离心率是 $\frac{c}{a}$，需要先由 $c^2=a^2-b^2$ 求出 $c=4$。这里把 $b$ 当成了 $c$。"#),
        "m7": ExercitareDiag(cause: "方法不当", text: #"$\frac{1}{12}$ 等于 $\frac{3}{36}$：你只数了 $(1,6)$、$(2,5)$、$(3,4)$ 三种。两枚骰子是可以区分的，交换之后的三种也要算进去。"#),
        "m8": ExercitareDiag(cause: "计算错误", text: #"$\log_2 8=3$ 是对的。$\log_3\frac{1}{9}$ 应该是 $-2$，你取成了 2，丢了负号，所以得到 $3+2=5$。"#),
        "m9": ExercitareDiag(cause: "概念不清", text: #"因式分解是对的，但取成了「两根之外」，那是 $(x-2)(x-3)>0$ 的解集。小于 0 时，$x$ 在两根之间。"#),
        "m10": ExercitareDiag(cause: "粗心", text: #"$1\times 3+2\times 1=5$：第二项里的 $-1$ 被当成了 $+1$。公式用对了，是抄数时丢了符号。"#)
    ]

    /// 分步评估脚本（示例）：evidence 必须在学生文字里出现
    static let assessScripts: [String: ExercitareAssessScript] = [
        "m2": ExercitareAssessScript(text: "解：f(0)=3，f(3)=0，所以最大值是 3，最小值是 0。", rubric: [
            ExercitareAssessScriptItem(criterion: "配方或求出对称轴", max: 2, evidence: "", points: 0, feedback: "解答里没有配方，也没有写出对称轴。"),
            ExercitareAssessScriptItem(criterion: "判断对称轴是否在区间内", max: 2, evidence: "", points: 0, feedback: "没有看到关于对称轴位置的判断。"),
            ExercitareAssessScriptItem(criterion: "求出顶点处的函数值", max: 3, evidence: "", points: 0, feedback: #"没有计算 $f(2)$，而最小值正是在这里取得。"#),
            ExercitareAssessScriptItem(criterion: "比较端点值并写出结论", max: 3, evidence: "f(0)=3，f(3)=0", points: 2, feedback: "两个端点值算对了，最大值正确；最小值的结论是错的。")]),
        "m4": ExercitareAssessScript(text: "f′(x)=3x²−3，令 f′(x)=0 得 x=±1，所以单调递减区间是 (−∞,−1)。", rubric: [
            ExercitareAssessScriptItem(criterion: "正确求导", max: 3, evidence: "f′(x)=3x²−3", points: 3, feedback: "求导正确。"),
            ExercitareAssessScriptItem(criterion: "求出导数的零点", max: 2, evidence: "x=±1", points: 2, feedback: "零点正确。"),
            ExercitareAssessScriptItem(criterion: "解不等式 f′(x)<0", max: 3, evidence: "", points: 0, feedback: "解答里没有解不等式的过程，直接给出了区间。"),
            ExercitareAssessScriptItem(criterion: "写出单调递减区间", max: 2, evidence: "(−∞,−1)", points: 0, feedback: "这个区间上导数为正，函数是递增的；递减区间应该在两个零点之间。")])
    ]

    static func providers() -> [ExercitareProvider] {
        [ExercitareProvider(id: "ollama", name: "Ollama（本机）", short: "本地", local: true, url: "http://127.0.0.1:11434/v1",
                    models: ["qwen2.5:7b", "qwen2.5:14b", "qwen2.5:32b"], on: true),
         ExercitareProvider(id: "deepseek", name: "DeepSeek", short: "DeepSeek", local: false, url: "https://api.deepseek.com/v1",
                    models: ["deepseek-chat", "deepseek-reasoner"], on: false),
         ExercitareProvider(id: "qwen", name: "通义千问", short: "通义千问", local: false, url: "https://dashscope.aliyuncs.com/compatible-mode/v1",
                    models: ["qwen-plus"], on: false)]
    }

    /// 拍照录入的示例识别结果
    static let photoSample = (stem: #"已知函数 $f(x)=2x^2-8x+5$，求 $f(x)$ 的最小值。"#, mine: "5", answer: "$-3$", kp: "kp3",
                              solution: #"配方得 $f(x)=2(x-2)^2-3$，当 $x=2$ 时取得最小值 $-3$。"#,
                              hints: [#"先把 $f(x)$ 配方成 $a(x-h)^2+k$ 的形式。"#, #"$f(x)=2(x-2)^2-3$，平方项最小是 0。"#])

    /// 整页试卷的示例识别结果
    static let pageSample: [(stem: String, mine: String, answer: String, kp: String, solution: String, hints: [String])] = [
        (#"函数 $y=-x^2+4x$ 的最大值是多少？"#, "2", "4", "kp3", #"配方得 $y=-(x-2)^2+4$，当 $x=2$ 时取得最大值 4。"#,
         ["先把函数配方。", #"$y=-(x-2)^2+4$，平方项前面是负号，什么时候函数值最大？"#]),
        (#"已知 $\tan\alpha=2$，求 $\sin\alpha\cos\alpha$ 的值。"#, "2", #"$\frac{2}{5}$"#, "kp5",
         #"$\sin\alpha\cos\alpha=\frac{\sin\alpha\cos\alpha}{\sin^2\alpha+\cos^2\alpha}=\frac{\tan\alpha}{\tan^2\alpha+1}=\frac{2}{5}$。"#,
         [#"把分母看成 $\sin^2\alpha+\cos^2\alpha$，它等于 1。"#, #"分子分母同时除以 $\cos^2\alpha$，就能用 $\tan\alpha$ 表示。"#]),
        (#"求曲线 $y=x^2$ 在点 $(1,1)$ 处的切线方程。"#, "$y=x$", "$y=2x-1$", "kp6",
         #"$y'=2x$，在 $x=1$ 处切线斜率为 2，切线方程为 $y-1=2(x-1)$，即 $y=2x-1$。"#,
         ["切线的斜率等于导数在该点的值。", #"$y'=2x$，所以斜率是 2；再用点斜式写出方程。"#])
    ]
}
