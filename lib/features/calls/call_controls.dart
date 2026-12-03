import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../../core/connectivity/connectivity_service.dart';

typedef DashboardCall = ({String id, String label, String state});

List<DashboardCall> currentCalls(ConnectivitySnapshot snapshot) {
  final info = snapshot.calls;
  final entries = info?['calls'];
  if (!snapshot.daemonConnected ||
      info?['phase'] != 'connected' ||
      entries is! List) {
    return [];
  }
  return [
    for (final entry in entries.whereType<Map>())
      if (entry case {'id': final String id, 'state': final String state})
        (
          id: id,
          label:
              (entry['name'] as String?) ??
              (entry['number'] as String?) ??
              'Unknown caller',
          state: state,
        ),
  ];
}

bool ringing(DashboardCall call) =>
    call.state == 'incoming' || call.state == 'waiting';

Future<void> requestCall(
  ConnectivityService service,
  String action, {
  String target = '',
}) async {
  final operation = DateTime.now().microsecondsSinceEpoch;
  final done = Completer<void>();
  final subscription = service.connectivityChanges.listen((snapshot) {
    if (done.isCompleted) return;
    if (snapshot.calls?['operation'] == operation) {
      final error = snapshot.calls?['error'];
      if (error == null) {
        done.complete();
      } else {
        done.completeError(StateError(error.toString()));
      }
    } else if (!snapshot.daemonConnected) {
      done.completeError(StateError('Call controller disconnected'));
    }
  });
  try {
    await Future.wait([
      service.connectivityCommand(action, target: target, prompt: operation),
      done.future.timeout(const Duration(seconds: 16)),
    ], eagerError: true);
  } finally {
    unawaited(subscription.cancel());
    if (!done.isCompleted) done.complete();
  }
}

class CallControls extends StatefulWidget {
  const CallControls({required this.call, required this.service, super.key});
  final DashboardCall call;
  final ConnectivityService service;
  @override
  State<CallControls> createState() => _CallControlsState();
}

class _CallControlsState extends State<CallControls> {
  bool busy = false;
  Future<void> run(String action) async {
    if (busy) return;
    final id = widget.call.id;
    if (!currentCalls(widget.service.connectivity).any((call) => call.id == id)) {
      return;
    }
    setState(() => busy = true);
    try {
      await requestCall(widget.service, action, target: id);
    } on Object catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final call = widget.call;
    final incoming = ringing(call);
    final colors = Theme.of(context).colorScheme;
    final phase = switch (call.state) {
      'incoming' => 'Incoming call',
      'waiting' => 'Call waiting',
      'active' => 'In call',
      'dialing' || 'alerting' => 'Calling…',
      'held' => 'On hold',
      _ => 'Phone call',
    };
    return Material(
      color: colors.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(16),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      phase,
                      style: Theme.of(context).textTheme.labelMedium
                          ?.copyWith(color: colors.primary),
                    ),
                    Text(
                      call.label,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ],
                ),
              ),
            ),
            if (incoming)
              IconButton.filled(
                tooltip: 'Answer',
                icon: const Icon(Icons.call),
                onPressed: busy ? null : () => run('callsAnswer'),
              ),
            IconButton.filledTonal(
              tooltip: incoming ? 'Decline' : 'End call',
              color: colors.error,
              icon: const Icon(Icons.call_end),
              onPressed: busy ? null : () => run('callsHangup'),
            ),
          ],
        ),
      ),
    );
  }
}
