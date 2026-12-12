import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'copilot_model_client.dart';
import 'local_model_client.dart';
import 'summary_templates.dart';

enum AiProvider { copilot, local }

/// General AI settings. Choose once; every later step uses them automatically.
///
/// Copilot is the default provider but is only used after the user confirms
/// once that transcript text (never audio) is sent to GitHub Copilot.
class AiSettings extends ChangeNotifier {
  AiSettings._(this._file);

  final File _file;
  AiProvider provider = AiProvider.copilot;
  bool copilotConfirmed = true;

  /// True once the user has themselves flipped the Copilot switch; until
  /// then the default (on) applies, so an unrelated settings write cannot
  /// pin it off.
  bool copilotDecided = false;
  String localModel = 'qwen3.5:4b';
  bool autoProcessMeetings = true;
  bool detectMeetings = true;
  bool systemAudioVerified = false;
  bool showFloater = true;
  bool tellSpeakersApart = false;

  /// Load the speech model (and the local summary model) when the app starts,
  /// so the first dictation or summary is not slow.
  bool warmUpModels = true;

  /// Top bar: 'full' (title and search), 'compact' (search icon) or 'hidden'.
  String topBar = 'full';
  bool railLabels = false;
  bool commitmentsRail = true;
  bool developerTools = false;
  bool developmentChecks = false;

  /// The local MCP server answers tool calls. On by default; off makes every
  /// call return an error that says where to turn it back on.
  bool mcpEnabled = true;
  /// Per call app: 'ask' (default), 'always' or 'never', keyed by CallApp.id.
  Map<String, String> appRules = {};

  /// The one-time agreement to the recording terms; recording stays off
  /// until it is given.
  bool recordingConsent = false;
  String? consentAt;
  String templateId = defaultTemplateId;
  List<SummaryTemplate> templates = builtInTemplates;

  SummaryTemplate get template => resolveTemplate(templateId, templates);

  /// Re-reads the markdown template files, so edits apply without a restart.
  Future<void> reloadTemplates() async {
    templates = await TemplateFiles.load();
    notifyListeners();
  }

