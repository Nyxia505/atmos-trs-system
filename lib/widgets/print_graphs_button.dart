import 'package:flutter/material.dart';

import 'package:atmos_trs_system/utils/analytics_graphs_pdf.dart';

/// Opens the print dialog for the charts passed in. Does not change the screen.
class PrintGraphsButton extends StatefulWidget {
  const PrintGraphsButton({super.key, required this.document});

  final AnalyticsGraphsPrint Function() document;

  @override
  State<PrintGraphsButton> createState() => _PrintGraphsButtonState();
}

class _PrintGraphsButtonState extends State<PrintGraphsButton> {
  bool _busy = false;

  Future<void> _print() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await printAnalyticsGraphs(widget.document());
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open the print dialog.')),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: _busy ? null : _print,
      icon: _busy
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.print_outlined, size: 16),
      label: const Text('Print graphs'),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
    );
  }
}
