import 'package:material_ui/material_ui.dart';

import '../../../data/db/database.dart';
import '../../input/number_field.dart';
import '../../input/parse_decimal.dart';
import '../../../data/db/equipment_dao.dart';
import '../../../data/db/gas_analyses_dao.dart';
import '../../../data/db/open_blends_dao.dart';
import '../../../data/models/equipment.dart';
import '../../../labels/label_print_service.dart';
import '../gas_analysis_log_screen.dart';
import '../../util/saved_snack_bar.dart';

/// What a new cylinder gets for a field the diver leaves empty.
const _defaultNumber = 1;
const _defaultVolumeLiters = 5.0;
const _defaultWorkingPressureBar = 200;

/// The numeric fields as typed: null means left empty, never "unreadable".
typedef _CylinderNumbers = ({
  int? bailoutOrder,
  double? volumeLiters,
  int? workingPressureBar,
});

const _volumeLabel = 'Volume (L)';
const _pressureLabel = 'Working pressure (bar)';

class CylinderDetailScreen extends StatefulWidget {
  final EquipmentDao dao;
  final String? id; // null = create-new draft

  /// Cylinder analysis log (#111); null hides the "Gas analyses" entry.
  final GasAnalysesDaoLike? analysesDao;

  /// Cylinder label printing (#114), for reprints from the log.
  final LabelPrintService? labelPrinting;

  /// The open blends a sign-off in the cylinder's log can close (#112).
  final OpenBlendsDaoLike? openBlends;

  const CylinderDetailScreen(
      {super.key,
      required this.dao,
      this.id,
      this.analysesDao,
      this.labelPrinting,
      this.openBlends});

  @override
  State<CylinderDetailScreen> createState() => _CylinderDetailScreenState();
}

class _CylinderDetailScreenState extends State<CylinderDetailScreen> {
  Cylinder? _c;
  bool _missing = false;
  final _label = TextEditingController();
  final _vol = TextEditingController();
  final _press = TextEditingController();
  final _notes = TextEditingController();
  final _bailoutOrder = TextEditingController();
  String _role = CylinderRole.bailout;

  bool get _isDraft => widget.id == null;

  /// False while loading and when there is nothing to act on.
  bool get _ready => _isDraft || (_c != null && !_missing);

  @override
  void initState() {
    super.initState();
    if (!_isDraft) _load();
  }

  Future<int> _nextNumber(String role) async {
    final cylinders = await widget.dao.listCylinders();
    final maxOrder = cylinders
        .where((c) => c.role == role)
        .map((c) => c.bailoutOrder ?? 0)
        .fold<int>(0, (a, b) => a > b ? a : b);
    return maxOrder + 1;
  }

  Future<void> _load() async {
    final c = await widget.dao.getCylinder(widget.id!);
    if (!mounted) return;
    // A delete synced from another device leaves the row, with deletedAt set.
    if (c == null || c.deletedAt != null) {
      setState(() => _missing = true);
      return;
    }
    setState(() {
      _c = c;
      _label.text = c.label;
      _vol.text = c.volumeLiters.toString();
      _press.text = c.workingPressureBar.toString();
      _notes.text = c.notes ?? '';
      _bailoutOrder.text = (c.bailoutOrder ?? '').toString();
      _role = c.role;
    });
  }

  String get _numberLabel => _role == CylinderRole.stage
      ? 'Stage number (#)'
      : 'Bailout order (#)';

  /// The label of the first field showing an error, or null when all are fine.
  /// The number field is hidden, and ignored, for roles that carry none.
  String? _invalidField() {
    if (CylinderRole.isNumbered(_role) &&
        NumberField.errorFor(_bailoutOrder.text, decimal: false) != null) {
      return _numberLabel;
    }
    if (NumberField.errorFor(_vol.text) != null) return _volumeLabel;
    if (NumberField.errorFor(_press.text, decimal: false) != null) {
      return _pressureLabel;
    }
    return null;
  }

  /// Only meaningful once [_invalidField] is null.
  _CylinderNumbers _numbers() => (
        bailoutOrder: CylinderRole.isNumbered(_role)
            ? parseDecimal(_bailoutOrder.text)?.toInt()
            : null,
        volumeLiters: parseDecimal(_vol.text),
        workingPressureBar: parseDecimal(_press.text)?.toInt(),
      );

