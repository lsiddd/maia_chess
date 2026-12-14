import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_symbols_icons/symbols.dart';
import '../../../data/providers.dart';
import '../../stats/domain/player_stats.dart';

/// A single identity for the same opponent in the table, profile and game.
class MaiaMark extends StatefulWidget {
  const MaiaMark({super.key, required this.rating, this.size = 56});
  final int rating;
  final double size;
  @override
  State<MaiaMark> createState() => _MaiaMarkState();
}

class _MaiaMarkState extends State<MaiaMark>
    with SingleTickerProviderStateMixin {
  late final _scale = AnimationController.unbounded(vsync: this, value: 1);
  @override
  void didUpdateWidget(MaiaMark oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.rating != widget.rating) {
      if (MediaQuery.disableAnimationsOf(context)) {
        _scale.value = 1;
      } else {
        _scale.animateWith(
          SpringSimulation(
            const SpringDescription(mass: 1, stiffness: 500, damping: 29),
            .78,
            1,
            0,
          ),
        );
      }
    }
  }

  @override
  void dispose() {
    _scale.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return ScaleTransition(
      scale: _scale,
      child: Container(
        width: widget.size,
        height: widget.size,
        decoration: BoxDecoration(
          color: colors.primary,
          borderRadius: BorderRadius.only(
            topLeft: Radius.circular(widget.size * .48),
            bottomRight: Radius.circular(widget.size * .48),
            topRight: Radius.circular(widget.size * .22),
            bottomLeft: Radius.circular(widget.size * .22),
          ),
        ),
        child: Icon(
          Symbols.chess_knight_rounded,
          fill: 1,
          size: widget.size * .68,
          color: colors.onPrimary,
        ),
      ),
    );
  }
}

class OpponentProfile extends ConsumerWidget {
  const OpponentProfile({super.key, required this.rating, this.onHistory});
  final int rating;
  final VoidCallback? onHistory;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final record = ref.watch(opponentRecordProvider(rating));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            MaiaMark(rating: rating),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Maia · $rating', style: theme.textTheme.headlineSmall),
                  Text(
                    'Human-style chess AI',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        record.when(
          loading: () => const LinearProgressIndicator(),
          error: (_, _) => TextButton(
            onPressed: () => ref.invalidate(opponentRecordProvider(rating)),
            child: const Text('Retry loading record'),
          ),
          data: (record) {
            final score = record.score;
            final result = switch (record.lastResult) {
              PlayerGameOutcome.win => 'Win',
              PlayerGameOutcome.loss => 'Loss',
              PlayerGameOutcome.draw => 'Draw',
              null => '',
            };
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    for (final (label, value) in [
                      ('You', score.wins),
                      ('Draws', score.draws),
                      ('Maia', score.losses),
                    ])
                      Expanded(
                        child: Card(
                          color: label == 'You'
                              ? theme.colorScheme.secondaryContainer
                              : theme.colorScheme.surfaceContainerHigh,
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Column(
                              children: [
                                Text(
                                  '$value',
                                  style: theme.textTheme.headlineSmall,
                                ),
                                Text(label, style: theme.textTheme.labelLarge),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                if (onHistory != null)
                  TextButton.icon(
                    onPressed: score.total == 0 ? null : onHistory,
                    icon: const Icon(Symbols.history_rounded),
                    label: Text(
                      score.total == 0
                          ? 'No rated games yet'
                          : '${score.total} rated ${score.total == 1 ? "game" : "games"} · Last result: $result',
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
