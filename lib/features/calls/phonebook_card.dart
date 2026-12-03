import 'package:material_ui/material_ui.dart';

/// A bounded, transient PBAP page. Choosing a number never places a call.
class PhonebookCard extends StatefulWidget {
  const PhonebookCard({
    required this.book,
    this.kind,
    this.connected = true,
    required this.enabled,
    required this.request,
    required this.choose,
    super.key,
  });
  final Map<String, dynamic>? book;
  final String? kind;
  final bool enabled, connected;
  final Future<void> Function(String action, {String target}) request;
  final void Function(String number) choose;
  @override
  State<PhonebookCard> createState() => _PhonebookCardState();
}

class _PhonebookCardState extends State<PhonebookCard> {
  String query = '';
  @override
  Widget build(BuildContext context) {
    final selected = widget.kind;
    final book = selected == null || widget.book?['kind'] == selected
        ? widget.book
        : null;
    final loading = widget.book?['busy'] == true;
    final recent = book?['kind'] == 'recent';
    final offset = book?['offset'] as int? ?? 0;
    final entries = (book?['entries'] as List? ?? []).where(
      (e) => '${e['name']} ${(e['numbers'] as List).join(' ')}'
          .toLowerCase()
          .contains(query.toLowerCase()),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(switch (selected) {
          'recent' => 'Recent calls',
          'contacts' => 'Phone contacts',
          _ => 'Phone contacts and recent calls',
        }, style: Theme.of(context).textTheme.titleLarge),
        if (!widget.connected)
          const Text(
            'Connect a hands-free phone to see its calls and contacts.',
          )
        else if (book == null || book['kind'] == '')
          const Text(
            'Allow contact and call-history sharing on your phone to load this list.',
          ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            if (selected != 'recent')
              OutlinedButton(
                onPressed: widget.enabled && !loading
                    ? () =>
                          widget.request('callsPhonebook', target: 'contacts:0')
                    : null,
                child: const Text('Import contacts'),
              ),
            if (selected != 'contacts')
              OutlinedButton(
                onPressed: widget.enabled && !loading
                    ? () => widget.request('callsPhonebook', target: 'recent:0')
                    : null,
                child: const Text('Import recent calls'),
              ),
            if (loading || book != null && book['kind'] != '')
              TextButton(
                onPressed: () => widget.request('callsPhonebookClear'),
                child: Text(loading ? 'Cancel import' : 'Clear'),
              ),
          ],
        ),
        if (loading) const LinearProgressIndicator(),
        if (book?['detail'] case final String detail
            when detail.isNotEmpty &&
                (book?['failed'] == true ||
                    loading ||
                    (book?['entries'] as List?)?.isEmpty != false))
          Text(detail),
        if ((book?['entries'] as List? ?? []).isNotEmpty) ...[
          TextField(
            decoration: const InputDecoration(
              labelText: 'Search this page',
              prefixIcon: Icon(Icons.search),
            ),
            onChanged: (v) => setState(() => query = v),
          ),
          for (final entry in entries) ...[
            for (final number in entry['numbers'] as List)
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                leading: CircleAvatar(
                  child: Icon(recent ? Icons.history : Icons.person_outline),
                ),
                title: Text(
                  entry['name'] == 'Unnamed contact'
                      ? number as String
                      : entry['name'] as String,
                ),
                subtitle: entry['name'] == 'Unnamed contact'
                    ? null
                    : Text(number as String),
                trailing: const Icon(Icons.chevron_right),
                onTap: widget.enabled
                    ? () => widget.choose(number as String)
                    : null,
              ),
            if ((entry['numbers'] as List).isEmpty)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(entry['name'] as String),
                subtitle: const Text('No supported telephone number'),
              ),
          ],
        ],
        if (offset > 0 || book?['more'] == true)
          Wrap(
            spacing: 12,
            children: [
              OutlinedButton(
                onPressed: widget.enabled && !loading && offset > 0
                    ? () => widget.request(
                        'callsPhonebook',
                        target:
                            '${recent ? 'recent' : 'contacts'}:${(offset - 40).clamp(0, 1000)}',
                      )
                    : null,
                child: const Text('Previous page'),
              ),
              OutlinedButton(
                onPressed: widget.enabled && !loading && book?['more'] == true
                    ? () => widget.request(
                        'callsPhonebook',
                        target:
                            '${recent ? 'recent' : 'contacts'}:${offset + 40}',
                      )
                    : null,
                child: const Text('Next page'),
              ),
            ],
          ),
      ],
    );
  }
}
