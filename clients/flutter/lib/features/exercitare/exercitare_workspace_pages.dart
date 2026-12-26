import 'package:flutter/material.dart';
import 'package:exercitare/data/repository/app_repository.dart';
import 'package:exercitare/features/classes/class_home_page.dart';
import 'package:exercitare/features/family/family_workspace.dart';
import 'package:exercitare/features/notebook/assisted_learning_page.dart';
import 'package:exercitare/features/notebook/learning_page.dart';
import 'package:exercitare/features/notebook/learning_store.dart';
import 'package:exercitare/features/settings/notification_preferences_page.dart';
import 'package:exercitare/shared/app_controller.dart';
import 'package:exercitare/shared/error_message.dart';
import 'exercitare_section.dart';
import 'exercitare_theme.dart';

class ExercitarePlanPage extends StatefulWidget {
  const ExercitarePlanPage({super.key});

  @override
  State<ExercitarePlanPage> createState() => _ExercitarePlanPageState();
}

class _ExercitarePlanPageState extends State<ExercitarePlanPage> {
  String? _scope;
  LearningStore? _store;
  Object? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context);
    final scope = repository.notebookScope;
    if (scope != _scope) {
      _scope = scope;
      _open(repository, scope);
    }
  }

  Future<void> _open(AppRepository repository, String? scope) async {
    setState(() {
      _store = null;
      _error = null;
    });
    if (scope == null) return;
    try {
      final store = await LearningStore.open(scope);
      if (!mounted || repository.notebookScope != scope) return;
      setState(() => _store = store);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    final scope = _scope;
    if (_error != null) {
      return Center(child: Text(friendlyErrorMessage(_error!)));
    }
    if (store == null || scope == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final repository = AppScope.repositoryOf(context);
    return LearningPage(
      key: ValueKey('exercitarePlan_$scope'),
      store: store,
      initialTab: 'daily',
      embedded: true,
      send: (path, {method = 'GET', body}) => repository.notebookRequest(
        path,
        method: method,
        body: body,
        expectedScope: scope,
      ),
      sameAccount: () async => mounted && repository.notebookScope == scope,
      uploadImage: (bytes, extension) =>
          repository.uploadLearningImage(bytes, extension, scope),
    );
  }
}

class ExercitareTutorPage extends StatefulWidget {
  const ExercitareTutorPage({super.key, this.initialPrompt});

  final String? initialPrompt;

  @override
  State<ExercitareTutorPage> createState() => _ExercitareTutorPageState();
}

class _ExercitareTutorPageState extends State<ExercitareTutorPage> {
  String? _scope;
  LearningStore? _store;
  Object? _error;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final repository = AppScope.repositoryOf(context);
    final scope = repository.notebookScope;
    if (scope != _scope) {
      _scope = scope;
      _open(repository, scope);
    }
  }

  Future<void> _open(AppRepository repository, String? scope) async {
    setState(() {
      _store = null;
      _error = null;
    });
    if (scope == null) return;
    try {
      final store = await LearningStore.open(scope);
      if (!mounted || repository.notebookScope != scope) return;
      setState(() => _store = store);
    } catch (error) {
      if (mounted) setState(() => _error = error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    final scope = _scope;
    if (_error != null) {
      return Center(child: Text(friendlyErrorMessage(_error!)));
    }
    if (scope != null && store == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final repository = AppScope.repositoryOf(context);
    return AssistedLearningPage(
      key: ValueKey('exercitareTutor_${scope ?? ''}_${widget.initialPrompt}'),
      embedded: true,
      initialPrompt: widget.initialPrompt,
      store: store,
      send: (path, {method = 'GET', body}) => repository.notebookRequest(
        path,
        method: method,
        body: body,
        expectedScope: scope,
      ),
      sameAccount: () async => mounted && repository.notebookScope == scope,
      loadImage: scope == null
          ? null
          : (reference) => repository.notebookImage(reference, scope),
    );
  }
}

class ExercitareGroupsPage extends StatelessWidget {
  const ExercitareGroupsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Column(
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            child: Material(
              color: Colors.white,
              borderRadius: BorderRadius.all(Radius.circular(18)),
              child: TabBar(
                tabs: [
                  Tab(icon: Icon(Icons.groups_outlined), text: '班级与作业'),
                  Tab(icon: Icon(Icons.family_restroom), text: '家庭与家长'),
                ],
              ),
            ),
          ),
          Expanded(
            child: TabBarView(
              children: [
                ClassHomePage(embedded: true),
                FamilyWorkspace(embedded: true),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class ExercitareModelsPage extends StatelessWidget {
  const ExercitareModelsPage({super.key, required this.onNavigate});

  final ValueChanged<ExercitareSection> onNavigate;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(22, 12, 22, 32),
      children: [
        Container(
          padding: const EdgeInsets.all(24),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [ExercitareColors.navy, Color(0xFF28478F)],
            ),
            borderRadius: BorderRadius.circular(26),
          ),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.shield_outlined, color: Colors.white, size: 32),
              SizedBox(height: 16),
              Text(
                '你的学习资料，由你决定是否发送',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                ),
              ),
              SizedBox(height: 8),
              Text(
                'AI 引导默认关闭。每轮对话都先展示完整外发内容，只有本人确认后才会请求模型服务。',
                style: TextStyle(color: Colors.white70, height: 1.6),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth >= 720
                ? (constraints.maxWidth - 32) / 3
                : constraints.maxWidth;
            return Wrap(
              spacing: 16,
              runSpacing: 16,
              children: [
                SizedBox(
                  width: width,
                  child: _policyCard(
                    Icons.auto_awesome_outlined,
                    '引导对话',
                    '只发送当前明确选择的题目、过程与材料；支持引用、不确定性和答案显式揭示。',
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _policyCard(
                    Icons.fact_check_outlined,
                    '分步评估',
                    'AI 评分只是暂定反馈，由本人按量规复核，不改变掌握度。',
                  ),
                ),
                SizedBox(
                  width: width,
                  child: _policyCard(
                    Icons.schedule_outlined,
                    '保留边界',
                    '对话最多 20 轮并遵循服务端保留期限；敏感编辑内容不会写入本机草稿。',
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('使用入口', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                const Text(
                  '模型服务由当前后端环境统一提供。可用模型、配额与调用结果以服务端响应为准。',
                  style: TextStyle(color: ExercitareColors.sub, height: 1.5),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  children: [
                    FilledButton.icon(
                      onPressed: () => onNavigate(ExercitareSection.tutor),
                      icon: const Icon(Icons.auto_awesome_outlined),
                      label: const Text('打开 AI 导师'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).push<void>(
                        MaterialPageRoute(
                          builder: (_) => const NotificationPreferencesPage(),
                        ),
                      ),
                      icon: const Icon(Icons.notifications_outlined),
                      label: const Text('通知与免打扰'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _policyCard(IconData icon, String title, String body) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: ExercitareColors.blue),
            const SizedBox(height: 14),
            Text(
              title,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Text(
              body,
              style: const TextStyle(color: ExercitareColors.sub, height: 1.55),
            ),
          ],
        ),
      ),
    );
  }
}
