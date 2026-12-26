import 'package:flutter/material.dart';
import 'package:exercitare/core/models/stats.dart';
import 'package:exercitare/data/repository/app_repository.dart';
import 'package:exercitare/features/knowledge/knowledge_point_detail_page.dart';
import 'exercitare_section.dart';
import 'package:exercitare/shared/app_controller.dart';
import 'package:exercitare/shared/error_message.dart';
import 'exercitare_shell_widgets.dart';
import 'exercitare_theme.dart';

class ExercitareHomePage extends StatefulWidget {
  const ExercitareHomePage({
    super.key,
    required this.onNavigate,
    required this.onAskTutor,
    this.header,
    this.railLayout = false,
  });

  final ValueChanged<ExercitareSection> onNavigate;
  final ValueChanged<String> onAskTutor;

  /// 宽屏时由首页自己摆页头：页头只占主内容列，右侧个人栏从窗口顶部贯通到底部（与原生客户端一致）。
  final Widget? header;
  final bool railLayout;

  @override
  State<ExercitareHomePage> createState() => _ExercitareHomePageState();
}

class _HomeData {
  const _HomeData(this.stats, this.queue, this.mistakes);

  final StatsSnapshot stats;
  final List<DueReviewItem> queue;
  final List<MistakeListItem> mistakes;
}

