import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/colors.dart';
import '../../data/caldav/caldav_client.dart';
import '../../data/ical/ical_service.dart';
import '../../data/sync/sync_service.dart';
import '../../domain/models.dart';
import '../../state/providers.dart';
import '../errors.dart';
import '../format.dart';
import '../theme.dart';
import '../widgets/common.dart';
import '../widgets/form_dialogs.dart';

/// Lets the user pick which kind of calendar source to add. Closes with true
/// once one was added.
class AddCalendarScreen extends ConsumerStatefulWidget {
  const AddCalendarScreen({super.key});

  @override
  ConsumerState<AddCalendarScreen> createState() => _AddCalendarScreenState();
}

class _AddCalendarScreenState extends ConsumerState<AddCalendarScreen> {
  bool _busy = false;

  void _added() {
    showSnack(context, context.l10n.calendarAdded);
    Navigator.pop(context, true);
  }

  Future<void> _open(Widget screen) async {
    final added = await Navigator.of(context).push(MaterialPageRoute<bool>(builder: (_) => screen));
    if (added == true && mounted) _added();
  }

  Future<void> _addGoogle() async {
    setState(() => _busy = true);
    final revision = ref.read(dataRevisionProvider.notifier);
    Object? error;
    try {
      await ref.read(syncServiceProvider).addGoogleAccount();
    } catch (e) {
      error = e;
    }
    // The account may have been saved even if its first download failed.
    revision.bump();
    if (!mounted) return;
    setState(() => _busy = false);
    if (error == null) {
      _added();
    } else if (classifyError(error) != ErrorKind.cancelled) {
      showSnack(context, describeError(context, error));
    }
  }

  Future<void> _addLocal() async {
    final result =
        await askNewCalendar(context, title: context.l10n.sourceLocal, color: calendarPalette[4].color);
    if (result == null || !mounted) return;
    final revision = ref.read(dataRevisionProvider.notifier);
    final ok = await runGuarded(
        context, () => ref.read(syncServiceProvider).addLocalCalendar(result.name, result.color));
    revision.bump();
    if (ok && mounted) _added();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.addCalendar),
        bottom: _busy
            ? const PreferredSize(
                preferredSize: Size.fromHeight(2), child: LinearProgressIndicator(minHeight: 2))
            : null,
      ),
      body: AbsorbPointer(
        absorbing: _busy,
        child: ListView(
          children: [
            ListTile(
              leading: const CircleAvatar(child: Icon(Icons.dns_outlined)),
              title: Text(l10n.sourceCalDav),
              subtitle: Text(l10n.sourceCalDavSubtitle),
              onTap: () => _open(const CalDavAccountScreen()),
            ),
            ListTile(
              leading: const CircleAvatar(child: Text('G', style: TextStyle(fontWeight: FontWeight.bold))),
              title: Text(l10n.sourceGoogle),
              subtitle: Text(l10n.sourceGoogleSubtitle),
              onTap: _addGoogle,
            ),
            ListTile(
              leading: const CircleAvatar(child: Icon(Icons.link)),
              title: Text(l10n.sourceIcal),
              subtitle: Text(l10n.sourceIcalSubtitle),
              onTap: () => _open(const IcalSubscriptionScreen()),
            ),
            ListTile(
              leading: const CircleAvatar(child: Icon(Icons.phone_android)),
              title: Text(l10n.sourceLocal),
              subtitle: Text(l10n.sourceLocalSubtitle),
              onTap: _addLocal,
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(72, 16, 16, 16),
              child: Text(l10n.googleSingleAccountNote,
                  style: TextStyle(fontSize: 12, color: scheme.mutedText)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Adds a source that is first downloaded, which can take a while: the user
/// can give up at any time.
mixin _SourceForm<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  /// Number of the current attempt. Requests cannot be stopped once sent: the
  /// result of an attempt the user gave up is undone.
  int _attempt = 0;
  bool _busy = false;
  String? _error;

  Future<void> _connect(
      Future<CalendarSource> Function(SyncService sync, bool Function() isCancelled) add) async {
    final sync = ref.read(syncServiceProvider);
    final revision = ref.read(dataRevisionProvider.notifier);
    final attempt = ++_attempt;
    setState(() {
      _busy = true;
      _error = null;
    });
    CalendarSource? added;
    Object? error;
    try {
      added = await add(sync, () => !mounted || attempt != _attempt);
    } catch (e) {
      error = e;
    }
    if (!mounted || attempt != _attempt) {
      if (added != null) await sync.removeSource(added);
      revision.bump();
      return;
    }
    // The account may have been saved even if its first download failed.
    revision.bump();
    if (error == null) {
      Navigator.pop(context, true);
      return;
    }
    setState(() {
      _busy = false;
      _error = switch (classifyError(error!)) {
        // The answer of a website that has no calendar.
        ErrorKind.notFound || ErrorKind.rejected => context.l10n.errorNotACalendar,
        _ => describeError(context, error),
      };
    });
  }

  void _giveUp() => setState(() {
        _attempt++;
        _busy = false;
      });

  /// Leaving the screen gives up too.
  Widget _screen({required String title, required Widget body}) => PopScope(
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) _attempt++;
        },
        child: Scaffold(appBar: AppBar(title: Text(title)), body: body),
      );

  /// The error, the button to start, and the progress with a way out.
  List<Widget> _submitArea({required IconData icon, required String label, required VoidCallback onSubmit}) => [
        if (_error != null) ...[
          const SizedBox(height: 16),
          Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        ],
        const SizedBox(height: 24),
        if (_busy) ...[
          const LinearProgressIndicator(),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(child: Text(context.l10n.connecting)),
              TextButton(onPressed: _giveUp, child: Text(context.l10n.cancel)),
            ],
          ),
        ] else
          FilledButton.icon(onPressed: onSubmit, icon: Icon(icon), label: Text(label)),
      ];
}

