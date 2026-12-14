import 'dart:math' as math;

import 'package:dartchess/dartchess.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';

import '../../../core/widgets/error_state_card.dart';
import '../../../data/providers.dart';
import '../../../data/repositories/game_repository.dart';
import '../../../data/repositories/settings_repository.dart';
import '../../difficulty/presentation/opponent.dart';
import '../../difficulty/presentation/side_picker.dart';
import '../application/game_clock.dart';
import '../application/game_controller.dart';
import 'chess_board_widget.dart';
import 'game_clocks.dart';
import 'time_control_picker.dart';

final drawSideProvider = Provider<Side Function()>(
  (ref) => SideChoice.random.resolve,
);

class PlayTable extends StatelessWidget {
  const PlayTable({
    super.key,
    required this.saved,
    required this.settings,
    required this.busy,
    required this.side,
    required this.epoch,
    required this.onConfigure,
    required this.onClock,
    required this.onStart,
    required this.onContinue,
    required this.onReplace,
  });
  final GameSummary? saved;
  final StoredAppSettings settings;
  final Side side;
  final bool busy;
  final int epoch;
  final VoidCallback onConfigure;
  final VoidCallback onClock;
  final ValueChanged<NormalMove?> onStart;
  final VoidCallback onContinue;
  final VoidCallback onReplace;

  @override
  Widget build(BuildContext context) {
    final game = saved;
    final orientation = game == null ? side : game.playerSide ?? Side.white;
    final rating = game == null
        ? settings.defaultLevelRating
        : game.levelRating;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final white = orientation == Side.white;
    Chess position = Chess.initial;
    if (game != null) {
      try {
        position = Chess.fromSetup(Setup.parseFen(game.currentFen!));
      } catch (_) {
        return SafeArea(
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ErrorStateCard(
                  message: 'The saved position could not be displayed.',
                  onRetry: onContinue,
                  retryLabel: 'Try to restore',
                ),
                TextButton(
                  onPressed: busy ? null : onReplace,
                  child: const Text('New game'),
                ),
              ],
            ),
          ),
        );
      }
    }
    final last = game?.lastUci == null ? null : Move.parse(game!.lastUci!);
    final board = ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: game != null || !white
          ? StaticChessBoardWidget(
              position: position,
              orientation: orientation,
              lastMove: last is NormalMove ? last : null,
            )
          : ProviderScope(
              key: ValueKey(epoch),
              overrides: [
                gameControllerProvider.overrideWith(
                  () => GameController(onOpeningMove: onStart),
                ),
              ],
              child: const ChessBoardWidget(),
            ),
    );
    final top = Card(
      color: colors.surfaceContainer,
      child: ListTile(
        key: const Key('opponent'),
        onTap: rating != null && !busy ? onConfigure : null,
        leading: rating == null
            ? const CircleAvatar(child: Icon(Symbols.group_rounded))
            : MaiaMark(rating: rating, size: 48),
        title: Text(
          rating == null ? 'Local game' : 'Maia · $rating',
          style: theme.textTheme.titleLarge,
        ),
        subtitle: game != null
            ? Text(game.campaignMode ? 'Campaign · Paused' : 'Game paused')
            : _Record(rating: rating!),
        trailing: game == null
            ? const Icon(Symbols.tune_rounded)
            : Icon(Symbols.pause_circle_rounded, color: colors.primary),
      ),
    );
    final turn = position.turn == Side.white ? 'White' : 'Black';
    final actions = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (game == null) ...[
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              ActionChip(
                avatar: Icon(Symbols.chess_pawn_rounded, fill: white ? 0 : 1),
                label: Text(white ? 'White' : 'Black'),
                onPressed: busy ? null : onConfigure,
              ),
              ActionChip(
                avatar: Icon(
                  settings.defaultClockEnabled
                      ? Symbols.timer_rounded
                      : Symbols.all_inclusive_rounded,
                ),
                label: Text(timeControlLabel(settings.timeControl)),
                onPressed: busy ? null : onClock,
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (busy || white)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (!busy) ...[
                    Icon(
                      Symbols.touch_app_rounded,
                      size: 20,
                      color: colors.primary,
                    ),
                    const SizedBox(width: 8),
                  ],
                  Flexible(
                    child: Text(
                      busy ? 'Preparing Maia…' : 'Move a piece to play',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            FilledButton.icon(
              key: const Key('play-black'),
              onPressed: busy ? null : () => onStart(null),
              icon: const Icon(Symbols.play_arrow_rounded, fill: 1),
              label: const Text('Play as Black'),
            ),
        ] else ...[
          if (game.whiteTimeMs != null && game.blackTimeMs != null)
            GameClocks(
              orientation: orientation,
              frozen: ClockReading(
                whiteMs: game.whiteTimeMs!,
                blackMs: game.blackTimeMs!,
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Text(
              [
                if (game.lastSan != null)
                  '${(game.moveCount + 1) ~/ 2}${game.moveCount.isEven ? '...' : '.'} ${game.lastSan}',
                '$turn to move',
              ].join('   ·   '),
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
          ),
          FilledButton.icon(
            onPressed: busy ? null : onContinue,
            icon: const Icon(Symbols.play_arrow_rounded, fill: 1),
            label: Text(busy ? 'Opening game…' : 'Continue'),
          ),
          TextButton.icon(
            onPressed: busy ? null : onReplace,
            icon: const Icon(Symbols.add_rounded),
            label: const Text('New game'),
          ),
        ],
        if (busy)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: LinearProgressIndicator(semanticsLabel: 'Preparing game'),
          ),
      ],
    );
    return SafeArea(
      child: AbsorbPointer(
        absorbing: busy,
        child: LayoutBuilder(
          builder: (context, bounds) {
            final wide =
                bounds.maxWidth > bounds.maxHeight + 100 &&
                bounds.maxWidth >= 540;
            if (wide) {
              return Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      flex: 6,
                      child: AspectRatio(aspectRatio: 1, child: board),
                    ),
                    const SizedBox(width: 20),
                    Flexible(
                      flex: 5,
                      child: SingleChildScrollView(
                        child: Column(
                          children: [top, const SizedBox(height: 20), actions],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }
            final width = math.max(
              1.0,
              math.min(
                bounds.maxWidth - 24,
                math.min(620.0, math.max(272.0, bounds.maxHeight - 260)),
              ),
            );
            return SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: bounds.maxHeight),
                child: Center(
                  child: SizedBox(
                    width: width,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          top,
                          const SizedBox(height: 16),
                          AspectRatio(aspectRatio: 1, child: board),
                          const SizedBox(height: 12),
                          actions,
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Record extends ConsumerWidget {
  const _Record({required this.rating});
  final int rating;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final record = ref.watch(opponentRecordProvider(rating));
    final score = record.valueOrNull?.score;
    if (score == null || score.total == 0) {
      return const Text('Human-style chess AI');
    }
    return Text(
      '${score.wins} W  ·  ${score.draws} D  ·  ${score.losses} L',
      semanticsLabel:
          'Rated games: ${score.wins} wins, ${score.draws} draws and ${score.losses} losses',
    );
  }
}
