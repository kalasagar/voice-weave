import 'package:flutter/foundation.dart';

/// Debug builds only: lets the file-driven review harness switch the open
/// meeting's tab in whichever UI is running (0 summary, 1 notes, 2 transcript).
final debugMeetingTab = ValueNotifier<int>(0);

/// Harness only: which Settings section to show.
final debugSettingsSection = ValueNotifier<String>('');

/// Harness only: index of the vocabulary suggestion to open (-1 none).
final debugOpenSuggestion = ValueNotifier<int>(-1);

/// Review harness: 'deldlg', 'review', 'bulkdlg', 'dictdlg'. Debug builds only.
final debugUiAction = ValueNotifier<String>('');