class _ExercitareHomePageState extends State<ExercitareHomePage> {
  final _question = TextEditingController();
  AppRepository? _repository;
  int _loadedRevision = -1;
  int _generation = 0;
  bool _loading = true;
  Object? _error;
  _HomeData? _data;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context);
    final revision = AppScope.controllerOf(context).dataRevision;
    if (_repository != repository || _loadedRevision != revision) {
      _repository = repository;
      _loadedRevision = revision;
      _load();
    }
  }

  @override
  void dispose() {
    _question.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final repository = _repository;
    if (repository == null) return;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final values = await Future.wait<Object>([
        repository.stats.getStatsSnapshot(const StatsFilter()),
        repository.fetchDueReviewQueue(),
        repository.fetchMistakes(),
      ]);
      if (!mounted || generation != _generation) return;
      setState(() {
        _data = _HomeData(
          values[0] as StatsSnapshot,
          values[1] as List<DueReviewItem>,
          values[2] as List<MistakeListItem>,
        );
      });
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _error = error);
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final header = widget.header;
    if (widget.railLayout && header != null) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Column(
              children: [
                header,
                if (_loading) const LinearProgressIndicator(minHeight: 2),
                Expanded(
                  child: data == null
                      ? _buildUnavailable()
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: LayoutBuilder(
                            builder: (context, constraints) =>
                                SingleChildScrollView(
                                  physics:
                                      const AlwaysScrollableScrollPhysics(),
                                  padding: const EdgeInsets.fromLTRB(
                                    38,
                                    12,
                                    28,
                                    32,
                                  ),
                                  child: _buildMain(
                                    data,
                                    constraints.maxWidth - 66,
                                  ),
                                ),
                          ),
                        ),
                ),
              ],
            ),
          ),
          Container(
            key: const ValueKey('homeRail'),
            width: 306,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xFFF6F7F5), Color(0xFFEEF0EE)],
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
              ),
              border: Border(left: BorderSide(color: Color(0xFFE1E2E6))),
            ),
            child: data == null
                ? const SizedBox.shrink()
                : SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: _buildProfile(data),
                  ),
          ),
        ],
      );
    }
    return Column(
      children: [
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: data == null
              ? _buildUnavailable()
              : RefreshIndicator(
                  onRefresh: _load,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      return SingleChildScrollView(
                        physics: const AlwaysScrollableScrollPhysics(),
                        padding: const EdgeInsets.fromLTRB(22, 12, 22, 32),
                        child: Column(
                          children: [
                            _buildMain(data, constraints.maxWidth - 44),
                            const SizedBox(height: 20),
                            _buildProfile(data),
                          ],
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildUnavailable() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_loading)
              const CircularProgressIndicator()
            else ...[
              Text(friendlyErrorMessage(_error ?? StateError('暂无学习数据'))),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: _load,
                icon: const Icon(Icons.refresh),
                label: const Text('重新加载'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMain(_HomeData data, double width) {
    final twoColumns = width >= 620;
    final overview = data.stats.overview;
    final metrics = [
      _Metric(
        '本周复习',
        '${overview.weekReviewCount}',
        '次',
        ExercitareColors.blue,
        Icons.today_outlined,
      ),
      _Metric(
        '连续复习',
        '${overview.streakDays}',
        '天',
        ExercitareColors.pink,
        Icons.local_fire_department_outlined,
      ),
      _Metric(
        '本周新增',
        '${overview.weekNewCount}',
        '题',
        ExercitareColors.green,
        Icons.add_circle_outline,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (twoColumns)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _buildMastery(data)),
              const SizedBox(width: 16),
              Expanded(child: _buildWeek(data)),
            ],
          )
        else ...[
          _buildMastery(data),
          const SizedBox(height: 14),
          _buildWeek(data),
        ],
        const SizedBox(height: 14),
        if (twoColumns)
          Row(
            children: [
              for (var i = 0; i < metrics.length; i++) ...[
                if (i > 0) const SizedBox(width: 12),
                Expanded(child: _metricCard(metrics[i])),
              ],
            ],
          )
        else
          Column(
            children: [
              for (var i = 0; i < metrics.length; i++) ...[
                if (i > 0) const SizedBox(height: 10),
                _metricCard(metrics[i]),
              ],
            ],
          ),
        const SizedBox(height: 26),
        Row(
          children: [
            Text(
              '继续学习',
              style: Theme.of(
                context,
              ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 8),
            const Text(
              '3 项',
              style: TextStyle(color: ExercitareColors.sub, fontSize: 12),
            ),
            const Spacer(),
            TextButton(
              onPressed: () => widget.onNavigate(ExercitareSection.plan),
              child: const Text('查看计划'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        LayoutBuilder(
          builder: (context, constraints) {
            final showTutor = constraints.maxWidth >= 760;
            final tasks = Column(
              children: [
                _taskRow(
                  '今日复习 · ${data.queue.length} 道',
                  data.queue.isEmpty ? '今天的队列已清空' : '到期的错题，先回忆再看答案',
                  Icons.today_outlined,
                  () => widget.onNavigate(ExercitareSection.review),
                ),
                const SizedBox(height: 10),
                _taskRow(
                  '错题巩固 · ${data.mistakes.length} 道',
                  '筛选薄弱知识点，查看解析并重新作答',
                  Icons.menu_book_outlined,
                  () => widget.onNavigate(ExercitareSection.mistakes),
                  highlighted: true,
                ),
                const SizedBox(height: 10),
                _taskRow(
                  '智能练习 · 专项练习',
                  '按薄弱点组卷，错题可以直接收进错题本',
                  Icons.quiz_outlined,
                  () => widget.onNavigate(ExercitareSection.practice),
                ),
              ],
            );
            if (!showTutor) {
              return Column(
                children: [tasks, const SizedBox(height: 12), _tutorCard()],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: tasks),
                const SizedBox(width: 14),
                SizedBox(width: 250, child: _tutorCard()),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildMastery(_HomeData data) {
    final overview = data.stats.overview;
    final percent = (overview.masteryRate * 100).round();
    return _chartCard(
      title: '错题掌握',
      subtitle:
          '共 ${overview.totalMistakes} 道 · 已掌握 ${overview.masteredCount} 道',
      action: IconButton(
        tooltip: '查看学习报告',
        onPressed: () => widget.onNavigate(ExercitareSection.stats),
        icon: const Icon(Icons.bar_chart_rounded, size: 20),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 112,
            height: 112,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 100,
                  height: 100,
                  child: CircularProgressIndicator(
                    value: overview.masteryRate.clamp(0, 1),
                    strokeWidth: 10,
                    strokeCap: StrokeCap.round,
                    backgroundColor: ExercitareColors.blueSoft,
                    color: ExercitareColors.blue,
                  ),
                ),
                Text(
                  '$percent%',
                  style: const TextStyle(
                    fontSize: 25,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('掌握率', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 6),
                const Text(
                  '每一次复习，都让知识更牢固。',
                  style: TextStyle(color: ExercitareColors.sub, height: 1.5),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeek(_HomeData data) {
    final points = data.stats.trend.length > 7
        ? data.stats.trend.sublist(data.stats.trend.length - 7)
        : data.stats.trend;
    final maxValue = points.fold<int>(1, (max, point) {
      final value = point.reviewed + point.newMistakes + point.mastered;
      return value > max ? value : max;
    });
    return _chartCard(
      title: '本周学习',
      subtitle: '复习、录入与掌握动态',
      action: const ExercitareChip('近 7 天'),
      child: SizedBox(
        height: 116,
        child: points.isEmpty
            ? const Center(
                child: Text(
                  '还没有学习记录',
                  style: TextStyle(color: ExercitareColors.sub),
                ),
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  for (var i = 0; i < points.length; i++)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Expanded(
                              child: Align(
                                alignment: Alignment.bottomCenter,
                                child: Container(
                                  width: 18,
                                  height:
                                      12 +
                                      70 *
                                          (points[i].reviewed +
                                              points[i].newMistakes +
                                              points[i].mastered) /
                                          maxValue,
                                  decoration: BoxDecoration(
                                    color: i == points.length - 1
                                        ? ExercitareColors.blue
                                        : ExercitareColors.cyan,
                                    borderRadius: BorderRadius.circular(9),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              _weekday(points[i].date),
                              style: const TextStyle(
                                fontSize: 10,
                                color: ExercitareColors.sub,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }

  String _weekday(String value) {
    final date = DateTime.tryParse(value);
    if (date == null) {
      return value.length >= 5 ? value.substring(value.length - 5) : value;
    }
    return '周${'一二三四五六日'[date.weekday - 1]}';
  }

  Widget _chartCard({
    required String title,
    required String subtitle,
    required Widget action,
    required Widget child,
  }) {
    return Card(
      color: const Color(0xFFF8F9FB),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            SizedBox(height: 132, child: Center(child: child)),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(18),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          subtitle,
                          style: const TextStyle(
                            color: ExercitareColors.sub,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  action,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _metricCard(_Metric metric) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: metric.color.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(metric.icon, size: 20, color: metric.color),
            ),
            const SizedBox(width: 12),
            Text(
              metric.value,
              style: const TextStyle(fontSize: 25, fontWeight: FontWeight.w600),
            ),
            const SizedBox(width: 4),
            Text(
              metric.unit,
              style: const TextStyle(color: ExercitareColors.sub),
            ),
            const Spacer(),
            Flexible(
              child: Text(
                metric.label,
                style: const TextStyle(
                  color: ExercitareColors.sub,
                  fontSize: 12,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _taskRow(
    String title,
    String subtitle,
    IconData icon,
    VoidCallback onTap, {
    bool highlighted = false,
  }) {
    return Material(
      color: highlighted ? const Color(0xFFD3E5FC) : const Color(0xFFF8F9FB),
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
          child: Row(
            children: [
              Icon(icon, size: 20, color: ExercitareColors.blueDark),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        color: ExercitareColors.sub,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.arrow_forward, size: 18),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tutorCard() {
    return Container(
      height: 226,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF1E8BFF), Color(0xFF1667E8), Color(0xFF2AA9F5)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(26),
      ),
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(26),
              child: Transform.translate(
                offset: const Offset(40, 70),
                child: const CustomPaint(painter: ExercitareCurves()),
              ),
            ),
          ),
          _tutorCardContent(),
        ],
      ),
    );
  }

  Widget _tutorCardContent() {
    return Padding(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'AI 导师',
            style: TextStyle(
              color: Colors.white,
              fontSize: 11,
              letterSpacing: 1.5,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            '卡在哪一步？\n问问导师',
            style: TextStyle(
              color: Colors.white,
              fontSize: 23,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            '依据你的教材、笔记和错题来回答',
            style: TextStyle(color: Colors.white70, fontSize: 11),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.only(
              left: 14,
              right: 4,
              top: 3,
              bottom: 3,
            ),
            decoration: const BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.all(Radius.circular(24)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _question,
                    decoration: const InputDecoration(
                      hintText: '例如：为什么顶点在右边？',
                      border: InputBorder.none,
                      enabledBorder: InputBorder.none,
                      focusedBorder: InputBorder.none,
                      filled: false,
                      isDense: true,
                      contentPadding: EdgeInsets.zero,
                    ),
                    style: const TextStyle(fontSize: 12),
                    onSubmitted: _ask,
                  ),
                ),
                IconButton.filled(
                  key: const ValueKey('homeAskTutorButton'),
                  tooltip: '向 AI 导师提问',
                  onPressed: () => _ask(_question.text),
                  style: IconButton.styleFrom(
                    backgroundColor: ExercitareColors.navy,
                  ),
                  icon: const Icon(Icons.arrow_upward, size: 18),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _ask(String value) {
    final question = value.trim();
    if (question.isEmpty) {
      widget.onNavigate(ExercitareSection.tutor);
      return;
    }
    _question.clear();
    widget.onAskTutor(question);
  }

  Widget _buildProfile(_HomeData data) {
    final user = AppScope.repositoryOf(context).currentUser;
    final name = user?.nickname.trim().isNotEmpty == true
        ? user!.nickname
        : '同学';
    final weak = data.stats.weakness.take(3).toList();
    final now = DateTime.now();
    final blocks = <_AgendaBlock>[
      _AgendaBlock(
        data.queue.isEmpty ? '今日复习已完成' : '复习今日错题',
        data.queue.isEmpty ? '队列已清空' : '${data.queue.length} 道到期',
        const Color(0xFFFDEAA9),
        const Color(0xFFF5B83D),
        ExercitareSection.review,
      ),
      if (weak.isNotEmpty)
        _AgendaBlock(
          '专项练习 · ${weak.first.kp.name}',
          '${weak.first.unmasteredCount} 道未掌握，最薄弱',
          ExercitareColors.blueSoft,
          ExercitareColors.blue,
          ExercitareSection.practice,
        ),
      _AgendaBlock(
        '错题巩固',
        '${data.mistakes.length} 道错题可回看',
        ExercitareColors.greenSoft,
        ExercitareColors.green,
        ExercitareSection.mistakes,
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(16, 22, 16, 18),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(30),
          ),
          child: Column(
            children: [
              Container(
                width: 92,
                height: 92,
                padding: const EdgeInsets.all(5),
                decoration: const BoxDecoration(
                  color: Color(0xFFF3F5F9),
                  shape: BoxShape.circle,
                ),
                child: Container(
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: LinearGradient(
                      colors: [ExercitareColors.cyan, ExercitareColors.blue],
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                    ),
                  ),
                  child: Text(
                    name.characters.first.toUpperCase(),
                    style: const TextStyle(
                      fontSize: 38,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                name,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                user == null || user.grade == 0
                    ? '个人学习档案'
                    : '${user.grade} 年级 · 个人学习档案',
                style: const TextStyle(
                  color: ExercitareColors.sub,
                  fontSize: 12.5,
                ),
              ),
              const SizedBox(height: 16),
              if (weak.isEmpty)
                const Text(
                  '完成练习后，这里会显示需要巩固的知识点',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: ExercitareColors.sub, fontSize: 12),
                )
              else
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final item in weak) Expanded(child: _weakRing(item)),
                  ],
                ),
            ],
          ),
        ),
        const SizedBox(height: 22),
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    '今日安排',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                  ),
                  Text(
                    '${now.month}月${now.day}日 · 周${'一二三四五六日'[now.weekday - 1]}',
                    style: const TextStyle(
                      color: ExercitareColors.sub,
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
            ExercitareCircleButton(
              icon: Icons.calendar_month_outlined,
              tooltip: '打开学习计划',
              size: 38,
              onPressed: () => widget.onNavigate(ExercitareSection.plan),
            ),
          ],
        ),
        const SizedBox(height: 12),
        for (final block in blocks) ...[
          _agendaRow(block),
          const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _weakRing(WeaknessItem item) {
    final total = item.mistakeCount == 0 ? 1 : item.mistakeCount;
    final value = ((total - item.unmasteredCount) / total).clamp(0.0, 1.0);
    final color = value >= 0.8
        ? ExercitareColors.green
        : value >= 0.5
        ? const Color(0xFFF5B83D)
        : ExercitareColors.blue;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: () => Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => KnowledgePointDetailPage(pointId: item.kp.id),
        ),
      ),
      child: Column(
        children: [
          SizedBox(
            width: 58,
            height: 58,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 58,
                  height: 58,
                  child: CircularProgressIndicator(
                    value: value,
                    strokeWidth: 4.5,
                    strokeCap: StrokeCap.round,
                    backgroundColor: const Color(0xFFEEF0F4),
                    color: color,
                  ),
                ),
                Text(
                  '${(value * 100).round()}%',
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.kp.name,
            maxLines: 2,
            textAlign: TextAlign.center,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
          ),
          Text(
            '未掌握 ${item.unmasteredCount}',
            style: const TextStyle(fontSize: 11, color: ExercitareColors.sub),
          ),
        ],
      ),
    );
  }

  Widget _agendaRow(_AgendaBlock block) {
    return Material(
      color: block.background,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => widget.onNavigate(block.target),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            children: [
              Container(
                width: 3,
                height: 30,
                decoration: BoxDecoration(
                  color: block.accent,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      block.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      block.subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: ExercitareColors.sub,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AgendaBlock {
  const _AgendaBlock(
    this.title,
    this.subtitle,
    this.background,
    this.accent,
    this.target,
  );

  final String title;
  final String subtitle;
  final Color background;
  final Color accent;
  final ExercitareSection target;
}

class _Metric {
  const _Metric(this.label, this.value, this.unit, this.color, this.icon);

  final String label;
  final String value;
  final String unit;
  final Color color;
  final IconData icon;
}
