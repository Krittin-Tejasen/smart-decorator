import 'package:flutter/material.dart';

/// The app's palette, named by role. Deliberately only black, white and greys:
/// every color on screen comes from a room photo or from a color the user can
/// pick.
class AppColors {
  static const background = Colors.white;

  /// Neutral fill behind photos, placeholders and disabled controls.
  static const wash = Color(0xFFEEEFF0);

  static const line = Color(0xFFE0E2E3);

  /// Outline of something you can tap (3:1 on white).
  static const outline = Color(0xFF8B8F92);

  static const ink = Colors.black;
  static const muted = Color(0xFF55595C);

  /// Choices that are not picked. Large text and icons only (3:1 on white).
  static const faint = Color(0xFF909497);

  /// Dark glass behind controls that sit on a photo.
  static const glass = Color(0x7A141414);

  static const success = Color(0xFF1D6B43);
  static const warning = Color(0xFF8A4B00);
  static const danger = Color(0xFFB3261E);
}

/// Corner radii for thumbnails and panels. Large photos run to the screen edge
/// and buttons are pills, so neither needs one.
class AppRadius {
  static const photo = 8.0;
  static const panel = 12.0;
}
