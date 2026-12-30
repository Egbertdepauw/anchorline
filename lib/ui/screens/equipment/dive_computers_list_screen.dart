import 'package:material_ui/material_ui.dart';

import '../../../data/db/database.dart';
import '../../../data/db/equipment_dao.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';
import '../../notifiers/equipment_notifiers.dart';
import '../../util/dive_computer_labels.dart';
import 'dive_computer_detail_screen.dart';
import '../../util/format.dart';

class DiveComputersListScreen extends StatefulWidget {
  final EquipmentDao dao;

  const DiveComputersListScreen({super.key, required this.dao});

  @override
  State<DiveComputersListScreen> createState() =>
      _DiveComputersListScreenState();
}

class _DiveComputersListScreenState extends State<DiveComputersListScreen> {
  late final DiveComputersNotifier _notifier;

  @override
  void initState() {
    super.initState();
    _notifier = DiveComputersNotifier(widget.dao);
    _notifier.addListener(_onChanged);
    _notifier.load();
  }

  void _onChanged() => setState(() {});

  @override
  void dispose() {
    _notifier.removeListener(_onChanged);
    _notifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Dive Computers')),
      body: _notifier.loading
          ? const Center(child: CircularProgressIndicator())
          : _notifier.computers.isEmpty
              ? const Center(child: Text('No dive computers yet'))
              : ListView.builder(
                  itemCount: _notifier.computers.length,
                  itemBuilder: (_, i) {
                    final dc = _notifier.computers[i];
                    return ListTile(
                      title: Text(_displayName(dc)),
                      subtitle: Text(
                        'FW ${dc.firmwareVersion ?? '?'} · ${formatTimeAgoCompact(DateTime.fromMillisecondsSinceEpoch(dc.updatedAt), DateTime.now())}',
                      ),
                      onTap: () async {
                        await Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => DiveComputerDetailScreen(
                            dao: widget.dao,
                            id: dc.id,
                          ),
                        ));
                        await _notifier.load();
                      },
                    );
                  },
                ),
    );
  }

  String _displayName(DiveComputer dc) {
    if (dc.nickname != null && dc.nickname!.isNotEmpty) return dc.nickname!;
    if (!isShearwaterComputer(dc)) {
      // Another brand has no Shearwater hardware ID (model 0): name it by
      // the stored descriptor and end with its decimal serial.
      final serial = brandComputerSerialText(dc);
      final tail = serial.length > 4
          ? '…${serial.substring(serial.length - 4)}'
          : serial;
      return '${brandComputerName(dc)} · $tail';
    }
    final model =
        shearwaterProductName(modelFromHardware(dc.model)) ?? 'Unknown';
    final hex = dc.serial.toRadixString(16).padLeft(8, '0');
    final tail = hex.substring(hex.length - 4);
    return '$model · …$tail';
  }
}
