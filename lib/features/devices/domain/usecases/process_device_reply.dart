import '../../../../core/utils/id_generator.dart';
import '../../../panel/domain/device_model.dart';
import '../../../panel/domain/panel_commands.dart';
import '../../../panel/domain/panel_response_parser.dart';
import '../entities/device_message.dart';
import '../repositories/device_repository.dart';

/// Parses a device reply (received automatically or pasted) and folds it into local state.
class ProcessDeviceReply {
  ProcessDeviceReply({required this._repository, this._parser = const PanelResponseParser()});

  final DeviceRepository _repository;
  final PanelResponseParser _parser;

  /// [model] and [config] (programmed message texts) decide how the reply is read.
  ParsedResponse preview(
    String text, {
    DeviceModel model = DeviceModel.fallback,
    Map<String, Object?> config = const {},
  }) => _parser.parse(text, model: model, config: config);

  ParsedResponse _parse(String text, DeviceModel model, Map<String, Object?> config) {
    final parsed = _parser.parse(text, model: model, config: config);
    final output = parsed.output;
    if (output != null && config[ConfigKeys.outputMode(output)] == 'momentary') return parsed.asMomentary();
    return parsed;
  }

  Future<ParsedResponse> call(String deviceId, String text, {DateTime? at}) async {
    final device = await _repository.getDevice(deviceId);
    final config = await _repository.getConfig(deviceId);
    final parsed = _parse(text, device?.type ?? DeviceModel.fallback, config);
    final time = at ?? DateTime.now();

    // Replies can be processed out of order (inbox sync, queued while closed, pasted): every field
    // keeps the value of the newest SMS that reported it, so the latest SMS always defines the state.
    if (parsed.patch != null) {
      final status = await _repository.getStatus(deviceId);
      final next = status.applyAt(parsed.patch!, time);
      if (next != status) await _repository.saveStatus(deviceId, next);
    }
    await _repository.mergeConfig(deviceId, parsed.config, at: time);
    await _repository.addMessage(
      deviceId,
      DeviceMessage(
        id: IdGenerator.next(),
        direction: MessageDirection.incoming,
        title: parsed.title,
        body: text.trim(),
        detail: parsed.detail,
        severity: parsed.severity,
        at: time,
      ),
    );
    return parsed;
  }

  /// Re-reads every stored device reply with the current parser. Replies logged before the parser
  /// understood them (shown as «پیام دستگاه», e.g. «برق قطع شد») then still drive the status flags,
  /// so the shown state always matches the newest SMS in the message log, and get their proper title.
  /// Field stamps keep it idempotent: an old reply never overrides a newer reading.
  Future<void> reparseHistory(String deviceId) async {
    final device = await _repository.getDevice(deviceId);
    if (device == null) return;
    final config = await _repository.getConfig(deviceId);
    final initial = await _repository.getStatus(deviceId);
    var status = initial;
    final updated = <DeviceMessage>[];
    for (final m in await _repository.getMessages(deviceId)) {
      if (!m.isIncoming) continue;
      final parsed = _parse(m.body, device.type, config);
      if (parsed.patch != null) status = status.applyAt(parsed.patch!, m.at);
      if (parsed.title != m.title || parsed.detail != m.detail || parsed.severity != m.severity) {
        // The reply now reads differently, so its settings were never stored. Stamped per key:
        // a setting changed later (command or newer reply) is never rolled back.
        await _repository.mergeConfig(deviceId, parsed.config, at: m.at);
        updated.add(
          DeviceMessage(
            id: m.id,
            direction: m.direction,
            title: parsed.title,
            body: m.body,
            detail: parsed.detail,
            severity: parsed.severity,
            at: m.at,
          ),
        );
      }
    }
    if (status != initial) await _repository.saveStatus(deviceId, status);
    await _repository.updateMessages(deviceId, updated);
  }
}
