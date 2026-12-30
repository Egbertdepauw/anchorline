import 'package:material_ui/material_ui.dart';

import 'omarchy_colors.dart';

/// Omarchy "Hackerman" — themes/hackerman/colors.toml, read 2026-10-06.
/// Its "red", "yellow" and "orange" are all greens, and blue and magenta
/// are nearly identical, so cells keep the Wreck colours. Its "yellow" is a
/// teal too close to the cell 1 green, so the PPO2 trace keeps the Wreck
/// colour.
const OmarchyColors hackermanColors = OmarchyColors(
  accent: Color(0xFF82FB9C),
  selection: Color(0xFF1F253A),
  muted: Color(0xFF2D3450),
  background: Color(0xFF0B0C16),
  darkBackground: Color(0xFF080910),
  darkerBackground: Color(0xFF06060C),
  lighterBackground: Color(0xFF151828),
  foreground: Color(0xFFDDF7FF),
  darkForeground: Color(0xFF6A6E95),
  lightForeground: Color(0xFFB5C5DB),
  brightForeground: Color(0xFFDDF7FF),
  red: Color(0xFF50F872),
  yellow: Color(0xFF50F7D4),
  orange: Color(0xFF50F7A3),
  green: Color(0xFF4FE88F),
  cyan: Color(0xFF7CF8F7),
  blue: Color(0xFF829DD4),
  magenta: Color(0xFF86A7DF),
  brown: Color(0xFF287B51),
  brightRed: Color(0xFF85FF9D),
  brightYellow: Color(0xFFA4FFEC),
  brightGreen: Color(0xFF9CF7C2),
  brightCyan: Color(0xFFD1FFFE),
  brightBlue: Color(0xFFC4D2ED),
  brightMagenta: Color(0xFFCDDBF4),
  useOwnCellColors: false,
  useOwnPpo2Color: false,
);
