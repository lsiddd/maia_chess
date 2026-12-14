import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:dartchess/dartchess.dart' show Side, NormalMove;
import 'package:dynamic_color/dynamic_color.dart';
import 'package:material_symbols_icons/symbols.dart';
import 'features/difficulty/presentation/side_picker.dart';
import 'features/difficulty/presentation/opponent.dart';
import 'core/constants/chess_asset_licenses.dart';
import 'core/constants/piece_assets.dart';
import 'core/theming/app_page_route.dart';
import 'core/theming/app_theme.dart';
import 'core/theming/board_theme.dart';
import 'core/widgets/error_state_card.dart';
import 'core/widgets/max_width_body.dart';
import 'data/providers.dart';
import 'data/repositories/game_repository.dart';
import 'data/repositories/settings_repository.dart';
import 'features/difficulty/presentation/campaign_screen.dart';
import 'features/difficulty/presentation/new_game_vs_ai_screen.dart';
import 'features/game/application/game_controller.dart';
import 'features/game/presentation/game_screen.dart';
import 'features/game/presentation/time_control_picker.dart';
import 'features/history/presentation/history_screen.dart';
import 'features/settings/presentation/appearance_screen.dart';

import 'features/game/presentation/play_table.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  registerChessAssetLicenses();
  runApp(const ProviderScope(child: MaiaChessApp()));
}

class MaiaChessApp extends ConsumerWidget {
  const MaiaChessApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(appSettingsProvider).valueOrNull;
    final storedTheme = settings?.themeMode;
    final boardTheme = settings?.boardTheme ?? BoardTheme.brown;
    return DynamicColorBuilder(
      builder: (light, dark) => MaterialApp(
        title: 'Maia Chess',
        debugShowCheckedModeBanner: false,
        theme: AppTheme.lightFor(boardTheme, light),
        darkTheme: AppTheme.darkFor(boardTheme, dark),
        themeMode: switch (storedTheme) {
          StoredThemeMode.light => ThemeMode.light,
          StoredThemeMode.dark => ThemeMode.dark,
          StoredThemeMode.system || null => ThemeMode.system,
        },
        home: const HomeScreen(),
      ),
    );
  }
}

