import 'package:material_ui/material_ui.dart';

class VehicleAbout extends StatelessWidget {
  const VehicleAbout({required this.model, super.key});
  final String model;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Image.asset(
            'assets/dashboard/sedan.webp',
            height: 128,
            fit: BoxFit.contain,
            excludeFromSemantics: true,
          ),
          InkWell(
            key: const ValueKey('vehicle-model'),
            onLongPress: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => ServiceModePage(model: model),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('About this vehicle', style: theme.textTheme.labelLarge),
                  Text(model, style: theme.textTheme.headlineSmall),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class ServiceModePage extends StatelessWidget {
  const ServiceModePage({required this.model, super.key});
  final String model;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Service Mode')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(model, style: theme.textTheme.headlineMedium),
                  const SizedBox(height: 12),
                  Material(
                    color: theme.colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(14),
                    child: const ListTile(
                      leading: Icon(Icons.science_outlined),
                      title: Text('Demo data'),
                      subtitle: Text(
                        'Sample readings for a parked vehicle. Diagnostic CAN is offline.',
                      ),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Text('Electrical system', style: theme.textTheme.titleLarge),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 24,
                    runSpacing: 12,
                    children: [
                      for (final (label, value) in [
                        ('Supply voltage', '12.6 V'),
                        ('Ignition', 'Off'),
                        ('CAN bus load', '8%'),
                      ])
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(label, style: theme.textTheme.bodySmall),
                            Text(value, style: theme.textTheme.headlineSmall),
                          ],
                        ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Text('Control modules', style: theme.textTheme.titleLarge),
                  for (final (label, icon, status, detail) in [
                    (
                      'Gateway',
                      Icons.hub_outlined,
                      'Online',
                      'Three modules responded in the sample scan.',
                    ),
                    (
                      'Instrument cluster',
                      Icons.speed_outlined,
                      'Online',
                      'The sample cluster reports a healthy display and supply.',
                    ),
                    (
                      'Infotainment',
                      Icons.speaker_outlined,
                      '1 stored event',
                      'Sample event · Supply voltage dropped during a previous start.',
                    ),
                  ])
                    ExpansionTile(
                      leading: Icon(icon),
                      title: Text(label),
                      subtitle: Text(status),
                      children: [ListTile(title: Text(detail))],
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
