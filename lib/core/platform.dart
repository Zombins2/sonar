import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// The Samsung TV build (tv/, built with `--dart-define=SONAR_TV=true`).
/// A TV reports itself to Flutter as Linux, so platform checks can't tell.
const isTv = bool.fromEnvironment('SONAR_TV');

/// [isTv], or what a test set in [debugTvOverride]. Everything that behaves
/// differently on the TV reads this; only what must be constant (the font's
/// package name) reads [isTv].
bool get onTv => debugTvOverride ?? isTv;

/// Lets a test run the TV's behaviour (like `debugDefaultTargetPlatformOverride`).
@visibleForTesting
bool? debugTvOverride;

/// Running as a desktop app (the TV counts: it gets the desktop layout).
/// Read from [defaultTargetPlatform], so tests can switch it with
/// `debugDefaultTargetPlatformOverride`.
bool get isDesktopPlatform =>
    const {TargetPlatform.windows, TargetPlatform.linux, TargetPlatform.macOS}.contains(defaultTargetPlatform);

/// Windows at least this wide get the desktop layout: a sidebar, a full
/// player bar and side panels instead of tabs and a mini player.
const desktopBreakpoint = 900.0;

bool isWideLayout(BuildContext context) => MediaQuery.sizeOf(context).width >= desktopBreakpoint;
