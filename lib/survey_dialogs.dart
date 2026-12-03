import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'survey_store.dart';

typedef SavedSurvey = ({String id, Survey survey});
typedef OpenedSurvey = ({String id, Survey survey, Size planSize});

void _snack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
  );
}

/// Asks for a name and saves the survey [build] returns. [id] and [name] are
/// those of the survey already open: keeping the name replaces that survey,
/// a new name saves a new one. Returns null when cancelled or on failure.
Future<SavedSurvey?> saveSurvey(
  BuildContext context, {
  String? id,
  String? name,
  required Survey Function(String name, DateTime savedAt) build,
}) async {
  final entered = await showDialog<String>(
    context: context,
    builder: (_) => _NameDialog(
      title: 'Save survey',
      action: 'Save',
      initial: name ?? defaultSurveyName(DateTime.now()),
      helper: id == null ? null : 'Keep the name to replace the saved survey; a new name saves a copy',
    ),
  );
  if (entered == null) return null;
  // Built after the dialog, so points added meanwhile are saved too
  final survey = build(entered, DateTime.now());
  try {
    final store = await SurveyStore.open();
    final savedId = await store.save(survey, id: entered == name ? id : null);
    return (id: savedId, survey: survey);
  } catch (_) {
    if (context.mounted) _snack(context, 'Could not save the survey');
    return null;
  }
}

/// Shows the saved surveys of [kind] and loads the one picked. With
/// [unsaved], asks before replacing the points on the map.
Future<OpenedSurvey?> openSurvey(
  BuildContext context,
  SurveyKind kind, {
  required bool unsaved,
}) async {
  final SurveyStore store;
  try {
    store = await SurveyStore.open();
  } catch (_) {
    if (context.mounted) _snack(context, 'Could not read the saved surveys');
    return null;
  }
  if (!context.mounted) return null;
  final picked = await showModalBottomSheet<SurveyInfo>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _SurveyList(store: store, kind: kind),
  );
  if (picked == null || !context.mounted) return null;
  if (unsaved) {
    final ok = await _confirm(
      context,
      title: 'Open "${picked.name}"?',
      text: 'The points on the map that are not saved will be lost.',
      action: 'Open',
    );
    if (!ok || !context.mounted) return null;
  }
  try {
    final survey = await store.load(picked.id);
    final codec = await ui.instantiateImageCodec(survey.floorPlan);
    final image = (await codec.getNextFrame()).image;
    return (
      id: picked.id,
      survey: survey,
      planSize: Size(image.width.toDouble(), image.height.toDouble()),
    );
  } catch (_) {
    if (context.mounted) _snack(context, 'Could not open that survey');
    return null;
  }
}

Future<bool> _confirm(
  BuildContext context, {
  required String title,
  required String text,
  required String action,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(text),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(action)),
        ],
      ),
    ) ??
    false;

class _NameDialog extends StatefulWidget {
  final String title;
  final String action;
  final String initial;
  final String? helper;
  const _NameDialog({required this.title, required this.action, required this.initial, this.helper});

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _controller = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.title),
        content: TextField(
          controller: _controller,
          autofocus: true,
          maxLength: 60,
          textInputAction: TextInputAction.done,
          decoration: InputDecoration(
            labelText: 'Name',
            helperText: widget.helper,
            helperMaxLines: 3,
          ),
          onSubmitted: (_) => _submit(),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _submit, child: Text(widget.action)),
        ],
      );
}

enum _RowAction { rename, delete }

class _SurveyList extends StatefulWidget {
  final SurveyStore store;
  final SurveyKind kind;
  const _SurveyList({required this.store, required this.kind});

  @override
  State<_SurveyList> createState() => _SurveyListState();
}

class _SurveyListState extends State<_SurveyList> {
  late Future<List<SurveyInfo>> _surveys = widget.store.list(widget.kind);

  void _reload() => setState(() => _surveys = widget.store.list(widget.kind));

  Future<void> _rename(SurveyInfo info) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NameDialog(title: 'Rename survey', action: 'Rename', initial: info.name),
    );
    if (name == null || name == info.name) return;
    try {
      await widget.store.rename(info.id, name);
    } catch (_) {
      if (mounted) _snack(context, 'Could not rename that survey');
    }
    if (mounted) _reload();
  }

  Future<void> _delete(SurveyInfo info) async {
    final ok = await _confirm(
      context,
      title: 'Delete "${info.name}"?',
      text: 'The saved survey will be removed from this phone.',
      action: 'Delete',
    );
    if (!ok) return;
    try {
      await widget.store.delete(info.id);
    } catch (_) {
      if (mounted) _snack(context, 'Could not delete that survey');
    }
    if (mounted) _reload();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.7),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('Saved surveys', style: theme.textTheme.titleLarge),
            ),
            Flexible(
              child: FutureBuilder<List<SurveyInfo>>(
                future: _surveys,
                builder: (context, snapshot) {
                  final surveys = snapshot.data;
                  if (surveys == null) {
                    return const Padding(
                      padding: EdgeInsets.all(32),
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  if (surveys.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
                      child: Text(
                        'Nothing saved yet. Use the menu at the top right to save a survey.',
                        style: TextStyle(color: Colors.grey.shade600),
                      ),
                    );
                  }
                  return ListView.builder(
                    shrinkWrap: true,
                    itemCount: surveys.length,
                    itemBuilder: (context, i) {
                      final s = surveys[i];
                      final points = '${s.pointCount} point${s.pointCount == 1 ? '' : 's'}';
                      return ListTile(
                        leading: const Icon(Icons.map_outlined),
                        title: Text(s.name, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text('${surveyStamp(s.savedAt)} · $points'),
                        onTap: () => Navigator.pop(context, s),
                        trailing: PopupMenuButton<_RowAction>(
                          tooltip: 'Rename or delete',
                          onSelected: (a) => a == _RowAction.rename ? _rename(s) : _delete(s),
                          itemBuilder: (_) => const [
                            PopupMenuItem(value: _RowAction.rename, child: Text('Rename')),
                            PopupMenuItem(value: _RowAction.delete, child: Text('Delete')),
                          ],
                        ),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The entries of a page's menu: Save and Open, and the guide.
enum SurveyMenu { save, open, guide }

class SurveyMenuButton extends StatelessWidget {
  final VoidCallback? onSave; // null while there is nothing to save
  final VoidCallback onOpen;
  final VoidCallback onGuide;
  const SurveyMenuButton({
    super.key,
    required this.onSave,
    required this.onOpen,
    required this.onGuide,
  });

  @override
  Widget build(BuildContext context) => PopupMenuButton<SurveyMenu>(
        tooltip: 'Surveys and guide',
        onSelected: (m) => switch (m) {
          SurveyMenu.save => onSave?.call(),
          SurveyMenu.open => onOpen(),
          SurveyMenu.guide => onGuide(),
        },
        itemBuilder: (_) => [
          PopupMenuItem(
            value: SurveyMenu.save,
            enabled: onSave != null,
            child: const ListTile(
              leading: Icon(Icons.save_outlined),
              title: Text('Save survey'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
          const PopupMenuItem(
            value: SurveyMenu.open,
            child: ListTile(
              leading: Icon(Icons.folder_open),
              title: Text('Open survey'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: SurveyMenu.guide,
            child: ListTile(
              leading: Icon(Icons.help_outline),
              title: Text('How to use'),
              contentPadding: EdgeInsets.zero,
            ),
          ),
        ],
      );
}