/// Form to subscribe to an iCal (.ics / webcal) URL. Closes with true once
/// subscribed.
class IcalSubscriptionScreen extends ConsumerStatefulWidget {
  const IcalSubscriptionScreen({super.key});

  @override
  ConsumerState<IcalSubscriptionScreen> createState() => _IcalSubscriptionScreenState();
}

class _IcalSubscriptionScreenState extends ConsumerState<IcalSubscriptionScreen> with _SourceForm {
  final _formKey = GlobalKey<FormState>();
  final _url = TextEditingController();
  final _name = TextEditingController();
  Color _color = calendarPalette[7].color;

  @override
  void dispose() {
    _url.dispose();
    _name.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    _connect((sync, _) => sync.addIcalSubscription(url: _url.text, name: _name.text, color: _color));
  }

  String? _checkUrl(String? value) {
    final l10n = context.l10n;
    if (value == null || value.trim().isEmpty) return l10n.requiredField;
    final String url;
    try {
      url = IcalService.normalizeUrl(value).toString();
    } catch (_) {
      return l10n.invalidUrl;
    }
    final sources = ref.read(sourcesProvider).value ?? const [];
    return sources.any((s) => s.type == SourceType.ical && s.url == url) ? l10n.alreadySubscribed : null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _screen(
      title: l10n.sourceIcal,
      body: Form(
        key: _formKey,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _url,
              enabled: !_busy,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: l10n.icalUrl,
                hintText: l10n.icalUrlHint,
                border: const OutlineInputBorder(),
                prefixIcon: const Icon(Icons.link),
              ),
              validator: _checkUrl,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _name,
              enabled: !_busy,
              decoration: InputDecoration(
                labelText: l10n.nameOptional,
                border: const OutlineInputBorder(),
                prefixIcon: const Icon(Icons.label_outline),
              ),
            ),
            const SizedBox(height: 24),
            Text(l10n.color, style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 12),
            ColorSwatchRow(selected: _color, onSelected: (c) => setState(() => _color = c)),
            ..._submitArea(icon: Icons.add, label: l10n.subscribe, onSubmit: _submit),
            const SizedBox(height: 12),
            Text(l10n.sourceIcalSubtitle,
                style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.mutedText)),
          ],
        ),
      ),
    );
  }
}

