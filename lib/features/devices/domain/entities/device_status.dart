import 'package:equatable/equatable.dart';

enum ArmState {
  armed('فعال'),
  disarmed('غیرفعال'),
  partset('نیمه فعال'),
  silent('فعال بی‌صدا'),
  unknown('نامشخص');

  const ArmState(this.label);
  final String label;
}

enum SignalLevel {
  good('خوب'),
  medium('متوسط'),
  weak('ضعیف');

  const SignalLevel(this.label);
  final String label;

  /// Thresholds from the manual: 20-30 good, 15-19 medium, below 15 weak.
  static SignalLevel fromValue(int value) {
    if (value >= 20) return good;
    if (value >= 15) return medium;
    return weak;
  }
}

typedef StatusPatch = DeviceStatus Function(DeviceStatus status);

/// Last known device state, assembled from parsed device replies.
/// Each field remembers when the SMS that reported it was received ([stamps]), so a reply that is
/// processed late (inbox sync, pasted, queued while the app was closed) only updates the fields it is
/// actually newer for, and the newest SMS always wins regardless of processing order.
class DeviceStatus extends Equatable {
  const DeviceStatus({
    this.arm = ArmState.unknown,
    this.armSource,
    this.outputs = const [null, null, null, null],
    this.powerConnected,
    this.batteryOk,
    this.batteryVoltage,
    this.antenna,
    this.memories = const {},
    this.parts = const {},
    this.updatedAt,
    this.stamps = const {},
  });

  factory DeviceStatus.fromJson(Map<String, dynamic> json) => _withLegacyStamps(
    DeviceStatus(
      arm: ArmState.values.asNameMap()[json['arm']] ?? ArmState.unknown,
      armSource: json['armSource'] as String?,
      outputs: [
        for (final o in (json['outputs'] as List? ?? const [null, null, null, null])) o as bool?,
      ],
      powerConnected: json['power'] as bool?,
      batteryOk: json['battery'] as bool?,
      batteryVoltage: (json['batteryVoltage'] as num?)?.toDouble(),
      antenna: json['antenna'] as int?,
      memories: {for (final e in (json['memories'] as Map? ?? const {}).entries) int.parse('${e.key}'): '${e.value}'},
      parts: {for (final e in (json['parts'] as Map? ?? const {}).entries) int.parse('${e.key}'): e.value as bool},
      updatedAt: json['updatedAt'] == null ? null : DateTime.fromMillisecondsSinceEpoch(json['updatedAt'] as int),
      stamps: {
        for (final e in (json['stamps'] as Map? ?? const {}).entries)
          '${e.key}': DateTime.fromMillisecondsSinceEpoch((e.value as num).toInt()),
      },
    ),
  );

  /// Status saved before per-field stamps existed: its values date from [updatedAt].
  static DeviceStatus _withLegacyStamps(DeviceStatus s) {
    if (s.stamps.isNotEmpty || s.updatedAt == null) return s;
    final at = s.updatedAt!;
    return s.copyWith(stamps: {for (final key in s._reportedKeys) key: at});
  }

  static const _arm = 'arm';
  static const _power = 'power';
  static const _battery = 'battery';
  static const _antenna = 'antenna';
  static String _output(int index) => 'out${index + 1}';
  static String _memory(int memory) => 'mem$memory';
  static String _part(int part) => 'part$part';

  /// Stamp keys of the fields that hold a reading.
  List<String> get _reportedKeys => [
    if (arm != ArmState.unknown) _arm,
    for (var i = 0; i < outputs.length; i++)
      if (outputs[i] != null) _output(i),
    if (powerConnected != null) _power,
    if (batteryOk != null) _battery,
    if (antenna != null) _antenna,
    for (final m in memories.keys) _memory(m),
    for (final p in parts.keys) _part(p),
  ];

  static const empty = DeviceStatus();

  /// Below this the GSA-208 battery (`V BAT`) counts as dead; `0.0` means no battery connected.
  static const minBatteryVoltage = 11.0;

  final ArmState arm;

  /// How the arm state was last changed, e.g. "ریموت ۰۱" or "پیامک".
  final String? armSource;
  final List<bool?> outputs;
  final bool? powerConnected;
  final bool? batteryOk;

  /// Battery voltage, only reported by the GSA-208 (`V BAT:12.9 Volt`); belongs to [batteryOk].
  final double? batteryVoltage;
  final int? antenna;
  final Map<int, String> memories;

  /// Armed state of each partition part (1–4) from «قسمت n فعال/غیرفعال شد».
  final Map<int, bool> parts;

