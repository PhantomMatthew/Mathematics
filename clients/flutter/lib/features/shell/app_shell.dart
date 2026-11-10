import 'package:flutter/material.dart';
import 'package:math_mistakes/features/competition/competition_page.dart';
import 'package:math_mistakes/features/export/export_page.dart';
import 'package:math_mistakes/features/knowledge/knowledge_page.dart';
import 'package:math_mistakes/features/mistakes/mistakes_page.dart';
import 'package:math_mistakes/features/practice/practice_home_page.dart';
import 'package:math_mistakes/features/review/review_page.dart';
import 'package:math_mistakes/features/settings/settings_page.dart';
import 'package:math_mistakes/features/stats/stats_page.dart';

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  static const double _wideLayoutBreakpoint = 720;

  int _selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    const pages = [
      MistakesPage(),
      ReviewPage(),
      PracticeHomePage(),
      CompetitionPage(),
      KnowledgePage(),
      StatsPage(),
      ExportPage(),
      SettingsPage(),
    ];
    const destinations = [
      (Icons.error_outline, Icons.error, '错题'),
      (Icons.today_outlined, Icons.today, '今日复习'),
      (Icons.quiz_outlined, Icons.quiz, '练习'),
      (Icons.emoji_events_outlined, Icons.emoji_events, '竞赛'),
      (Icons.account_tree_outlined, Icons.account_tree, '知识'),
      (Icons.insights_outlined, Icons.insights, '统计'),
      (Icons.picture_as_pdf_outlined, Icons.picture_as_pdf, '导出'),
      (Icons.settings_outlined, Icons.settings, '设置'),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= _wideLayoutBreakpoint;
        final pageStack = IndexedStack(index: _selectedIndex, children: pages);
        if (wide) {
          return Scaffold(
            body: SafeArea(
              child: Row(
                children: [
                  NavigationRail(
                    selectedIndex: _selectedIndex,
                    onDestinationSelected: _selectPage,
                    labelType: NavigationRailLabelType.all,
                    destinations: [
                      for (final destination in destinations)
                        NavigationRailDestination(
                          icon: Icon(destination.$1),
                          selectedIcon: Icon(destination.$2),
                          label: Text(destination.$3),
                        ),
                    ],
                  ),
                  const VerticalDivider(width: 1),
                  Expanded(child: pageStack),
                ],
              ),
            ),
          );
        }
        return Scaffold(
          body: pageStack,
          bottomNavigationBar: NavigationBar(
            selectedIndex: _selectedIndex,
            onDestinationSelected: _selectPage,
            destinations: [
              for (final destination in destinations)
                NavigationDestination(
                  icon: Icon(destination.$1),
                  selectedIcon: Icon(destination.$2),
                  label: destination.$3,
                ),
            ],
          ),
        );
      },
    );
  }

  void _selectPage(int index) {
    setState(() => _selectedIndex = index);
  }
}