  static Future<AiSettings> load() async {
    final dir = await getApplicationSupportDirectory();
    final file = File('${dir.path}/VoiceWeave/ai_settings.json');
    final settings = AiSettings._(file);
    try {
      if (await file.exists()) {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map<String, Object?>) {
          settings.provider = raw['provider'] == 'local'
              ? AiProvider.local
              : AiProvider.copilot;
          settings.copilotDecided = raw['copilotDecided'] == true;
          settings.copilotConfirmed =
              !settings.copilotDecided || raw['copilotConfirmed'] == true;
          if (raw['localModel'] is String) {
            settings.localModel = raw['localModel'] as String;
          }
          settings.autoProcessMeetings = raw['autoProcessMeetings'] != false;
          settings.detectMeetings = raw['detectMeetings'] != false;
          settings.systemAudioVerified = raw['systemAudioVerified'] == true;
          settings.showFloater = raw['showFloater'] != false;
          settings.tellSpeakersApart = raw['tellSpeakersApart'] == true;
          settings.warmUpModels = raw['warmUpModels'] != false;
          if (const {'full', 'compact', 'hidden'}.contains(raw['topBar'])) {
            settings.topBar = raw['topBar'] as String;
          }
          settings.railLabels = raw['railLabels'] == true;
          settings.commitmentsRail = raw['commitmentsRail'] != false;
          settings.developerTools = raw['developerTools'] == true;
          settings.developmentChecks = raw['developmentChecks'] == true;
          settings.mcpEnabled = raw['mcpEnabled'] != false;
          settings.recordingConsent = raw['recordingConsent'] == true;
          if (raw['consentAt'] is String) {
            settings.consentAt = raw['consentAt'] as String;
          }
          final rules = raw['appRules'];
          if (rules is Map) {
            settings.appRules = {
              for (final e in rules.entries)
                if (e.key is String &&
                    const {'ask', 'always', 'never'}.contains(e.value))
                  e.key as String: e.value as String,
            };
          }
          if (raw['templateId'] is String) {
            settings.templateId = raw['templateId'] as String;
          }
        }
      }
    } catch (_) {
      // Unreadable settings fall back to defaults rather than blocking the app.
    }
    settings.templates = await TemplateFiles.load();
    return settings;
  }

  /// Copilot needs the one-time confirmation and an installed CLI; otherwise
  /// the local model is used and [explainProvider] says why.
  bool get copilotUsable =>
      provider == AiProvider.copilot &&
      copilotConfirmed &&
      CopilotModelClient.findExecutable() != null;

  String get explainProvider {
    if (provider == AiProvider.local) return 'Local model ($localModel)';
    if (!copilotConfirmed) {
      return 'Local model ($localModel) until Copilot is confirmed';
    }
    if (CopilotModelClient.findExecutable() == null) {
      return 'Local model ($localModel); the Copilot CLI is not installed';
    }
    return 'GitHub Copilot';
  }

  ChatModelClient newClient({
    required bool Function() isMemoryHealthy,
    bool forceLocal = false,
  }) {
    if (copilotUsable && !forceLocal) return CopilotModelClient();
    return LocalModelClient(
      config: LocalModelConfig(host: '127.0.0.1', modelId: localModel),
      isMemoryHealthy: isMemoryHealthy,
    );
  }

  Future<void> update({
    AiProvider? provider,
    bool? copilotConfirmed,
    String? localModel,
    bool? autoProcessMeetings,
    bool? detectMeetings,
    bool? systemAudioVerified,
    bool? showFloater,
    bool? tellSpeakersApart,
    bool? warmUpModels,
    String? templateId,
    String? topBar,
    bool? railLabels,
    bool? commitmentsRail,
    bool? developerTools,
    bool? developmentChecks,
    bool? mcpEnabled,
    Map<String, String>? appRules,
    bool? recordingConsent,
  }) async {
    this.provider = provider ?? this.provider;
    if (copilotConfirmed != null) copilotDecided = true;
    this.copilotConfirmed = copilotConfirmed ?? this.copilotConfirmed;
    this.localModel = localModel ?? this.localModel;
    this.autoProcessMeetings = autoProcessMeetings ?? this.autoProcessMeetings;
    this.detectMeetings = detectMeetings ?? this.detectMeetings;
    this.systemAudioVerified = systemAudioVerified ?? this.systemAudioVerified;
    this.showFloater = showFloater ?? this.showFloater;
    this.tellSpeakersApart = tellSpeakersApart ?? this.tellSpeakersApart;
    this.warmUpModels = warmUpModels ?? this.warmUpModels;
    this.templateId = templateId ?? this.templateId;
    this.topBar = topBar ?? this.topBar;
    this.railLabels = railLabels ?? this.railLabels;
    this.commitmentsRail = commitmentsRail ?? this.commitmentsRail;
    this.developerTools = developerTools ?? this.developerTools;
    this.developmentChecks = developmentChecks ?? this.developmentChecks;
    this.mcpEnabled = mcpEnabled ?? this.mcpEnabled;
    this.appRules = appRules ?? this.appRules;
    if (recordingConsent != null && recordingConsent != this.recordingConsent) {
      this.recordingConsent = recordingConsent;
      consentAt = recordingConsent ? DateTime.now().toIso8601String() : null;
    }
    notifyListeners();
    try {
      await _file.parent.create(recursive: true);
      await _file.writeAsString(
        jsonEncode({
          'provider': this.provider.name,
          'copilotConfirmed': this.copilotConfirmed,
          'copilotDecided': copilotDecided,
          'localModel': this.localModel,
          'autoProcessMeetings': this.autoProcessMeetings,
          'detectMeetings': this.detectMeetings,
          'systemAudioVerified': this.systemAudioVerified,
          'showFloater': this.showFloater,
          'tellSpeakersApart': this.tellSpeakersApart,
          'warmUpModels': this.warmUpModels,
          'templateId': this.templateId,
          'topBar': this.topBar,
          'railLabels': this.railLabels,
          'commitmentsRail': this.commitmentsRail,
          'developerTools': this.developerTools,
          'developmentChecks': this.developmentChecks,
          'mcpEnabled': this.mcpEnabled,
          'appRules': this.appRules,
          'recordingConsent': this.recordingConsent,
          'consentAt': consentAt,
        }),
      );
    } catch (_) {
      // Settings stay in memory for this run if the file cannot be written.
    }
  }
}
