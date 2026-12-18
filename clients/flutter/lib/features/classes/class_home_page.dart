import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/catalog.dart';
import 'package:math_mistakes/core/models/org.dart';
import 'package:math_mistakes/data/repository/org_repository.dart';
import 'package:math_mistakes/features/classes/async_section.dart';
import 'package:math_mistakes/features/classes/class_detail_page.dart';
import 'package:math_mistakes/features/classes/join_class_page.dart';
import 'package:math_mistakes/features/classes/my_assignments_page.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';

class ClassHomePage extends StatefulWidget {
  const ClassHomePage({super.key, this.embedded = false});

  final bool embedded;

  @override
  State<ClassHomePage> createState() => _ClassHomePageState();
}

class _ClassHomePageState extends State<ClassHomePage> {
  int _revision = 0;

  void _refresh() => setState(() => _revision++);

  Future<void> _push(Widget page) async {
    await Navigator.of(
      context,
    ).push<void>(MaterialPageRoute(builder: (_) => page));
    if (mounted) {
      _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final org = AppScope.repositoryOf(context).org;
    return Scaffold(
      appBar: widget.embedded ? null : AppBar(title: const Text('班级')),
      body: AsyncSection<ClassHome>(
        key: ValueKey('classHome_$_revision'),
        load: org.loadHome,
        builder: (context, home, reload) => RefreshIndicator(
          onRefresh: reload,
          child: ListView(
            padding: const EdgeInsets.all(12),
            children: [
              Card(
                child: Column(
                  children: [
                    ListTile(
                      key: const ValueKey('joinClassTile'),
                      leading: const Icon(Icons.group_add_outlined),
                      title: const Text('加入班级'),
                      subtitle: const Text('输入老师提供的邀请码'),
                      onTap: () => _push(const JoinClassPage()),
                    ),
                    ListTile(
                      key: const ValueKey('myAssignmentsTile'),
                      leading: const Icon(Icons.assignment_outlined),
                      title: const Text('我的作业'),
                      onTap: () => _push(const MyAssignmentsPage()),
                    ),
                  ],
                ),
              ),
              if (home.isTeacherOrAdmin || home.classes.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: const ValueKey('createOrgButton'),
                        onPressed: () => _createOrg(),
                        icon: const Icon(Icons.apartment_outlined),
                        label: const Text('创建机构'),
                      ),
                      if (home.manageableOrgs.isNotEmpty)
                        OutlinedButton.icon(
                          key: const ValueKey('createClassButton'),
                          onPressed: () => _createClass(home.manageableOrgs),
                          icon: const Icon(Icons.add),
                          label: const Text('创建班级'),
                        ),
                    ],
                  ),
                ),
              for (final org in home.orgs.where((org) => org.archived))
                ListTile(
                  key: ValueKey('archivedOrg_${org.id}'),
                  dense: true,
                  leading: const Icon(Icons.inventory_2_outlined),
                  title: Text(org.name),
                  trailing: const Chip(label: Text('已归档')),
                ),
              const SizedBox(height: 8),
              Text('我的班级', style: Theme.of(context).textTheme.titleSmall),
              if (home.classes.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('还没有加入任何班级', key: ValueKey('noClassesText')),
                ),
              for (final item in home.classes)
                Card(
                  key: ValueKey('classTile_${item.id}'),
                  child: ListTile(
                    leading: const Icon(Icons.groups_outlined),
                    title: Text(item.name),
                    subtitle: Text(
                      '${item.orgName.isEmpty ? '' : '${item.orgName} · '}'
                      '${OrgRole.label(item.myRole)} · ${item.studentCount} 名学生',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => _push(
                      ClassDetailPage(
                        schoolClass: item,
                        orgArchived: home.isOrgArchived(item.orgId),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _createOrg() async {
    final name = TextEditingController();
    var type = 'SCHOOL';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('创建机构'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('orgNameField'),
                controller: name,
                decoration: const InputDecoration(labelText: '机构名称'),
              ),
              DropdownButtonFormField<String>(
                initialValue: type,
                decoration: const InputDecoration(labelText: '类型'),
                items: const [
                  DropdownMenuItem(value: 'SCHOOL', child: Text('学校')),
                  DropdownMenuItem(value: 'INSTITUTION', child: Text('培训机构')),
                ],
                onChanged: (value) => setLocal(() => type = value ?? type),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('orgSubmitButton'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('创建'),
            ),
          ],
        ),
      ),
    );
    final value = name.text.trim();
    name.dispose();
    if (ok != true || value.isEmpty || !mounted) {
      return;
    }
    try {
      await AppScope.repositoryOf(
        context,
      ).org.api.createOrg(value, orgType: type);
      _refresh();
    } catch (error) {
      if (mounted) {
        showMessage(context, friendlyErrorMessage(error));
      }
    }
  }

  Future<void> _createClass(List<Org> orgs) async {
    final repository = AppScope.repositoryOf(context);
    List<Subject> subjects = const [];
    try {
      subjects = (await repository.fetchCatalog()).subjects;
    } catch (_) {}
    if (!mounted) {
      return;
    }
    final name = TextEditingController();
    final grade = TextEditingController();
    var orgId = orgs.first.id;
    int? subjectId;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocal) => AlertDialog(
          title: const Text('创建班级'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<String>(
                  key: const ValueKey('classOrgField'),
                  initialValue: orgId,
                  decoration: const InputDecoration(labelText: '所属机构'),
                  items: [
                    for (final org in orgs)
                      DropdownMenuItem(value: org.id, child: Text(org.name)),
                  ],
                  onChanged: (value) => setLocal(() => orgId = value ?? orgId),
                ),
                TextField(
                  key: const ValueKey('classNameField'),
                  controller: name,
                  decoration: const InputDecoration(labelText: '班级名称'),
                ),
                TextField(
                  controller: grade,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: '年级（可选）'),
                ),
                DropdownButtonFormField<int?>(
                  initialValue: subjectId,
                  decoration: const InputDecoration(labelText: '科目（可选）'),
                  items: [
                    const DropdownMenuItem<int?>(
                      value: null,
                      child: Text('不限'),
                    ),
                    for (final subject in subjects)
                      DropdownMenuItem<int?>(
                        value: subject.id,
                        child: Text(subject.name),
                      ),
                  ],
                  onChanged: (value) => setLocal(() => subjectId = value),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('classSubmitButton'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('创建'),
            ),
          ],
        ),
      ),
    );
    final value = name.text.trim();
    final gradeValue = int.tryParse(grade.text.trim());
    name.dispose();
    grade.dispose();
    if (ok != true || value.isEmpty || !mounted) {
      return;
    }
    try {
      await repository.org.api.createClass(
        orgId,
        name: value,
        grade: gradeValue,
        subjectId: subjectId,
      );
      _refresh();
    } catch (error) {
      if (mounted) {
        showMessage(context, friendlyErrorMessage(error));
      }
    }
  }
}
