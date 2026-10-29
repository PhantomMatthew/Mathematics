import 'package:flutter/material.dart';
import 'package:math_mistakes/core/models/auth.dart';
import 'package:math_mistakes/features/capture/image_capture_service.dart';
import 'package:math_mistakes/shared/app_controller.dart';
import 'package:math_mistakes/shared/error_message.dart';
import 'package:math_mistakes/shared/user_avatar.dart';

String? validateNickname(String? value) {
  final text = value?.trim() ?? '';
  if (text.isEmpty) return '请输入昵称';
  if (text.runes.length > 50) return '昵称不能超过 50 个字符';
  return null;
}

String? validateGrade(String? value) {
  final grade = int.tryParse(value?.trim() ?? '');
  if (grade == null || grade < 1 || grade > 12) return '年级须为 1–12 的整数';
  return null;
}

class ProfilePage extends StatefulWidget {
  const ProfilePage({super.key});

  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  final _formKey = GlobalKey<FormState>();
  final _nickname = TextEditingController();
  final _grade = TextEditingController();
  bool _loading = true;
  bool _saving = false;
  bool _started = false;
  String? _errorText;
  User? _user;
  double? _avatarProgress;
  String? _avatarError;
  bool _avatarRefreshed = false;

  bool get _avatarBusy => _avatarProgress != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  @override
  void dispose() {
    _nickname.dispose();
    _grade.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final repository = AppScope.repositoryOf(context);
    try {
      final user = await repository.loadProfile();
      if (!mounted) return;
      _user = user;
      _nickname.text = user.nickname;
      _grade.text = user.grade > 0 ? '${user.grade}' : '';
    } catch (error) {
      if (mounted) setState(() => _errorText = friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _errorText = null;
    });
    try {
      await AppScope.repositoryOf(context).saveProfile(
        nickname: _nickname.text.trim(),
        grade: int.parse(_grade.text.trim()),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('资料已保存')));
    } catch (error) {
      if (mounted) setState(() => _errorText = friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickAvatar() async {
    final service = AppScope.imageCaptureServiceOf(context);
    final sources = ImageCaptureSource.values
        .where(service.supportedSources.contains)
        .toList();
    if (sources.isEmpty) {
      setState(() => _avatarError = '当前平台不支持选择图片');
      return;
    }
    final source = sources.length == 1
        ? sources.single
        : await showModalBottomSheet<ImageCaptureSource>(
            context: context,
            builder: (context) => SafeArea(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final source in sources)
                    ListTile(
                      key: ValueKey('avatarSource_${source.name}'),
                      leading: Icon(switch (source) {
                        ImageCaptureSource.camera => Icons.photo_camera,
                        ImageCaptureSource.gallery => Icons.photo_library,
                        ImageCaptureSource.file => Icons.folder_open,
                      }),
                      title: Text(switch (source) {
                        ImageCaptureSource.camera => '拍照',
                        ImageCaptureSource.gallery => '从相册选择',
                        ImageCaptureSource.file => '选择图片文件',
                      }),
                      onTap: () => Navigator.of(context).pop(source),
                    ),
                ],
              ),
            ),
          );
    if (source == null || !mounted) return;
    final repository = AppScope.repositoryOf(context);
    setState(() {
      _avatarProgress = 0;
      _avatarError = null;
    });
    try {
      final image = await service.capture(source);
      if (image == null) {
        if (mounted) setState(() => _avatarProgress = null);
        return;
      }
      final user = await repository.uploadAvatar(
        image,
        onProgress: (fraction) {
          if (mounted) setState(() => _avatarProgress = fraction);
        },
      );
      if (!mounted) return;
      setState(() => _user = user);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('头像已更新')));
    } catch (error) {
      if (mounted) setState(() => _avatarError = friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _avatarProgress = null);
    }
  }

  Future<void> _removeAvatar() async {
    final repository = AppScope.repositoryOf(context);
    setState(() {
      _avatarProgress = 0;
      _avatarError = null;
    });
    try {
      final user = await repository.clearAvatar();
      if (mounted) setState(() => _user = user);
    } catch (error) {
      if (mounted) setState(() => _avatarError = friendlyErrorMessage(error));
    } finally {
      if (mounted) setState(() => _avatarProgress = null);
    }
  }

  /// The avatar URL is a 1-hour pre-signed link; re-fetch the profile once.
  Future<void> _refreshExpiredAvatar() async {
    if (_avatarRefreshed) return;
    _avatarRefreshed = true;
    try {
      final user = await AppScope.repositoryOf(context).loadProfile();
      if (mounted) setState(() => _user = user);
    } catch (_) {}
  }

  Widget _avatarSection() {
    final user = _user;
    final progress = _avatarProgress;
    return Column(
      children: [
        UserAvatar(
          key: const ValueKey('profileAvatar'),
          url: user?.avatarUrl ?? '',
          radius: 44,
          onLoadError: _refreshExpiredAvatar,
        ),
        const SizedBox(height: 8),
        if (progress != null)
          Semantics(
            label: '头像上传进度',
            child: LinearProgressIndicator(
              key: const ValueKey('profileAvatarProgress'),
              value: progress > 0 ? progress : null,
            ),
          ),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: [
            OutlinedButton.icon(
              key: const ValueKey('profileAvatarPickButton'),
              onPressed: _avatarBusy ? null : _pickAvatar,
              icon: const Icon(Icons.add_a_photo_outlined),
              label: Text(
                (user?.avatarKey.isNotEmpty ?? false) ||
                        (user?.avatarUrl.isNotEmpty ?? false)
                    ? '更换头像'
                    : '选择头像',
              ),
            ),
            if ((user?.avatarKey.isNotEmpty ?? false) ||
                (user?.avatarUrl.isNotEmpty ?? false))
              TextButton(
                key: const ValueKey('profileAvatarRemoveButton'),
                onPressed: _avatarBusy ? null : _removeAvatar,
                child: const Text('移除头像'),
              ),
          ],
        ),
        if (_avatarError != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _avatarError!,
              key: const ValueKey('profileAvatarError'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: 16),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('个人资料')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : Form(
              key: _formKey,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  _avatarSection(),
                  TextFormField(
                    key: const ValueKey('profileNicknameField'),
                    controller: _nickname,
                    decoration: const InputDecoration(labelText: '昵称'),
                    validator: validateNickname,
                  ),
                  const SizedBox(height: 12),
                  TextFormField(
                    key: const ValueKey('profileGradeField'),
                    controller: _grade,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: '年级（1–12）'),
                    validator: validateGrade,
                  ),
                  if (_errorText != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        _errorText!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                  FilledButton(
                    key: const ValueKey('profileSaveButton'),
                    onPressed: _saving ? null : _save,
                    child: Text(_saving ? '保存中…' : '保存'),
                  ),
                ],
              ),
            ),
    );
  }
}
