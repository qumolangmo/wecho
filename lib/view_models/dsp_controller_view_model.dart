/// Copyright (C) 2026 qumolangmo
///
/// This file is part of Wecho.
///
/// Wecho is free software: you can redistribute it and/or modify
/// it under the terms of the GNU General Public License as published by
/// the Free Software Foundation, either version 3 of the License, or
/// (at your option) any later version.
///
/// Wecho is distributed in the hope that it will be useful,
/// but WITHOUT ANY WARRANTY; without even the implied warranty of
/// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
/// GNU General Public License for more details.
///
/// You should have received a copy of the GNU General Public License
/// along with Wecho.  If not, see <https://www.gnu.org/licenses/>.

import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart';
import 'dart:io';
import 'dart:async';
import 'dart:convert';
import '../models/audio_config.dart';
import '../models/config_manager.dart';
import '../effects/effects.dart';
import '../platform/wcpi.dart';
import '../platform/android/feature_android.dart';
import '../platform/android/wcpi_android.dart';
import '../platform/linux/wcpi_linux.dart';
import '../platform/windows/wcpi_windows.dart';

class AppError {
  final String message;
  const AppError(this.message);
}

class DSPControllerViewModel {
  AudioConfig _config = AudioConfig();

  /// Effect-card expansion states, keyed by card expand key. The keys double
  /// as the SharedPreferences keys and are unchanged from the previous
  /// per-field implementation, so persisted states stay compatible.
  final Map<String, bool> _expandedState = {};

  bool isExpanded(String key) => _expandedState[key] ?? false;

  /* Home effect layout: user-defined card order (expand keys) and the set of
   * hidden keys. An empty order falls back to the default kEffectCards
   * order, so newly added effects automatically show up at the end.
   */
  List<String> _effectOrder = <String>[];
  Set<String> _effectHidden = <String>{};

  /// Every effect card in the merged display order (hidden ones included) —
  /// the settings page uses this to arrange and toggle cards.
  List<EffectDesc> get orderedEffectCards {
    final byKey = {for (final c in kEffectCards) c.expandKey!: c};
    final ordered = <EffectDesc>[];
    for (final key in _effectOrder) {
      final c = byKey.remove(key);
      if (c != null) ordered.add(c);
    }
    // Keys missing from the saved order are appended in default order.
    ordered.addAll(byKey.values);
    return ordered;
  }

  /// Data-driven description of the effect cards shown on the main page:
  /// user-defined order with hidden cards filtered out. The view renders the
  /// UI purely from this list.
  List<EffectDesc> get effectCards => orderedEffectCards
      .where((c) => !_effectHidden.contains(c.expandKey))
      .toList();

  bool isEffectHidden(String expandKey) => _effectHidden.contains(expandKey);

  /// Shows/hides one card on the main page and persists immediately.
  Future<void> setEffectHidden(String expandKey, bool hidden) async {
    if (hidden) {
      _effectHidden.add(expandKey);
    } else {
      _effectHidden.remove(expandKey);
    }
    await _prefs.setStringList('homeEffectHidden', _effectHidden.toList());
    _notifyStateListeners();
  }

  /// Reorders the merged card list from a ReorderableListView callback and
  /// persists. The in-memory order and the UI refresh happen synchronously:
  /// ReorderableListView plays its settle animation right after onReorder,
  /// so an async update (awaiting the prefs platform call first) makes the
  /// proxy snap back to the old order and then jump to the new one. Flutter
  /// reorder semantics: when moving down, the displaced item is already
  /// removed, so the index needs the -1 adjustment.
  void reorderEffectCards(int oldIndex, int newIndex) {
    final keys = orderedEffectCards.map((c) => c.expandKey!).toList();
    if (oldIndex < 0 || oldIndex >= keys.length) return;
    if (newIndex > oldIndex) newIndex--;
    final key = keys.removeAt(oldIndex);
    keys.insert(newIndex.clamp(0, keys.length), key);
    _effectOrder = keys;
    unawaited(_prefs.setString('homeEffectOrder', jsonEncode(_effectOrder)));
    _notifyStateListeners();
  }

