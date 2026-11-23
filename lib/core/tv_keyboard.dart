import 'dart:async';

import 'package:flutter/services.dart';

/// Typing on a Samsung TV through Sonar's own keyboard connection
/// (packages/tv_keyboard_tizen, native).
///
/// flutter-tizen's own text input drops the "delete" half of the SmartThings
/// phone keyboard's edits, so every change was added again. The plugin
/// handles them and sends the whole text after each change; Flutter's text
/// boxes aren't used for typing on the TV at all.
class TvKeyboard {
  TvKeyboard([MethodChannel? channel]) : _channel = channel ?? const MethodChannel('sonar/tv_keyboard') {
    _channel.setMethodCallHandler(_handle);
  }

  /// Set by the TV app (tv/lib/main.dart), where the plugin is built in.
  /// Null elsewhere: phones and PCs type in normal text boxes.
  static TvKeyboard? instance;

  final MethodChannel _channel;
  final _text = StreamController<String>.broadcast();
  final _panel = StreamController<bool>.broadcast();

  /// The whole text, after every change the keyboard makes.
  Stream<String> get text => _text.stream;

  /// The TV's keyboard appearing (true) and going away (false).
  Stream<bool> get panelShown => _panel.stream;

  /// Opens the TV's keyboard on [text]. [layout]: normal, url, password, email.
  Future<void> show({String text = '', String layout = 'normal'}) =>
      _channel.invokeMethod('show', {'text': text, 'layout': layout});

  Future<void> hide() => _channel.invokeMethod('hide');

  Future<void> _handle(MethodCall call) async {
    switch (call.method) {
      case 'changed':
        final text = (call.arguments as Map?)?['text'];
        if (text is String) _text.add(text);
      case 'panel':
        _panel.add(call.arguments == 'show');
    }
  }
}
