import 'package:flutter/material.dart';

import '../errors.dart';
import '../format.dart';
import 'common.dart';

/// Asks for a name. Null when dismissed.
Future<String?> askName(BuildContext context, {required String title, required String initial}) =>
    showDialog<String>(context: context, builder: (_) => _NameDialog(title: title, initial: initial));

class _NameDialog extends StatefulWidget {
  const _NameDialog({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _name = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: TextField(
          controller: _name,
          autofocus: true,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: context.l10n.name),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l10n.cancel)),
          TextButton(
            onPressed: _name.text.trim().isEmpty ? null : _submit,
            child: Text(context.l10n.ok),
          ),
        ],
      );
}

/// Asks for the name and the color of a new calendar. Null when dismissed.
Future<({String name, Color color})?> askNewCalendar(
  BuildContext context, {
  required String title,
  required Color color,
}) =>
    showDialog<({String name, Color color})>(
        context: context, builder: (_) => _NewCalendarDialog(title: title, color: color));

class _NewCalendarDialog extends StatefulWidget {
  const _NewCalendarDialog({required this.title, required this.color});

  final String title;
  final Color color;

  @override
  State<_NewCalendarDialog> createState() => _NewCalendarDialogState();
}

class _NewCalendarDialogState extends State<_NewCalendarDialog> {
  final _name = TextEditingController();
  late Color _color = widget.color;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _name.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, (name: name, color: _color));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _name,
                autofocus: true,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(labelText: context.l10n.name),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _submit(),
              ),
              const SizedBox(height: 16),
              ColorSwatchRow(selected: _color, onSelected: (c) => setState(() => _color = c)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(context.l10n.cancel)),
          TextButton(
            onPressed: _name.text.trim().isEmpty ? null : _submit,
            child: Text(context.l10n.create),
          ),
        ],
      );
}

/// Asks for the password an account now has, when it was changed elsewhere.
/// [submit] checks and saves it; the dialog stays open while it fails. True
/// when it was saved.
Future<bool> askSavedPassword(
  BuildContext context, {
  required Future<void> Function(String password) submit,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => _PasswordDialog(
        title: context.l10n.updateSavedPassword,
        help: context.l10n.updateSavedPasswordHelp,
        submit: (_, password) => submit(password),
      ),
    ) ??
    false;

/// Asks for the [current] and the [next] password of an account, to change it
/// on the server. True when it was changed.
Future<bool> askPasswordChange(
  BuildContext context, {
  required Future<void> Function(String current, String next) submit,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => _PasswordDialog(
        title: context.l10n.changeMyPassword,
        help: context.l10n.changeMyPasswordHelp,
        change: true,
        submit: submit,
      ),
    ) ??
    false;

class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({
    required this.title,
    required this.help,
    this.change = false,
    required this.submit,
  });

  final String title;
  final String help;

  /// Also asks for the current password, and for the new one twice.
  final bool change;
  final Future<void> Function(String current, String password) submit;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  /// Shortest password a TimeFix server accepts.
  static const _minLength = 8;

  final _formKey = GlobalKey<FormState>();
  final _current = TextEditingController();
  final _password = TextEditingController();
  final _repeated = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _password.dispose();
    _repeated.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.submit(_current.text, _password.text);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = switch (classifyError(e)) {
          // The server refuses the change when the current password is wrong.
          ErrorKind.auth || ErrorKind.forbidden when widget.change => context.l10n.wrongCurrentPassword,
          _ => describeError(context, e),
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    Widget field(TextEditingController controller, String label,
            {bool first = false, bool last = false, String? Function(String value)? check}) =>
        TextFormField(
          controller: controller,
          autofocus: first,
          obscureText: true,
          enabled: !_busy,
          decoration: InputDecoration(labelText: label),
          textInputAction: last ? TextInputAction.done : TextInputAction.next,
          validator: (v) => (v ?? '').isEmpty ? l10n.requiredField : check?.call(v!),
          onFieldSubmitted: last ? (_) => _submit() : null,
        );

    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.help),
              if (widget.change) ...[
                field(_current, l10n.currentPassword, first: true),
                field(_password, l10n.newPassword,
                    check: (v) => v.length < _minLength ? l10n.passwordTooShort(_minLength) : null),
                field(_repeated, l10n.repeatPassword,
                    last: true, check: (v) => v == _password.text ? null : l10n.passwordsDiffer),
              ] else
                field(_password, l10n.password, first: true, last: true),
              if (_error != null) ...[
                const SizedBox(height: 16),
                Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
              if (_busy) ...[
                const SizedBox(height: 16),
                const LinearProgressIndicator(),
              ],
            ],
          ),
        ),
      ),
      actions: [
        // Once sent, the change cannot be taken back.
        TextButton(onPressed: _busy ? null : () => Navigator.pop(context), child: Text(l10n.cancel)),
        TextButton(onPressed: _busy ? null : _submit, child: Text(l10n.ok)),
      ],
    );
  }
}