/// Form to connect a CalDAV account (TimeFix server or another one). Closes
/// with true once connected.
class CalDavAccountScreen extends ConsumerStatefulWidget {
  const CalDavAccountScreen({super.key});

  @override
  ConsumerState<CalDavAccountScreen> createState() => _CalDavAccountScreenState();
}

class _CalDavAccountScreenState extends ConsumerState<CalDavAccountScreen> with _SourceForm {
  final _formKey = GlobalKey<FormState>();
  final _url = TextEditingController();
  final _username = TextEditingController();
  final _password = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _url.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (_busy || !_formKey.currentState!.validate()) return;
    if (_alreadyConnected()) {
      setState(() => _error = context.l10n.alreadyConnected);
      return;
    }
    _connect((sync, isCancelled) => sync.addCalDavAccount(
          serverUrl: _url.text,
          username: _username.text,
          password: _password.text,
          isCancelled: isCancelled,
        ));
  }

  bool _alreadyConnected() {
    final host = CalDavClient.normalizeServerUrl(_url.text).authority.toLowerCase();
    final username = _username.text.trim().toLowerCase();
    final sources = ref.read(sourcesProvider).value ?? const [];
    return sources.any((s) =>
        s.type == SourceType.caldav &&
        s.username?.toLowerCase() == username &&
        Uri.tryParse(s.url ?? '')?.authority.toLowerCase() == host);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final insecure = _url.text.trim().toLowerCase().startsWith('http://');
    String? required(String? v) => (v == null || v.trim().isEmpty) ? l10n.requiredField : null;
    return _screen(
      title: l10n.sourceCalDav,
      body: Form(
        key: _formKey,
        child: AutofillGroup(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TextFormField(
                controller: _url,
                enabled: !_busy,
                keyboardType: TextInputType.url,
                autocorrect: false,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: l10n.serverUrl,
                  hintText: l10n.serverUrlHint,
                  helperText: insecure ? l10n.insecureUrlWarning : null,
                  helperMaxLines: 3,
                  helperStyle: TextStyle(color: scheme.error),
                  border: const OutlineInputBorder(),
                  prefixIcon: const Icon(Icons.dns_outlined),
                ),
                onChanged: (_) => setState(() {}),
                validator: (v) {
                  if (required(v) case final error?) return error;
                  try {
                    CalDavClient.normalizeServerUrl(v!);
                    return null;
                  } catch (_) {
                    return l10n.invalidUrl;
                  }
                },
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _username,
                enabled: !_busy,
                autocorrect: false,
                textInputAction: TextInputAction.next,
                autofillHints: const [AutofillHints.username],
                decoration: InputDecoration(
                  labelText: l10n.username,
                  border: const OutlineInputBorder(),
                  prefixIcon: const Icon(Icons.person_outline),
                ),
                validator: required,
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _password,
                enabled: !_busy,
                obscureText: _obscure,
                autofillHints: const [AutofillHints.password],
                decoration: InputDecoration(
                  labelText: l10n.password,
                  border: const OutlineInputBorder(),
                  prefixIcon: const Icon(Icons.lock_outline),
                  suffixIcon: IconButton(
                    tooltip: _obscure ? l10n.showPassword : l10n.hidePassword,
                    icon: Icon(_obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
                validator: (v) => (v == null || v.isEmpty) ? l10n.requiredField : null,
                onFieldSubmitted: (_) => _submit(),
              ),
              ..._submitArea(icon: Icons.login, label: l10n.connect, onSubmit: _submit),
              const SizedBox(height: 12),
              Text(l10n.caldavHelp, style: TextStyle(fontSize: 12, color: scheme.mutedText)),
            ],
          ),
        ),
      ),
    );
  }
}
