import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform.dart';
import '../../core/tv_keyboard.dart';
import '../../core/theme.dart';
import '../../data/subsonic/server_finder.dart';
import '../../state/providers.dart';
import '../widgets/common.dart';

/// Filled in at build time with
/// `--dart-define=SONAR_SERVER=https://music.example.com`; empty otherwise.
const defaultServerUrl = String.fromEnvironment('SONAR_SERVER');

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key, this.tv = isTv});

  /// The TV's sign-in: rows to move between with the remote, each typed on
  /// its own screen. A TV remote can't leave a text box (the arrows move its
  /// cursor), and Samsung's keyboard opens whenever one has focus.
  final bool tv;

  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _url = TextEditingController(text: defaultServerUrl);
  final _user = TextEditingController();
  final _pass = TextEditingController();
  bool _busy = false;
  bool _obscure = true;
  String? _error;

  /// The TV's look around the home network: null before or during it.
  List<FoundServer>? _found;
  bool _finding = false;

  @override
  void initState() {
    super.initState();
    if (widget.tv && _url.text.isEmpty) {
      _finding = true;
      _look();
    }
  }

  void _find() {
    setState(() {
      _finding = true;
      _found = null;
    });
    _look();
  }

  Future<void> _look() async {
    List<FoundServer> found;
    try {
      found = await ref.read(serverFinderProvider).find();
    } catch (_) {
      found = const [];
    }
    if (!mounted) return;
    setState(() {
      _finding = false;
      _found = found;
      // One server: that's the one. More: the list below says which.
      if (found.length == 1 && _url.text.isEmpty) _url.text = found.single.url;
    });
  }

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_user.text.trim().isEmpty || _pass.text.isEmpty) {
      setState(() => _error = 'Enter your username and password.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await ref.read(sessionProvider.notifier).login(url: _url.text, username: _user.text, password: _pass.text);
      // The router redirect takes us Home once the session is set.
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.center,
            colors: [Color(0xFF14361F), SonarColors.background],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              // A phone-width form, even in a wide desktop window.
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: AutofillGroup(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Icon(Icons.graphic_eq_rounded, size: 56, color: SonarColors.accentDefault),
                      const SizedBox(height: 16),
                      Text('Sonar', textAlign: TextAlign.center, style: text.headlineMedium),
                      const SizedBox(height: 6),
                      Text('Log in to your Navidrome server', textAlign: TextAlign.center, style: text.bodyMedium),
                      const SizedBox(height: 36),
                      if (widget.tv) ..._tvFields() else ..._fields(),
                      AnimatedSize(
                        duration: SonarMotion.fast,
                        child: _error == null
                            ? const SizedBox(height: 24)
                            : Padding(
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                child: Row(
                                  children: [
                                    const Icon(Icons.error_outline_rounded, color: Color(0xFFFF7A7A), size: 20),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(_error!, style: const TextStyle(color: Color(0xFFFF9C9C))),
                                    ),
                                  ],
                                ),
                              ),
                      ),
                      FilledButton(
                        onPressed: _busy ? null : _submit,
                        child: _busy
                            ? const SizedBox.square(
                                dimension: 22,
                                child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.black),
                              )
                            : const Text('Log in'),
                      ),
                      const SizedBox(height: 20),
                      Text(
                        'Tip: use a non-admin Navidrome user for this app.',
                        textAlign: TextAlign.center,
                        style: text.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _fields() => [
    TextField(
      controller: _url,
      keyboardType: TextInputType.url,
      autocorrect: false,
      decoration: const InputDecoration(
        labelText: 'Server URL',
        hintText: isTv ? 'http://192.168.1.20:4533' : 'https://music.example.com',
        prefixIcon: Icon(Icons.dns_rounded),
      ),
    ),
    const SizedBox(height: 12),
    TextField(
      controller: _user,
      autocorrect: false,
      textInputAction: TextInputAction.next,
      autofillHints: const [AutofillHints.username],
      decoration: const InputDecoration(labelText: 'Username', prefixIcon: Icon(Icons.person_rounded)),
    ),
    const SizedBox(height: 12),
    TextField(
      controller: _pass,
      obscureText: _obscure,
      autofillHints: const [AutofillHints.password],
      onSubmitted: (_) => _submit(),
      decoration: InputDecoration(
        labelText: 'Password',
        prefixIcon: const Icon(Icons.lock_rounded),
        suffixIcon: IconButton(
          tooltip: _obscure ? 'Show password' : 'Hide password',
          icon: Icon(_obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded),
          onPressed: () => setState(() => _obscure = !_obscure),
        ),
      ),
    ),
  ];

  List<Widget> _tvFields() => [
    TvFieldRow(
      key: const Key('tv-server'),
      label: 'Server URL',
      value: _url.text,
      placeholder: 'http://192.168.1.20:4533',
      icon: Icons.dns_rounded,
      autofocus: true,
      onPressed: () => _type(_url, 'Server URL', keyboardType: TextInputType.url, hint: 'http://192.168.1.20:4533'),
    ),
    ..._foundServers(),
    const SizedBox(height: 12),
    TvFieldRow(
      key: const Key('tv-username'),
      label: 'Username',
      value: _user.text,
      icon: Icons.person_rounded,
      onPressed: () => _type(_user, 'Username'),
    ),
    const SizedBox(height: 12),
    TvFieldRow(
      key: const Key('tv-password'),
      label: 'Password',
      value: '•' * _pass.text.length,
      icon: Icons.lock_rounded,
      onPressed: () => _type(_pass, 'Password', obscure: true),
    ),
  ];

  /// Under the server row: the look around the network, and what it found.
  List<Widget> _foundServers() {
    final text = Theme.of(context).textTheme;
    final found = _found;
    if (_finding) {
      return [
        const SizedBox(height: 10),
        Row(
          children: [
            const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 10),
            Expanded(child: Text('Looking for your music server on this network…', style: text.bodySmall)),
          ],
        ),
      ];
    }
    if (found == null) return const [];
    if (found.isEmpty) {
      return [
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(child: Text('No music server answered on this network. Type its address.', style: text.bodySmall)),
            TextButton(key: const Key('tv-find-again'), onPressed: _find, child: const Text('Look again')),
          ],
        ),
      ];
    }
    if (found.length == 1) {
      return [const SizedBox(height: 8), Text('Found on this network: ${found.single.label}', style: text.bodySmall)];
    }
    return [
      const SizedBox(height: 10),
      Text('Music servers on this network (OK to pick):', style: text.bodySmall),
      for (final s in found)
        TextButton(
          key: Key('tv-found-${s.url}'),
          onPressed: () => setState(() {
            _url.text = s.url;
            _error = null;
          }),
          child: Align(alignment: Alignment.centerLeft, child: Text(s.label)),
        ),
    ];
  }

  /// Types one field on its own screen and keeps the result; Back keeps the
  /// old value. The screen starts empty: the TV's keyboard handed text it
  /// didn't type itself can enter it twice.
  Future<void> _type(
    TextEditingController c,
    String label, {
    TextInputType? keyboardType,
    String? hint,
    bool obscure = false,
  }) async {
    final typed = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => TvTextEntry(
          label: label,
          keyboardType: keyboardType,
          obscure: obscure,
          hint: hint,
          current: c.text.isEmpty ? null : (obscure ? '•' * c.text.length : c.text),
        ),
      ),
    );
    if (typed == null || typed.isEmpty || !mounted) return;
    setState(() {
      c.text = typed;
      _error = null;
    });
  }
}