  Future<void> _save() async {
    final label = _label.text.trim();
    // Captured before any pop so "Saved" outlives this route.
    final messenger = ScaffoldMessenger.of(context);
    // Saving anyway would store a default or the old value in place of what
    // the diver typed (#455).
    final invalid = _invalidField();
    if (invalid != null) {
      showBriefSnackBar(messenger, 'Not saved: check $invalid');
      return;
    }
    final numbers = _numbers();
    if (_isDraft) {
      final newId = await widget.dao.addCylinder(
        label: label.isEmpty ? 'New cylinder' : label,
        role: _role,
        bailoutOrder: CylinderRole.isNumbered(_role)
            ? numbers.bailoutOrder ?? _defaultNumber
            : null,
        volumeLiters: numbers.volumeLiters ?? _defaultVolumeLiters,
        workingPressureBar:
            numbers.workingPressureBar ?? _defaultWorkingPressureBar,
        notes: _notes.text.trim(),
      );
      if (!mounted) return;
      Navigator.of(context).pop(newId);
      showSavedSnackBar(messenger);
    } else {
      await widget.dao.updateCylinder(
        _c!.id,
        label: label,
        role: _role,
        // Null keeps the stored value, so an emptied field changes nothing.
        bailoutOrder: numbers.bailoutOrder,
        volumeLiters: numbers.volumeLiters,
        workingPressureBar: numbers.workingPressureBar,
        notes: _notes.text.trim(),
      );
      await _load();
      if (!_missing) showSavedSnackBar(messenger);
    }
  }

  Future<void> _delete() async {
    if (_c == null) return;
    await widget.dao.softDeleteCylinder(_c!.id);
    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _label.dispose();
    _vol.dispose();
    _press.dispose();
    _notes.dispose();
    _bailoutOrder.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cylinder'),
        actions: [
          IconButton(
            tooltip: 'Save',
            icon: const Icon(Icons.check),
            onPressed: _ready ? _save : null,
          ),
          if (!_isDraft)
            IconButton(
              tooltip: 'Delete',
              icon: const Icon(Icons.delete_outline),
              onPressed: _ready ? _delete : null,
            ),
        ],
      ),
      body: _missing
          ? const Center(child: Text('This cylinder no longer exists.'))
          : (!_isDraft && _c == null)
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                TextField(
                  controller: _label,
                  decoration: const InputDecoration(labelText: 'Label'),
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<String>(
                  initialValue: _role,
                  decoration: const InputDecoration(labelText: 'Role'),
                  items: [
                    for (final r in CylinderRole.all)
                      DropdownMenuItem(value: r, child: Text(cylinderRoleLabel(r))),
                  ],
                  onChanged: (v) async {
                    final newRole = v ?? _role;
                    if (newRole != _role) {
                      // The number is per role: clear a stale one, then
                      // propose the next free number for a numbered role.
                      final next = CylinderRole.isNumbered(newRole)
                          ? await _nextNumber(newRole)
                          : null;
                      if (!mounted) return;
                      setState(() {
                        _role = newRole;
                        _bailoutOrder.text = next?.toString() ?? '';
                      });
                    } else {
                      setState(() => _role = newRole);
                    }
                  },
                ),
                if (CylinderRole.isNumbered(_role))
                  NumberField(
                    controller: _bailoutOrder,
                    decimal: false,
                    decoration: InputDecoration(labelText: _numberLabel),
                  ),
                NumberField(
                  controller: _vol,
                  decoration: const InputDecoration(labelText: _volumeLabel),
                ),
                NumberField(
                  controller: _press,
                  decimal: false,
                  decoration:
                      const InputDecoration(labelText: _pressureLabel),
                ),
                TextField(
                  controller: _notes,
                  decoration: const InputDecoration(labelText: 'Notes'),
                  maxLines: 3,
                ),
                if (!_isDraft && widget.analysesDao != null) ...[
                  const SizedBox(height: 16),
                  ListTile(
                    key: const ValueKey('cylinder-analyses'),
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.science_outlined),
                    title: const Text('Gas analyses'),
                    subtitle:
                        const Text('Analyzer readings saved for this cylinder'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => GasAnalysisLogScreen(
                        dao: widget.analysesDao!,
                        cylinderId: widget.id,
                        cylinderLabel: _c?.label,
                        labelPrinting: widget.labelPrinting,
                        openBlends: widget.openBlends,
                      ),
                    )),
                  ),
                ],
              ],
            ),
    );
  }
}
