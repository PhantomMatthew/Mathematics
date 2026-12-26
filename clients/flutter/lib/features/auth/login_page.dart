import 'package:flutter/material.dart';
import 'learner_login_page.dart';
import 'package:flutter/services.dart';
import 'package:exercitare/data/api/api_models.dart';
import 'package:exercitare/shared/app_controller.dart';
import 'package:exercitare/shared/error_message.dart';
import 'package:exercitare/features/exercitare/exercitare_theme.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _formKey = GlobalKey<FormState>();
  final _phoneFieldKey = GlobalKey<FormFieldState<String>>();
  final _phoneController = TextEditingController();
  final _codeController = TextEditingController();

  bool _sendingCode = false;
  bool _submitting = false;
  String? _errorText;

  @override
  void dispose() {
    _phoneController.dispose();
    _codeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bootstrapError = AppScope.controllerOf(context).bootstrapError;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const ExercitareLogo(size: 72),
                    const SizedBox(height: 16),
                    Text(
                      'Exercitare',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.headlineMedium
                          ?.copyWith(
                            color: ExercitareColors.blueDark,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 2,
                          ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Exercitare · 个人学习空间',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        color: ExercitareColors.sub,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '登录后同步错题与复习进度',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 32),
                    TextButton(
                      onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute<void>(
                          builder: (_) => const LearnerLoginPage(),
                        ),
                      ),
                      child: const Text('独立学习账号登录 / 接收托管档案'),
                    ),
                    TextFormField(
                      key: _phoneFieldKey,
                      controller: _phoneController,
                      keyboardType: TextInputType.phone,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(11),
                      ],
                      decoration: const InputDecoration(
                        labelText: '手机号',
                        hintText: '请输入 11 位手机号',
                        prefixIcon: Icon(Icons.phone_iphone),
                      ),
                      validator: _validatePhone,
                    ),
                    const SizedBox(height: 16),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextFormField(
                            key: const ValueKey('loginCodeField'),
                            controller: _codeController,
                            keyboardType: TextInputType.number,
                            inputFormatters: [
                              FilteringTextInputFormatter.digitsOnly,
                              LengthLimitingTextInputFormatter(6),
                            ],
                            decoration: const InputDecoration(
                              labelText: '验证码',
                              hintText: '6 位验证码',
                              prefixIcon: Icon(Icons.pin_outlined),
                            ),
                            validator: _validateCode,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: FilledButton.tonal(
                            key: const ValueKey('sendCodeButton'),
                            onPressed: _sendingCode || _submitting
                                ? null
                                : _sendCode,
                            child: _sendingCode
                                ? const SizedBox(
                                    width: 20,
                                    height: 20,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Text('发送验证码'),
                          ),
                        ),
                      ],
                    ),
                    if (_errorText != null || bootstrapError != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        _errorText ?? '会话恢复失败，请重新登录',
                        key: const ValueKey('loginError'),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 24),
                    FilledButton(
                      key: const ValueKey('loginButton'),
                      onPressed: _submitting ? null : _login,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: _submitting
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text('登录'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _sendCode() async {
    if (!(_phoneFieldKey.currentState?.validate() ?? false)) {
      return;
    }
    setState(() {
      _sendingCode = true;
      _errorText = null;
    });
    try {
      await AppScope.repositoryOf(
        context,
      ).requestSmsCode(_phoneController.text.trim());
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('验证码已发送')));
    } catch (error) {
      if (mounted) {
        setState(() => _errorText = friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _sendingCode = false);
      }
    }
  }

  Future<void> _login() async {
    if (!(_formKey.currentState?.validate() ?? false)) {
      return;
    }
    await _performLogin(confirmRestore: false);
  }

  Future<void> _performLogin({required bool confirmRestore}) async {
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    try {
      await AppScope.repositoryOf(context).login(
        _phoneController.text.trim(),
        _codeController.text.trim(),
        confirmRestore: confirmRestore,
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      if (!confirmRestore && _isAccountCooling(error)) {
        final confirmed = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('恢复账号数据？'),
            content: const Text('该账号处于冷却期。确认后将恢复账号及云端数据。'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                key: const ValueKey('confirmRestoreButton'),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('确认恢复'),
              ),
            ],
          ),
        );
        if (!mounted) {
          return;
        }
        if (confirmed == true) {
          await _performLogin(confirmRestore: true);
          return;
        }
      } else {
        setState(() => _errorText = friendlyErrorMessage(error));
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  static bool _isAccountCooling(Object error) {
    return error is ApiHttpException &&
        error.statusCode == 409 &&
        error.code == 'ACCOUNT_COOLING';
  }

  static String? _validatePhone(String? value) {
    final phone = value?.trim() ?? '';
    if (!RegExp(r'^1\d{10}$').hasMatch(phone)) {
      return '请输入正确的 11 位手机号';
    }
    return null;
  }

  static String? _validateCode(String? value) {
    if (!RegExp(r'^\d{6}$').hasMatch(value?.trim() ?? '')) {
      return '请输入 6 位数字验证码';
    }
    return null;
  }
}