  /// Restores the default order and visibility of all cards.
  Future<void> resetEffectLayout() async {
    _effectOrder = <String>[];
    _effectHidden = <String>{};
    await _prefs.remove('homeEffectOrder');
    await _prefs.remove('homeEffectHidden');
    _notifyStateListeners();
  }

  bool autoOutputSwitch = true;
  String currentAudioOutput = 'unknown';
  String appVersion = 'Unknown';
  /// ***************************************** tcc compile error & crash state variable ****************************************
  String _lastCompileError = '';
  String get lastCompileError => _lastCompileError;
  void Function(String error)? onScriptCompileError;
  final StreamController<String> _compileErrorController = StreamController<String>.broadcast();
  Stream<String> get compileErrorStream => _compileErrorController.stream;
  /// ***********************************************************************************************
  bool isCapturing = false;
  double processingLatencyMs = 0;

  String captureMode = 'projection';
  static const double deadlineMs = 512 / 48000 * 1000; // 10.67ms
  bool masterEnabled = true;

  /// Android-only features (power saving, recents exclusion, app blacklist,
  /// installed apps). Owns its state and persistence; state changes are
  /// forwarded through the same listener chain as the view model's own.
  late final FeatureAndroid androidFeature;

  /// Platform WCPI implementation; owns every Flutter+native coupled call
  /// (invoke transport and the native -> Dart event dispatcher).
  late WCPI _wcpi;

  /// Read-only access for pages outside the VM (e.g. the settings page's
  /// playback-device picker); WCPI.instance is an unwired placeholder.
  WCPI get wcpi => _wcpi;

  late SharedPreferences _prefs;
  late ConfigManager _configManager;
  Function()? onStateChanged;

  /* Multi-cast state listeners. The single onStateChanged field is kept for
   * the legacy owner chain (native pages overwrite it on mount/dispose);
   * additional consumers (custom UI root) must use addStateListener so no
   * one can steal or break their notification channel.
   */
  final List<Function()> _stateListeners = <Function()>[];

  void addStateListener(Function() listener) => _stateListeners.add(listener);

  void removeStateListener(Function() listener) => _stateListeners.remove(listener);

  void _notifyStateListeners() {
    onStateChanged?.call();
    for (final listener in List<Function()>.of(_stateListeners)) {
      listener();
    }
  }
  Function(String)? onOutputModeChanged;
  String currentDeviceKey = 'disabled';
  Timer? _pollingTimer;

  /// Latency is polled every second and displayed only in the header.
  /// Exposed as a ValueNotifier so the header rebuilds locally instead of
  /// triggering a full-page setState on every poll.
  final ValueNotifier<double> latencyNotifier = ValueNotifier<double>(0);

  /// Debounced persistence state: slider drags and EQ curve drags fire
  /// update() on every tick; JSON-serializing the whole config (including the
  /// multi-KB script code) and writing prefs per tick stalls the UI thread.
  /// The trailing timer coalesces bursts into a single save.
  static const _configSaveDelay = Duration(milliseconds: 500);
  Timer? _configSaveDebounce;
  ParamID? _lastUpdatedParamId;
  Map<String, String>? _scriptLibraryCache;

  final Completer<void> _initCompleter = Completer<void>();
  Future<void> get initialized => _initCompleter.future;

  final Completer<void> _settingsLoadedCompleter = Completer<void>();
  Future<void> get settingsLoaded => _settingsLoadedCompleter.future;

  DSPControllerViewModel({this.onStateChanged}) {
    androidFeature = FeatureAndroid(onStateChanged: _notifyStateListeners);
    _initialize();
  }

  Future<void> _initialize() async {
    // Native-coupled (Flutter + native) invokes go through WCPI; this class
    // keeps only the Flutter-side state and persistence.
    _wcpi = 
      Platform.isWindows ? WcpiWindows() 
      : Platform.isLinux ? WcpiLinux() 
      : WcpiAndroid();
    // Native -> Dart events (recv); the dispatcher lives in wcpi.dart.
    _wcpi.installEventDispatcher(
      DspNativeCallbacks(
        onCaptureStatusChanged: (capturing) {
          isCapturing = capturing;
          unawaited(refreshCaptureMode());
          _notifyStateListeners();
        },
        onAudioOutputChanged: (device) {
          currentAudioOutput = device;
          _notifyStateListeners();
        },
        onOutputModeChanged: (output) async {
          currentAudioOutput = output;
          if (autoOutputSwitch) {
            await _configManager.updateOutputDevice(output);
            if (_configManager.deviceConfigCreated) {
              // The new device had no persisted config, so the native side
              // skipped applying it and the DSP is still running the previous
              // device's params. The default was just persisted: force a
              // native reload so DSP and UI stay in sync.
              await _wcpi.reloadConfig(currentDeviceKey);
            }
          }
          _notifyStateListeners();
        },
        onScriptCompileError: (error) {
          _lastCompileError = error;
          _compileErrorController.add(error);
          onScriptCompileError?.call(error);
        },
      ),
    );

    await _loadSettings();


    _initCompleter.complete();
  }

