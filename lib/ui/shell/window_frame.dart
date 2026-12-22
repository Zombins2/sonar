import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/platform.dart';
import '../../core/theme.dart';

/// The strip along the top of the Windows app where the title bar would be,
/// and each of its three buttons. windows/runner/window_frame.cpp has the same
/// sizes: it makes the strip drag, snap and resize like a title bar.
const windowStripHeight = 32.0;
const windowButtonWidth = 46.0;

/// True while a screen shows only the music (lean_back.dart): the buttons fade
/// out, except under the mouse. They still work.
final windowButtonsFaded = ValueNotifier(false);

/// On Windows, the app draws to the top edge of its window: this adds
/// minimize, maximize and close at the top right, over every page, dialog and
/// the guided tour, and tells pages to keep clear of them the way they keep
/// clear of a phone's status bar. Elsewhere it's just [child].
class WindowFrame extends StatefulWidget {
  const WindowFrame({super.key, required this.child});
  final Widget child;

  @visibleForTesting
  static const channel = MethodChannel('sonar/window');

  @override
  State<WindowFrame> createState() => _WindowFrameState();
}

class _WindowFrameState extends State<WindowFrame> {
  static bool get _on => defaultTargetPlatform == TargetPlatform.windows && !onTv;

  var _maximized = false;
  var _active = true;

  /// The mouse on the maximize button. Windows has that button (it shows the
  /// snap layouts there), so the app doesn't see the mouse over it.
  var _hover = false;
  var _pressed = false;

  @override
  void initState() {
    super.initState();
    if (!_on) return;
    WindowFrame.channel.setMethodCallHandler(_onCall);
    _call('ready');
  }

  @override
  void dispose() {
    if (_on) WindowFrame.channel.setMethodCallHandler(null);
    super.dispose();
  }

  Future<void> _onCall(MethodCall call) async {
    if (call.method != 'state' || !mounted) return;
    final state = call.arguments as Map;
    setState(() {
      _maximized = state['maximized'] == true;
      _active = state['active'] == true;
      _hover = state['hover'] == true;
      _pressed = state['pressed'] == true;
    });
  }

  void _call(String method) => WindowFrame.channel
      .invokeMethod<void>(method)
      .catchError(
        (Object _) {},
        test: (e) => e is MissingPluginException, // Tests have no window.
      );

  @override
  Widget build(BuildContext context) {
    if (!_on) return widget.child;
    final media = MediaQuery.of(context);
    EdgeInsets clear(EdgeInsets p) => p.copyWith(top: p.top + windowStripHeight);
    return Stack(
      children: [
        MediaQuery(
          data: media.copyWith(padding: clear(media.padding), viewPadding: clear(media.viewPadding)),
          child: widget.child,
        ),
        Positioned(
          top: 0,
          right: 0,
          child: Row(
            children: [
              _WindowButton(
                label: 'Minimize',
                icon: const _GlyphPainter.minimize(),
                active: _active,
                onTap: () => _call('minimize'),
              ),
              _WindowButton(
                label: _maximized ? 'Restore' : 'Maximize',
                icon: _maximized ? const _GlyphPainter.restore() : const _GlyphPainter.maximize(),
                active: _active,
                hover: _hover,
                pressed: _pressed,
                onTap: () => _call('toggleMaximized'),
              ),
              _WindowButton(
                label: 'Close',
                icon: const _GlyphPainter.close(),
                active: _active,
                danger: true,
                onTap: () => _call('close'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One of the window's buttons. Like Windows' own, not reached with Tab.
class _WindowButton extends StatefulWidget {
  const _WindowButton({
    required this.label,
    required this.icon,
    required this.active,
    required this.onTap,
    this.hover = false,
    this.pressed = false,
    this.danger = false,
  });
  final String label;
  final _GlyphPainter icon;

  /// Whether the window is the one in use; the icons are dimmer when not.
  final bool active;
  final VoidCallback onTap;
  final bool hover;
  final bool pressed;

  /// Close: red under the mouse.
  final bool danger;

  @override
  State<_WindowButton> createState() => _WindowButtonState();
}

class _WindowButtonState extends State<_WindowButton> {
  var _hover = false;
  var _pressed = false;

  @override
  Widget build(BuildContext context) {
    final hover = _hover || widget.hover;
    final pressed = _pressed || widget.pressed;
    final Color back;
    if (widget.danger) {
      back = pressed ? const Color(0xFFB3271E) : (hover ? const Color(0xFFC42B1C) : const Color(0x00C42B1C));
    } else {
      back = pressed ? const Color(0x14FFFFFF) : (hover ? const Color(0x24FFFFFF) : const Color(0x00FFFFFF));
    }
    return Semantics(
      container: true,
      button: true,
      label: widget.label,
      onTap: widget.onTap,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = _pressed = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          onTap: widget.onTap,
          child: ColoredBox(
            color: back,
            child: SizedBox(
              width: windowButtonWidth,
              height: windowStripHeight,
              child: Center(
                child: ValueListenableBuilder(
                  valueListenable: windowButtonsFaded,
                  builder: (_, faded, icon) =>
                      AnimatedOpacity(opacity: faded && !hover ? 0 : 1, duration: SonarMotion.normal, child: icon),
                  child: CustomPaint(
                    size: const Size.square(10),
                    painter: widget.icon.withColor(
                      widget.active || hover ? const Color(0xFFFFFFFF) : const Color(0x80FFFFFF),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

enum _Glyph { minimize, maximize, restore, close }

/// Windows 11's thin window icons. Drawn, as the icon font with them isn't on
/// every Windows 10.
class _GlyphPainter extends CustomPainter {
  const _GlyphPainter._(this.glyph, this.color);
  const _GlyphPainter.minimize() : this._(_Glyph.minimize, const Color(0xFFFFFFFF));
  const _GlyphPainter.maximize() : this._(_Glyph.maximize, const Color(0xFFFFFFFF));
  const _GlyphPainter.restore() : this._(_Glyph.restore, const Color(0xFFFFFFFF));
  const _GlyphPainter.close() : this._(_Glyph.close, const Color(0xFFFFFFFF));
  final _Glyph glyph;
  final Color color;

  _GlyphPainter withColor(Color c) => _GlyphPainter._(glyph, c);

  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    const corner = Radius.circular(1.5);
    switch (glyph) {
      case _Glyph.minimize:
        canvas.drawLine(const Offset(0, 5.5), const Offset(10, 5.5), line);
      case _Glyph.maximize:
        canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(0.5, 0.5, 9, 9), corner), line);
      case _Glyph.restore:
        canvas
          ..drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(0.5, 2.5, 7, 7), corner), line)
          ..drawPath(
            Path()
              ..moveTo(2.5, 0.5)
              ..lineTo(7.5, 0.5)
              ..arcToPoint(const Offset(9.5, 2.5), radius: const Radius.circular(2))
              ..lineTo(9.5, 7.5),
            line,
          );
      case _Glyph.close:
        canvas
          ..drawLine(Offset.zero, const Offset(10, 10), line)
          ..drawLine(const Offset(10, 0), const Offset(0, 10), line);
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.glyph != glyph || old.color != color;
}
