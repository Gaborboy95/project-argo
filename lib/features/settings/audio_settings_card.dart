import '../../core/haptics/haptics.dart';
import '../../core/diagnostics/service_failure.dart';
import '../../core/settings/app_setting_keys.dart';
import '../../core/settings/settings_service.dart';
import '../shared/status_panel.dart';
import '../shared/argo_components.dart';
import 'audio_output_setup.dart';

import 'package:material_ui/material_ui.dart';

import '../../core/audio/audio_service.dart';
import '../../core/audio/audio_snapshot.dart';
import '../../core/audio/audio_types.dart';

class AudioSettingsCard extends StatelessWidget {
  const AudioSettingsCard({required this.audio, this.settings, super.key});
  final AudioService audio;
  final SettingsService? settings;
  @override
  Widget build(BuildContext context) => StreamBuilder<AudioSnapshot>(
    stream: audio.changes,
    initialData: audio.current,
    builder: (context, snapshot) {
      final s = snapshot.requireData;
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const ArgoSection(title: 'Sound', children: []),
              const SizedBox(height: 8),
              if (s.failure case final failure?)
                ArgoStatusPanel(
                  status: ArgoStatus.failed,
                  summary: failure.summary,
                  failure: failure,
                  onRetry: failure.retryable
                      ? () => _run(
                          context,
                          () => audio.selectOutput(s.selectedOutput),
                        )
                      : null,
                )
              else
                Text(
                  s.backendAvailable ? 'System audio output' : 'Host audio is unavailable. Check the desktop audio service, then retry.',
                ),
              if (audio.outputSetup case final setup?)
                AudioOutputSetupCard(audio: audio, setup: setup),
              const SizedBox(height: 20),
              AudioSettingSlider(
                label: 'Volume',
                value: s.masterVolume,
                minimum: 0,
                maximum: 1,
                enabled: s.backendAvailable && s.capabilities.masterVolume,
                percentage: true,
                commit: audio.setMasterVolume,
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Mute output'),
                value: s.muted,
                onChanged: s.backendAvailable && s.capabilities.mute
                    ? Haptics.toggle(
                        (v) => _run(context, () => audio.setMuted(v)),
                      )
                    : null,
              ),
              if (settings case final preferences?)
                StreamBuilder<SettingChange>(
                  stream: preferences.changes.where(
                    (change) =>
                        change.keyId ==
                            AppSettingKeys.audioStartupMaxVolume.id ||
                        change.keyId ==
                            AppSettingKeys.spotifyResumeOnStartup.id,
                  ),
                  builder: (context, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 16),
                      AudioSettingSlider(
                        label: 'Maximum startup volume',
                        value: preferences.get(
                          AppSettingKeys.audioStartupMaxVolume,
                        ),
                        minimum: 0,
                        maximum: 1,
                        percentage: true,
                        enabled: true,
                        commit: (value) => preferences.set(
                          AppSettingKeys.audioStartupMaxVolume,
                          value,
                        ),
                      ),
                      const Text(
                        'A quieter volume or muted output stays that way when Argo starts.',
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Resume Spotify on startup'),
                        subtitle: const Text(
                          'Continue from where you left off with a short fade-in.',
                        ),
                        value: preferences.get(
                          AppSettingKeys.spotifyResumeOnStartup,
                        ),
                        onChanged: Haptics.toggle(
                          (value) => _run(
                            context,
                            () => preferences.set(
                              AppSettingKeys.spotifyResumeOnStartup,
                              value,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              if (s.capabilities.balance)
                AudioSettingSlider(
                  label: 'Balance',
                  value: s.balance,
                  minimum: -1,
                  maximum: 1,
                  enabled: s.backendAvailable,
                  commit: audio.setBalance,
                ),
              if (s.capabilities.fader)
                AudioSettingSlider(
                  label: 'Fader',
                  value: s.fader,
                  minimum: -1,
                  maximum: 1,
                  enabled: s.backendAvailable,
                  commit: audio.setFader,
                ),
              if (s.capabilities.equalizer)
                for (final band
                    in <(String, double, Future<void> Function(double))>[
                      (
                        'Bass (dB)',
                        s.equalizer.bassDb,
                        (v) =>
                            audio.setEqualizer(s.equalizer.copyWith(bassDb: v)),
                      ),
                      (
                        'Mid (dB)',
                        s.equalizer.midDb,
                        (v) =>
                            audio.setEqualizer(s.equalizer.copyWith(midDb: v)),
                      ),
                      (
                        'Treble (dB)',
                        s.equalizer.trebleDb,
                        (v) => audio.setEqualizer(
                          s.equalizer.copyWith(trebleDb: v),
                        ),
                      ),
                    ])
                  AudioSettingSlider(
                    label: band.$1,
                    value: band.$2,
                    minimum: AudioEqualizer.minimumDb,
                    maximum: AudioEqualizer.maximumDb,
                    enabled: s.backendAvailable,
                    commit: band.$3,
                  ),
              if (!s.capabilities.balance &&
                  !s.capabilities.fader &&
                  !s.capabilities.equalizer)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    'This output supports volume and mute. Balance, fader and equalizer require an audio backend with those controls.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}

Future<void> _run(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
  } catch (e) {
    if (context.mounted) {
      await showArgoFailure(
        context,
        ServiceFailure(
          feature: 'audio',
          operation: 'configure',
          kind: FailureKind.rejected,
          summary: 'Could not change the audio setting',
          cause: e,
          retryable: true,
        ),
        onRetry: () => _run(context, action),
      );
    }
  }
}

/// Preview follows the drag; only the committed value is sent to the host.
class AudioSettingSlider extends StatefulWidget {
  const AudioSettingSlider({
    required this.label,
    required this.value,
    required this.minimum,
    required this.maximum,
    required this.enabled,
    required this.commit,
    this.percentage = false,
    super.key,
  });
  final String label;
  final double value, minimum, maximum;
  final bool enabled, percentage;
  final Future<void> Function(double) commit;
  @override
  State<AudioSettingSlider> createState() => _AudioSettingSliderState();
}

class _AudioSettingSliderState extends State<AudioSettingSlider> {
  double? preview;
  bool saving = false;
  ServiceFailure? failure;
  double? failedValue;
  Future<void> _commit(double value) async {
    setState(() {
      saving = true;
      failure = null;
    });
    try {
      await widget.commit(value);
    } catch (error) {
      failure = ServiceFailure(
        feature: 'audio',
        operation: 'configure',
        kind: FailureKind.rejected,
        summary: 'Could not change the audio setting',
        cause: error,
        retryable: true,
      );
      failedValue = value;
    } finally {
      if (mounted) {
        setState(() {
          saving = false;
          preview = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final value = (preview ?? widget.value).clamp(
      widget.minimum,
      widget.maximum,
    );
    final label = widget.percentage
        ? '${(value * 100).round()}%'
        : value.toStringAsFixed(1);
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: Text(widget.label)),
            Text(label),
          ],
        ),
        Slider(
          value: value,
          min: widget.minimum,
          max: widget.maximum,
          label: label,
          onChanged: widget.enabled && !saving
              ? (v) => setState(() => preview = v)
              : null,
          onChangeEnd: widget.enabled && !saving ? _commit : null,
        ),
        if (failure case final error?)
          ArgoStatusPanel(
            status: ArgoStatus.failed,
            summary: error.summary,
            failure: error,
            onRetry: saving || !widget.enabled
                ? null
                : () => _commit(failedValue!),
          ),
      ],
    );
  }
}
