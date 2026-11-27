// Pure helpers for the Hermes relay voice (`POST /api/audio/speak`).
//
// No Flutter or plugin imports on purpose: everything here is plain Dart so it
// can be unit-tested without a device.
import 'dart:convert';
import 'dart:typed_data';

/// Removes Markdown that a text-to-speech voice would read out loud
/// ("asterisk asterisk", raw URLs, code fences) while keeping the words.
String cleanForSpeech(String input) {
  var text = input;
  // Fenced code blocks are noise when spoken.
  text = text.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
  // Images and links: keep the visible label only.
  text = text.replaceAllMapped(
    RegExp(r'!?\[([^\]]*)\]\([^)]*\)'),
    (m) => m.group(1) ?? '',
  );
  // Bare URLs.
  text = text.replaceAll(RegExp(r'https?://\S+'), ' ');
  // Inline code: keep the code text, drop the backticks.
  text = text.replaceAll('`', '');
  // Headings, blockquotes and list bullets at the start of a line.
  text = text.replaceAll(RegExp(r'^\s{0,3}#{1,6}\s*', multiLine: true), '');
  text = text.replaceAll(RegExp(r'^\s*>\s?', multiLine: true), '');
  text = text.replaceAll(RegExp(r'^\s*[-*+]\s+', multiLine: true), '');
  // Emphasis markers.
  text = text.replaceAll(RegExp(r'(\*\*|__|\*|~~)'), '');
  // Table pipes and horizontal rules.
  text = text.replaceAll(RegExp(r'^\s*[-=_*]{3,}\s*$', multiLine: true), ' ');
  text = text.replaceAll('|', ' ');
  // Collapse whitespace.
  text = text.replaceAll(RegExp(r'[ \t]+'), ' ');
  text = text.replaceAll(RegExp(r'\s*\n\s*'), '\n');
  return text.trim();
}

/// Splits [text] into pieces of at most [maxChars], preferring sentence ends,
/// then line breaks, then spaces. The first piece is kept short
/// ([firstMaxChars]) so playback can start quickly.
List<String> splitForSpeech(
  String text, {
  int maxChars = 380,
  int firstMaxChars = 160,
}) {
  final cleaned = text.trim();
  if (cleaned.isEmpty) return const [];
  final pieces = <String>[];
  var rest = cleaned;
  var limit = firstMaxChars < maxChars ? firstMaxChars : maxChars;
  while (rest.isNotEmpty) {
    if (rest.length <= limit) {
      pieces.add(rest.trim());
      break;
    }
    final window = rest.substring(0, limit);
    var cut = _lastBoundary(window);
    if (cut <= 0) cut = limit;
    final piece = rest.substring(0, cut).trim();
    if (piece.isNotEmpty) pieces.add(piece);
    rest = rest.substring(cut).trimLeft();
    limit = maxChars;
  }
  return pieces.where((p) => p.isNotEmpty).toList(growable: false);
}

int _lastBoundary(String window) {
  // Sentence end followed by whitespace, or a line break.
  var best = -1;
  for (final m in RegExp(r'[.!?…]["”’)\]]*\s|\n').allMatches(window)) {
    best = m.end;
  }
  if (best > 0) return best;
  final space = window.lastIndexOf(' ');
  return space > 0 ? space + 1 : -1;
}

/// Decodes the `data_url` from a `/api/audio/speak` response body
/// (`{"ok": true, "data_url": "data:audio/mpeg;base64,...."}`).
/// Returns null for anything that is not a usable audio payload.
Uint8List? audioBytesFromSpeakBody(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is! Map) return null;
    if (decoded['ok'] != true) return null;
    final url = decoded['data_url'];
    if (url is! String || !url.startsWith('data:audio/')) return null;
    final comma = url.indexOf(',');
    if (comma < 0) return null;
    final header = url.substring(0, comma);
    if (!header.contains(';base64')) return null;
    final bytes = base64Decode(url.substring(comma + 1));
    return bytes.isEmpty ? null : Uint8List.fromList(bytes);
  } catch (_) {
    return null;
  }
}
