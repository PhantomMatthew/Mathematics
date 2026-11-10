import 'package:flutter/material.dart';
import 'package:math_mistakes/shared/app_controller.dart';

class ProtectedImage extends StatelessWidget {
  const ProtectedImage(this.reference, {super.key});

  final String reference;

  @override
  Widget build(BuildContext context) {
    final repository = AppScope.repositoryOf(context);
    final scope = repository.notebookScope;
    if (scope == null) return const Text('图片需要登录后加载');
    return FutureBuilder(
      future: repository.notebookImage(reference, scope),
      builder: (context, snapshot) {
        if (snapshot.hasError) return Text('图片加载失败：${snapshot.error}');
        if (!snapshot.hasData) {
          return const Padding(
            padding: EdgeInsets.all(16),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        return Image.memory(snapshot.data!, fit: BoxFit.contain);
      },
    );
  }
}
