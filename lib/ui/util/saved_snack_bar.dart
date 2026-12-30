import 'package:material_ui/material_ui.dart';

/// Shows [message] as a short floating bar in place of whatever bar is up.
/// Takes the messenger so it still works after the calling route has popped.
void showBriefSnackBar(ScaffoldMessengerState messenger, String message) {
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 2),
    ));
}

/// The confirmation after saving a piece of equipment.
void showSavedSnackBar(ScaffoldMessengerState messenger) =>
    showBriefSnackBar(messenger, 'Saved');
