import 'package:flutter/material.dart';

import '../updater.dart';

/// Блок обновления в «О программе».
class UpdateCard extends StatelessWidget {
  final Updater updater;
  const UpdateCard({super.key, required this.updater});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: updater,
        builder: (context, _) => _body(context),
      );

  Widget _body(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final muted = TextStyle(color: cs.onSurfaceVariant, fontSize: 13);
    final u = updater.available;
    final err = updater.error;
    final children = <Widget>[];

    if (u != null) {
      children.add(Text('Доступна версия ${u.version}',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)));
      if (u.notes.isNotEmpty) {
        children
          ..add(const SizedBox(height: 6))
          ..add(Text(u.notes, style: muted));
      }
      children.add(const SizedBox(height: 12));
    }

    switch (updater.stage) {
      case UpdateStage.checking:
        children.add(_busy('Проверяем…'));
      case UpdateStage.installing:
        children.add(_busy('Запускаем установку…'));
      case UpdateStage.downloading:
        final p = updater.progress;
        children
          ..add(LinearProgressIndicator(value: p))
          ..add(const SizedBox(height: 6))
          ..add(Row(children: [
            Expanded(
              child: Text(
                  p == null ? 'Скачиваем…' : 'Скачиваем… ${(p * 100).floor()}%',
                  style: muted),
            ),
            TextButton(
                onPressed: updater.cancel, child: const Text('Отмена')),
          ]));
      case UpdateStage.idle:
        children.add(u == null
            ? OutlinedButton.icon(
                onPressed: updater.check,
                icon: const Icon(Icons.system_update_alt, size: 18),
                label: const Text('Проверить обновления'),
              )
            : FilledButton.icon(
                onPressed: updater.install,
                icon: const Icon(Icons.system_update_alt, size: 18),
                label: Text(Updater.canInstall && u.sha256 != null
                    ? 'Обновить'
                    : 'Открыть страницу загрузки'),
              ));
        if (updater.upToDate) {
          children
            ..add(const SizedBox(height: 8))
            ..add(Text('У вас последняя версия.', style: muted));
        }
    }
    if (err != null) {
      children
        ..add(const SizedBox(height: 8))
        ..add(Text(err, style: TextStyle(color: cs.error, fontSize: 13)));
      if (u != null && !updater.busy) {
        children.add(TextButton(
            onPressed: updater.openPage,
            child: const Text('Открыть страницу загрузки')));
      }
    }
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: children);
  }

  Widget _busy(String text) => Row(children: [
        const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: 10),
        Text(text),
      ]);
}

/// Плашка «Доступна новая версия» внизу любого экрана.
class UpdateBanner extends StatelessWidget {
  final Updater updater;

  /// Открыть «О программе», где видно ход скачивания.
  final VoidCallback onUpdate;
  const UpdateBanner(
      {super.key, required this.updater, required this.onUpdate});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: updater,
        builder: (context, _) {
          if (!updater.showBanner) return const SizedBox.shrink();
          final cs = Theme.of(context).colorScheme;
          return Material(
            color: cs.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
              child: Row(children: [
                Icon(Icons.system_update_alt,
                    size: 20, color: cs.onSecondaryContainer),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                      'Доступна новая версия ${updater.available!.version}',
                      style: TextStyle(color: cs.onSecondaryContainer)),
                ),
                TextButton(onPressed: onUpdate, child: const Text('Обновить')),
                IconButton(
                  tooltip: 'Скрыть',
                  onPressed: updater.hideBanner,
                  icon: Icon(Icons.close,
                      size: 18, color: cs.onSecondaryContainer),
                ),
              ]),
            ),
          );
        },
      );
}
