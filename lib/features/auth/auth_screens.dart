import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/booking_repository.dart';
import '../../state/app_state.dart';

class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key});

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  bool _hidden = true;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<AppState>().signIn(_email.text.trim(), _password.text);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is AuthFailure
              ? error.message
              : 'Could not sign in. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _AuthPage(
    title: 'Sign in',
    children: [
      AutofillGroup(
        child: Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _emailField(
                _email,
                enabled: !_busy,
                action: TextInputAction.next,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _password,
                enabled: !_busy,
                obscureText: _hidden,
                autofillHints: const [AutofillHints.password],
                textInputAction: TextInputAction.done,
                onFieldSubmitted: (_) => _submit(),
                validator: (value) => value == null || value.isEmpty
                    ? 'Enter your password.'
                    : null,
                decoration: InputDecoration(
                  labelText: 'Password',
                  suffixIcon: IconButton(
                    tooltip: _hidden ? 'Show password' : 'Hide password',
                    onPressed: _busy
                        ? null
                        : () => setState(() => _hidden = !_hidden),
                    icon: Icon(
                      _hidden
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton(
          onPressed: _busy
              ? null
              : () => Navigator.of(context).push<void>(
                  PageRouteBuilder<void>(
                    transitionDuration: const Duration(milliseconds: 160),
                    reverseTransitionDuration: const Duration(
                      milliseconds: 160,
                    ),
                    pageBuilder: (_, _, _) =>
                        PasswordResetScreen(email: _email.text.trim()),
                    transitionsBuilder: (_, animation, _, child) =>
                        FadeTransition(opacity: animation, child: child),
                  ),
                ),
          child: const Text('Forgot password?'),
        ),
      ),
      const SizedBox(height: 8),
      if (_error case final message?) _AuthFeedback(message),
      FilledButton(
        onPressed: _busy ? null : _submit,
        child: Text(_busy ? 'Signing in…' : 'Sign in'),
      ),
    ],
  );
}

class PasswordResetScreen extends StatefulWidget {
  const PasswordResetScreen({
    super.key,
    required this.email,
    this.returnLabel = 'Back to sign in',
  });

  final String email;
  final String returnLabel;

  @override
  State<PasswordResetScreen> createState() => _ResetPasswordScreenState();
}

class _ResetPasswordScreenState extends State<PasswordResetScreen> {
  final _form = GlobalKey<FormState>();
  late final _email = TextEditingController(text: widget.email);
  bool _busy = false;
  bool _sent = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await context.read<AppState>().sendPasswordReset(_email.text.trim());
      if (mounted) setState(() => _sent = true);
    } catch (error) {
      if (mounted) {
        setState(
          () => _error = error is AuthFailure
              ? error.message
              : 'Could not send the reset email. Check your connection and try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => _AuthPage(
    title: _sent ? 'Check your email' : 'Reset password',
    subtitle: _sent ? null : 'Enter your account email to get a reset link.',
    children: [
      if (_sent)
        const Padding(
          padding: EdgeInsets.only(bottom: 16),
          child: Text(
            'If an account exists for that email, you’ll receive a link to reset your password.',
          ),
        )
      else ...[
        Form(
          key: _form,
          child: _emailField(
            _email,
            enabled: !_busy,
            action: TextInputAction.done,
            onSubmit: _submit,
          ),
        ),
        const SizedBox(height: 16),
        if (_error case final message?) _AuthFeedback(message),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: Text(_busy ? 'Sending…' : 'Send reset link'),
        ),
      ],
      const SizedBox(height: 8),
      TextButton(
        onPressed: _busy ? null : () => Navigator.of(context).pop(),
        child: Text(widget.returnLabel),
      ),
    ],
  );
}

class ProfileRecoveryScreen extends StatelessWidget {
  const ProfileRecoveryScreen({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final state = context.read<AppState>();
    return _AuthPage(
      title: 'Account setup needs attention',
      children: [
        _AuthFeedback(message),
        FilledButton(
          onPressed: state.restoreSession,
          child: const Text('Retry'),
        ),
        TextButton(onPressed: state.logout, child: const Text('Sign out')),
      ],
    );
  }
}

TextFormField _emailField(
  TextEditingController controller, {
  required bool enabled,
  required TextInputAction action,
  VoidCallback? onSubmit,
}) => TextFormField(
  controller: controller,
  enabled: enabled,
  keyboardType: TextInputType.emailAddress,
  autofillHints: const [AutofillHints.username, AutofillHints.email],
  autocorrect: false,
  textInputAction: action,
  onFieldSubmitted: onSubmit == null ? null : (_) => onSubmit(),
  decoration: const InputDecoration(labelText: 'Email address'),
  validator: (value) =>
      RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(value?.trim() ?? '')
      ? null
      : 'Enter a valid email address.',
);

class _AuthPage extends StatelessWidget {
  const _AuthPage({required this.title, this.subtitle, required this.children});

  final String title;
  final String? subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const radius = BorderRadius.all(Radius.circular(12));
    OutlineInputBorder outline(Color color, {double width = 1}) =>
        OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: color, width: width),
        );
    final authTheme = theme.copyWith(
      inputDecorationTheme: theme.inputDecorationTheme.copyWith(
        border: outline(colors.outline),
        enabledBorder: outline(colors.outline),
        focusedBorder: outline(colors.primary, width: 2),
        errorBorder: outline(colors.error),
        focusedErrorBorder: outline(colors.error, width: 2),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 16,
        ),
        errorMaxLines: 4,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 48),
          shape: const RoundedRectangleBorder(borderRadius: radius),
        ),
      ),
    );
    return Scaffold(
      backgroundColor: theme.brightness == Brightness.dark
          ? colors.surface
          : const Color(0xFFF1EFFB),
      body: SafeArea(
        child: Theme(
          data: authTheme,
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Use the viewport rather than the form height to anchor both pages.
              final top = ((constraints.maxHeight - 410) / 2)
                  .clamp(24.0, 200.0)
                  .toDouble();
              return SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(24, top, 24, 24),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 400),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            const DecoratedBox(
                              decoration: BoxDecoration(
                                color: Color(0xFF384BC2),
                                borderRadius: radius,
                              ),
                              child: SizedBox.square(
                                dimension: 44,
                                child: Icon(
                                  Icons.event_available_rounded,
                                  size: 24,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'HIRAYA',
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(letterSpacing: 1.2),
                                  ),
                                  Text(
                                    'Student Consultation',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 24),
                        Semantics(
                          header: true,
                          child: Text(
                            title,
                            style: theme.textTheme.headlineSmall,
                          ),
                        ),
                        if (subtitle case final instruction?) ...[
                          const SizedBox(height: 8),
                          Text(
                            instruction,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: 20),
                        ...children,
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _AuthFeedback extends StatelessWidget {
  const _AuthFeedback(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        message,
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      ),
    ),
  );
}
