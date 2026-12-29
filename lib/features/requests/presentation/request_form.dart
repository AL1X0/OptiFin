import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/design_system/design_system.dart';
import '../../../core/l10n/l.dart';
import '../domain/request_blocks.dart';
import 'request_page_view.dart' show RequestActionButton;
import 'requests_providers.dart';

/// Formulaire décrit par le greffon : l'appli tient les réponses, le greffon décide des questions.
class RequestForm extends ConsumerStatefulWidget {
  const RequestForm({super.key, required this.block});

  final FormBlock block;

  @override
  ConsumerState<RequestForm> createState() => _RequestFormState();
}

class _RequestFormState extends ConsumerState<RequestForm> {
  /// Attente après un choix, avant de redemander les options qui en dépendent.
  static const _settle = Duration(milliseconds: 700);

  final Map<String, Object> _values = {};
  final Map<String, TextEditingController> _texts = {};
  final Map<String, List<RequestOption>> _found = {};
  final Set<String> _loading = {};
  final Map<String, Timer> _timers = {};
  final Map<String, int> _asked = {};
  late bool _open = widget.block.collapsed == null;

  List<RequestField> get _fields => widget.block.fields;

  @override
  void initState() {
    super.initState();
    _adopt();
    if (_open) _askAll();
  }

  @override
  void didUpdateWidget(RequestForm old) {
    super.didUpdateWidget(old);
    // Page relue : les réponses déjà données restent.
    _adopt();
  }

  @override
  void dispose() {
    for (final t in _timers.values) {
      t.cancel();
    }
    for (final c in _texts.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _adopt() {
    for (final f in _fields) {
      _values.putIfAbsent(f.id, () => f.initial);
      if (f.kind == RequestFieldKind.text) {
        _texts.putIfAbsent(f.id, () => TextEditingController(text: '${f.initial}'));
      }
    }
  }

  Map<String, Object> _collect() => {
    for (final f in _fields)
      if (f.visible(_values)) f.id: _values[f.id]!,
  };

  List<RequestOption> _optionsOf(RequestField f) => _found[f.id] ?? f.options;

  void _askAll() {
    for (final f in _fields) {
      if (f.source != null) _ask(f, Duration.zero);
    }
  }

  void _ask(RequestField field, Duration wait) {
    _timers[field.id]?.cancel();
    final turn = _asked[field.id] = (_asked[field.id] ?? 0) + 1;
    _loading.add(field.id);
    _timers[field.id] = Timer(wait, () async {
      List<RequestOption>? options;
      try {
        options = await ref.read(requestsRepositoryProvider).options(field.source!, _collect());
      } catch (_) {
        // Sans les sources, on peut quand même demander : les options d'origine restent.
      }
      // Une question plus récente est partie entre-temps.
      if (!mounted || _asked[field.id] != turn) return;
      setState(() {
        _loading.remove(field.id);
        if (options == null || options.isEmpty) {
          _found.remove(field.id);
        } else {
          _found[field.id] = options;
        }
        final now = _optionsOf(field);
        if (field.kind == RequestFieldKind.choice && now.every((o) => o.value != _values[field.id])) {
          _values[field.id] = now.firstOrNull?.value ?? '';
        }
      });
    });
  }

  void _set(RequestField field, Object value) {
    HapticFeedback.selectionClick();
    setState(() {
      _values[field.id] = value;
      for (final f in _fields) {
        if (f.source != null && f.dependsOn.contains(field.id)) _ask(f, _settle);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final b = widget.block;
    if (!_open) {
      return Align(
        alignment: Alignment.centerLeft,
        child: OFButton.secondary(
          label: b.collapsed ?? '',
          icon: Icons.add_rounded,
          onPressed: () => setState(() {
            _open = true;
            _askAll();
          }),
        ),
      );
    }
    final secondary = OFTypography.callout.copyWith(color: OFColors.textSecondary);
    return Container(
      padding: const EdgeInsets.all(OFSpacing.lg),
      decoration: const BoxDecoration(color: OFColors.surface, borderRadius: OFRadius.lgAll),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (b.title != null) Text(b.title!, style: OFTypography.title2),
          if (b.text != null) ...[const SizedBox(height: OFSpacing.xs), Text(b.text!, style: secondary)],
          for (final f in _fields)
            if (f.visible(_values)) ...[
              const SizedBox(height: OFSpacing.lg),
              if (f.kind != RequestFieldKind.text) ...[
                Text(f.label, style: OFTypography.callout),
                const SizedBox(height: OFSpacing.sm),
              ],
              _field(f),
            ],
          if (b.help != null) ...[const SizedBox(height: OFSpacing.lg), Text(b.help!, style: secondary)],
          const SizedBox(height: OFSpacing.xl),
          RequestActionButton(button: b.submit, values: _collect, expand: true),
        ],
      ),
    );
  }

  Widget _field(RequestField f) {
    switch (f.kind) {
      case RequestFieldKind.text:
        return TextField(
          controller: _texts[f.id],
          onChanged: (v) => _values[f.id] = v,
          maxLength: f.max,
          minLines: f.lines,
          maxLines: f.lines + 3,
          style: OFTypography.body,
          cursorColor: Theme.of(context).colorScheme.primary,
          decoration: InputDecoration(
            labelText: f.label,
            alignLabelWithHint: true,
            counterText: '',
            labelStyle: OFTypography.callout.copyWith(color: OFColors.textSecondary),
            filled: true,
            fillColor: OFColors.surfaceRaised,
            border: const OutlineInputBorder(borderRadius: OFRadius.mdAll, borderSide: BorderSide.none),
          ),
        );
      case RequestFieldKind.multi:
        final chosen = [...(_values[f.id]! as List).cast<String>()];
        return Wrap(
          spacing: OFSpacing.sm,
          runSpacing: OFSpacing.sm,
          children: [
            for (final o in f.options)
              _Choice(
                option: o,
                selected: chosen.contains(o.value),
                many: true,
                onTap: () => _set(f, [
                  for (final v in chosen)
                    if (v != o.value) v,
                  if (!chosen.contains(o.value)) o.value,
                ]),
              ),
          ],
        );
      case RequestFieldKind.choice:
        final options = _optionsOf(f);
        final current = options.where((o) => o.value == _values[f.id]).firstOrNull;
        final loading = _loading.contains(f.id);
        final note = loading ? f.loading : current?.help;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (f.menu)
              _Menu(field: f, options: options, current: current, loading: loading, onChosen: (v) => _set(f, v))
            else
              Wrap(
                spacing: OFSpacing.sm,
                runSpacing: OFSpacing.sm,
                children: [
                  for (final o in options)
                    _Choice(option: o, selected: o.value == _values[f.id], onTap: () => _set(f, o.value)),
                ],
              ),
            if (note != null) ...[
              const SizedBox(height: OFSpacing.sm),
              Text(note, style: OFTypography.caption.copyWith(color: OFColors.textSecondary)),
            ],
          ],
        );
    }
  }
}

/// Réponse à cocher : une seule ([many] faux) ou plusieurs.
class _Choice extends StatelessWidget {
  const _Choice({required this.option, required this.selected, required this.onTap, this.many = false});

