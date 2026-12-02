#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# SQL correctness check: items.quantity must equal the sum of its adjustments.
podman exec -i inv-pg-test psql -U inventory -d inventory_load -At -c "
SELECT 'items with quantity != sum(adjustments): ' || count(*) FROM items i
LEFT JOIN (SELECT item_id, sum(delta) s FROM item_adjustments GROUP BY 1) a ON a.item_id = i.id WHERE i.quantity <> COALESCE(a.s, 0);
SELECT 'items=' || (SELECT count(*) FROM items) || ' adjustments=' || (SELECT count(*) FROM item_adjustments) || ' locations=' || (SELECT count(*) FROM locations) || ' products=' || (SELECT count(*) FROM products);
SELECT 'duplicate rev values (hh): ' || count(*) FROM (SELECT household_id, rev FROM (SELECT household_id, rev FROM items UNION ALL SELECT household_id, rev FROM item_adjustments UNION ALL SELECT household_id, rev FROM products UNION ALL SELECT household_id, rev FROM locations) x GROUP BY 1,2 HAVING count(*)>1) d;"
