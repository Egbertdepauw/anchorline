import 'dart:async';
import 'dart:io';

import 'package:ccrlogger/data/models/dive_attachment.dart';
import 'package:ccrlogger/ui/screens/image_viewer_screen.dart';
import 'package:ccrlogger/ui/screens/pdf_viewer_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdfx/pdfx.dart' show PlatformNotSupportedException;

const _shareChannel = MethodChannel('dev.fluttercommunity.plus/share');

FileAttachment _attachment({
  int? sizeBytes = 12345,
  String? originalFilename = 'original.bin',
  String? description = ' Bow section ',
  DateTime? createdAt,
}) {
  final at = createdAt ?? DateTime(2026, 4, 9, 7, 5);
  return FileAttachment(
    id: 'f1',
    parentKind: DiveAttachmentParentKind.dive,
    parentId: 'd1',
    description: description,
    storageKey: 'attachments/o/d1/f1',
    mimeType: 'application/test',
    originalFilename: originalFilename,
    sizeBytes: sizeBytes,
    uploadState: UploadState.uploaded,
    createdAt: at,
    updatedAt: at,
  );
}

typedef _ViewerBuilder = Widget Function(
    FileAttachment attachment, VoidCallback onDelete);

/// Everything around the media is the same in both viewers, so every test
/// here runs against both.
void main() {
  final viewers = <({
    String name,
    _ViewerBuilder build,
    String infoTitle,
    String deleteText,
  })>[
    (
      name: 'image viewer',
      build: (a, onDelete) => ImageViewerScreen(
            file: File('/nowhere/file.bin'),
            title: 'Wreck',
            attachment: a,
            onDelete: onDelete,
          ),
      infoTitle: 'Image info',
      deleteText: 'The photo will be removed from this dive. '
          'You can re-upload it later if you change your mind.',
    ),
    (
      name: 'PDF viewer',
      build: (a, onDelete) => PdfViewerScreen(
            file: File('/nowhere/file.bin'),
            title: 'Wreck',
            attachment: a,
            onDelete: onDelete,
          ),
      infoTitle: 'PDF info',
      deleteText: 'The PDF will be removed from this dive. '
          'You can re-upload it later if you change your mind.',
    ),
  ];

  for (final v in viewers) {
    group(v.name, () {
      // The media itself never loads here (there is no file and no PDF
      // plugin), so a spinner may run forever: pump past the route
      // animations instead of settling.
      Future<void> settle(WidgetTester tester) async {
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      Future<void> show(WidgetTester tester, FileAttachment a,
          {VoidCallback? onDelete, Size size = const Size(400, 900)}) async {
        // By default a phone in portrait, tall enough for the whole info
        // sheet.
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.reset);
        // pdfx has no Linux renderer and throws from a future nobody awaits;
        // what surrounds the page still works.
        await runZonedGuarded(
          () => tester
              .pumpWidget(MaterialApp(home: v.build(a, onDelete ?? () {}))),
          (error, stack) {
            if (error is! PlatformNotSupportedException) {
              Zone.root.handleUncaughtError(error, stack);
            }
          },
        );
        await settle(tester);
      }

      testWidgets('app bar has the title, Info, Share and Delete',
          (tester) async {
        await show(tester, _attachment());
        expect(find.text('Wreck'), findsOneWidget);
        for (final tip in ['Info', 'Share', 'Delete']) {
          expect(find.byTooltip(tip), findsOneWidget);
        }
      });

      testWidgets('Info lists the metadata and closes', (tester) async {
        await show(tester, _attachment());
        await tester.tap(find.byTooltip('Info'));
        await settle(tester);

        expect(find.text(v.infoTitle), findsOneWidget);
        expect(find.text('original.bin'), findsOneWidget);
        expect(find.text('application/test'), findsOneWidget);
        expect(find.text('12.1 KB'), findsOneWidget);
        expect(find.text('2026-04-09 07:05'), findsOneWidget);
        expect(find.text('Bow section'), findsOneWidget);

        await tester.tap(find.text('Close'));
        await settle(tester);
        expect(find.text(v.infoTitle), findsNothing);
      });

      testWidgets('Info leaves out what is unknown', (tester) async {
        await show(
            tester,
            _attachment(
                sizeBytes: null, originalFilename: null, description: '  '));
        await tester.tap(find.byTooltip('Info'));
        await settle(tester);

        expect(find.text('—'), findsOneWidget);
        expect(find.text('Size'), findsNothing);
        expect(find.text('Description'), findsNothing);
      });

      testWidgets('Info scrolls on a short window', (tester) async {
        await show(tester, _attachment(), size: const Size(400, 500));
        await tester.tap(find.byTooltip('Info'));
        await settle(tester);
        expect(tester.takeException(), isNull);

        await tester.ensureVisible(find.text('Close'));
        await settle(tester);
        await tester.tap(find.text('Close'));
        await settle(tester);
        expect(find.text(v.infoTitle), findsNothing);
      });

      // Only tells the two apart where the machine isn't on UTC.
      testWidgets('Info shows a UTC upload time in local time',
          (tester) async {
        final utc = DateTime.utc(2026, 4, 9, 7, 5);
        final local = utc.toLocal();
        String two(int n) => n.toString().padLeft(2, '0');
        await show(tester, _attachment(createdAt: utc));
        await tester.tap(find.byTooltip('Info'));
        await settle(tester);
        expect(
            find.text('2026-04-${two(local.day)} '
                '${two(local.hour)}:${two(local.minute)}'),
            findsOneWidget);
      });

      testWidgets('Delete asks first; Cancel keeps the file', (tester) async {
        var deletes = 0;
        await show(tester, _attachment(), onDelete: () => deletes++);

        await tester.tap(find.byTooltip('Delete'));
        await settle(tester);
        expect(find.text('Delete this attachment?'), findsOneWidget);
        expect(find.text(v.deleteText), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await settle(tester);
        expect(deletes, 0);

        await tester.tap(find.byTooltip('Delete'));
        await settle(tester);
        await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
        await settle(tester);
        expect(deletes, 1);
        expect(find.text('Delete this attachment?'), findsNothing);
      });

      testWidgets('Share hands over the file, anchored to the button',
          (tester) async {
        final calls = <MethodCall>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(_shareChannel, (call) async {
          calls.add(call);
          return 'dev.fluttercommunity.plus/share/unavailable';
        });
        addTearDown(
            () => messenger.setMockMethodCallHandler(_shareChannel, null));

        await show(tester, _attachment());
        await tester.tap(find.byTooltip('Share'));
        await settle(tester);

        final args = calls.single.arguments as Map;
        expect(args['paths'], ['/nowhere/file.bin']);
        // iOS refuses a share without an anchor rectangle.
        expect(args['originWidth'], greaterThan(0));
        expect(args['originHeight'], greaterThan(0));
      });
    });
  }
}
