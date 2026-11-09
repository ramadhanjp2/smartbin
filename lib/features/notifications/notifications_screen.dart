import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/format/formatters.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/common.dart';
import '../../data/models.dart';
import '../../state/providers.dart';

/// S10 – Daftar notifikasi yang dibuka dari ikon lonceng di app bar.
class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({super.key});

  @override
  ConsumerState<NotificationsScreen> createState() => _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen> {
  Future<void> _refresh() async {
    ref.invalidate(notificationsProvider);
    try {
      await ref.read(notificationsProvider.future);
    } catch (error) {
      if (mounted) showSnack(context, errorText(error));
    }
  }

  Future<void> _markRead(AppNotification notification) async {
    if (notification.read) return;
    try {
      await ref.read(repositoryProvider).markNotificationRead(notification.id);
      ref.invalidate(notificationsProvider);
    } catch (error) {
      if (mounted) showSnack(context, errorText(error));
    }
  }

  Future<void> _markAllRead() async {
    try {
      await ref.read(repositoryProvider).markAllNotificationsRead();
      ref.invalidate(notificationsProvider);
    } catch (error) {
      if (mounted) showSnack(context, errorText(error));
    }
  }

  String? _destinationFor(AppNotification notification) {
    final user = ref.read(currentUserProvider);
    switch (notification.kind) {
      case NotificationKind.deposit:
        final id = notification.depositId;
        return id == null || id.isEmpty ? null : '/deposit/${Uri.encodeComponent(id)}';
      case NotificationKind.card:
        return '/profile';
      case NotificationKind.sync:
        final heldPoints = notification.tag?.toLowerCase() == 'tertahan' || notification.body.toLowerCase().contains('belum tertaut');
        return heldPoints && user?.isCardLinked == false ? '/link-ktp' : null;
      case NotificationKind.machine:
        return '/machines';
      case NotificationKind.achievement:
        return null;
    }
  }

  Future<void> _openNotification(AppNotification notification, String destination) async {
    if (!notification.read) await _markRead(notification);
    if (mounted) context.push(destination);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final notifications = ref.watch(notificationsProvider);
    final unreadCount = notifications.value?.where((notification) => !notification.read).length ?? 0;

    return Scaffold(
      appBar: const SmartbinAppBar(title: 'Notifikasi', showBack: true),
      body: RefreshIndicator(
        color: p.brand,
        onRefresh: _refresh,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text('$unreadCount Belum Dibaca', style: context.text.headlineLarge?.copyWith(color: p.textPrimary)),
                ),
                TextButton(onPressed: unreadCount == 0 ? null : _markAllRead, child: const Text('Tandai Semua Dibaca')),
              ],
            ),
            const SizedBox(height: 4),
            Text('Informasi terbaru tentang setoran dan akun Anda.', style: context.text.bodyMedium?.copyWith(color: p.textMuted)),
            const SizedBox(height: 16),
            switch (notifications) {
              AsyncValue(:final value?) when value.isEmpty => const EmptyView(
                icon: Icons.notifications_none,
                title: 'Belum ada notifikasi',
                message: 'Notifikasi setoran dan akun akan muncul di sini.',
              ),
              AsyncValue(:final value?) => Column(
                children: [
                  for (final notification in value)
                    Builder(
                      builder: (context) {
                        final destination = _destinationFor(notification);
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: _NotificationCard(
                            notification: notification,
                            onTap: destination == null ? null : () => _openNotification(notification, destination),
                          ),
                        );
                      },
                    ),
                ],
              ),
              AsyncValue(:final error?) => ErrorView(error: error, onRetry: () => ref.invalidate(notificationsProvider)),
              _ => const SkeletonList(count: 4),
            },
          ],
        ),
      ),
    );
  }
}

class _NotificationCard extends StatelessWidget {
  const _NotificationCard({required this.notification, this.onTap});

  final AppNotification notification;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final (icon, color) = switch (notification.kind) {
      NotificationKind.deposit => (Icons.recycling, p.success),
      NotificationKind.card => (Icons.credit_card, p.brand),
      NotificationKind.sync => (Icons.sync, p.warning),
      NotificationKind.achievement => (Icons.emoji_events_outlined, p.warning),
      NotificationKind.machine => (Icons.sensors, p.brand),
    };

    return SectionCard(
      color: notification.read ? p.card : p.cardMuted,
      padding: const EdgeInsets.all(16),
      onTap: onTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconTile(icon: icon, background: color.withValues(alpha: 0.12), foreground: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        notification.title,
                        style: context.text.titleMedium?.copyWith(
                          color: p.textPrimary,
                          fontWeight: notification.read ? FontWeight.w600 : FontWeight.w800,
                        ),
                      ),
                    ),
                    if (!notification.read) ...[
                      const SizedBox(width: 8),
                      Container(
                        width: 9,
                        height: 9,
                        margin: const EdgeInsets.only(top: 6),
                        decoration: BoxDecoration(color: p.brand, shape: BoxShape.circle),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                Text(notification.body, style: context.text.bodySmall?.copyWith(color: p.textSecondary)),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(Fmt.ago(notification.createdAt, DateTime.now()), style: context.text.labelMedium?.copyWith(color: p.textMuted)),
                    if (notification.tag case final tag?) StatusPill(label: tag, tone: PillTone.neutral),
                    if (notification.points case final points?) StatusPill(label: '+${Fmt.points(points)} poin'),
                  ],
                ),
              ],
            ),
          ),
          if (onTap != null) ...[const SizedBox(width: 8), Icon(Icons.chevron_right, color: p.textMuted)],
        ],
      ),
    );
  }
}
