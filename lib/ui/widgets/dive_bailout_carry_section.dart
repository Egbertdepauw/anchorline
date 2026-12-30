/// Per-dive bailout-carry list on Dive Detail → Equipment, next to the
/// gas-mix-to-cylinder table. Rows come from the gas mixes linked to Bailout,
/// Stage and Travel cylinders on a CCR dive (the diver edits only their fill
/// and order) plus the rows the diver added by hand. Both go through
/// [resolveDiveCarry], the same call the bailout check makes (#404).
///
/// Linked rows have no gas edit and no Remove: unlink the mix above to drop
/// one. Tapping a fill opens a dialog; on a linked row the edit is stored as
/// an override row, and Reset goes back to the derived fill.
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:subsurface_core/data/models/dive.dart'
    show DiveGasMix, DiveTank;

import '../../analysis/bailout/bailout_carry_resolver.dart';
import '../../analysis/bailout/bailout_inputs.dart';
import '../../analysis/bailout/tank_recommender.dart' show usableGasLitres;
import '../../analysis/gas_naming.dart';
import '../../data/db/database.dart';
import '../../data/db/equipment_dao.dart';
import '../input/number_field.dart';
import '../notifiers/dive_annotations_notifier.dart';
import '../util/bailout_carry_inputs.dart';

class DiveBailoutCarrySection extends StatefulWidget {
  /// `annotationsDiveId` on a merged dive (principle 5).
  final String diveId;
  final EquipmentDao dao;

  /// Source of the live gas-mix-to-cylinder links, unsaved edits included.
  final DiveAnnotationsNotifier notifier;
  final int? diveMode;
  final List<DiveGasMix> gasMixes;
  final List<DiveTank> tanks;

  /// The computer's transmitter-to-cylinder link, by transmitter slot.
  final Map<int, Cylinder> mappedCylinders;

  /// Settings → Planning: pressure left out of the litres shown (#298).
  final int reserveBar;

  const DiveBailoutCarrySection({
    super.key,
    required this.diveId,
    required this.dao,
    required this.notifier,
    required this.diveMode,
    this.gasMixes = const [],
    this.tanks = const [],
    this.mappedCylinders = const {},
    this.reserveBar = 0,
  });

  @override
  State<DiveBailoutCarrySection> createState() =>
      _DiveBailoutCarrySectionState();
}

