import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../state/providers.dart';
import '../../state/settings.dart';
import '../calendars/add_calendar_screen.dart';
import '../format.dart';
import '../theme.dart';
import '../widgets/common.dart';

/// Shows [child] (the calendar), or the first-launch question while there is
/// no calendar at all and it was not answered.
class StartScreen extends ConsumerWidget {
  const StartScreen({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(settingsProvider.select((s) => s.onboardingDone))) return child;
    final sources = ref.watch(sourcesProvider);
    if (sources.isLoading && !sources.hasValue) return const Scaffold();
    return sources.value?.isEmpty ?? false ? const OnboardingScreen() : child;
  }
}

/// First launch: connect to a server, or use the app without an account.
class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  bool _busy = false;

  Future<void> _connect() async {
    final settings = ref.read(settingsProvider.notifier);
    final connected = await Navigator.of(context)
        .push(MaterialPageRoute<bool>(builder: (_) => const CalDavAccountScreen()));
    if (connected == true) settings.setOnboardingDone();
  }

  Future<void> _useWithoutAccount() async {
    setState(() => _busy = true);
    final name = context.l10n.myCalendar;
    final settings = ref.read(settingsProvider.notifier);
    final revision = ref.read(dataRevisionProvider.notifier);
    final ok = await runGuarded(
        context, () => ref.read(syncServiceProvider).ensureLocalCalendar(name));
    if (ok) {
      settings.setOnboardingDone();
      revision.bump();
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scheme = Theme.of(context).colorScheme;
    final muted = TextStyle(color: scheme.mutedText);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Icon(Icons.calendar_month_outlined, size: 72, color: scheme.primary),
                  const SizedBox(height: 24),
                  Text(
                    l10n.welcomeTitle,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 12),
                  Text(l10n.welcomeText, textAlign: TextAlign.center, style: muted),
                  const SizedBox(height: 32),
                  FilledButton.icon(
                    onPressed: _busy ? null : _connect,
                    icon: const Icon(Icons.dns_outlined),
                    label: Text(l10n.welcomeConnect),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: _busy ? null : _useWithoutAccount,
                    child: Text(l10n.welcomeWithoutAccount),
                  ),
                  const SizedBox(height: 16),
                  Text(l10n.welcomeLater, textAlign: TextAlign.center, style: muted.copyWith(fontSize: 12)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
