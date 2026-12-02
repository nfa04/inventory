// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:drift/drift.dart' show OrderingTerm, CustomExpression;
import 'package:drift/native.dart';
import 'package:home_inventory/data/db/database.dart';
import 'package:home_inventory/data/repos/item_repo.dart';
import 'package:home_inventory/data/repos/location_repo.dart';
import 'package:home_inventory/data/repos/product_repo.dart';
import 'package:home_inventory/data/repos/repo_support.dart';

class TestEnv {
  TestEnv({this.userId = 'user-1', void Function()? onPoke}) {
    db = AppDatabase(NativeDatabase.memory());
    var t = DateTime.utc(2026, 12, 2, 10);
    ctx = RepoContext(
      db: db,
      now: () => t = t.add(const Duration(seconds: 1)),
      currentUserId: () => userId,
      pokeSync: () {
        pokes++;
        onPoke?.call();
      },
    );
    locations = LocationRepo(ctx);
    products = ProductRepo(ctx, null);
    items = ItemRepo(ctx);
  }

  final String userId;
  late final AppDatabase db;
  late final RepoContext ctx;
  late final LocationRepo locations;
  late final ProductRepo products;
  late final ItemRepo items;
  int pokes = 0;

  Future<List<OutboxEntry>> outbox() =>
      (db.select(db.outbox)..orderBy([
            (o) => OrderingTerm.asc(const CustomExpression<int>('rowid')),
          ]))
          .get();

  Future<void> close() => db.close();
}