/// One sign-in field on the TV: a row the remote can land on, showing what's
/// been typed. OK opens [TvTextEntry].
class TvFieldRow extends StatelessWidget {
  const TvFieldRow({
    super.key,
    required this.label,
    required this.value,
    required this.icon,
    required this.onPressed,
    this.placeholder,
    this.autofocus = false,
  });

  final String label;
  final String value;
  final String? placeholder;
  final IconData icon;
  final VoidCallback onPressed;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final empty = value.isEmpty;
    return Material(
      color: SonarColors.surfaceElevated,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(SonarRadius.art)),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        autofocus: autofocus,
        onTap: onPressed,
        focusColor: SonarColors.accentDefault.withValues(alpha: 0.28),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            children: [
              Icon(icon, color: SonarColors.textSecondary),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: text.bodySmall),
                    const SizedBox(height: 2),
                    Text(
                      empty ? (placeholder ?? 'Press OK to type') : value,
                      overflow: TextOverflow.ellipsis,
                      style: text.bodyLarge?.copyWith(color: empty ? SonarColors.textSecondary : null),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.keyboard_rounded, color: SonarColors.textSecondary),
            ],
          ),
        ),
      ),
    );
  }
}

/// Typing one value on the TV: a single box with the TV's keyboard. Done
/// returns what was typed; Back returns nothing.
///
/// On the TV app this types through [TvKeyboard] (Sonar's own keyboard
/// connection), not a Flutter text box: flutter-tizen's text input doubles
/// what the SmartThings phone keyboard sends.
class TvTextEntry extends StatefulWidget {
  const TvTextEntry({
    super.key,
    required this.label,
    this.keyboardType,
    this.obscure = false,
    this.hint,
    this.current,
    this.keyboard,
  });

