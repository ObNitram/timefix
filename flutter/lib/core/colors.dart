import 'dart:math' as math;

import 'package:flutter/material.dart';

/// A named color from the Google Calendar palette.
class PaletteColor {
  const PaletteColor(this.key, this.color, {this.googleEventColorId});

  /// Stable key used for translations ("tomato", "basil", ...).
  final String key;
  final Color color;

  /// Matching Google Calendar event `colorId`, if any.
  final String? googleEventColorId;
}

/// The 24 colors Google Calendar proposes for calendars and events. Its API
/// gives an event `colorId` to the first eleven only. The app's default colors
/// are taken here by position: do not reorder (see [pickerPalette]).
const List<PaletteColor> calendarPalette = [
  PaletteColor('tomato', Color(0xFFD50000), googleEventColorId: '11'),
  PaletteColor('flamingo', Color(0xFFE67C73), googleEventColorId: '4'),
  PaletteColor('tangerine', Color(0xFFF4511E), googleEventColorId: '6'),
  PaletteColor('banana', Color(0xFFF6BF26), googleEventColorId: '5'),
  PaletteColor('sage', Color(0xFF33B679), googleEventColorId: '2'),
  PaletteColor('basil', Color(0xFF0B8043), googleEventColorId: '10'),
  PaletteColor('peacock', Color(0xFF039BE5), googleEventColorId: '7'),
  PaletteColor('blueberry', Color(0xFF3F51B5), googleEventColorId: '9'),
  PaletteColor('lavender', Color(0xFF7986CB), googleEventColorId: '1'),
  PaletteColor('grape', Color(0xFF8E24AA), googleEventColorId: '3'),
  PaletteColor('graphite', Color(0xFF616161), googleEventColorId: '8'),
  PaletteColor('radicchio', Color(0xFFAD1457)),
  PaletteColor('cherryBlossom', Color(0xFFD81B60)),
  PaletteColor('pumpkin', Color(0xFFEF6C00)),
  PaletteColor('mango', Color(0xFFF09300)),
  PaletteColor('citron', Color(0xFFE4C441)),
  PaletteColor('avocado', Color(0xFFC0CA33)),
  PaletteColor('pistachio', Color(0xFF7CB342)),
  PaletteColor('eucalyptus', Color(0xFF009688)),
  PaletteColor('cobalt', Color(0xFF4285F4)),
  PaletteColor('wisteria', Color(0xFFB39DDB)),
  PaletteColor('amethyst', Color(0xFF9E69AF)),
  PaletteColor('cocoa', Color(0xFF795548)),
  PaletteColor('birch', Color(0xFFA79B8E)),
];

/// [calendarPalette] in the order it is shown: neighbours look alike.
final List<PaletteColor> pickerPalette = [
  for (final key in const [
    'radicchio', 'cherryBlossom', 'tomato', 'flamingo', 'pumpkin', 'tangerine', 'mango', 'banana', //
    'citron', 'avocado', 'pistachio', 'basil', 'eucalyptus', 'sage', 'peacock', 'cobalt', //
    'blueberry', 'lavender', 'wisteria', 'amethyst', 'grape', 'cocoa', 'graphite', 'birch', //
  ])
    calendarPalette.firstWhere((p) => p.key == key),
];

/// The palette entry of [color], or null for a color chosen elsewhere.
PaletteColor? paletteColorOf(Color color) {
  for (final p in calendarPalette) {
    if (p.color == color) return p;
  }
  return null;
}

const Color googleBlue = Color(0xFF1A73E8);

Color? colorForGoogleEventColorId(String? id) {
  if (id == null) return null;
  for (final p in calendarPalette) {
    if (p.googleEventColorId == id) return p.color;
  }
  return null;
}

/// Closest Google event colorId for an arbitrary color.
String googleEventColorIdFor(Color color) {
  PaletteColor best = calendarPalette.first;
  double bestDist = double.infinity;
  for (final p in calendarPalette.where((p) => p.googleEventColorId != null)) {
    final dr = p.color.r - color.r;
    final dg = p.color.g - color.g;
    final db = p.color.b - color.b;
    final dist = dr * dr + dg * dg + db * db;
    if (dist < bestDist) {
      bestDist = dist;
      best = p;
    }
  }
  return best.googleEventColorId!;
}

Color parseHexColor(String? hex, {Color fallback = googleBlue}) {
  if (hex == null) return fallback;
  var h = hex.trim().replaceFirst('#', '');
  if (h.length == 6) h = 'FF$h';
  if (h.length != 8) return fallback;
  final v = int.tryParse(h, radix: 16);
  return v == null ? fallback : Color(v);
}

/// Text color readable on top of [background]: white, as on Google's palette,
/// when its contrast is enough for small text (WCAG AA, 4.5:1). On lighter
/// colors a dark gray, or black, always is.
Color onColor(Color background) {
  final opaque = background.withValues(alpha: 1);
  for (final color in const [Colors.white, Color(0xFF1F1F1F)]) {
    if (contrastRatio(color, opaque) >= 4.5) return color;
  }
  return Colors.black;
}

/// Color of an event that is over, on [surface].
Color pastColor(Color color, Color surface) =>
    Color.alphaBlend(color.withValues(alpha: 0.45), surface);

/// WCAG contrast between two opaque colors, from 1 (same) to 21 (black on
/// white).
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
}
