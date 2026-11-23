import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../state/providers.dart';
import '../ui/screens/detail_screens.dart';
import '../ui/screens/discover_screen.dart';
import '../ui/screens/genre_screen.dart';
import '../ui/screens/get_music_screen.dart';
import '../ui/screens/home_screen.dart';
import '../ui/screens/library_screen.dart';
import '../ui/screens/login_screen.dart';
import '../ui/screens/now_playing_screen.dart';
import '../ui/screens/queue_screen.dart';
import '../ui/screens/search_screen.dart';
import '../ui/screens/settings_screen.dart';
import '../ui/shell/app_shell.dart';
import 'nav.dart';
import 'platform.dart';
import 'theme.dart';

final _rootKey = GlobalKey<NavigatorState>();

/// A page inside the tabs (next to the sidebar and player bar).
///
/// Each page is its own focus scope, and by default the remote's arrows stop
/// at its edge, so on the TV they could never reach the sidebar or the player
/// bar. There the page lets them carry on into the surrounding layout.
GoRoute _tabPage(String path, GoRouterWidgetBuilder builder, {List<RouteBase> routes = const []}) => onTv
    ? GoRoute(
        path: path,
        pageBuilder: (context, state) => _TvPage(
          key: state.pageKey,
          name: state.name ?? state.path,
          restorationId: state.pageKey.value,
          child: builder(context, state),
        ),
        routes: routes,
      )
    : GoRoute(path: path, builder: builder, routes: routes);

class _TvPage extends Page<void> {
  const _TvPage({super.key, super.name, super.restorationId, required this.child});
  final Widget child;

  @override
  Route<void> createRoute(BuildContext context) => _TvPageRoute(this);
}

/// MaterialPage's route, except the arrows may leave it.
class _TvPageRoute extends PageRoute<void> with MaterialRouteTransitionMixin<void> {
  _TvPageRoute(_TvPage page)
    : super(settings: page, directionalTraversalEdgeBehavior: TraversalEdgeBehavior.parentScope);

  _TvPage get _page => settings as _TvPage;

  @override
  Widget buildContent(BuildContext context) => _page.child;

  @override
  bool get maintainState => true;

  @override
  String get debugLabel => '${super.debugLabel}(${_page.name})';
}

/// Album / artist / playlist pages, nested under each tab.
List<RouteBase> _detailRoutes() => [
  _tabPage(
    'album/:id',
    (_, s) => AlbumScreen(id: s.pathParameters['id']!, preview: DetailPreview.of(s.extra)),
  ),
  _tabPage(
    'artist/:id',
    (_, s) => ArtistScreen(id: s.pathParameters['id']!),
  ),
  _tabPage(
    'playlist/:id',
    (_, s) => PlaylistScreen(id: s.pathParameters['id']!, preview: DetailPreview.of(s.extra)),
  ),
  _tabPage(
    'mix/:id',
    (_, s) => MixScreen(artistId: s.pathParameters['id']!, preview: DetailPreview.of(s.extra)),
  ),
  _tabPage(
    'genre/:name',
    (_, s) => GenreScreen(name: s.pathParameters['name']!, color: s.extra is Color ? s.extra! as Color : null),
  ),
  // Get music (Soulbeet): search, then the albums on their way.
  _tabPage(
    'get-music',
    (_, s) => GetMusicScreen(initialQuery: s.extra is String ? s.extra! as String : null),
    routes: [_tabPage('downloads', (_, _) => const MusicDownloadsScreen())],
  ),
  _tabPage('discover', (_, _) => const DiscoverScreen()),
  // Wide windows open settings inside the page area, keeping the sidebar and player bar.
  _tabPage('settings', (_, _) => const SettingsScreen()),
];

/// Slides up from the bottom, like opening a sheet.
Page<void> _slideUp(GoRouterState state, Widget child) => CustomTransitionPage<void>(
  key: state.pageKey,
  child: child,
  transitionDuration: SonarMotion.normal,
  reverseTransitionDuration: SonarMotion.fast,
  transitionsBuilder: (_, animation, _, child) => SlideTransition(
    position: Tween(
      begin: const Offset(0, 1),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: animation, curve: SonarMotion.curve)),
    child: child,
  ),
);

final routerProvider = Provider<GoRouter>((ref) {
  // Bridge the session into go_router's refresh mechanism.
  final refresh = ValueNotifier(0);
  ref.listen(sessionProvider, (_, _) => refresh.value++);
  ref.onDispose(refresh.dispose);

  return GoRouter(
    navigatorKey: _rootKey,
    initialLocation: '/home',
    refreshListenable: refresh,
    redirect: (_, state) {
      final session = ref.read(sessionProvider);
      if (session.isLoading) return state.matchedLocation == '/splash' ? null : '/splash';
      final loggedIn = session.valueOrNull != null;
      final at = state.matchedLocation;
      if (!loggedIn) return at == '/login' ? null : '/login';
      if (at == '/login' || at == '/splash') return '/home';
      return null;
    },
    routes: [
      GoRoute(path: '/splash', builder: (_, _) => const Scaffold()),
      GoRoute(path: '/login', builder: (_, _) => const LoginScreen()),
      StatefulShellRoute.indexedStack(
        builder: (_, _, shell) => AppShell(shell: shell),
        branches: [
          StatefulShellBranch(
            routes: [_tabPage('/home', (_, _) => const HomeScreen(), routes: _detailRoutes())],
          ),
          StatefulShellBranch(
            routes: [_tabPage('/search', (_, _) => const SearchScreen(), routes: _detailRoutes())],
          ),
          StatefulShellBranch(
            routes: [_tabPage('/library', (_, _) => const LibraryScreen(), routes: _detailRoutes())],
          ),
        ],
      ),
      GoRoute(
        path: '/now-playing',
        parentNavigatorKey: _rootKey,
        pageBuilder: (_, s) => _slideUp(s, const NowPlayingScreen()),
      ),
      GoRoute(path: '/queue', parentNavigatorKey: _rootKey, builder: (_, _) => const QueueScreen()),
      GoRoute(path: '/settings', parentNavigatorKey: _rootKey, builder: (_, _) => const SettingsScreen()),
    ],
  );
});
