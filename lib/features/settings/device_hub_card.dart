import '../../core/haptics/haptics.dart';

import 'package:material_ui/material_ui.dart';

import '../../core/connectivity/device_connection_service.dart';
import '../../core/connectivity/device_hub_models.dart';
import '../../core/projection/projection_types.dart';
import '../shared/argo_components.dart';

/// All connection actions refer to a physical phone. Protocol preferences live
/// on their own settings pages and never become a second device inventory.
class DeviceHubCard extends StatefulWidget {
  const DeviceHubCard({
    required this.service,
    this.onAndroidAutoSettings,
    this.onCarPlaySettings,
    super.key,
  });
  final DeviceConnectionService service;
  final VoidCallback? onAndroidAutoSettings, onCarPlaySettings;

  @override
  State<DeviceHubCard> createState() => _DeviceHubCardState();
}

class _DeviceHubCardState extends State<DeviceHubCard> {
  bool _pending = false;
  String? _error;
  // Updating an existing entry preserves its position in this insertion-ordered map.
  final _rows = <String, ({DeviceHubDevice device, String label})>{};
  String? _adapter;

  @override
  void didUpdateWidget(DeviceHubCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) _rows.clear();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_pending || widget.service.busy) return;
    setState(() {
      _pending = true;
      _error = null;
    });
    try {
      await action();
    } on Object catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _pending = false);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: widget.service.changes,
    builder: (context, snapshot) {
      final service = widget.service;
      final busy = _pending || service.busy;
      final ready = !busy && !snapshot.hasError;
      final error = snapshot.hasError
          ? 'Device status is temporarily unavailable.'
          : _error ?? service.error;
      final pairing = service.pairingProtocol;
      final radio = service.connectivity;
      if (_adapter != radio.adapter) {
        _rows.clear();
        _adapter = radio.adapter;
      }
      final current = {for (final device in service.devices) device.id: device};
      final scanning = pairing != null || radio.discovering;
      final showAll = service.showAllBluetoothDevices;
      // During pairing, keep a missing result in place with its actions disabled.
      // This keeps the next phone under the user's finger across scan updates.
      _rows.removeWhere(
        (id, row) =>
            (!scanning && !current.containsKey(id)) ||
            (!showAll && row.label.isEmpty),
      );
      for (final device in current.values) {
        final bluetooth =
            device.bluetoothAddress != null || device.endpoints.isNotEmpty;
        final label = !bluetooth || device.hasDisplayName
            ? device.name
            : _rows[device.id]?.label ?? '';
        if (label.isNotEmpty || showAll) {
          _rows[device.id] = (device: device, label: label);
        }
      }
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Devices', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              const Text(
                'Choose a phone to connect. Its projection, audio and calls are managed together.',
              ),
              if (busy) ...[
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
              if (error != null) ...[
                const SizedBox(height: 12),
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              const SizedBox(height: 12),
              SwitchListTile(
                key: const ValueKey('device-startup-reconnect'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Reconnect selected phone at startup'),
                subtitle: const Text(
                  'Reconnect only the selected device using its connection type.',
                ),
                value: service.autoConnect,
                onChanged: ready
                    ? Haptics.toggle(
                        (value) => _run(() => service.setAutoConnect(value)),
                      )
                    : null,
              ),
              const SizedBox(height: 12),
              if (pairing == null)
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('add-android-phone'),
                      onPressed: ready
                          ? () => _run(
                              () => service.beginPairing(
                                ProjectionProtocol.androidAuto,
                              ),
                            )
                          : null,
                      icon: const Icon(Icons.add),
                      label: const Text('Add Android phone'),
                    ),
                    FilledButton.tonalIcon(
                      key: const ValueKey('add-iphone'),
                      onPressed: ready && service.carPlayAvailable
                          ? () => _run(
                              () => service.beginPairing(
                                ProjectionProtocol.carPlay,
                              ),
                            )
                          : null,
                      icon: const Icon(Icons.add),
                      label: const Text('Add iPhone'),
                    ),
                  ],
                )
              else ...[
                Text(
                  'Adding ${deviceProtocolLabel(pairing)} phone',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                const SizedBox(height: 8),
                Text(
                  pairing == ProjectionProtocol.carPlay
                      ? _carPlayPairingInstructions(service)
                      : 'Open Bluetooth settings on your Android phone. Choose the phone below to pair; approve any matching code in Argo.',
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    key: const ValueKey('cancel-device-pairing'),
                    onPressed: ready ? () => _run(service.cancelPairing) : null,
                    child: const Text('Cancel adding phone'),
                  ),
                ),
              ],
              const SizedBox(height: 16),
              SwitchListTile(
                key: const ValueKey('show-all-bluetooth-devices'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Show all Bluetooth devices'),
                subtitle: const Text('Include devices without a name.'),
                value: showAll,
                onChanged: (value) async {
                  Haptics.play(value ? Pulse.enable : Pulse.disable);
                  try {
                    await service.setShowAllBluetoothDevices(value);
                  } on Object catch (error) {
                    if (mounted) setState(() => _error = '$error');
                  }
                },
              ),
              if (_rows.isEmpty)
                Text(
                  pairing == null
                      ? 'No remembered devices. Add a phone to get started.'
                      : 'Waiting for a phone…',
                ),
              for (final row in _rows.values)
                _phone(
                  row.device,
                  label: row.label.isEmpty ? row.device.identifier : row.label,
                  present: current.containsKey(row.device.id),
                  ready: ready && current.containsKey(row.device.id),
                  pairing: pairing != null,
                ),
              const Divider(height: 32),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (widget.onAndroidAutoSettings != null)
                    TextButton(
                      onPressed: widget.onAndroidAutoSettings,
                      child: const Text('Android Auto settings'),
                    ),
                  if (widget.onCarPlaySettings != null)
                    TextButton(
                      onPressed: widget.onCarPlaySettings,
                      child: const Text('CarPlay settings'),
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );

  String _carPlayPairingInstructions(DeviceConnectionService service) {
    final method = service.carPlayTransport;
    if (method == 'usb') return 'Plug in your iPhone and allow CarPlay.';
    var name = 'Argo CarPlay';
    if (method == 'host_wireless') {
      final state = service.connectivity;
      final radio = state.adapters
          .where((r) => r.id == state.adapter)
          .firstOrNull;
      final label = radio?.name ?? '';
      final suffix = ' (${radio?.id})';
      name = label.endsWith(suffix)
          ? label.substring(0, label.length - suffix.length).trim()
          : label.trim();
      if (name == radio?.id) name = '';
    }
    if (method != 'host_wireless' && method != 'wireless') {
      return 'Follow the connection method selected in CarPlay settings.';
    }
    final device = name.isEmpty ? 'this computer’s Bluetooth name' : '“$name”';
    return 'On your iPhone, open Bluetooth settings and choose $device. Approve pairing in Argo and allow CarPlay on your iPhone.';
  }

  Widget _phone(
    DeviceHubDevice device, {
    required String label,
    required bool present,
    required bool ready,
    required bool pairing,
  }) {
    final service = widget.service;
    final active = device.connected || device.connecting;
    final standby = device.liveSessions
        .where((s) => s.standbySupported && service.canSwitchProjection(s))
        .firstOrNull;
    final projectionActive =
        device.connecting || device.liveSessions.isNotEmpty;
    final partialProjection =
        device.connected && !projectionActive && device.protocol != null;
    final partialMedia =
        device.connected &&
        !device.connecting &&
        device.bluetoothOnly &&
        device.audioSource &&
        !device.mediaConnected;
    final usbProjection =
        device.id.startsWith('projection:') &&
        device.bluetoothAddress == null &&
        device.protocol != null;
    final connectable =
        device.paired ||
        usbProjection ||
        device.saved &&
            device.protocol == ProjectionProtocol.carPlay &&
            service.carPlayTransport != 'host_wireless';
    final linkCandidates =
        usbProjection &&
            device.liveSessions.any(
              (session) => session.device.transport == ProjectionTransport.usb,
            )
        ? service.devices
              .where(
                (phone) =>
                    phone.bluetoothAddress != null &&
                    (phone.paired || phone.saved),
              )
              .toList()
        : const <DeviceHubDevice>[];
    final identified = device.protocol != null || device.bluetoothOnly;
    final chooseProtocol =
        !projectionActive || !identified || device.protocols.length > 1;
    final type = device.protocol == null
        ? device.bluetoothOnly
              ? 'Bluetooth'
              : 'Choose connection type'
        : deviceProtocolLabel(device.protocol!);
    final radio = service.connectivity;
    final wirelessFailure =
        present &&
        device.protocol == ProjectionProtocol.androidAuto &&
        !projectionActive &&
        radio.phase == 'failed' &&
        device.endpoints.any((endpoint) => endpoint.id == radio.selected);
    final status = wirelessFailure
        ? 'Connection failed'
        : standby != null
        ? 'Connected · Standby'
        : device.connecting
        ? 'Connecting…'
        : device.connected
        ? partialMedia
              ? 'Audio not connected'
              : partialProjection
              ? 'Bluetooth connected'
              : 'Connected'
        : device.paired
        ? 'Disconnected'
        : device.saved
        ? 'Saved'
        : 'Nearby';
    return ArgoDeviceChoice(
      key: ValueKey(device.id),
      name: label,
      identifier: device.identifier,
      selected: device.selected,
      status: present ? '$type · $status' : 'No longer nearby',
      actions: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (wirelessFailure && radio.detail.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  radio.detail,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            if (chooseProtocol) ...[
              DropdownButtonFormField<String>(
                key: ValueKey(
                  'device-protocol:${device.id}:${device.protocol?.name}:${device.bluetoothOnly}',
                ),
                isExpanded: true,
                initialValue: device.bluetoothOnly
                    ? 'bluetooth'
                    : device.protocol == null
                    ? null
                    : deviceProtocolValue(device.protocol!),
                decoration: const InputDecoration(
                  labelText: 'Connection type',
                  hintText: 'Choose for this phone',
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'android-auto',
                    child: Text('Android Auto'),
                  ),
                  DropdownMenuItem(value: 'carplay', child: Text('CarPlay')),
                  DropdownMenuItem(
                    value: 'bluetooth',
                    child: Text('Bluetooth only'),
                  ),
                ],
                onChanged: ready && !projectionActive
                    ? (value) {
                        if (value == null) return;
                        _run(
                          () => service.selectProtocol(
                            device.id,
                            deviceProtocolFromValue(value),
                          ),
                        );
                      }
                    : null,
              ),
              const SizedBox(height: 8),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (!active && connectable || partialProjection || partialMedia)
                  FilledButton.icon(
                    key: ValueKey('device-connect:${device.id}'),
                    onPressed: ready && identified
                        ? () => _run(() => service.connect(device.id))
                        : null,
                    icon: const Icon(Icons.link),
                    label: const Text('Connect device'),
                  ),
                if (standby != null)
                  FilledButton.icon(
                    key: ValueKey('device-show:${device.id}'),
                    onPressed: ready
                        ? () => _run(
                            () => service.showProjectionSession(
                              device.id,
                              standby.id,
                            ),
                          )
                        : null,
                    icon: const Icon(Icons.screen_share),
                    label: const Text('Show on dashboard'),
                  ),
                if (active)
                  OutlinedButton.icon(
                    key: ValueKey('device-disconnect:${device.id}'),
                    onPressed: ready
                        ? () => _run(() => service.disconnect(device.id))
                        : null,
                    icon: const Icon(Icons.link_off),
                    label: const Text('Disconnect device'),
                  )
                else if (!connectable && device.endpoints.isNotEmpty)
                  FilledButton.icon(
                    key: ValueKey('device-pair:${device.id}'),
                    onPressed: ready && pairing
                        ? () => _run(() => service.pair(device.id))
                        : null,
                    icon: const Icon(Icons.bluetooth),
                    label: const Text('Pair device'),
                  ),
                if (linkCandidates.isNotEmpty)
                  PopupMenuButton<String>(
                    key: ValueKey('device-link:${device.id}'),
                    enabled: ready,
                    tooltip: 'Link to saved phone',
                    itemBuilder: (_) => [
                      for (final phone in linkCandidates)
                        PopupMenuItem(value: phone.id, child: Text(phone.name)),
                    ],
                    onSelected: (id) async {
                      final phone = linkCandidates
                          .where((phone) => phone.id == id)
                          .firstOrNull;
                      if (phone == null) return;
                      final confirmed = await showDialog<bool>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: Text('Link to ${phone.name}?'),
                          content: const Text(
                            'Only link if this is the same phone. Its USB and Bluetooth connections will share one device entry.',
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context, false),
                              child: const Text('Cancel'),
                            ),
                            FilledButton(
                              onPressed: () => Navigator.pop(context, true),
                              child: const Text('Link device'),
                            ),
                          ],
                        ),
                      );
                      if (confirmed == true && mounted) {
                        await _run(() => service.linkDevice(device.id, id));
                      }
                    },
                    child: const Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 12,
                      ),
                      child: Text('Link to saved phone'),
                    ),
                  ),
                if (device.saved || device.paired)
                  TextButton(
                    key: ValueKey('device-forget:${device.id}'),
                    onPressed: ready
                        ? () async {
                            if (await confirmArgoAction(
                                  context,
                                  title: 'Forget ${device.name}?',
                                  explanation: device.paired
                                      ? 'Remove this phone from Argo and unpair it from the available Bluetooth controllers.'
                                      : 'Remove this saved phone and its connection preferences from Argo. Pairings on disconnected Bluetooth controllers must be removed separately.',
                                  action: 'Forget device',
                                ) &&
                                mounted) {
                              await _run(() => service.forget(device.id));
                            }
                          }
                        : null,
                    child: const Text('Forget device'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