  /// Receive time of the newest SMS behind [arm], [outputs] etc.; null when nothing was reported yet.
  final DateTime? updatedAt;

  /// Receive time of the SMS that set each field.
  final Map<String, DateTime> stamps;

  SignalLevel? get signal => antenna == null ? null : SignalLevel.fromValue(antenna!);

  DeviceStatus copyWith({
    ArmState? arm,
    String? armSource,
    bool clearArmSource = false,
    List<bool?>? outputs,
    bool? powerConnected,
    bool? batteryOk,
    double? batteryVoltage,
    int? antenna,
    Map<int, String>? memories,
    Map<int, bool>? parts,
    DateTime? updatedAt,
    Map<String, DateTime>? stamps,
  }) => DeviceStatus(
    arm: arm ?? this.arm,
    armSource: clearArmSource ? armSource : (armSource ?? this.armSource),
    outputs: outputs ?? this.outputs,
    powerConnected: powerConnected ?? this.powerConnected,
    batteryOk: batteryOk ?? this.batteryOk,
    batteryVoltage: batteryVoltage ?? this.batteryVoltage,
    antenna: antenna ?? this.antenna,
    memories: memories ?? this.memories,
    parts: parts ?? this.parts,
    updatedAt: updatedAt ?? this.updatedAt,
    stamps: stamps ?? this.stamps,
  );

  /// Applies an SMS received at [at]: every field the SMS reports is taken only when no newer SMS
  /// already set it. Returns this status unchanged when the SMS is older for every field.
  DeviceStatus applyAt(StatusPatch patch, DateTime at) {
    final reported = patch(DeviceStatus.empty);
    final next = patch(this);
    final stamps = {...this.stamps};
    var changed = false;

    bool take(String key) {
      final stamp = stamps[key];
      if (stamp != null && at.isBefore(stamp)) return false;
      stamps[key] = at;
      changed = true;
      return true;
    }

    final takeArm = reported.arm != ArmState.unknown && take(_arm);
    final arm = takeArm ? next.arm : this.arm;
    final armSource = takeArm ? next.armSource : this.armSource;
    final outputs = [
      for (var i = 0; i < this.outputs.length; i++)
        i < reported.outputs.length && reported.outputs[i] != null && take(_output(i))
            ? next.outputs[i]
            : this.outputs[i],
    ];
    final power = reported.powerConnected != null && take(_power) ? next.powerConnected : powerConnected;
    final takeBattery = reported.batteryOk != null && take(_battery);
    final battery = takeBattery ? next.batteryOk : batteryOk;
    // A battery report without a voltage clears the old one, so it never contradicts [batteryOk].
    final voltage = takeBattery ? reported.batteryVoltage : batteryVoltage;
    final antenna = reported.antenna != null && take(_antenna) ? next.antenna : this.antenna;
    final memories = {...this.memories};
    for (final m in reported.memories.keys) {
      if (take(_memory(m))) memories[m] = next.memories[m] ?? '';
    }
    final parts = {...this.parts};
    for (final p in reported.parts.keys) {
      if (take(_part(p))) parts[p] = next.parts[p]!;
    }
    if (!changed) return this;

    return DeviceStatus(
      arm: arm,
      armSource: armSource,
      outputs: outputs,
      powerConnected: power,
      batteryOk: battery,
      batteryVoltage: voltage,
      antenna: antenna,
      memories: memories,
      parts: parts,
      updatedAt: updatedAt == null || at.isAfter(updatedAt!) ? at : updatedAt,
      stamps: stamps,
    );
  }

  DeviceStatus withOutput(int output, bool on) {
    final next = [...outputs];
    next[output - 1] = on;
    return copyWith(outputs: next);
  }

  Map<String, dynamic> toJson() => {
    'arm': arm.name,
    'armSource': armSource,
    'outputs': outputs,
    'power': powerConnected,
    'battery': batteryOk,
    'batteryVoltage': batteryVoltage,
    'antenna': antenna,
    'memories': {for (final e in memories.entries) '${e.key}': e.value},
    'parts': {for (final e in parts.entries) '${e.key}': e.value},
    'updatedAt': updatedAt?.millisecondsSinceEpoch,
    'stamps': {for (final e in stamps.entries) e.key: e.value.millisecondsSinceEpoch},
  };

  @override
  List<Object?> get props => [
    arm,
    armSource,
    outputs,
    powerConnected,
    batteryOk,
    batteryVoltage,
    antenna,
    memories,
    parts,
    updatedAt,
    stamps,
  ];
}
