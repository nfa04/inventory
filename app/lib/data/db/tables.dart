// SPDX-License-Identifier: AGPL-3.0-or-later
import 'package:drift/drift.dart';

/// Local mirror of the contract entities. Timestamps are stored as ISO-8601
/// text (see build.yaml), dates (`expires_on`) as `YYYY-MM-DD` text.
/// `rev` is only ever written from pulled rows (0 for never-synced rows).

@DataClassName('Location')
@TableIndex(name: 'idx_locations_code', columns: {#code})
class Locations extends Table {
  TextColumn get id => text()();
  TextColumn get parentId => text().nullable()();
  TextColumn get name => text()();
  TextColumn get code => text().nullable()();
  IntColumn get sort => integer().withDefault(const Constant(0))();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  IntColumn get rev => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('Product')
@TableIndex(name: 'idx_products_barcode', columns: {#barcode})
class Products extends Table {
  TextColumn get id => text()();
  TextColumn get barcode => text().nullable()();
  TextColumn get name => text()();
  TextColumn get brand => text().nullable()();
  TextColumn get imageUrl => text().nullable()();
  TextColumn get defaultUnit => text().withDefault(const Constant('pcs'))();
  TextColumn get source => text().withDefault(const Constant('manual'))();
  TextColumn get mergedInto => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  IntColumn get rev => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('Item')
@TableIndex(name: 'idx_items_location', columns: {#locationId})
@TableIndex(name: 'idx_items_product', columns: {#productId})
@TableIndex(name: 'idx_items_expires_on', columns: {#expiresOn})
class Items extends Table {
  TextColumn get id => text()();
  TextColumn get productId => text()();
  TextColumn get locationId => text()();
  RealColumn get quantity => real().withDefault(const Constant(0))();
  TextColumn get unit => text().withDefault(const Constant('pcs'))();
  TextColumn get expiresOn => text().nullable()();
  TextColumn get note => text().nullable()();
  TextColumn get addedBy => text().nullable()();
  DateTimeColumn get updatedAt => dateTime()();
  DateTimeColumn get deletedAt => dateTime().nullable()();
  IntColumn get rev => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('Adjustment')
@TableIndex(name: 'idx_adjustments_item', columns: {#itemId})
class Adjustments extends Table {
  TextColumn get id => text()();
  TextColumn get itemId => text()();
  RealColumn get delta => real()();
  TextColumn get userId => text().nullable()();
  DateTimeColumn get at => dateTime()();
  IntColumn get rev => integer().withDefault(const Constant(0))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('User')
class Users extends Table {
  TextColumn get id => text()();
  TextColumn get username => text()();
  TextColumn get role => text().withDefault(const Constant('member'))();
  BoolColumn get disabled => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Pending (or rejected) local changes. `id` is the push `op_id`. Rows are
/// pushed in insertion (rowid) order.
@DataClassName('OutboxEntry')
class Outbox extends Table {
  TextColumn get id => text()();

  /// location | product | item | adjustment
  TextColumn get entity => text()();

  /// upsert | delete | create
  TextColumn get kind => text()();
  TextColumn get entityId => text()();

  /// JSON text of the wire `data` object.
  TextColumn get payload => text()();
  DateTimeColumn get createdAt => dateTime()();
  TextColumn get lastError => text().nullable()();
  BoolColumn get rejected => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('SyncStateEntry')
class SyncState extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}
