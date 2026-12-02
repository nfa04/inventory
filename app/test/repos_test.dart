// SPDX-License-Identifier: AGPL-3.0-or-later
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/core/label_codes.dart';
import 'package:home_inventory/data/repos/repo_support.dart';

import 'support.dart';

void main() {
  late TestEnv env;
  setUp(() => env = TestEnv());
  tearDown(() => env.close());

  group('outbox atomicity', () {
    test('one outbox entry per op, with matching payload', () async {
      final id = await env.locations.create('Kitchen', null);
      await env.locations.rename(id, 'Kitchen 2');
      final ob = await env.outbox();
      expect(ob.length, 2);
      expect(
        ob.every((o) => o.entity == 'location' && o.kind == 'upsert'),
        isTrue,
      );
      final last = jsonDecode(ob.last.payload) as Map<String, dynamic>;
      expect(last['name'], 'Kitchen 2');
      expect(last['parent_id'], isNull);
      expect(last['deleted_at'], isNull);
      expect(
        last['updated_at'],
        matches(RegExp(r'^\d{4}-\d\d-\d\dT[\d:]+\.\d{3}Z$')),
      );
      expect(env.pokes, 2);
    });

    test('failed transaction leaves neither row nor outbox entry', () async {
      await expectLater(
        env.ctx.write(() async {
          await env.locations.create('A', null);
          throw StateError('boom');
        }),
        throwsStateError,
      );
      expect(await env.outbox(), isEmpty);
      expect(await env.db.select(env.db.locations).get(), isEmpty);
    });

    test('refused operation writes nothing', () async {
      final k = await env.locations.create('K', null);
      await env.locations.create('Sub', k);
      final before = (await env.outbox()).length;
      await expectLater(env.locations.delete(k), throwsA(isA<RepoException>()));
      expect((await env.outbox()).length, before);
    });

    test('item creation = item upsert + adjustment create; merge = adjustment only', () async {
      final loc = await env.locations.create('Pantry', null);
      final p = await env.products.create(name: 'Beans', barcode: '123');
      final base = (await env.outbox()).length;
      await env.items.addOne(p.id, loc);
      var ob = (await env.outbox()).skip(base).toList();
      expect(ob.map((o) => '${o.entity}/${o.kind}'), [
        'item/upsert',
        'adjustment/create',
      ]);
      await env.items.addOne(p.id, loc);
      ob = (await env.outbox()).skip(base + 2).toList();
      expect(ob.map((o) => '${o.entity}/${o.kind}'), ['adjustment/create']);
    });
  });

  group('items', () {
    test('addOne merges into existing item with same expiry', () async {
      final loc = await env.locations.create('Pantry', null);
      final p = await env.products.create(name: 'Beans');
      final t1 = await env.items.addOne(
        p.id,
        loc,
        expiresOn: DateTime(2027, 3, 1),
      );
      final t2 = await env.items.addOne(
        p.id,
        loc,
        expiresOn: DateTime(2027, 3, 1),
      );
      expect(t2.itemId, t1.itemId);
      expect(t2.createdItem, isFalse);
      final other = await env.items.addOne(
        p.id,
        loc,
        expiresOn: DateTime(2027, 4, 1),
      );
      expect(other.itemId, isNot(t1.itemId));
      final noExp = await env.items.addOne(p.id, loc);
      expect(noExp.itemId, isNot(t1.itemId));
      expect((await env.items.getById(t1.itemId))!.quantity, 2);
      expect((await env.items.getById(t1.itemId))!.expiresOn, '2027-03-01');
      final adj = await env.items.history(t1.itemId);
      expect(adj.length, 2);
      expect(adj.first.adjustment.userId, 'user-1');
    });

    test('undo restores quantity (inverse adjustment queued)', () async {
      final loc = await env.locations.create('Pantry', null);
      final p = await env.products.create(name: 'Beans');
      await env.items.addOne(p.id, loc);
      final tok = await env.items.addOne(p.id, loc, qty: 2);
      expect((await env.items.getById(tok.itemId))!.quantity, 3);
      await env.items.undo(tok);
      expect((await env.items.getById(tok.itemId))!.quantity, 1);
      final ob = await env.outbox();
      final last = jsonDecode(ob.last.payload) as Map<String, dynamic>;
      expect(last['delta'], -2);
    });

    test(
      'removeOne takes earliest expiry first, nothing in stock gives null',
      () async {
        final loc = await env.locations.create('Fridge', null);
        final p = await env.products.create(name: 'Milk');
        expect(await env.items.removeOne(p.id, loc), isNull);
        await env.items.addOne(p.id, loc);
        final late = await env.items.addOne(
          p.id,
          loc,
          expiresOn: DateTime(2027, 1, 10),
        );
        final early = await env.items.addOne(
          p.id,
          loc,
          expiresOn: DateTime(2027, 1, 2),
        );
        final tok = await env.items.removeOne(p.id, loc);
        expect(tok!.itemId, early.itemId);
        expect((await env.items.getById(early.itemId))!.quantity, 0);
        expect((await env.items.getById(late.itemId))!.quantity, 1);
        await env.items.undo(tok);
        expect((await env.items.getById(early.itemId))!.quantity, 1);
      },
    );

    test('adjust below zero is allowed; view clamps to 0', () async {
      final loc = await env.locations.create('L', null);
      final p = await env.products.create(name: 'X');
      final t = await env.items.addOne(p.id, loc);
      await env.items.adjust(t.itemId, -3);
      final v = await env.items.getView(t.itemId);
      expect(v!.item.quantity, -2);
      expect(v.quantity, 0);
      expect(v.inStock, isFalse);
    });

    test('move whole stock to empty target relocates the item', () async {
      final a = await env.locations.create('A', null);
      final b = await env.locations.create('B', null);
      final p = await env.products.create(name: 'X');
      final t = await env.items.addOne(p.id, a, qty: 3);
      final base = (await env.outbox()).length;
      final mt = await env.items.moveItem(t.itemId, b);
      final it = (await env.items.getById(t.itemId))!;
      expect(it.locationId, b);
      expect(it.quantity, 3);
      expect((await env.outbox()).length, base + 1);
      await env.items.undo(mt);
      expect((await env.items.getById(t.itemId))!.locationId, a);
    });

    test('partial move creates target item; second partial merges', () async {
      final a = await env.locations.create('A', null);
      final b = await env.locations.create('B', null);
      final p = await env.products.create(name: 'X');
      final t = await env.items.addOne(
        p.id,
        a,
        qty: 5,
        expiresOn: DateTime(2027, 1, 1),
      );
      final m1 = await env.items.moveItem(t.itemId, b, qty: 2);
      expect(m1.createdItem, isTrue);
      expect((await env.items.getById(t.itemId))!.quantity, 3);
      final dst = (await env.items.getById(m1.itemId))!;
      expect(dst.locationId, b);
      expect(dst.quantity, 2);
      expect(dst.expiresOn, '2027-01-01');
      final m2 = await env.items.moveItem(t.itemId, b, qty: 1);
      expect(m2.itemId, dst.id);
      expect(m2.createdItem, isFalse);
      expect((await env.items.getById(dst.id))!.quantity, 3);
      await env.items.undo(m2);
      expect((await env.items.getById(dst.id))!.quantity, 2);
      expect((await env.items.getById(t.itemId))!.quantity, 3);
    });

    test('whole move into a location holding same stock merges', () async {
      final a = await env.locations.create('A', null);
      final b = await env.locations.create('B', null);
      final p = await env.products.create(name: 'X');
      final s = await env.items.addOne(p.id, a, qty: 2);
      final d = await env.items.addOne(p.id, b, qty: 1);
      await env.items.moveItem(s.itemId, b);
      expect((await env.items.getById(s.itemId))!.quantity, 0);
      expect((await env.items.getById(d.itemId))!.quantity, 3);
    });

    test('setExpiry / setNote queue item upserts', () async {
      final a = await env.locations.create('A', null);
      final p = await env.products.create(name: 'X');
      final t = await env.items.addOne(p.id, a);
      await env.items.setExpiry(t.itemId, DateTime(2027, 5, 6));
      await env.items.setNote(t.itemId, ' open ');
      final it = (await env.items.getById(t.itemId))!;
      expect(it.expiresOn, '2027-05-06');
      expect(it.note, 'open');
      final ob = await env.outbox();
      expect(ob.where((o) => o.entity == 'item').length, 3);
    });

    test(
      'watchItems filters by location subtree, stock and search; expiring',
      () async {
        final k = await env.locations.create('Kitchen', null);
        final s = await env.locations.create('Shelf', k);
        final o = await env.locations.create('Garage', null);
        final milk = await env.products.create(name: 'Milk');
        final tape = await env.products.create(name: 'Tape');
        await env.items.addOne(milk.id, s, expiresOn: DateTime(2026, 12, 5));
        await env.items.addOne(tape.id, o);
        final gone = await env.items.addOne(tape.id, s);
        await env.items.adjust(gone.itemId, -1);

        final inK = await env.items.watchItems(locationId: k).first;
        expect(inK.map((v) => v.product.name), ['Milk']);
        expect(inK.first.locationPath, 'Kitchen › Shelf');
        final all = await env.items.watchItems(includeOutOfStock: true).first;
        expect(all.length, 3);
        final srch = await env.items.watchItems(search: 'gara').first;
        expect(srch.map((v) => v.product.name), ['Tape']);
        final exp = await env.items
            .watchExpiring(7, today: DateTime(2026, 12, 2))
            .first;
        expect(exp.length, 1);
        expect(exp.first.daysUntilExpiry(DateTime(2026, 12, 2)), 3);
        expect(
          await env.items.watchExpiring(1, today: DateTime(2026, 12, 2)).first,
          isEmpty,
        );
      },
    );
  });

  group('locations', () {
    test('pathOf and tree with counts', () async {
      final k = await env.locations.create('Kitchen', null);
      final pa = await env.locations.create('Pantry', k);
      final sh = await env.locations.create('Shelf 2', pa);
      expect(await env.locations.pathOf(sh), 'Kitchen › Pantry › Shelf 2');
      final p = await env.products.create(name: 'X');
      await env.items.addOne(p.id, sh);
      await env.items.addOne(p.id, pa);
      final tree = await env.locations.watchTree().first;
      expect(tree.length, 1);
      expect(tree.first.totalItemCount, 2);
      expect(tree.first.itemCount, 0);
      expect(tree.first.children.first.children.first.itemCount, 1);
      expect(tree.first.flatten().length, 3);
    });

    test('assignCode refuses duplicates, allows reassigning to same', () async {
      final a = await env.locations.create('A', null);
      final b = await env.locations.create('B', null);
      final code = generateLocationCode();
      await env.locations.assignCode(a, code);
      expect((await env.locations.findByCode(code))!.id, a);
      await expectLater(
        env.locations.assignCode(b, code),
        throwsA(isA<RepoException>()),
      );
      await env.locations.assignCode(a, code); // same location: fine
      await env.locations.assignCode(a, null);
      expect(await env.locations.findByCode(code), isNull);
      await env.locations.assignCode(b, code);
      // deleted locations free their code
      await env.locations.delete(b);
      await env.locations.assignCode(a, code);
    });

    test(
      'delete refuses with children or stock; tombstones otherwise',
      () async {
        final k = await env.locations.create('K', null);
        final s = await env.locations.create('S', k);
        final p = await env.products.create(name: 'X');
        final t = await env.items.addOne(p.id, s);
        await expectLater(
          env.locations.delete(k),
          throwsA(isA<RepoException>()),
        );
        await expectLater(
          env.locations.delete(s),
          throwsA(isA<RepoException>()),
        );
        await env.items.adjust(t.itemId, -1);
        await env.locations.delete(s);
        expect((await env.locations.getById(s))!.deletedAt, isNotNull);
        expect((await env.items.getById(t.itemId))!.deletedAt, isNotNull);
        final ob = await env.outbox();
        expect(ob.where((o) => o.kind == 'delete').map((o) => o.entity), [
          'item',
          'location',
        ]);
        await env.locations.delete(k);
      },
    );

    test('move refuses cycles', () async {
      final a = await env.locations.create('A', null);
      final b = await env.locations.create('B', a);
      await expectLater(
        env.locations.move(a, b),
        throwsA(isA<RepoException>()),
      );
      await env.locations.move(b, null);
      expect(await env.locations.pathOf(b), 'B');
    });
  });

  group('label codes', () {
    test('generated codes match the contract format', () {
      for (var i = 0; i < 200; i++) {
        final c = generateLocationCode();
        expect(isGeneratedLocationCode(c), isTrue, reason: c);
      }
      expect(isGeneratedLocationCode('INVLOC:ILOU00'), isFalse);
    });
  });
}
