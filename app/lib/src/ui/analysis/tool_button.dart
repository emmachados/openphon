import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// [label] with its keyboard shortcut on desktop.
String withShortcut(String label, String keys) =>
    switch (defaultTargetPlatform) {
      TargetPlatform.android || TargetPlatform.iOS => label,
      _ => '$label ($keys)',
    };

/// Tools of one tab with their [hint]. In a narrow [side] column they take rows
/// of four, with the hint below.
class ToolGroup extends StatelessWidget {
  const ToolGroup({
    super.key,
    required this.tools,
    this.hint,
    this.side = false,
  });

  final List<Widget> tools;
  final String? hint;
  final bool side;

  static const _perRow = 4;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (hint case final hint? when !side) ToolHint(hint),
      if (side)
        for (var i = 0; i < tools.length; i += _perRow)
          Row(
            children: [
              for (var j = i; j < i + _perRow; j++)
                Expanded(child: j < tools.length ? tools[j] : const SizedBox()),
            ],
          )
      else
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (final tool in tools)
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 48, maxWidth: 88),
                  child: SizedBox(width: double.infinity, child: tool),
                ),
              ),
          ],
        ),
      if (hint case final hint? when side) ToolHint(hint),
    ],
  );
}

/// Line about the tools. Its text size has a limit, to keep the tools in sight.
class ToolHint extends StatelessWidget {
  const ToolHint(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
    child: Text(
      text,
      style: Theme.of(context).textTheme.labelMedium,
      textAlign: TextAlign.center,
      textScaler: MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.5),
    ),
  );
}

class _IconOverName extends StatelessWidget {
  const _IconOverName({required this.icon, required this.label});

  final Widget icon;
  final String label;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      icon,
      const SizedBox(height: 2),
      // Screen readers get the full name from the tooltip.
      ExcludeSemantics(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(label, maxLines: 1),
        ),
      ),
    ],
  );
}

/// An icon with a short name under it; [tooltip] is the full name.
class ToolButton extends StatelessWidget {
  const ToolButton({
    super.key,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    style: ButtonStyle(
      textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.labelSmall),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 2, vertical: 6),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    ),
    icon: _IconOverName(icon: Icon(icon), label: label),
  );
}

/// A [ToolButton] that opens a menu.
class ToolMenu extends StatelessWidget {
  const ToolMenu({
    super.key,
    required this.icon,
    required this.label,
    required this.onSelected,
    required this.itemBuilder,
    this.tooltip,
    this.enabled = true,
  });

  final Widget icon;
  final String label;
  final String? tooltip;
  final bool enabled;
  final PopupMenuItemSelected<String> onSelected;
  final PopupMenuItemBuilder<String> itemBuilder;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = enabled
        ? theme.colorScheme.onSurfaceVariant
        : theme.colorScheme.onSurface.withValues(alpha: 0.38);
    return Semantics(
      button: true,
      child: PopupMenuButton<String>(
        tooltip: tooltip ?? label,
        enabled: enabled,
        onSelected: onSelected,
        itemBuilder: itemBuilder,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
          child: IconTheme.merge(
            data: IconThemeData(color: color),
            child: DefaultTextStyle.merge(
              style: theme.textTheme.labelSmall?.copyWith(color: color),
              child: _IconOverName(icon: icon, label: label),
            ),
          ),
        ),
      ),
    );
  }
}
