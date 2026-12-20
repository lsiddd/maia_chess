<div align="center">

<img src="assets/branding/app_icon.png" alt="Maia Chess app icon" width="112" height="112">

# Maia Chess

**A human-style opponent, wherever you play.**

Play offline against 16 human-style Maia-3 opponents, from 600 to 2600 Elo.
Use Stockfish for hints, opponent plans, and post-game review.

[![Android 7.0+](https://img.shields.io/badge/Android-7.0%2B-3DDC84?logo=android&logoColor=white)](#get-the-app)
[![Works offline](https://img.shields.io/badge/Play-Offline-187B80)](#why-maia)
[![AGPL v3 or later](https://img.shields.io/badge/License-AGPL_v3%2B-68704B)](LICENSE)

**[Download for Android](https://github.com/lsiddd/maia_chess/releases/latest)** ·
[Screenshots](#a-look-inside) · [How to play](#your-first-game) · [Build from source](#build-from-source)

</div>

Play a quick match against Maia, work your way through the campaign, or share a
board with a friend on one Android device.

## Get the app

**[Download the Android APK →](https://github.com/lsiddd/maia_chess/releases/latest)**

You'll need **Android 7.0 or newer on a 64-bit ARM device (ARM64)**. The Maia-3 79M model comes bundled with the app.

1. Open the download page and select the `.apk` file under **Assets**.
2. Open the downloaded file. If Android asks, allow installation from your
   browser or file manager, then tap **Install**.
3. Open **Maia Chess** to see the board.

Want the newest development build? [Try the nightly](https://github.com/lsiddd/maia_chess/releases/tag/nightly),
built after verified changes to `main`, on a daily schedule at 06:17 UTC, or on demand.
The nightly title shows when the APK was built in UTC.

## A look inside

<table>
  <tr>
    <th align="center" width="33%">Play the first move</th>
    <th align="center" width="33%">Meet Maia</th>
    <th align="center" width="33%">Resume a game</th>
  </tr>
  <tr>
    <td align="center"><a href="docs/images/home-light.png"><img src="docs/images/home-light.png" alt="White’s e-pawn selected with e3 and e4 highlighted on the Play tab" width="100%"></a></td>
    <td align="center"><a href="docs/images/setup-dark.png"><img src="docs/images/setup-dark.png" alt="Maia 1100 with two rated games, a win and a draw, and Random selected" width="100%"></a></td>
    <td align="center"><a href="docs/images/resume.png"><img src="docs/images/resume.png" alt="Saved position after 12…Nd7 with both clocks paused and the Continue button" width="100%"></a></td>
  </tr>
  <tr>
    <th align="center" width="33%">Play against Maia</th>
    <th align="center" width="33%">Explore Maia’s plans</th>
    <th align="center" width="33%">Review a mistake</th>
  </tr>
  <tr>
    <td align="center"><a href="docs/images/game.png"><img src="docs/images/game.png" alt="White to move against Maia 1100 with both clocks and training tools visible" width="100%"></a></td>
    <td align="center"><a href="docs/images/plans.png"><img src="docs/images/plans.png" alt="Arrows show possible moves for Black’s bishop and queen" width="100%"></a></td>
    <td align="center"><a href="docs/images/review.png"><img src="docs/images/review.png" alt="Stockfish shows how Black can force mate after 2. g4" width="100%"></a></td>
  </tr>
</table>

<details>
<summary>Campaign, game history and performance</summary>

<table>
  <tr>
    <th align="center" width="33%">Climb the campaign</th>
    <th align="center" width="33%">Revisit games</th>
    <th align="center" width="33%">Track your rating</th>
  </tr>
  <tr>
    <td align="center"><a href="docs/images/campaign.png"><img src="docs/images/campaign.png" alt="Campaign progress with Maia 600 unlocked and the next two levels locked" width="100%"></a></td>
    <td align="center"><a href="docs/images/library.png"><img src="docs/images/library.png" alt="Games tab with a saved position and completed games available for replay" width="100%"></a></td>
    <td align="center"><a href="docs/images/stats.png"><img src="docs/images/stats.png" alt="Performance chart, winning streaks and rated results by Maia level" width="100%"></a></td>
  </tr>
</table>

</details>

## Why Maia?

Maia-3 learns from real human games. It uses the selected opponent rating to
predict the moves a person at that level is likely to play. [Maia-3 project](https://github.com/CSSLab/maia3)

| What you want to do | What Maia Chess offers |
| --- | --- |
| ♟️ Find an opponent | Play any of 16 Maia-3 levels as White, Black, or a randomly assigned side. |
| 🏁 Work toward a goal | Start at Maia-3 600 and unlock higher campaign levels as you win. |
| 💡 Explore a position | Ask for a hint, inspect attacked pieces, or view possible opponent plans. |
| 🔍 Learn from a game | Review key moments with Stockfish, explore alternatives, and retry mistakes offline. |
| 🤝 Play with a friend | Two players, one phone. Tap or drag pieces and rotate the board. |
| 📚 Revisit a game | Resume your autosave, replay saved games, and import or share PGN files. |
| 📈 Follow your progress | See your personal in-app rating, winning streaks, and results by Maia level. |
| 🎨 Set the mood | Pick a light, dark, or system theme and one of four tonal board palettes. |

## Your first game

- **Play** opens on a ready board. With White, your first legal move starts
  the game. With Black, tap **Play as Black** to watch Maia open. Selecting
  a piece alone creates no game.
- Tap **Maia** or the side and time controls to choose a level from 600 to
  2600. **Apply** remembers the level and clock. The initial defaults are 600
  and unlimited time. A new match draws your colour again, including a rematch.
  You can choose White or Black for one game.
- **Campaign** starts at level 600. Choose a colour or keep Random in **Game
  setup**. Win two rated games as White and two as Black at each level to
  unlock the next opponent. Campaign games disable hints, attacks, plans and undo.
- **Games** includes replay, PGN, filters and **My performance**. Maia's
  profile links to your rated games against that level, including campaign
  games. Assisted games stay in the library and do not affect this score.
- **More** includes local two-player games, appearance and credits.

Tap a piece and its destination, or drag it to a legal square. Use **More** to
rotate the board, save the game, or change its appearance.

Choose **Unlimited time** or **Clock** before starting any mode. With a clock,
set **Minutes per player** and **Increment in seconds** (0–180 each). The
increment is added after every legal move. With zero minutes, each player
starts with one increment; a clock cannot have both values set to zero.

Both clocks appear near the board and highlight the active side. In the wide
landscape layout, they sit beside the board. Running out of time ends the game
in a draw if the opponent has insufficient mating material, and in a loss
otherwise. Clocks pause when you leave the game, open appearance settings, or
background the app, and resume with the saved balances. Restart and rematch
keep the time control. Undo retains the remaining time without a refund.

The app keeps one ongoing game and saves it automatically after each move.
The table shows the saved position, last move and remaining time. Tap
**Continue** to resume any mode, including after backgrounding the app.
Starting a new game replaces the autosave after confirmation.

**More → Resign** ends the game after confirmation. Against Maia-3, you can
resign on either turn; in local play, the side to move resigns. The result stays
in your history and follows the usual rated-game and campaign rules.

### Practise with a little help

The toolbar keeps useful tools within reach:

| Tool | How to use it |
| --- | --- |
| **Undo** | Try a different idea. Against Maia, return to your previous decision; in local play, take back one move. |
| **Hint** | An amber outline marks the piece Stockfish suggests moving. Work out where you'd like to play it. |
| **Attacks** | Spot attacked pieces: a single border for pieces without geometric defence and a double border for defended pieces. Use **More** to show your pieces only or both sides. |
| **Plans** | Explore up to three possible opponent continuations. Tap the counter to cycle through them. |
| **More** | Rotate, restart, resign, save, customise the board, or open the tool guide. |

Your in-app rating tracks completed, unassisted games against Maia. Campaign
progress uses eligible campaign games. In free play against Maia, hints,
attacks, plans, and undo make the game unrated. The tools are also available in
local two-player games.

### Keep a chess notebook

Open **Games** to replay your games move by move. Import a PGN
from your files, or export a game to share it with a friend or open it in another
chess app. During a live game, tap the move history to review the position;
**Current position** brings you back to play.

Choose **Review game** after a game or from the replay of a completed or
imported game. Stockfish scans the game on the device and shows an evaluation
graph, accuracy and average centipawn loss by side, and annotated moves.
Jump to a key move to compare the best move with the played continuation.
You can play alternative moves on the board, analyze a position more deeply,
retry mistakes for either side, or export the review as an annotated PGN.
Full review supports up to 400 half-moves. Longer games still support
individual position analysis.

The library shows 50 games per page. PGN imports accept a single game up to
4 MiB, with at most 20,000 moves including variations and 64 nested variation
levels.

Open **My performance** to see your rating history, current and best winning
streaks, and results against each Maia level.

## Your board, your pace

Choose **Appearance** from the **More** tab or from the
in-game **More** menu. Match the app to your phone's theme, or select light or
dark mode. Choose a **Amber**, **Azure**, **Sage**, or **Violet** board with
Cburnett pieces. Your settings also carry over to game replays.
Material 3 uses system colours on supported Android devices and a violet seed
elsewhere. The board tones stay independent of the system palette.

The board works in portrait and landscape, supports tap and drag controls,
and includes square labels and accessibility announcements. The screen stays
awake while you play. Reduced-motion preferences, larger text, and Android
back navigation are supported.

Your games, settings, statistics, and campaign progress are stored on your
device. You can play without an account or an internet connection and take
your games with you using PGN export.

<details>
<summary><strong>Need a hand?</strong></summary>

- **Maia takes a moment to start:** the first AI game loads the 79M
  model. Give it a few seconds; use **Try again** if the app offers it.
- **A hint or plan needs another try:** tap **Hint** again, or switch **Plans**
  off and on.
- **Android won't install an update:** updates need the same signing key as
  the installed app. Export your games as PGN before uninstalling an older
  installation, since uninstalling removes its local data.
- **Something else went wrong:** [open an issue](https://github.com/lsiddd/maia_chess/issues)
  with your Android version, app version, and the steps to reproduce it.

</details>

## Build from source

Maia Chess is built with **Flutter and Dart**. **ONNX Runtime** runs one
bundled **Maia-3 79M** model in a Dart isolate for all opponent levels.
**Stockfish** loads on demand for assistance and review. **Riverpod** manages
app state, and **Drift/SQLite** stores games locally, saving move history
incrementally and loading moves only when a game is opened from the library.

<details>
<summary><strong>Developer setup and build commands</strong></summary>

Use the toolchain pinned in [.github/workflows/ci.yaml](.github/workflows/ci.yaml):

| Tool | Version |
| --- | --- |
| Flutter / Dart | Flutter 3.47.4 / Dart 3.13.3 |
| Java | JDK 17 |
| Gradle / AGP / Kotlin | 9.3.1 / 9.1.0 / 2.3.20 (AGP built-in) |
| Android SDK / build tools | Platform 36 / 36.0.0 |
| Android NDK | 28.2.13676358 |
| CMake | 3.22.1 |

Install Flutter and the Android SDK, add their tools to `PATH`, and configure
`ANDROID_HOME` if your SDK is outside its default location.

```sh
git clone https://github.com/lsiddd/maia_chess.git
cd maia_chess
git lfs install
git lfs pull
sdkmanager 'platform-tools' 'platforms;android-36' 'build-tools;36.0.0' 'ndk;28.2.13676358' 'cmake;3.22.1'
flutter doctor --android-licenses
flutter doctor -v
flutter pub get
dart run tool/verify_maia3.dart
flutter devices
flutter run -d DEVICE
```

Replace `DEVICE` with your connected ARM64 Android device or emulator ID.
Dependency setup and the native build use the internet, for Flutter and native dependencies. The final ONNX model is versioned in
Git LFS; no Python or model conversion is required to build or run the app.

To build an ARM64 APK:

```sh
flutter build apk --release --split-per-abi --target-platform android-arm64
dart run tool/verify_apk.dart build/app/outputs/flutter-apk/app-arm64-v8a-release.apk
```

The APK is written to `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`.
Configure `android/app/key.properties` for release signing. Local builds use
the debug key when that file is absent. CI publishes stable and nightly builds
after native acceptance on an Android emulator and verification of the signed
ARM64 APK. [Android releases](docs/android-releases.md)

Run Android builds and integration tests sequentially. After integration tests,
use the normal build command to refresh plugin registration.

</details>

## Join in

Have an idea, found a bug, or want to help? [Open an issue](https://github.com/lsiddd/maia_chess/issues)
or send a pull request. If you enjoy the app, a GitHub star helps other players
find it.

- [Contributing](CONTRIBUTING.md): checks, tests, code generation, and contribution conventions.
- [Architecture](docs/architecture.md): app state, storage, and engine integration.
- [Android releases](docs/android-releases.md): build, signing, and release workflow.

## Licence and credits

Copyright (C) 2026 Maia Chess contributors. Original project code, documentation,
and assets are licensed under the **GNU Affero General Public License, version 3
or any later version (`AGPL-3.0-or-later`)**. See [LICENSE](LICENSE).

Built with the work of the [Maia researchers](https://github.com/CSSLab/maia3),
[ONNX Runtime](https://github.com/microsoft/onnxruntime),
[Stockfish](https://github.com/official-stockfish/Stockfish), and
[dartchess](https://github.com/lichess-org/dartchess). The piece set is by Colin M. L. Burnett.

Third-party components retain their original licences. See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for their attribution and terms.
