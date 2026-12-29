/// The choice to use a transparent Zcash address, which makes payments to it
/// public (SPEC §9.1: only by the person's choice, and told so).
library;

import 'package:flutter/material.dart';

import '../src/connect/payee.dart';

/// Shows, while [field] holds a public address, that it is one and a box to
/// use it all the same; nothing for any other text. The box sets [choice],
/// which holds for that address alone. Keys: `public$tag`, `usePublic$tag`.
class PublicAddressChoice extends StatefulWidget {
  const PublicAddressChoice({
    super.key,
    required this.field,
    required this.choice,
    this.tag = '',
    this.keepsShielded = false,
  });

  final TextEditingController field;
  final PublicChoice choice;
  final String tag;

  /// Whether a shielded address stays ahead of this one.
  final bool keepsShielded;

  @override
  State<PublicAddressChoice> createState() => _PublicAddressChoiceState();
}

class _PublicAddressChoiceState extends State<PublicAddressChoice> {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.field,
    builder: (context, _) {
      final address = widget.field.text.trim();
      if (!isPublicPayee(address)) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 8),
          Text(
            widget.keepsShielded
                ? '$publicWords The shielded address already on the bill is '
                      'paid first.'
                : publicWords,
            key: Key('public${widget.tag}'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
          CheckboxListTile(
            key: Key('usePublic${widget.tag}'),
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('Use it anyway'),
            value: widget.choice.allows(address),
            onChanged: (v) =>
                setState(() => widget.choice.set(address, v ?? false)),
          ),
        ],
      );
    },
  );
}