class _DiveBailoutCarrySectionState extends State<DiveBailoutCarrySection> {
  DiveCarryRows _data = const DiveCarryRows();
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    widget.notifier.addListener(_onNotifier);
    _reload();
    _sub = widget.dao.watchDiveBailoutCarry().listen((_) => _reload());
  }

  @override
  void didUpdateWidget(DiveBailoutCarrySection old) {
    super.didUpdateWidget(old);
    if (old.notifier != widget.notifier) {
      old.notifier.removeListener(_onNotifier);
      widget.notifier.addListener(_onNotifier);
    }
  }

  void _onNotifier() {
    if (mounted) setState(() {});
  }

  Future<void> _reload() async {
    final data = await loadDiveCarryRows(widget.dao, widget.diveId);
    if (!mounted) return;
    setState(() => _data = data);
  }

  @override
  void dispose() {
    widget.notifier.removeListener(_onNotifier);
    _sub?.cancel();
    super.dispose();
  }

  DiveCarry _resolve() => resolveDiveCarry(
        diveMode: widget.diveMode,
        gasMixes: widget.gasMixes,
        cylinderByMix: widget.notifier.cylinderByMix,
        data: _data,
        tanks: widget.tanks,
        mappedCylinders: widget.mappedCylinders,
      );

  @override
  Widget build(BuildContext context) {
    final carry = _resolve();
    final rows = carry.rows;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Bailout carry',
            style: Theme.of(context).textTheme.titleSmall,
          ),
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'No bailout cylinders. Link a gas mix to a Bailout, Stage or '
                'Travel cylinder above, or add one.',
              ),
            )
          else
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: rows.length,
              onReorderItem: (from, to) => _reorder(rows, from, to),
              itemBuilder: (context, i) {
                final r = rows[i];
                return _CarryRow(
                  key: ValueKey(r.cylinderId),
                  index: i,
                  carry: r,
                  cylinder: carry.cylinderById[r.cylinderId],
                  reserveBar: widget.reserveBar,
                  onEditGas: (newGas) async {
                    await widget.dao
                        .updateBailoutCarry(r.storedRowId!, gasMix: newGas);
                    await _reload();
                  },
                  onEditFill: (bar) async {
                    if (r.kind == CarryKind.linked) {
                      await widget.dao.upsertBailoutCarryOverride(
                        widget.diveId,
                        r.cylinderId,
                        r.gasMix,
                        fillPressureBar: bar.toDouble(),
                        // Keep the row where it is: a new override row would
                        // otherwise start at order 0 and jump to the top.
                        bailoutOrder: r.order,
                      );
                    } else {
                      await widget.dao.updateBailoutCarry(r.storedRowId!,
                          fillPressureBar: bar);
                    }
                    await _reload();
                  },
                  onResetFill: () async {
                    await widget.dao.upsertBailoutCarryOverride(
                      widget.diveId,
                      r.cylinderId,
                      r.gasMix,
                      clearFill: true,
                      bailoutOrder: r.order,
                    );
                    await _reload();
                  },
                  onDelete: () async {
                    await widget.dao.deleteBailoutCarry(r.storedRowId!);
                    await _reload();
                  },
                );
              },
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Add cylinder'),
              onPressed: () => _addCylinder(context, rows),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _reorder(List<ResolvedCarry> rows, int from, int to) async {
    if (from == to) return;
    final moved = [...rows];
    moved.insert(to, moved.removeAt(from));
    final changed = [
      for (var i = 0; i < moved.length; i++)
        if (moved[i].order != i + 1)
          (
            cylinderId: moved[i].cylinderId,
            gasMix: moved[i].gasMix,
            linked: moved[i].kind == CarryKind.linked,
            order: i + 1,
          ),
    ];
    await widget.dao.reorderBailoutCarry(widget.diveId, changed);
    await _reload();
  }

  Future<void> _addCylinder(
      BuildContext context, List<ResolvedCarry> rows) async {
    final listed = {for (final r in rows) r.cylinderId};
    final stored = {for (final r in _data.stored) r.cylinderId};
    final cylinders = [
      for (final c in await widget.dao.listCylinders())
        if (!listed.contains(c.id)) c,
    ];
    if (!context.mounted) return;
    final picked = await showModalBottomSheet<Cylinder>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final c in cylinders)
              ListTile(
                title: Text(c.label),
                subtitle: Text(
                  '${c.volumeLiters}L @ ${c.workingPressureBar} bar',
                ),
                onTap: () => Navigator.of(ctx).pop(c),
              ),
            if (cylinders.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'No other cylinders to add. Define one in Equipment → '
                  'Cylinders first.',
                ),
              ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    // Not listed, so an override stored for it is a leftover of a link that
    // is gone.
    final dormant = stored.contains(picked.id);
    var maxOrder = 0;
    for (final r in rows) {
      if (r.order > maxOrder) maxOrder = r.order;
    }
    await widget.dao.addBailoutCarry(
      diveId: widget.diveId,
      cylinderId: picked.id,
      gasMix: '21',
      bailoutOrder: maxOrder + 1,
      replaceOverride: dormant,
    );
    await _reload();
  }
}

class _CarryRow extends StatelessWidget {
  final int index;
  final ResolvedCarry carry;
  final Cylinder? cylinder;
  final int reserveBar;
  final ValueChanged<String> onEditGas;
  final ValueChanged<int> onEditFill;
  final VoidCallback onResetFill;
  final VoidCallback onDelete;

  const _CarryRow({
    super.key,
    required this.index,
    required this.carry,
    required this.cylinder,
    this.reserveBar = 0,
    required this.onEditGas,
    required this.onEditFill,
    required this.onResetFill,
    required this.onDelete,
  });

  bool get _linked => carry.kind == CarryKind.linked;

