import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'parse_decimal.dart';

/// The one numeric text field of the app. Every number a diver types goes
/// through it, so the keyboard, the separator and the validation cannot drift
/// apart again (#309). `test/ui/input/numeric_input_guard_test.dart` fails when
/// a file under `lib/ui` bypasses it.
///
/// What it owns:
/// - the keyboard: `numberWithOptions` with a decimal key when [decimal] is
///   true and a minus key when [signed] is true (`TextInputType.number` has no
///   separator key on iOS);
/// - an input formatter that lets through digits, `,` and `.` (and `-` when
///   [signed]);
/// - parsing through [parseDecimal], so `1,4` and `1.4` are the same;
/// - [min] / [max] with an inline error text. [onChanged] only ever receives a
///   valid value (or null for an empty field), so a mistyped number never
///   reaches the model and the caller keeps its last valid value;
/// - display formatting of [value] (no `11.100000001`), and no rewriting of
///   the text while the user is typing in it.
///
/// Styling stays with the caller through [decoration] and [style].
///
/// Pass [value] to let the field own its text, or a [controller] when the
/// caller reads the text itself on save (use [parseDecimal] for that). With a
/// controller the field never touches the text.
class NumberField extends StatefulWidget {
  const NumberField({
    super.key,
    this.controller,
    this.value,
    this.onChanged,
    this.onTextChanged,
    this.onSubmitted,
    this.decimal = true,
    this.signed = false,
    this.min,
    this.max,
    this.fractionDigits,
    this.decoration = const InputDecoration(),
    this.style,
    this.textAlign = TextAlign.start,
    this.focusNode,
    this.autofocus = false,
    this.enabled,
    this.textInputAction,
    this.inputFormatters = const [],
  }) : assert(controller == null || value == null,
            'Pass a controller or a value, not both');

  final TextEditingController? controller;

  /// The current value; ignored when a [controller] is given. When it changes
  /// while the field is not focused, the text follows it.
  final num? value;

  /// Called with the parsed value when the text is valid and within range, and
  /// with null when the field is empty. An integer field ([decimal] false)
  /// gets an `int`. Never called for invalid input.
  final ValueChanged<num?>? onChanged;

  /// Called with the raw text on every edit, valid or not, for callers that
  /// show their own error state.
  final ValueChanged<String>? onTextChanged;
  final VoidCallback? onSubmitted;

  /// False for a whole number: no separator key, digits only.
  final bool decimal;
  final bool signed;
  final num? min;
  final num? max;

  /// Fixed number of decimals for the displayed [value]; null shows the
  /// shortest form (`11.1`, `20`).
  final int? fractionDigits;
  final InputDecoration decoration;
  final TextStyle? style;
  final TextAlign textAlign;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool? enabled;
  final TextInputAction? textInputAction;

  /// Extra formatters after the built-in separator filter, e.g. a length limit.
  final List<TextInputFormatter> inputFormatters;

  /// The text shown for [v]: trailing zeros and float noise removed unless
  /// [fractionDigits] fixes the length.
  static String format(num v, {int? fractionDigits}) {
    if (fractionDigits != null) return v.toStringAsFixed(fractionDigits);
    if (v is int || v == v.roundToDouble()) return v.round().toString();
    var s = v.toStringAsFixed(6);
    s = s.replaceFirst(RegExp(r'0+$'), '');
    return s.endsWith('.') ? s.substring(0, s.length - 1) : s;
  }

  /// The error a field with these limits shows for [text], or null when it is
  /// empty or acceptable. Public so a form that reads its own controller can
  /// refuse to save on exactly what the diver sees as an error.
  static String? errorFor(String text,
      {bool decimal = true, bool signed = false, num? min, num? max}) {
    if (text.trim().isEmpty) return null;
    final v = parseDecimal(text);
    if (v == null) return 'Enter a number';
    if (!decimal && v != v.truncateToDouble()) return 'Enter a whole number';
    if (!signed && v < 0) return 'Enter a positive number';
    if (min != null && v < min) return 'At least ${format(min)}';
    if (max != null && v > max) return 'At most ${format(max)}';
    return null;
  }

  @override
  State<NumberField> createState() => _NumberFieldState();
}

class _NumberFieldState extends State<NumberField> {
  TextEditingController? _ownCtrl;
  FocusNode? _ownFocus;
  String? _error;

  TextEditingController get _ctrl => widget.controller ?? _ownCtrl!;
  FocusNode get _focus => widget.focusNode ?? _ownFocus!;

  String _shown(num? v) =>
      v == null ? '' : NumberField.format(v, fractionDigits: widget.fractionDigits);

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _ownCtrl = TextEditingController(text: _shown(widget.value));
    }
    if (widget.focusNode == null) _ownFocus = FocusNode();
    _focus.addListener(_onFocus);
  }

  // Leaving the field shows the value the caller kept, which may differ
  // from a valid typed one when the caller rounds or clamps it (#292).
  // Invalid text is left for the diver to correct.
  void _onFocus() {
    if (_focus.hasFocus || widget.controller != null) return;
    final v = widget.value;
    if (v == null || _error != null) return;
    final typed = parseDecimal(_ownCtrl!.text);
    if (typed != null && typed != v.toDouble()) {
      _ownCtrl!.text = _shown(v);
    }
  }

  @override
  void didUpdateWidget(NumberField old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      (old.focusNode ?? _ownFocus)?.removeListener(_onFocus);
      if (widget.focusNode == null) _ownFocus ??= FocusNode();
      _focus.addListener(_onFocus);
    }
    if (widget.controller != null) return;
    _ownCtrl ??= TextEditingController(text: _shown(widget.value));
    if (_focus.hasFocus) return;
    final typed = parseDecimal(_ownCtrl!.text);
    if (typed != widget.value?.toDouble()) _ownCtrl!.text = _shown(widget.value);
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _ownCtrl?.dispose();
    _ownFocus?.dispose();
    super.dispose();
  }

  void _changed(String s) {
    widget.onTextChanged?.call(s);
    final v = parseDecimal(s);
    final error = NumberField.errorFor(s,
        decimal: widget.decimal,
        signed: widget.signed,
        min: widget.min,
        max: widget.max);
    if (error != _error) setState(() => _error = error);
    if (error != null) return;
    widget.onChanged?.call(v == null ? null : (widget.decimal ? v : v.toInt()));
  }

  @override
  Widget build(BuildContext context) {
    final decoration = widget.decoration;
    return TextField(
      controller: _ctrl,
      focusNode: _focus,
      autofocus: widget.autofocus,
      enabled: widget.enabled,
      textInputAction: widget.textInputAction,
      textAlign: widget.textAlign,
      style: widget.style,
      keyboardType: TextInputType.numberWithOptions(
          decimal: widget.decimal, signed: widget.signed),
      inputFormatters: [
        FilteringTextInputFormatter.allow(RegExp(widget.decimal
            ? (widget.signed ? r'[\d.,\-]' : r'[\d.,]')
            : (widget.signed ? r'[\d\-]' : r'\d'))),
        ...widget.inputFormatters,
      ],
      decoration: decoration.copyWith(errorText: _error ?? decoration.errorText),
      onChanged: _changed,
      onSubmitted: widget.onSubmitted == null ? null : (_) => widget.onSubmitted!(),
    );
  }
}