  Future<void>? _nativeInitFuture;

  Future<void> ensureNativeInitialized() {
    return _nativeInitFuture ??= _wcpi.init(this);
  }

  /// Re-reads the active capture path from the native side (best effort).
  Future<void> refreshCaptureMode() async {
    final mode = await _wcpi.getCaptureMode();
    if (mode != null && mode != captureMode) {
      captureMode = mode;
      _notifyStateListeners();
    }
  }

  /* Script sliders hand raw doubles to update(), but params declared as
   * int are read back strictly (get<int>, toJson). Normalize every write
   * by the declared ParamID type so the config map never holds a
   * mismatched runtime type.
   */
  dynamic _coerceParamValue(ParamID id, dynamic value) {
    if (id.type == int) return value is num ? value.round() : value;
    if (id.type == double) return value is num ? value.toDouble() : value;
    return value;
  }

  Future<void> update<T>(ParamID id, T value) async {
    final coerced = _coerceParamValue(id, value);
    _config = _config.copyWith({id: coerced});
    _lastUpdatedParamId = id;
    // Notify the UI before the async platform call so sliders/switches react
    // instantly even when the channel round-trip is slow.
    _notifyStateListeners();
    await setEffectParam(id.index, coerced);
    _configSaveDebounce?.cancel();
    _configSaveDebounce = Timer(_configSaveDelay, _flushConfigSave);
  }

  /// Multi-parameter batch update (e.g. the AI assistant applying several
  /// directives from one reply). updateEffect is not concurrent-safe for
  /// rapid multi-parameter changes, so every affected param is pushed once
  /// with the initialize flag instead of relying on repeated hot updates.
  Future<void> updateAll(Map<ParamID, dynamic> values) async {
    if (values.isEmpty) return;
    debugPrint('[Echo] updateAll: ${values.keys.map((k) => k.name).join(', ')}');
    final coerced = values
        .map((id, v) => MapEntry(id, _coerceParamValue(id, v)));
    _config = _config.copyWith(coerced);
    _lastUpdatedParamId = coerced.keys.last;
    _notifyStateListeners();
    for (final entry in coerced.entries) {
      await setEffectParam(entry.key.index, entry.value, initialize: true);
    }
    _configSaveDebounce?.cancel();
    _configSaveDebounce = Timer(_configSaveDelay, _flushConfigSave);
  }

  /// Debounced persistence: saves the current config once parameter updates
  /// settle down, plus script params when the last update touched them.
  Future<void> _flushConfigSave() async {
    _configSaveDebounce = null;
    await _configManager.saveConfig(currentDeviceKey, _config);
    if (_lastUpdatedParamId == ParamID.scriptEffectParams) {
      await _saveCurrentScriptParams();
    }
  }

  T get<T>(ParamID id) => _config[id] as T;

  Future<List<double>?> getDeviceSimulationFreqResponse() =>
      _wcpi.getDeviceSimulationFreqResponse();

