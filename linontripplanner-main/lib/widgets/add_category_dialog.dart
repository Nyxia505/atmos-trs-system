import 'package:flutter/material.dart';

import '../theme/tourism_app_theme.dart';

Future<bool> confirmDeleteCategory(BuildContext context, String name) async {
  final yes = await showDialog<bool>(
    context: context,
    useRootNavigator: true,
    builder: (dialogContext) => AlertDialog(
      title: const Text('Delete category?'),
      content: Text(
        'Remove "$name" from the list. Spots and events that already use it keep that name.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  return yes == true;
}

/// Asks for a category name. The text field owns its controller so closing
/// the dialog does not dispose it while the field is still on screen.
Future<String?> showAddCategoryDialog(
  BuildContext context, {
  required bool Function(String label) alreadyExists,
  String title = 'Add category',
  String hint = 'e.g. sports',
}) {
  return showDialog<String>(
    context: context,
    useRootNavigator: true,
    builder: (dialogContext) => _AddCategoryDialog(
      title: title,
      hint: hint,
      alreadyExists: alreadyExists,
    ),
  );
}

class _AddCategoryDialog extends StatefulWidget {
  const _AddCategoryDialog({
    required this.title,
    required this.hint,
    required this.alreadyExists,
  });

  final String title;
  final String hint;
  final bool Function(String label) alreadyExists;

  @override
  State<_AddCategoryDialog> createState() => _AddCategoryDialogState();
}

class _AddCategoryDialogState extends State<_AddCategoryDialog> {
  final _controller = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _clean(String raw) => raw.trim().replaceAll(RegExp(r'\s+'), ' ');

  void _submit() {
    final label = _clean(_controller.text);
    if (label.length < 2 || label.length > 40) {
      setState(() => _error = 'Use 2–40 characters.');
      return;
    }
    if (widget.alreadyExists(label)) {
      setState(() => _error = 'That category already exists');
      return;
    }
    Navigator.of(context).pop(label);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textCapitalization: TextCapitalization.words,
        decoration: InputDecoration(
          labelText: 'Category',
          hintText: widget.hint,
          errorText: _error,
          border: const OutlineInputBorder(),
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _submit,
          style: FilledButton.styleFrom(
            backgroundColor: OptacaAdminTheme.primary,
          ),
          child: const Text('Add'),
        ),
      ],
    );
  }
}
