// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:flutter_test/flutter_test.dart';
import 'package:home_inventory/core/api_client.dart';
import 'package:home_inventory/core/models.dart';
import 'package:home_inventory/data/repos/product_repo.dart';
import 'package:mocktail/mocktail.dart';

import 'support.dart';

class MockApi extends Mock implements ApiClient {}

void main() {
  late TestEnv env;
  late MockApi api;
  late ProductRepo repo;
  setUp(() {
    env = TestEnv();
    api = MockApi();
    repo = ProductRepo(env.ctx, api);
  });
  tearDown(() => env.close());

  test('resolveBarcode: local first, no server call', () async {
    final p = await repo.create(name: 'Beans', barcode: '111');
    final r = await repo.resolveBarcode('111');
    expect(r!.local!.id, p.id);
    verifyNever(() => api.productLookup(any()));
  });

  test('resolveBarcode: server lookup creates nothing', () async {
    when(() => api.productLookup('222')).thenAnswer(
      (_) async =>
          const ProductLookupData(barcode: '222', name: 'Pasta', brand: 'B'),
    );
    final r = await repo.resolveBarcode('222');
    expect(r!.lookup!.name, 'Pasta');
    expect(await repo.findByBarcode('222'), isNull);
    expect(await env.outbox(), isEmpty);
  });

  test('resolveBarcode: offline or not found gives null', () async {
    when(() => api.productLookup('333'))
        .thenThrow(const ApiException('network', 'down'));
    expect(await repo.resolveBarcode('333'), isNull);
    when(() => api.productLookup('444')).thenAnswer((_) async => null);
    expect(await repo.resolveBarcode('444'), isNull);
  });

  test('create dedups by barcode; update queues upsert', () async {
    final a = await repo.create(name: 'A', barcode: '5');
    final b = await repo.create(name: 'B', barcode: '5');
    expect(b.id, a.id);
    expect((await env.outbox()).length, 1);
    final u = await repo.update(a.id, name: 'A2', brand: 'Br');
    expect(u.name, 'A2');
    expect(u.brand, 'Br');
    expect(u.barcode, '5');
    expect((await env.outbox()).length, 2);
  });
}