/// Home screen for free play, campaign, and local player data.
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  bool _precachedChessAssets = false;
  bool _openingGame = false;
  final _stackKey = GlobalKey();
  int _tab = 0;
  final _visited = {0};
  int _epoch = 0;
  SideChoice _choice = SideChoice.random;
  late Side _side = ref.read(drawSideProvider)();
  GameStartRequest? _request;
  static const _tabs = [
    ('Play', Symbols.chess_knight_rounded),
    ('Campaign', Symbols.trophy_rounded),
    ('Games', Symbols.history_rounded),
    ('More', Symbols.more_horiz_rounded),
  ];

  @override
  void dispose() {
    _request?.cancel();
    super.dispose();
  }

  void _select(int index) {
    if (_openingGame || _campaignBusy) return;
    setState(() {
      _tab = index;
      _visited.add(index);
    });
  }

  bool _campaignBusy = false;
  void _newDraw() {
    _epoch++;
    _choice = SideChoice.random;
    _side = ref.read(drawSideProvider)();
  }

  Future<void> _openGame(Future<void> Function() open) async {
    if (_openingGame || !mounted) return;
    setState(() => _openingGame = true);
    try {
      await open();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not open your game. Please try again.'),
        ),
      );
    } finally {
      _request = null;
      if (mounted) {
        setState(() {
          _openingGame = false;
          _epoch++;
        });
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Decode once before the first drag.
    if (_precachedChessAssets) return;
    _precachedChessAssets = true;
    unawaited(precachePieceSvgs(context));
  }

  void _historyFor(BuildContext sheet, int level) {
    Navigator.pop(sheet);
    ref.read(gameFilterProvider.notifier).state = (
      level: level,
      result: null,
      ratedOnly: true,
    );
    ref.read(gameLibraryPageProvider.notifier).state = 0;
    _select(2);
  }

  Future<void> _profile(int level) => showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    builder: (sheet) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: OpponentProfile(
          rating: level,
          onHistory: () => _historyFor(sheet, level),
        ),
      ),
    ),
  );

  Future<void> _clock(StoredAppSettings settings) async {
    final control = await showTimeControlDialog(
      context,
      current: settings.timeControl,
    );
    if (!mounted || control == null) return;
    try {
      final repo = ref.read(settingsRepositoryProvider);
      final current = await repo.get();
      await repo.save(current.copyWith(timeControl: control));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save the time control.')),
        );
      }
    }
  }

  Future<void> _configure(StoredAppSettings settings) async {
    final choice = await showModalBottomSheet<SideChoice>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (sheet) => FractionallySizedBox(
        heightFactor: .91,
        child: NewGameVsAiScreen(
          settings: settings,
          editing: true,
          side: _choice,
          onHistory: (level) => _historyFor(sheet, level),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    setState(() {
      if (choice != _choice) {
        _side = choice == SideChoice.random
            ? ref.read(drawSideProvider)()
            : choice.resolve();
      }
      _choice = choice;
      _epoch++;
    });
  }

  Future<void> _start(StoredAppSettings settings, NormalMove? move) async {
    final request = _request = GameStartRequest();
    final started = await ref
        .read(gameControllerProvider.notifier)
        .startVsAi(
          humanSide: _side,
          levelRating: settings.defaultLevelRating,
          timeControl: settings.timeControl,
          openingMove: move,
          request: request,
          deferActivation: true,
        );
    if (!mounted || request.isCancelled) return;
    if (!started) {
      final state = ref.read(gameControllerProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            state.engineError ??
                state.persistenceError ??
                'Could not start the game.',
          ),
        ),
      );
      return;
    }
    _request = null;
    final black = _side == Side.black;
    setState(_newDraw);
    await Navigator.of(
      context,
    ).push(AppPageRoute(builder: (_) => GameScreen(animateOpening: black)));
  }

  Widget _play() {
    final active = ref.watch(activeGameProvider);
    final settings = ref.watch(appSettingsProvider);
    if (active.hasError || settings.hasError) {
      return Center(
        child: ErrorStateCard(
          message: 'Could not load the table.',
          onRetry: () {
            ref.invalidate(activeGameProvider);
            ref.invalidate(appSettingsProvider);
          },
        ),
      );
    }
    if (!active.hasValue || !settings.hasValue) {
      return const Center(child: CircularProgressIndicator());
    }
    final preferences = settings.requireValue;
    final opponent = active.valueOrNull?.levelRating;
    return PlayTable(
      saved: active.valueOrNull,
      settings: preferences,
      side: _side,
      epoch: _epoch,
      busy: _openingGame,
      onClock: () => _clock(preferences),
      onConfigure: opponent == null
          ? () => _configure(preferences)
          : () => _profile(opponent),
      onStart: (move) => _openGame(
        () => _start(ref.read(appSettingsProvider).requireValue, move),
      ),
      onContinue: () => _openGame(() => _resume(context, ref)),
      onReplace: () => _openGame(() => _openNewAiGame(context, ref)),
    );
  }

  Widget _more() => Scaffold(
    appBar: AppBar(title: const Text('More')),
    body: MaxWidthBody(
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: ListTile(
              leading: const Icon(Symbols.group_rounded),
              title: const Text('Play (2 local players)'),
              subtitle: const Text('Share this board'),
              trailing: const Icon(Symbols.chevron_right_rounded),
              onTap: _openingGame
                  ? null
                  : () => _openGame(() => _startLocalGame(context, ref)),
            ),
          ),
          const SizedBox(height: 16),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Symbols.palette_rounded),
                  title: const Text('Appearance'),
                  subtitle: const Text('App theme and board colors'),
                  trailing: const Icon(Symbols.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    AppPageRoute(builder: (_) => const AppearanceScreen()),
                  ),
                ),
                const Divider(indent: 56),
                ListTile(
                  leading: const Icon(Symbols.info_rounded),
                  title: const Text('Credits and licences'),
                  trailing: const Icon(Symbols.chevron_right_rounded),
                  onTap: () => showLicensePage(
                    context: context,
                    applicationName: 'Maia Chess',
                    applicationLegalese:
                        'Cburnett pieces by Colin M. L. Burnett. Roboto Flex by the Roboto Flex Project Authors.',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 600;
    final current = ModalRoute.isCurrentOf(context) ?? true;
    final content = IndexedStack(
      key: _stackKey,
      index: _tab,
      children: [
        for (var index = 0; index < _tabs.length; index++)
          TickerMode(
            enabled: current && index == _tab,
            child: !_visited.contains(index)
                ? const SizedBox.shrink()
                : switch (index) {
                    0 => _play(),
                    1 => CampaignScreen(
                      onBusy: (busy) => setState(() => _campaignBusy = busy),
                    ),
                    2 => const HistoryScreen(),
                    _ => _more(),
                  },
          ),
      ],
    );
    return PopScope(
      canPop: _tab == 0 && !_openingGame,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_openingGame) {
          _request?.cancel();
          return;
        }
        if (!_campaignBusy) _select(0);
      },
      child: Scaffold(
        body: wide
            ? Row(
                children: [
                  NavigationRail(
                    selectedIndex: _tab,
                    onDestinationSelected: _select,
                    labelType: NavigationRailLabelType.all,
                    scrollable: true,
                    destinations: [
                      for (final (label, icon) in _tabs)
                        NavigationRailDestination(
                          icon: Icon(icon),
                          selectedIcon: Icon(icon, fill: 1),
                          label: Text(label),
                        ),
                    ],
                  ),
                  Expanded(child: content),
                ],
              )
            : content,
        bottomNavigationBar: wide
            ? null
            : NavigationBar(
                selectedIndex: _tab,
                onDestinationSelected: _select,
                destinations: [
                  for (final (label, icon) in _tabs)
                    NavigationDestination(
                      icon: Icon(icon),
                      selectedIcon: Icon(icon, fill: 1),
                      label: label,
                    ),
                ],
              ),
      ),
    );
  }

  Future<void> _resume(BuildContext context, WidgetRef ref) async {
    final controller = ref.read(gameControllerProvider.notifier);
    final restored = await controller.restoreActiveGame(deferActivation: true);
    if (!context.mounted) return;
    if (!restored) {
      final state = ref.read(gameControllerProvider);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            state.persistenceError ??
                state.engineError ??
                'There is no game to continue.',
          ),
        ),
      );
      return;
    }
    await Navigator.of(
      context,
    ).push(AppPageRoute(builder: (_) => const GameScreen()));
  }

  Future<void> _openNewAiGame(BuildContext context, WidgetRef ref) async {
    if (!await _confirmReplacingActiveGame(context, ref)) return;
    if (!context.mounted) return;
    await Navigator.of(context).push(
      AppPageRoute(
        builder: (_) => NewGameVsAiScreen(
          settings: ref.read(appSettingsProvider).requireValue,
        ),
      ),
    );
  }

  Future<void> _startLocalGame(BuildContext context, WidgetRef ref) async {
    if (!await _confirmReplacingActiveGame(context, ref)) return;
    if (!context.mounted) return;
    final timeControl = await showTimeControlDialog(context);
    if (timeControl == null || !context.mounted) return;
    await ref
        .read(gameControllerProvider.notifier)
        .startTwoPlayers(timeControl: timeControl, deferActivation: true);
    if (!context.mounted) return;
    final error = ref.read(gameControllerProvider).persistenceError;
    if (error != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    await Navigator.of(
      context,
    ).push(AppPageRoute(builder: (_) => const GameScreen()));
  }

  Future<bool> _confirmReplacingActiveGame(
    BuildContext context,
    WidgetRef ref,
  ) async {
    StoredGame? active;
    try {
      active = await ref.read(gameRepositoryProvider).getActiveGame();
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to check autosave: $error')),
        );
      }
      return false;
    }
    if (active == null || !context.mounted) return active == null;
    return await showDialog<bool>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Replace the ongoing game?'),
            content: const Text(
              'Starting another game will remove the current autosave. '
              'You can go back and continue it from the home screen.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('Back'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('Replace'),
              ),
            ],
          ),
        ) ??
        false;
  }
}