  /// 1 Hz latency poll feeding the header readout. Called by WcpiAndroid
  /// during platform init; stopped in dispose.
  void startLatencyPolling() {
    _pollingTimer?.cancel();
    _pollingTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _pollLatency();
    });
  }

  Future<void> _pollLatency() async {
    final latency = await _wcpi.getProcessingLatency();
    if (latency != null) {
      processingLatencyMs = latency;
      // Local update only: the header listens to this notifier. A full-page
      // onStateChanged here rebuilt every effect card every second.
      latencyNotifier.value = latency;
    }
  }

  void _stopPolling() {
    _pollingTimer?.cancel();
    _pollingTimer = null;
  }

  String get activeScriptDesc {
    try {
      return _configManager.getActiveScriptDesc(currentDeviceKey);
    } catch (_) {
      return '';
    }
  }

  Future<void> _saveCurrentScriptParams() async {
    final desc = activeScriptDesc;
    if (desc.isEmpty) return;
    final params = _config[ParamID.scriptEffectParams] as List<ScriptParam>;
    await _configManager.saveScriptParamsForDesc(currentDeviceKey, desc, params);
  }

  void _loadCurrentScriptParams() {
    final desc = activeScriptDesc;
    if (desc.isEmpty) {
      _config = _config.copyWith({ParamID.scriptEffectParams: <ScriptParam>[]});
      return;
    }

    final library = _configManager.loadScriptLibrary();
    final code = library[desc];
    if (code != null) {
      _config = _config.copyWith({ParamID.scriptEffectCode: code});
    }

    final savedParams = _configManager.loadScriptParamsForDesc(currentDeviceKey, desc);
    _syncScriptParams(savedParams: savedParams);
  }

  /* PARAM definitions parsed from the active script source with the shared
   * PARAM parser, merged (per name) with the live values of [savedParams]
   * or the current config. Both the native editor and the UI-script bridge
   * go through this, so they always render identical parameter controls.
   */
  List<ScriptParam> resolveScriptParams({List<ScriptParam>? savedParams}) {
    final code = _config[ParamID.scriptEffectCode] as String;
    if (code.isEmpty) return const <ScriptParam>[];
    final parsed = parseScriptParams(code);
    if (parsed.isEmpty) return const <ScriptParam>[];
    final mergeSource = savedParams ?? _config[ParamID.scriptEffectParams] as List<ScriptParam>;
    return parsed.map((np) {
      final old = mergeSource.where((op) => op.name == np.name);
      return ScriptParam(
        np.name,
        old.isNotEmpty ? old.first.value : np.value,
        min: np.min, max: np.max, step: np.step,
      );
    }).toList();
  }

  void _syncScriptParams({List<ScriptParam>? savedParams}) {
    final merged = resolveScriptParams(savedParams: savedParams);
    if (merged.isNotEmpty || (_config[ParamID.scriptEffectParams] as List<ScriptParam>).isNotEmpty) {
      _config = _config.copyWith({ParamID.scriptEffectParams: merged});
    }
  }

  Map<String, String> getScriptLibrary() {
    final cached = _scriptLibraryCache;
    if (cached != null) return cached;
    try {
      // Cache the parsed library: jsonDecoding the whole library (including
      // full script sources) on every widget rebuild is expensive.
      return _scriptLibraryCache = _configManager.loadScriptLibrary();
    } catch (_) {
      return {};
    }
  }

  void _invalidateScriptLibraryCache() {
    _scriptLibraryCache = null;
  }

  /// Returns false if missing @desc, true otherwise.
  /// Compile errors are pushed via onScriptCompileError callback.
  Future<bool> saveScript(String code) async {
    final desc = parseScriptDesc(code);
    if (desc.isEmpty || desc == 'not found desc.') return false;
    await _configManager.saveScriptToLibrary(desc, code);
    _invalidateScriptLibraryCache();
    await _configManager.setActiveScriptDesc(currentDeviceKey, desc);

    _config = _config.copyWith({ParamID.scriptEffectCode: code});
    _syncScriptParams();

    await _configManager.saveScriptParamsForDesc(currentDeviceKey, desc, _config[ParamID.scriptEffectParams] as List<ScriptParam>);

    _lastCompileError = '';
    await setEffectParam(ParamID.scriptEffectCode.index, code);
    await setEffectParam(ParamID.scriptEffectParams.index, _config[ParamID.scriptEffectParams]);
    await _saveSettings();
    _notifyStateListeners();
    return true;
  }

  Future<void> switchScript(String desc) async {
    final library = _configManager.loadScriptLibrary();
    final code = library[desc];
    if (code == null) return;

    await _saveCurrentScriptParams();

    await _configManager.setActiveScriptDesc(currentDeviceKey, desc);
    _config = _config.copyWith({ParamID.scriptEffectCode: code});

    final savedParams = _configManager.loadScriptParamsForDesc(currentDeviceKey, desc);
    _syncScriptParams(savedParams: savedParams);

    await _configManager.saveScriptParamsForDesc(currentDeviceKey, desc, _config[ParamID.scriptEffectParams] as List<ScriptParam>);
    await setEffectParam(ParamID.scriptEffectCode.index, code);
    await setEffectParam(ParamID.scriptEffectParams.index, _config[ParamID.scriptEffectParams]);
    await _saveSettings();
    _notifyStateListeners();
  }

  Future<void> deleteScript(String desc) async {
    await _configManager.deleteScriptFromLibrary(desc);
    _invalidateScriptLibraryCache();
    if (activeScriptDesc == desc) {
      await _configManager.setActiveScriptDesc(currentDeviceKey, '');
      _config = _config.copyWith({
        ParamID.scriptEffectCode: '',
        ParamID.scriptEffectParams: <ScriptParam>[],
      });
      await _saveSettings();
    }
    _notifyStateListeners();
  }

  /// Import a script from external .c file content.
  /// Parses @desc, saves to script library, but does NOT switch to it.
  /// Returns the desc of the imported script, or empty string if invalid.
  Future<String> importScript(String code) async {
    final desc = parseScriptDesc(code);
    if (desc.isEmpty || desc == 'not found desc.') return '';
    await _configManager.saveScriptToLibrary(desc, code);
    _invalidateScriptLibraryCache();
    _notifyStateListeners();
    return desc;
  }

  /// Export the current active script code.
  /// Returns null if no active script.
  String? exportScriptCode() {
    final desc = activeScriptDesc;
    if (desc.isEmpty) return null;
    final library = _configManager.loadScriptLibrary();
    return library[desc];
  }

  Future<void> _loadSettings() async {
    _prefs = await SharedPreferences.getInstance();
    _configManager = ConfigManager(_prefs);
    await _configManager.initialize();

    _configManager.onConfigChanged = (deviceKey, config) async {
      // Config is about to be replaced wholesale; drop any pending debounced
      // save of the old config so it can't land after the switch.
      _configSaveDebounce?.cancel();
      _configSaveDebounce = null;
      await _saveCurrentScriptParams();
      await _configManager.saveConfig(currentDeviceKey, _config);

      _config = config;
      currentDeviceKey = deviceKey;
      _loadCurrentScriptParams();

      onOutputModeChanged?.call(deviceKey);
      _notifyStateListeners();
    };

    _config = _configManager.getCurrentConfig();

    var library = _configManager.loadScriptLibrary();
    final defaultDesc = parseScriptDesc(kDefaultScriptCode);
    // Always overwrite template script to ensure it's up-to-date
    await _configManager.saveScriptToLibrary(defaultDesc, kDefaultScriptCode);
    library = _configManager.loadScriptLibrary();
    // Ensure default script is active for current mode if none set
    currentDeviceKey = _configManager.currentDeviceKey;
    var curActiveDesc = _configManager.getActiveScriptDesc(currentDeviceKey);
    if (curActiveDesc.isEmpty) {

      final legacyDesc = _prefs.getString('activeScriptDesc') ?? '';
      if (legacyDesc.isNotEmpty) {
        await _configManager.setActiveScriptDesc(currentDeviceKey, legacyDesc);
        curActiveDesc = legacyDesc;
      } else {
        await _configManager.setActiveScriptDesc(currentDeviceKey, defaultDesc);
        curActiveDesc = defaultDesc;
      }
    }

    final code = library[curActiveDesc];
    if (code != null) {
      _config = _config.copyWith({ParamID.scriptEffectCode: code});
    }

    final savedParams = _configManager.loadScriptParamsForDesc(currentDeviceKey, curActiveDesc);
    _syncScriptParams(savedParams: savedParams);

    autoOutputSwitch = _prefs.getBool('autoOutputSwitch') ?? true;
    masterEnabled = _prefs.getBool('masterEnabled') ?? true;
    final savedOrder = _prefs.getString('homeEffectOrder');
    if (savedOrder != null) {
      final decoded = jsonDecode(savedOrder);
      if (decoded is List) {
        _effectOrder = decoded.whereType<String>().toList();
      }
    }
    _effectHidden =
        (_prefs.getStringList('homeEffectHidden') ?? <String>[]).toSet();
    await androidFeature.load();
    for (final effect in kEffectCards) {
      final key = effect.expandKey;
      if (key != null) {
        _expandedState[key] = _prefs.getBool(key) ?? false;
      }
    }

    if (Platform.isAndroid) {
      await _fetchCaptureStatus();
      await androidFeature.applyStartup();
    }
    await setAutoOutputSwitch(autoOutputSwitch);
    await _fetchAutoOutput();
    await _fetchAppVersion();
    await _loadLogSettings();

    _notifyStateListeners();

    _settingsLoadedCompleter.complete();
  }

  Future<void> _saveSettings() async {
    await _configManager.saveConfig(currentDeviceKey, _config);
    await _prefs.setBool('autoOutputSwitch', autoOutputSwitch);
    await _prefs.setBool('masterEnabled', masterEnabled);
    await androidFeature.save();
  }



  Future<void> _fetchCaptureStatus() async {
    isCapturing = await androidFeature.getCaptureStatus();
    _notifyStateListeners();
  }

  Future<void> setAutoOutputSwitch(bool enabled) async {
    autoOutputSwitch = enabled;
    await _prefs.setBool('autoOutputSwitch', enabled);
    await _configManager.setAutoOutputSwitch(enabled);
    await _wcpi.setAutoOutputSwitch(enabled);
    if (enabled) {
      await _fetchAutoOutput();
    } else {
      // Save current script params before switching to disabled mode
      _configSaveDebounce?.cancel();
      _configSaveDebounce = null;
      await _saveCurrentScriptParams();
      await _configManager.saveConfig(currentDeviceKey, _config);
      await _configManager.updateOutputDevice(currentAudioOutput);
      currentDeviceKey = 'disabled';
      _config = _configManager.loadConfig('disabled');
      _loadCurrentScriptParams();
      await _saveSettings();
      await _wcpi.reloadConfig(currentDeviceKey);
      onOutputModeChanged?.call(currentDeviceKey);
    }
    _notifyStateListeners();
  }

  Future<void> _fetchAutoOutput() async {
    final device = await _wcpi.getCurrentOutput();
    if (device != null) {
      currentAudioOutput = device;
      if (autoOutputSwitch) {
        await _configManager.updateOutputDevice(device);
      }
      _notifyStateListeners();
    }
  }

  Future<void> updateOutputDevice(String device) async {
    await _configManager.updateOutputDevice(device);
  }

  Future<void> toggleCapture() async {
    if (!isCapturing) {
      await androidFeature.startCapture();
    } else {
      await androidFeature.stopCapture();
    }
  }

  /// Start the audio capture workflow once the first screen (splash + onboarding)
  /// has finished loading. Re-syncs capture status, then requests the
  /// MediaProjection consent + starts capture if not already capturing.
  Future<void> startCaptureWorkflow() async {
    await ensureNativeInitialized();
    await _fetchCaptureStatus();

    if (!isCapturing) {
      await androidFeature.startCapture();
    }
  }

  Future<void> setEffectParam(int paramId, dynamic value, {bool initialize = false}) async {
    dynamic finalValue = value;
    if (paramId == ParamID.scriptEffectParams.index && value is List<ScriptParam>) {
      finalValue = serializeScriptParams(value);
    }

    final name = paramId >= 0 && paramId < ParamID.values.length
        ? ParamID.values[paramId].name
        : '$paramId';
    debugPrint('[EffectParam] set $name = '
        '${value is List<ScriptParam> ? '${value.length} params' : value}'
        '${initialize ? ' (init)' : ''}');
    final ok = await _wcpi.setEffectParam(paramId, finalValue,
        initialize: initialize);
    if (!ok) {
      debugPrint('[EffectParam] FAILED $name');
    }
  }

  Future<void> setMasterEnabled(bool enabled) async {
    await _wcpi.setMasterEnabled(enabled);
  }

  Future<String?> readAssetFile(String relPath) =>
      _wcpi.readAssetFile(relPath);

  Future<void> _fetchAppVersion() async {
    final version = await _wcpi.getAppVersion();
    if (version != null) {
      appVersion = version;
      _notifyStateListeners();
    }
  }

  Future<void> updateMasterEnabled(bool enabled) async {
    masterEnabled = enabled;
    _notifyStateListeners();
    await setMasterEnabled(enabled);
    await _saveSettings();
  }

  Future<void> toggleExpanded(String key) async {
    _expandedState[key] = !isExpanded(key);
    await _prefs.setBool(key, _expandedState[key]!);
    _notifyStateListeners();
  }

  Future<List<String>> getSavedConfigNames() async {
    return await _configManager.loadSavedConfigNames();
  }

  String? getLastSelectedConfig() {
    return _configManager.getLastSelectedConfig();
  }

  Future<void> saveLastSelectedConfig(String? name) async {
    await _configManager.saveLastSelectedConfig(name);
  }

  Future<bool> isConfigModified(String name) async {
    final savedConfig = await _configManager.loadConfigByName(name);
    if (savedConfig == null) return true;

    final currentJson = _config.toJsonString();
    final savedJson = savedConfig.toJsonString();

    return currentJson != savedJson;
  }

  String exportCurrentConfig() {
    return _config.toJsonString();
  }

  Future<void> saveConfig(String name, AudioConfig config) async {
    await _configManager.saveConfigWithName(name, config);
  }

  Future<void> deleteConfig(String name) async {
    await _configManager.deleteConfigByName(name);
  }

  Future<bool> applySavedConfig(String name) async {
    final config = await _configManager.loadConfigByName(name);
    if (config == null) {
      return false;
    }

    _configSaveDebounce?.cancel();
    _configSaveDebounce = null;
    _config = config;

    final scriptCode = _config[ParamID.scriptEffectCode] as String;

    await saveScript(scriptCode);
    await _saveSettings();

    await _configManager.saveLastSelectedConfig(name);
    await _wcpi.reloadConfig(currentDeviceKey);

    _notifyStateListeners();
    return true;
  }

  String exportConfig(String name) {
    final configJson = _config.toJsonString();
    final exportData = {
      'name': name,
      'config': jsonDecode(configJson),
    };
    return jsonEncode(exportData);
  }

  Future<bool> importConfig(String jsonString) async {
    try {
      final data = jsonDecode(jsonString) as Map<String, dynamic>;
      final name = data['name'] as String?;
      final configData = data['config'] as Map<String, dynamic>?;

      if (name == null || configData == null) return false;

      final config = AudioConfig.fromJson(configData);
      await _configManager.saveConfigWithName(name, config);

      _notifyStateListeners();
      return true;
    } catch (e) {
      return false;
    }
  }

  void dispose() {
    _stopPolling();
    // Flush a pending debounced config save so the last tweak isn't lost.
    if (_configSaveDebounce != null) {
      _configSaveDebounce!.cancel();
      _configSaveDebounce = null;
      _flushConfigSave();
    }
    latencyNotifier.dispose();
  }

  Set<String> logLevels = {'wecho-kotlin', 'wecho-native', 'framework'};
  int logMaxCount = 100;

  Future<List<Map<String, dynamic>>> getLogs() async {
    final tags = logLevels.toList();
    final logs = await _wcpi.getLogs(tags, logMaxCount);
    return (logs ?? []).map((log) {
      if (log.length >= 3) {
        return {
          'tag': log[0] as String,
          'message': log[1] as String,
          'timestamp': log[2] as int,
        };
      }
      return {'tag': '', 'message': log.toString(), 'timestamp': 0};
    }).toList();
  }

  Future<void> setLogMaxCount(int count) async {
    logMaxCount = count;
    await _prefs.setInt('logMaxCount', count);
    _notifyStateListeners();
  }

  Future<void> toggleLogLevel(String level) async {
    if (logLevels.contains(level)) {
      logLevels.remove(level);
    } else {
      logLevels.add(level);
    }
    await _prefs.setStringList('logLevels', logLevels.toList());
    _notifyStateListeners();
  }

  Future<void> _loadLogSettings() async {
    final savedLevels = _prefs.getStringList('logLevels');
    if (savedLevels != null) {
      logLevels = savedLevels.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
    }
    logMaxCount = _prefs.getInt('logMaxCount') ?? 100;
  }
}