  final RequestOption option;
  final bool selected;
  final bool many;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final tap = option.disabled ? null : onTap;
    return Semantics(
      button: true,
      selected: selected,
      enabled: !option.disabled,
      child: OFFocusable(
        onSelect: tap,
        borderRadius: OFRadius.mdAll,
        scale: 1.03,
        child: GestureDetector(
          onTap: tap,
          child: Opacity(
            opacity: option.disabled ? 0.45 : 1,
            child: AnimatedContainer(
              duration: OFMotion.of(context).fast,
              constraints: const BoxConstraints(minHeight: 44),
              padding: const EdgeInsets.symmetric(horizontal: OFSpacing.md, vertical: OFSpacing.sm),
              decoration: BoxDecoration(
                color: selected ? accent.withValues(alpha: 0.2) : OFColors.surfaceRaised,
                borderRadius: OFRadius.mdAll,
                border: Border.all(color: selected ? accent : const Color(0x00000000), width: 1.5),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    many
                        ? (selected ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded)
                        : (selected ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded),
                    size: 20,
                    color: selected ? accent : OFColors.textTertiary,
                  ),
                  const SizedBox(width: OFSpacing.sm),
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        text: option.label,
                        style: OFTypography.callout,
                        children: [
                          if (option.hint != null)
                            TextSpan(
                              text: '  ${option.hint}',
                              style: OFTypography.caption.copyWith(color: OFColors.textSecondary),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Menu extends StatelessWidget {
  const _Menu({
    required this.field,
    required this.options,
    required this.current,
    required this.loading,
    required this.onChosen,
  });

  final RequestField field;
  final List<RequestOption> options;
  final RequestOption? current;
  final bool loading;
  final ValueChanged<String> onChosen;

  Future<void> _pick(BuildContext context) async {
    final chosen = await showOFSheet<String>(
      context,
      builder: (context) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(OFSpacing.lg, 0, OFSpacing.lg, OFSpacing.xl),
        children: [
          Padding(
            padding: const EdgeInsets.all(OFSpacing.sm),
            child: Text(field.label, style: OFTypography.title2),
          ),
          for (final o in options)
            ListTile(
              enabled: !o.disabled,
              shape: const RoundedRectangleBorder(borderRadius: OFRadius.mdAll),
              title: Text(o.label, style: OFTypography.body),
              subtitle: o.hint == null
                  ? null
                  : Text(o.hint!, style: OFTypography.caption.copyWith(color: OFColors.textSecondary)),
              trailing: o == current ? Icon(Icons.check_rounded, color: Theme.of(context).colorScheme.primary) : null,
              onTap: () => Navigator.of(context).pop(o.value),
            ),
        ],
      ),
    );
    if (chosen != null) onChosen(chosen);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: L.f('{0} : {1}', [field.label, current?.label ?? '']),
    excludeSemantics: true,
    child: OFFocusable(
      onSelect: () => unawaited(_pick(context)),
      borderRadius: OFRadius.mdAll,
      scale: 1.02,
      child: GestureDetector(
        onTap: () => unawaited(_pick(context)),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: OFSpacing.lg, vertical: OFSpacing.sm),
          decoration: const BoxDecoration(color: OFColors.surfaceRaised, borderRadius: OFRadius.mdAll),
          child: Row(
            children: [
              Expanded(child: Text(current?.label ?? '', style: OFTypography.body)),
              if (current?.hint != null && !loading)
                Padding(
                  padding: const EdgeInsets.only(left: OFSpacing.sm),
                  child: Text(current!.hint!, style: OFTypography.caption.copyWith(color: OFColors.textSecondary)),
                ),
              const SizedBox(width: OFSpacing.sm),
              if (loading)
                const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
              else
                const Icon(Icons.expand_more_rounded, color: OFColors.textSecondary),
            ],
          ),
        ),
      ),
    ),
  );
}
