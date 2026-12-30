import 'dart:async';

import 'package:ccrlogger/data/db/dive_attachments_dao.dart';
import 'package:ccrlogger/data/models/dive_attachment.dart';
import 'package:ccrlogger/sync/attachments/attachment_uploader.dart';
import 'package:ccrlogger/ui/notifiers/dive_attachments_notifier.dart';
import 'package:ccrlogger/ui/screens/attachment_metadata_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../_helpers/powersync_test_helper.dart';

/// Records what the sheets save. [gate] holds a save open until the test
/// completes it.
class _FakeNotifier extends ChangeNotifier implements DiveAttachmentsNotifier {
  final List<({String url, String? title, String? description})> added = [];
  final List<({String id, String? title, String? description, String? url})>
      updated = [];
  Completer<void>? gate;

  @override
  Future<void> addLink({
    required String url,
    String? title,
    String? description,
  }) async {
    added.add((url: url, title: title, description: description));
    await gate?.future;
  }

  @override
  Future<void> updateMetadata(
    String id, {
    String? title,
    String? description,
    String? url,
  }) async {
    updated.add((id: id, title: title, description: description, url: url));
    await gate?.future;
  }

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Editing metadata never touches the file's bytes.
class _UnusedUploader implements AttachmentUploader {
  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _at = DateTime(2026, 4, 9);

final _link = LinkAttachment(
  id: 'l1',
  parentKind: DiveAttachmentParentKind.dive,
  parentId: 'd1',
  url: 'https://old.example.com',
  title: 'Old title',
  description: 'Old description',
  createdAt: _at,
  updatedAt: _at,
);

final _file = FileAttachment(
  id: 'f1',
  parentKind: DiveAttachmentParentKind.dive,
  parentId: 'd1',
  storageKey: 'attachments/o/d1/f1',
  mimeType: 'application/pdf',
  title: 'Plan',
  uploadState: UploadState.uploaded,
  createdAt: _at,
  updatedAt: _at,
);

/// Opens a sheet from a page that itself sits on top of a home page, so a
/// pop too many is visible: it takes 'Dive page' away.
Future<void> _open(
    WidgetTester tester, Future<void> Function(BuildContext) show) async {
  await tester.pumpWidget(MaterialApp(
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => Scaffold(
            appBar: AppBar(title: const Text('Dive page')),
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => show(context),
                child: const Text('Open sheet'),
              ),
            ),
          ),
        )),
        child: const Text('Home page'),
      ),
    ),
  ));
  await tester.tap(find.text('Home page'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Open sheet'));
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.widgetWithText(TextFormField, label);

TextField _inner(WidgetTester tester, String label) =>
    tester.widget<TextField>(
        find.descendant(of: _field(label), matching: find.byType(TextField)));

void main() {
  group('add link', () {
    Future<void> open(WidgetTester tester, _FakeNotifier n) =>
        _open(tester, (c) => showAddLinkSheet(c, notifier: n));

    testWidgets('starts empty with the URL focused and a hint',
        (tester) async {
      await open(tester, _FakeNotifier());
      final url = _inner(tester, 'URL');
      expect(url.autofocus, isTrue);
      expect(url.controller!.text, isEmpty);
      expect(url.keyboardType, TextInputType.url);
      expect(url.decoration!.hintText, 'https://example.com/wreck-report');
      expect(_inner(tester, 'Title (optional)').controller!.text, isEmpty);
      expect(_inner(tester, 'Title (optional)').textInputAction, isNull);
    });

    testWidgets('refuses an empty URL and one without a scheme',
        (tester) async {
      final n = _FakeNotifier();
      await open(tester, n);
      await tester.tap(find.widgetWithText(FilledButton, 'Add link'));
      await tester.pumpAndSettle();
      expect(find.text('URL is required'), findsOneWidget);

      await tester.enterText(_field('URL'), 'example.com');
      await tester.tap(find.widgetWithText(FilledButton, 'Add link'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid URL'), findsOneWidget);
      expect(n.added, isEmpty);
    });

    testWidgets('saves trimmed text, blanks as null, and closes',
        (tester) async {
      final n = _FakeNotifier();
      await open(tester, n);
      await tester.enterText(_field('URL'), ' https://a.example.com ');
      await tester.enterText(_field('Title (optional)'), ' Report ');
      await tester.enterText(_field('Description (optional)'), '  ');
      await tester.tap(find.widgetWithText(FilledButton, 'Add link'));
      await tester.pumpAndSettle();
      expect(n.added.single, (
        url: 'https://a.example.com',
        title: 'Report',
        description: null,
      ));
      expect(_field('URL'), findsNothing);
      expect(find.text('Dive page'), findsOneWidget);
    });

    testWidgets('a failed save keeps the sheet open and says so',
        (tester) async {
      final n = _FakeNotifier()..gate = Completer<void>();
      await open(tester, n);
      await tester.enterText(_field('URL'), 'https://a.example.com');
      await tester.tap(find.widgetWithText(FilledButton, 'Add link'));
      await tester.pump();
      // Both buttons are off while saving.
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
              .onPressed,
          isNull);

      n.gate!.completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not add link:'), findsOneWidget);
      expect(_field('URL'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Add link'), findsOneWidget);
    });
  });

  group('edit', () {
    Future<void> open(
            WidgetTester tester, _FakeNotifier n, DiveAttachment a) =>
        _open(tester,
            (c) => showEditAttachmentSheet(c, notifier: n, attachment: a));

    testWidgets('a link starts with its values and saves the URL',
        (tester) async {
      final n = _FakeNotifier();
      await open(tester, n, _link);
      expect(find.text('Edit link'), findsOneWidget);
      final url = _inner(tester, 'URL');
      expect(url.autofocus, isFalse);
      expect(url.decoration!.hintText, isNull);
      expect(url.controller!.text, 'https://old.example.com');
      expect(_inner(tester, 'Title (optional)').controller!.text, 'Old title');
      expect(_inner(tester, 'Title (optional)').textInputAction,
          TextInputAction.next);
      expect(_inner(tester, 'Description (optional)').controller!.text,
          'Old description');

      await tester.enterText(_field('URL'), 'nonsense');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a valid URL'), findsOneWidget);

      await tester.enterText(_field('URL'), ' https://new.example.com ');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(n.updated.single, (
        id: 'l1',
        title: 'Old title',
        description: 'Old description',
        url: 'https://new.example.com',
      ));
      expect(_field('URL'), findsNothing);
    });

    testWidgets('a file has no URL field and saves none', (tester) async {
      final n = _FakeNotifier();
      await open(tester, n, _file);
      expect(find.text('Edit file'), findsOneWidget);
      expect(_field('URL'), findsNothing);
      await tester.enterText(_field('Description (optional)'), 'Page 2');
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(n.updated.single,
          (id: 'f1', title: 'Plan', description: 'Page 2', url: null));
    });

    testWidgets('clearing title and description stores NULL', (tester) async {
      late final DiveAttachmentsDao dao;
      late final DiveAttachmentsNotifier notifier;
      await tester.runAsync(() async {
        final db = await openPowerSyncForTest();
        dao = DiveAttachmentsDao(db, FakeSessionSource());
        await dao.insertLink(_link);
        notifier = DiveAttachmentsNotifier(dao, _UnusedUploader());
        await notifier.load('d1');
      });
      addTearDown(notifier.dispose);
      await _open(
          tester,
          (c) => showEditAttachmentSheet(c,
              notifier: notifier, attachment: _link));
      await tester.enterText(_field('Title (optional)'), '');
      await tester.enterText(_field('Description (optional)'), '  ');

      late final DiveAttachment stored;
      await tester.runAsync(() async {
        // The save runs in the real zone, so its database work finishes.
        final saved = Completer<void>();
        notifier.addListener(() {
          if (!notifier.loading && !saved.isCompleted) saved.complete();
        });
        await tester.tap(find.widgetWithText(FilledButton, 'Save'));
        await saved.future;
        stored = (await dao.get('l1'))!;
      });
      await tester.pumpAndSettle();

      expect(stored.title, isNull);
      expect(stored.description, isNull);
      expect((stored as LinkAttachment).url, 'https://old.example.com');
    });

    testWidgets('a failed save says so', (tester) async {
      final n = _FakeNotifier()..gate = Completer<void>();
      await open(tester, n, _file);
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pump();
      n.gate!.completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not save changes:'), findsOneWidget);
      expect(find.text('Edit file'), findsOneWidget);
    });
  });

  // The sheet closes itself after an await; the user can swipe it away in
  // between.
  group('closing during a save', () {
    final sheets = <({
      String name,
      String submit,
      Future<void> Function(BuildContext, _FakeNotifier) show,
    })>[
      (
        name: 'add link',
        submit: 'Add link',
        show: (c, n) => showAddLinkSheet(c, notifier: n),
      ),
      (
        name: 'edit',
        submit: 'Save',
        show: (c, n) =>
            showEditAttachmentSheet(c, notifier: n, attachment: _link),
      ),
    ];

    for (final s in sheets) {
      Future<_FakeNotifier> startSave(WidgetTester tester) async {
        final n = _FakeNotifier()..gate = Completer<void>();
        await _open(tester, (c) => s.show(c, n));
        await tester.enterText(_field('URL'), 'https://a.example.com');
        await tester.tap(find.widgetWithText(FilledButton, s.submit));
        await tester.pump();
        return n;
      }

      testWidgets('${s.name}: a sheet already gone leaves the page alone',
          (tester) async {
        final n = await startSave(tester);
        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(_field('URL'), findsNothing);

        n.gate!.complete();
        await tester.pumpAndSettle();
        expect(find.text('Dive page'), findsOneWidget);
      });

      testWidgets('${s.name}: a sheet still sliding out is not popped twice',
          (tester) async {
        final n = await startSave(tester);
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        // Still mounted, so a mounted check alone would not catch this.
        expect(_field('URL'), findsOneWidget);

        n.gate!.complete();
        await tester.pumpAndSettle();
        expect(_field('URL'), findsNothing);
        expect(find.text('Dive page'), findsOneWidget);
      });

      testWidgets('${s.name}: a dialog on top stays, the sheet goes',
          (tester) async {
        final n = await startSave(tester);
        unawaited(showDialog<void>(
          context: tester.element(_field('URL')),
          builder: (_) => const AlertDialog(content: Text('Storage dialog')),
        ));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        n.gate!.complete();
        await tester.pumpAndSettle();
        expect(find.text('Storage dialog'), findsOneWidget);
        expect(_field('URL'), findsNothing);
        expect(find.text('Dive page', skipOffstage: false), findsOneWidget);
      });
    }
  });
}