  Future<void> _editGas(BuildContext context) async {
    final v = await _showStringDialog(
      context,
      title: 'Gas mix',
      initial: carry.gasMix,
      hint: 'e.g. 21/35, 50, 100',
    );
    if (v == null || v.isEmpty) return;
    // The planner skips an unparsable mix, so refuse it here.
    if (parseCarryGasMix(v) == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Not a gas mix. Use e.g. 21/35, 50 or 100.')));
      }
      return;
    }
    onEditGas(v);
  }

  Future<void> _editFill(BuildContext context) async {
    final r = await _showFillDialog(
      context,
      initial: carry.fillBar ?? cylinder?.workingPressureBar ?? 0,
      canReset: _linked,
    );
    if (r == null) return;
    if (r.reset) {
      onResetFill();
    } else if (r.bar != null && r.bar! > 0) {
      onEditFill(r.bar!);
    }
  }

  String? get _sourceLine => switch (carry.fillSource) {
        CarryFillSource.transmitter => 'from transmitter',
        CarryFillSource.workingPressure => 'working pressure',
        CarryFillSource.edited => 'edited',
        CarryFillSource.manual => null,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small =
        theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline);
    final fillBar = carry.fillBar;
    final volumeL = (cylinder != null && fillBar != null)
        ? usableGasLitres(
                waterCapacityL: cylinder!.volumeLiters,
                fillBar: fillBar,
                reserveBar: reserveBar)
            .round()
        : null;
    final sourceLine = _sourceLine;
    // Stored as `50` or `18/45` for the bailout check; shown by name.
    final mix = parseCarryGasMix(carry.gasMix);
    final gasName = mix == null
        ? carry.gasMix
        : gasMixName(mix.oxygenPercent, mix.heliumPercent);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          ReorderableDragStartListener(
            index: index,
            child: const Padding(
              padding: EdgeInsets.only(right: 8),
              child: Icon(Icons.drag_handle, size: 20),
            ),
          ),
          SizedBox(
            width: 20,
            child: Text('${index + 1}', style: theme.textTheme.bodyMedium),
          ),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(carry.cylinderLabel),
                if (cylinder != null)
                  Text('${cylinder!.volumeLiters}L', style: small),
                if (carry.mixConflict)
                  Text(
                    'Two different mixes are linked to this cylinder',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.error),
                  ),
              ],
            ),
          ),
          if (_linked)
            SizedBox(
              width: 72,
              child: Text(gasName, style: theme.textTheme.bodyMedium),
            )
          else
            GestureDetector(
              onTap: () => _editGas(context),
              child: SizedBox(
                width: 72,
                child: Text(gasName, style: theme.textTheme.bodyMedium),
              ),
            ),
          GestureDetector(
            onTap: () => _editFill(context),
            child: SizedBox(
              width: 100,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(fillBar == null ? '-' : '$fillBar bar',
                      style: theme.textTheme.bodyMedium),
                  if (sourceLine != null) Text(sourceLine, style: small),
                ],
              ),
            ),
          ),
          SizedBox(
            width: 56,
            child: Text(volumeL == null ? '' : '${volumeL}L', style: small),
          ),
          if (_linked)
            const SizedBox(width: 48)
          else
            IconButton(
              icon: const Icon(Icons.close, size: 18),
              tooltip: 'Remove',
              onPressed: onDelete,
            ),
        ],
      ),
    );
  }
}

Future<String?> _showStringDialog(
  BuildContext context, {
  required String title,
  required String initial,
  String? hint,
}) async {
  final ctl = TextEditingController(text: initial);
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: ctl,
        autofocus: true,
        decoration: InputDecoration(hintText: hint),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(ctl.text.trim()),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

Future<({int? bar, bool reset})?> _showFillDialog(
  BuildContext context, {
  required int initial,
  required bool canReset,
}) async {
  final ctl = TextEditingController(text: '$initial');
  return showDialog<({int? bar, bool reset})>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Fill pressure (bar)'),
      content: NumberField(
        controller: ctl,
        decimal: false,
        autofocus: true,
      ),
      actions: [
        if (canReset)
          TextButton(
            onPressed: () => Navigator.of(ctx).pop((bar: null, reset: true)),
            child: const Text('Reset'),
          ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx)
              .pop((bar: int.tryParse(ctl.text.trim()), reset: false)),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}
