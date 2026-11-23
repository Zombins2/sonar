# Sonar for Samsung TVs

The whole app comes from the parent folder (`package:sonar`). This folder adds
what a Samsung TV (Tizen) needs: the Tizen runner, Samsung's Tizen plugin
packages, the TV player (`../packages/just_audio_tizen`) and the TV's own
sqlite3. See [docs/TV_PLAN.md](../docs/TV_PLAN.md) for the design and the
setup (developer mode, Tizen SDK, Samsung certificate).

```bash
flutter-tizen run --release --dart-define=SONAR_TV=true
```
