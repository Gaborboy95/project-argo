import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/diagnostics/service_failure.dart';
import '../../app/navigation/dashboard_navigation.dart';
import '../../core/audio/microphone_ownership.dart';
import '../../core/connectivity/connectivity_service.dart';
import '../shared/status_panel.dart';
import '../shared/argo_components.dart';
import 'call_controls.dart';
import 'phonebook_card.dart';

enum _PhoneTab { recent, contacts, keypad }

class CallsPage extends StatefulWidget {
  const CallsPage({
    required this.service,
    this.recentCallsRequest = 0,
    super.key,
  });
  final ConnectivityService? service;
  final int recentCallsRequest;
  @override
  State<CallsPage> createState() => _CallsPageState();
}

class _CallsPageState extends State<CallsPage> {
  final number = TextEditingController();
  _PhoneTab tab = _PhoneTab.recent;
  String? phone, error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.recentCallsRequest != 0) _wheelRecents();
  }

  @override
  void didUpdateWidget(CallsPage old) {
    super.didUpdateWidget(old);
    if (old.recentCallsRequest != widget.recentCallsRequest) _wheelRecents();
  }

  void _wheelRecents() {
    tab = _PhoneTab.recent;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || busy) return;
      final calls = widget.service?.connectivity.calls;
      if (calls?['phase'] != 'connected') return;
      final book = calls?['phonebook'];
      if (book is Map && book['busy'] == true) return;
      phone = calls?['device'] as String?;
      unawaited(command('callsPhonebook', target: 'recent:0'));
    });
  }

  @override
  void dispose() {
    number.dispose();
    super.dispose();
  }

  Future<void> command(String action, {String target = ''}) async {
    final service = widget.service;
    if (busy || service == null) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await requestCall(service, action, target: target);
    } on Object catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  void choose(String value) => setState(() {
    number.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    tab = _PhoneTab.keypad;
  });

  @override
  Widget build(BuildContext context) {
    final service = widget.service;
    final theme = Theme.of(context);
    return StreamBuilder<ConnectivitySnapshot>(
      stream: service?.connectivityChanges,
      initialData: service?.connectivity,
      builder: (context, event) {
        final state = event.data ?? const ConnectivitySnapshot();
        final calls = state.calls;
        final devices = state.devices
            .where((d) => d.paired && d.adapterId == state.adapter)
            .toList();
        final chosen =
            [
                  phone,
                  calls?['device'],
                  state.selected,
                  if (devices.length == 1) devices.first.id,
                ]
                .whereType<String>()
                .where((id) => devices.any((d) => d.id == id))
                .firstOrNull;
        final connected =
            state.daemonConnected &&
            chosen != null &&
            calls?['phase'] == 'connected' &&
            calls?['device'] == chosen;
        final device = devices.where((d) => d.id == chosen).firstOrNull;
        return ListView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 25,
                    backgroundColor: theme.colorScheme.primaryContainer,
                    child: Icon(
                      Icons.phone_outlined,
                      color: theme.colorScheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Phone', style: theme.textTheme.headlineMedium),
                        Text(
                          connected ? device!.name : 'Hands-free disconnected',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (service != null && !connected && chosen != null)
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.bluetooth),
                      label: const Text('Connect'),
                      onPressed: busy
                          ? null
                          : () => command('callsConnect', target: chosen),
                    )
                  else if (DashboardNavigation.of(context) case final nav?
                      when chosen == null)
                    TextButton(
                      onPressed: nav.openDevices,
                      child: const Text('Devices'),
                    ),
                ],
              ),
            ),
            if (service != null)
              ExpansionTile(
                title: const Text('Phone & microphone'),
                leading: const Icon(Icons.tune),
                childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                children: [
                  if (devices.isNotEmpty)
                    DropdownButtonFormField<String>(
                      key: ValueKey(chosen),
                      initialValue: chosen,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Paired phone',
                      ),
                      items: [
                        for (final d in devices)
                          DropdownMenuItem(value: d.id, child: Text(d.name)),
                      ],
                      onChanged: busy
                          ? null
                          : (id) => setState(() {
                              phone = id;
                              number.clear();
                            }),
                    ),
                  if (connected)
                    TextButton(
                      onPressed: busy ? null : () => command('callsDisconnect'),
                      child: const Text('Disconnect calls'),
                    ),
                  if (calls?['detail'] case final String detail
                      when detail.isNotEmpty)
                    Text(detail),
                  const Text(
                    'For a dual-SIM phone, choose the default calling SIM on the phone.',
                  ),
                  MicrophoneCard(service: service),
                  if (currentCalls(state).isNotEmpty)
                    TextButton(
                      onPressed: busy ? null : () => command('callsAudio'),
                      child: const Text('Retry call audio'),
                    ),
                ],
              ),
            if (error ?? calls?['error'] case final String message)
              Text(message, style: TextStyle(color: theme.colorScheme.error)),
            if (service != null)
              for (final call in currentCalls(state))
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: CallControls(
                    key: ValueKey(call.id),
                    call: call,
                    service: service,
                  ),
                ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final (item, label, icon) in [
                  (_PhoneTab.recent, 'Recents', Icons.history),
                  (_PhoneTab.contacts, 'Contacts', Icons.contacts_outlined),
                  (_PhoneTab.keypad, 'Keypad', Icons.dialpad),
                ])
                  ChoiceChip(
                    label: Text(label),
                    avatar: Icon(icon, size: 18),
                    showCheckmark: false,
                    selected: item == tab,
                    onSelected: (_) => setState(() => tab = item),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            if (tab == _PhoneTab.keypad)
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 330),
                  child: Column(
                    children: [
                      TextField(
                        controller: number,
                        keyboardType: TextInputType.phone,
                        maxLength: 64,
                        textAlign: TextAlign.center,
                        style: theme.textTheme.headlineSmall,
                        decoration: InputDecoration(
                          labelText: 'Telephone number',
                          counterText: '',
                          suffixIcon: IconButton(
                            tooltip: 'Backspace',
                            icon: const Icon(Icons.backspace_outlined),
                            onPressed: () => _editNumber(null),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      for (final row in ['123', '456', '789', '*0#'])
                        Row(
                          children: [
                            for (final digit in row.split(''))
                              Expanded(
                                child: Padding(
                                  padding: const EdgeInsets.all(3),
                                  child: OutlinedButton(
                                    onPressed: () => _editNumber(digit),
                                    onLongPress: digit == '0'
                                        ? () => _editNumber('+')
                                        : null,
                                    child: Text(
                                      digit,
                                      style: theme.textTheme.titleLarge,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      const SizedBox(height: 12),
                      ValueListenableBuilder(
                        valueListenable: number,
                        builder: (context, value, _) => FilledButton.icon(
                          icon: const Icon(Icons.call),
                          label: const Text('Call'),
                          onPressed:
                              connected && !busy && value.text.trim().isNotEmpty
                              ? () => command(
                                  'callsDial',
                                  target: value.text.trim(),
                                )
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (tab != _PhoneTab.keypad)
              PhonebookCard(
                key: ValueKey((chosen, tab)),
                kind: tab.name,
                connected: connected,
                book: connected
                    ? (calls?['phonebook'] as Map<String, dynamic>?)
                    : null,
                enabled: connected && !busy,
                request: command,
                choose: choose,
              ),
          ],
        );
      },
    );
  }

  void _editNumber(String? digit) {
    final text = number.text;
    final selection = number.selection;
    var start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    if (digit == null && start == end && start > 0) start--;
    final result = text.replaceRange(start, end, digit ?? '');
    if (result.length > 64) return;
    number.value = TextEditingValue(
      text: result,
      selection: TextSelection.collapsed(offset: start + (digit?.length ?? 0)),
    );
  }
}

class MicrophoneCard extends StatelessWidget {
  const MicrophoneCard({required this.service, super.key});
  final ConnectivityService service;
  Future<void> _command(
    BuildContext context,
    String action, {
    String target = '',
    bool accept = false,
  }) async {
    try {
      await service.connectivityCommand(action, target: target, accept: accept);
    } on Object catch (e) {
      if (context.mounted) {
        await showArgoFailure(
          context,
          ServiceFailure(
            feature: 'audio',
            operation: 'configure',
            kind: FailureKind.rejected,
            summary: 'Could not change the microphone setting',
            cause: e,
            retryable: true,
          ),
          onRetry: () =>
              _command(context, action, target: target, accept: accept),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<ConnectivitySnapshot>(
    stream: service.connectivityChanges,
    initialData: service.connectivity,
    builder: (context, event) {
      final voice = event.data?.voice;
      final inputs = (voice?['inputs'] as List?) ?? [];
      final selected = voice?['selected'] as String?;
      final owner = voice?['owner'] as String? ?? '';
      final ownership = MicrophoneOwnership.parse(voice?['ownership']);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ArgoSection(title: 'Voice input', children: []),
          Text(ownership.message),
          if (ownership.occupied)
            const Text(
              'End the current voice session before retrying. Active capture will not be interrupted.',
            ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: ValueKey(selected),
            initialValue: inputs.any((i) => i['id'] == selected)
                ? selected
                : null,
            decoration: const InputDecoration(
              labelText: 'USB ADC or mixed PipeWire input',
            ),
            items: [
              for (final i in inputs)
                DropdownMenuItem(
                  value: i['id'] as String,
                  child: Text(i['name'] as String),
                ),
            ],
            onChanged: owner.isNotEmpty || ownership.occupied
                ? null
                : (v) {
                    if (v != null) {
                      _command(context, 'microphone', target: v);
                    }
                  },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Mute microphone'),
            value: voice?['muted'] == true,
            onChanged: (v) => _command(context, 'microphoneMute', accept: v),
          ),
          Text(voice?['detail'] as String? ?? 'Microphone service unavailable'),
          if (voice?['test_error'] case final String error)
            ArgoStatusPanel(
              status: ArgoStatus.failed,
              summary: 'Microphone input test failed',
              failure: ServiceFailure(
                feature: 'audio',
                operation: 'configure',
                kind: FailureKind.unavailableDevice,
                summary: 'Microphone input test failed',
                cause: error,
                retryable: true,
              ),
              onRetry: owner.isEmpty && !ownership.occupied
                  ? () => _command(context, 'microphoneTest')
                  : null,
            ),
          if (voice?['testing'] == true) ...[
            LinearProgressIndicator(
              value: (voice?['test_peak'] as num? ?? 0).toDouble().clamp(0, 1),
            ),
            TextButton(
              onPressed: () => _command(context, 'microphoneTestStop'),
              child: const Text('Stop input test'),
            ),
          ] else
            TextButton(
              onPressed:
                  owner.isNotEmpty || ownership.occupied || selected == null
                  ? null
                  : () => _command(context, 'microphoneTest'),
              child: const Text('Test input level for 3 seconds'),
            ),
          const Text(
            'Only a level meter is shown; microphone audio is not saved.',
          ),
          if (owner.isNotEmpty)
            Text(
              'Microphone owner: ${switch (owner) {
                'androidAuto' => 'Android Auto',
                'bluetoothCall' => 'Bluetooth call',
                'setupTest' => 'Input level test',
                _ => owner,
              }}',
            ),
          const Text(
            'The selected input is mixed to mono. Use an ADC mix node to choose channel weights. CarPlay calls use echo cancellation; Bluetooth calls and Android Auto do not.',
          ),
        ],
      );
    },
  );
}
