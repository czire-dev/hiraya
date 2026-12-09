// OWNER: Person 6 (Notifications & QA)
// This screen presents repository notifications; reminder delivery stays in
// the existing trusted worker (Firebase) or in-memory repository (mock).

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/format.dart';
import '../../core/widgets.dart';
import '../../models/app_notification.dart';
import '../../state/app_state.dart';

enum _AlertFilter { all, unread, reminders }

class NotificationsScreen extends StatefulWidget {
  const NotificationsScreen({super.key});

  @override
  State<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends State<NotificationsScreen> {
  _AlertFilter _filter = _AlertFilter.all;
  bool _marking = false;

  Future<void> _markAllRead() async {
    if (_marking) return;
    setState(() => _marking = true);
    try {
      await context.read<AppState>().markAllRead();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not mark alerts as read. Try again.')),
      );
    } finally {
      if (mounted) setState(() => _marking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = context.watch<AppState>();
    final items = state.repo.notificationsFor(state.me.id).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final unread = items.where((item) => !item.read).length;
    final reminders = items.where((item) => item.isReminder).length;
    final visible = items.where((item) => switch (_filter) {
      _AlertFilter.all => true,
      _AlertFilter.unread => !item.read,
      _AlertFilter.reminders => item.isReminder,
    }).toList();
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              sliver: SliverToBoxAdapter(
                child: Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: colors.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: colors.outlineVariant),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Your alerts', style: theme.textTheme.headlineSmall),
                      const SizedBox(height: 6),
                      Text(
                        unread == 0 ? 'You are all caught up.' : '$unread unread ${unread == 1 ? 'alert' : 'alerts'}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text('$reminders consultation ${reminders == 1 ? 'reminder' : 'reminders'}'),
                      const SizedBox(height: 8),
                      OutlinedButton.icon(
                        onPressed: unread == 0 || _marking ? null : _markAllRead,
                        icon: _marking
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.done_all),
                        label: const Text('Mark all as read'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              sliver: SliverToBoxAdapter(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final option in _AlertFilter.values)
                      ChoiceChip(
                        label: Text(switch (option) {
                          _AlertFilter.all => 'All',
                          _AlertFilter.unread => 'Unread',
                          _AlertFilter.reminders => 'Reminders',
                        }),
                        selected: _filter == option,
                        onSelected: (_) => setState(() => _filter = option),
                      ),
                  ],
                ),
              ),
            ),
            if (visible.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: EmptyState(
                  icon: _filter == _AlertFilter.reminders
                      ? Icons.alarm
                      : Icons.notifications_none,
                  message: switch (_filter) {
                    _AlertFilter.all => 'No notifications yet.',
                    _AlertFilter.unread => 'No unread notifications.',
                    _AlertFilter.reminders => 'No consultation reminders yet.',
                  },
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) => Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _NotificationCard(notification: visible[index]),
                    ),
                    childCount: visible.length,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _NotificationCard extends StatelessWidget {
  const _NotificationCard({required this.notification});

  final AppNotification notification;

  @override
  Widget build(BuildContext context) {
    final n = notification;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final icon = n.isReminder
        ? (n.read ? Icons.alarm : Icons.alarm_on)
        : (n.read ? Icons.notifications_none : Icons.notifications_active);
    final category = n.isReminder ? 'Upcoming consultation' : 'Booking update';
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: n.read ? colors.surface : colors.surfaceContainerHigh,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: n.read ? colors.outlineVariant : colors.primary),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                color: n.read ? colors.surfaceContainerHighest : colors.primaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                icon,
                color: n.read ? colors.onSurfaceVariant : colors.onPrimaryContainer,
                semanticLabel: n.isReminder ? 'Reminder' : 'Update',
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(category, style: theme.textTheme.labelMedium?.copyWith(color: colors.primary)),
                      if (!n.read)
                        Text('New', style: theme.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.bold)),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    n.message,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: n.read ? FontWeight.normal : FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    fmtDateTime(n.createdAt),
                    style: theme.textTheme.bodySmall?.copyWith(color: colors.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
