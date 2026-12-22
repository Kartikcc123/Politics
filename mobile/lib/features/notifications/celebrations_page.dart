import 'package:flutter/material.dart';

import '../../core/api_client.dart';
import '../../core/contact_actions.dart';
import '../../core/theme.dart';
import '../../layout/app_layout.dart';
import '../../widgets/common.dart';
import '../calendar/calendar_events_page.dart';
import '../messages/bulk_message_page.dart';
import '../voters/voter_edit_page.dart';

class CelebrationsPage extends StatefulWidget {
  const CelebrationsPage({super.key});
  @override
  State<CelebrationsPage> createState() => _CelebrationsPageState();
}

class _CelebrationsPageState extends State<CelebrationsPage> {
  String _fullImageUrl(String? rel) {
    final path = (rel ?? '').trim();
    if (path.isEmpty) return '';
    if (path.startsWith('http://') || path.startsWith('https://')) return path;
    return '${api.baseUrl}${path.startsWith('/') ? '' : '/'}$path';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('आज की सूचनाएँ व कार्यक्रम'),
          actions: [
            IconButton(
              tooltip: 'कार्यक्रम कैलेंडर खोलें',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const CalendarEventsPage(),
                ),
              ),
              icon: const Icon(Icons.calendar_month_rounded),
            ),
            IconButton(
              tooltip: 'Birthday bulk campaign',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const BulkMessagePage(
                    initialEventType: 'birthday',
                  ),
                ),
              ),
              icon: const Icon(Icons.campaign_rounded),
            ),
          ],
        ),
        body: AppPage(children: [
          FutureBlock<Map<String, dynamic>>(
            load: () => api.get('/api/notifications/today'),
            builder: (data) => Column(children: [
              _calendarGroup(
                '📅 आज के कार्यक्रम (कैलेंडर)',
                List.from(data['calendarEvents'] ?? []),
                showDate: false,
              ),
              const SizedBox(height: 16),
              if ((data['upcomingEvents'] as List?)?.isNotEmpty == true) ...[
                _calendarGroup(
                  '📆 आने वाले कार्यक्रम',
                  List.from(data['upcomingEvents'] ?? []),
                  showDate: true,
                ),
                const SizedBox(height: 16),
              ],
              _group('🎂 जन्मदिन', List.from(data['birthdays'] ?? []), true),
              const SizedBox(height: 16),
              _group('💐 विवाह वर्षगाँठ',
                  List.from(data['anniversaries'] ?? []), false),
            ]),
          ),
        ]),
      );

  Widget _calendarGroup(String title, List<dynamic> items,
          {required bool showDate}) =>
      Panel(
        title: '$title (${items.length})',
        child: items.isEmpty
            ? Row(
                children: [
                  const Expanded(child: Text('आज कोई कैलेंडर कार्यक्रम नहीं है।')),
                  TextButton.icon(
                    onPressed: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const CalendarEventsPage(),
                      ),
                    ),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('कैलेंडर खोलें'),
                  ),
                ],
              )
            : Column(
                children: items.map((raw) {
                  final ev = Map<String, dynamic>.from(raw);
                  final imgUrl = _fullImageUrl('${ev['imageUrl'] ?? ''}');
                  final phone = '${ev['contactPhone'] ?? ''}'.trim();
                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(vertical: 4),
                    leading: imgUrl.isNotEmpty
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Image.network(
                              imgUrl,
                              width: 48,
                              height: 48,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => const CircleAvatar(
                                backgroundColor: softBlue,
                                child: Icon(Icons.event_rounded, color: blue),
                              ),
                            ),
                          )
                        : const CircleAvatar(
                            backgroundColor: softBlue,
                            child: Icon(Icons.event_rounded, color: blue),
                          ),
                    title: Text(
                      '${ev['title'] ?? ''}',
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                    subtitle: Text(
                      [
                        if (showDate && '${ev['date'] ?? ''}'.isNotEmpty)
                          '📅 ${ev['date']}',
                        if ('${ev['time'] ?? ''}'.isNotEmpty) '🕒 ${ev['time']}',
                        if ('${ev['category'] ?? ''}'.isNotEmpty)
                          '${ev['category']}',
                        if ('${ev['location'] ?? ''}'.isNotEmpty)
                          '📍 ${ev['location']}',
                      ].join(' • '),
                    ),
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const CalendarEventsPage(),
                      ),
                    ),
                    trailing: phone.isNotEmpty
                        ? IconButton(
                            tooltip: 'कॉल करें',
                            icon: const Icon(Icons.call_rounded, color: blue),
                            onPressed: () => callNumber(context, phone),
                          )
                        : const Icon(Icons.chevron_right_rounded, color: muted),
                  );
                }).toList(),
              ),
      );

  Widget _group(String title, List<dynamic> items, bool birthday) => Panel(
        title: '$title (${items.length})',
        child: items.isEmpty
            ? const Text('आज कोई कार्यक्रम नहीं है।')
            : Column(
                children: items.map((raw) {
                  final voter = Map<String, dynamic>.from(raw);
                  return ListTile(
                    leading: CircleAvatar(
                        child: Icon(birthday
                            ? Icons.cake_outlined
                            : Icons.favorite_outline)),
                    title: Text(
                        '${voter['name'] ?? ''} ${voter['surname'] ?? ''}',
                        style: const TextStyle(fontWeight: FontWeight.w800)),
                    subtitle: Text(
                        '${voter['mobile'] ?? '-'} • ${voter['village'] ?? voter['location'] ?? ''}'),
                    onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => VoterEditPage(
                                voter: voter, onSaved: () => setState(() {})))),
                    trailing: IconButton(
                      tooltip: 'WhatsApp greeting',
                      icon: const Icon(Icons.chat, color: Colors.green),
                      onPressed: () => openWhatsApp(
                        context,
                        '${voter['mobile'] ?? ''}',
                        message: birthday
                            ? '🎂 जन्मदिन की हार्दिक शुभकामनाएँ ${voter['name'] ?? ''} जी! आपका जीवन सुख, स्वास्थ्य और सफलता से भरा रहे।'
                            : '💐 विवाह वर्षगाँठ की हार्दिक शुभकामनाएँ ${voter['name'] ?? ''} जी! आपका दाम्पत्य जीवन सदैव सुखमय रहे।',
                      ),
                    ),
                  );
                }).toList(),
              ),
      );
}