  final String label;
  final TextInputType? keyboardType;
  final bool obscure;
  final String? hint;

  /// What the field holds now, shown above the box (typing replaces it).
  final String? current;

  /// The TV keyboard connection; defaults to [TvKeyboard.instance]. Without
  /// one (tests of the plain form, phones), a normal text box.
  final TvKeyboard? keyboard;

  @override
  State<TvTextEntry> createState() => _TvTextEntryState();
}

class _TvTextEntryState extends State<TvTextEntry> {
  final _c = TextEditingController();
  late final TvKeyboard? _kb = widget.keyboard ?? TvKeyboard.instance;
  final _subs = <StreamSubscription<Object>>[];
  String _typed = '';
  bool _panelUp = false;
  bool _done = false;

  String get _layout => widget.obscure
      ? 'password'
      : widget.keyboardType == TextInputType.url
      ? 'url'
      : widget.keyboardType == TextInputType.emailAddress
      ? 'email'
      : 'normal';

  @override
  void initState() {
    super.initState();
    final kb = _kb;
    if (kb == null) return;
    _subs
      ..add(kb.text.listen((t) => setState(() => _typed = t)))
      ..add(
        kb.panelShown.listen((shown) {
          // The keyboard closed on its own (its Done, or Back on it): keep
          // what was typed, as Done would.
          if (!shown && _panelUp) _finish(_typed);
          _panelUp = shown;
        }),
      );
    kb.show(layout: _layout);
  }

  /// Leaves with [value]; the form keeps its old value when it's empty.
  void _finish(String value) {
    if (_done || !mounted) return;
    _done = true;
    _kb?.hide();
    Navigator.of(context).pop(value);
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    if (!_done) _kb?.hide();
    _c.dispose();
    super.dispose();
  }

  /// OK (Select) or Enter while typing: Done.
  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is KeyDownEvent && (e.logicalKey == LogicalKeyboardKey.select || e.logicalKey == LogicalKeyboardKey.enter)) {
      _finish(_typed);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Widget _typedBox(TextTheme text) {
    final shown = widget.obscure ? '•' * _typed.length : _typed;
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: Container(
        key: const Key('tv-typed'),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: SonarColors.surfaceElevated,
          borderRadius: BorderRadius.circular(SonarRadius.art),
          border: Border.all(color: SonarColors.accentDefault, width: 2),
        ),
        child: Text(
          _typed.isEmpty ? (widget.hint ?? '') : '$shown|',
          style: text.titleMedium?.copyWith(color: _typed.isEmpty ? SonarColors.textSecondary : null),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(widget.label, style: text.headlineSmall),
                const SizedBox(height: 8),
                Text(
                  widget.current == null
                      ? 'Type with the TV keyboard or the SmartThings app, then press Done. Back cancels.'
                      : 'Now: ${widget.current}. Type a new one and press Done, or Back to keep it.',
                  style: text.bodyMedium,
                ),
                const SizedBox(height: 20),
                if (_kb != null)
                  _typedBox(text)
                else
                  TextField(
                    controller: _c,
                    autofocus: true,
                    keyboardType: widget.keyboardType,
                    obscureText: widget.obscure,
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.done,
                    decoration: InputDecoration(labelText: widget.label, hintText: widget.hint),
                    onSubmitted: (v) => Navigator.of(context).pop(v.trim().isEmpty && !widget.obscure ? null : v),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
