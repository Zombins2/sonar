// Matching names written different ways: across Navidrome, Deezer,
// MusicBrainz and other people's file names.

final _notLetterOrDigit = RegExp(r'[^\p{L}\p{N}]', unicode: true);

/// A name for matching: lower case, letters and digits only.
String plainName(String s) => s.toLowerCase().replaceAll(_notLetterOrDigit, '');

/// Two [plainName]s that are the same name, or one a longer form of the
/// other: "BULLY" and "BULLY (Deluxe)", "Kirk Franklin & The Family" and
/// "Kirk Franklin". Names too short to tell ("Ye") must match whole.
bool sameName(String a, String b) => a == b || (a.length >= 4 && b.length >= 4 && (a.startsWith(b) || b.startsWith(a)));
