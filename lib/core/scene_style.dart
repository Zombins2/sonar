/// Lyric scenes: moving backgrounds in the cover's colours, drawn live
/// (docs/VISUALS_PLAN.md). Plain Canvas drawing, not fragment shaders:
/// Samsung TVs draw nothing for a shader (checked on the TV), and these run
/// at 60 fps there.
enum SceneStyle {
  lavaLamp('Lava lamp'),
  aurora('Aurora'),
  gradientDrift('Gradient drift');

  const SceneStyle(this.label);
  final String label;
}

/// What the "Moving background" setting holds: off, one style for every
/// song, or [auto] (each song gets its own, the same one every time).
const sceneOff = 'off';
const sceneAuto = 'auto';

/// The style for [songId] under [setting], or null when scenes are off.
SceneStyle? sceneFor(String setting, String songId) {
  if (setting == sceneAuto) {
    // A small stable hash (String.hashCode may change between runs).
    var h = 0;
    for (final c in songId.codeUnits) {
      h = (h * 31 + c) & 0x7fffffff;
    }
    return SceneStyle.values[h % SceneStyle.values.length];
  }
  return SceneStyle.values.where((s) => s.name == setting).firstOrNull;
}

