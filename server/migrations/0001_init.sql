-- SPDX-License-Identifier: AGPL-3.0-or-later
-- Initial schema. See docs/CONTRACT.md.

-- Every insert/update of a synced row takes its `rev` from this sequence.
CREATE SEQUENCE change_seq;

CREATE TABLE households (
    id          UUID PRIMARY KEY,
    name        TEXT NOT NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE users (
    id             UUID PRIMARY KEY,
    household_id   UUID NOT NULL REFERENCES households(id),
    username       TEXT NOT NULL UNIQUE,
    password_hash  TEXT NOT NULL,
    role           TEXT NOT NULL CHECK (role IN ('admin', 'member')),
    disabled       BOOLEAN NOT NULL DEFAULT false,
    created_at     TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE sessions (
    token_hash  BYTEA PRIMARY KEY,
    user_id     UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_seen   TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX sessions_user_idx ON sessions (user_id);

CREATE TABLE locations (
    id            UUID PRIMARY KEY,
    household_id  UUID NOT NULL REFERENCES households(id),
    parent_id     UUID REFERENCES locations(id),
    name          TEXT NOT NULL,
    code          TEXT,
    sort          INTEGER NOT NULL DEFAULT 0,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at    TIMESTAMPTZ NOT NULL,
    deleted_at    TIMESTAMPTZ,
    rev           BIGINT NOT NULL
);
CREATE UNIQUE INDEX locations_code_uq ON locations (household_id, code)
    WHERE code IS NOT NULL AND deleted_at IS NULL;
CREATE INDEX locations_rev_idx ON locations (household_id, rev);

CREATE TABLE products (
    id            UUID PRIMARY KEY,
    household_id  UUID NOT NULL REFERENCES households(id),
    barcode       TEXT,
    name          TEXT NOT NULL,
    brand         TEXT,
    image_url     TEXT,
    default_unit  TEXT NOT NULL DEFAULT 'pcs',
    source        TEXT NOT NULL DEFAULT 'manual' CHECK (source IN ('off', 'manual')),
    merged_into   UUID REFERENCES products(id),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at    TIMESTAMPTZ NOT NULL,
    deleted_at    TIMESTAMPTZ,
    rev           BIGINT NOT NULL
);
CREATE UNIQUE INDEX products_barcode_uq ON products (household_id, barcode)
    WHERE barcode IS NOT NULL AND deleted_at IS NULL;
CREATE INDEX products_rev_idx ON products (household_id, rev);

CREATE TABLE items (
    id            UUID PRIMARY KEY,
    household_id  UUID NOT NULL REFERENCES households(id),
    product_id    UUID NOT NULL REFERENCES products(id),
    location_id   UUID NOT NULL REFERENCES locations(id),
    quantity      NUMERIC(14, 3) NOT NULL DEFAULT 0,
    unit          TEXT NOT NULL DEFAULT 'pcs',
    expires_on    DATE,
    note          TEXT,
    added_by      UUID NOT NULL REFERENCES users(id),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at    TIMESTAMPTZ NOT NULL,
    deleted_at    TIMESTAMPTZ,
    rev           BIGINT NOT NULL
);
CREATE INDEX items_rev_idx ON items (household_id, rev);
CREATE INDEX items_product_idx ON items (product_id);

CREATE TABLE item_adjustments (
    id            UUID PRIMARY KEY,
    household_id  UUID NOT NULL REFERENCES households(id),
    item_id       UUID NOT NULL REFERENCES items(id),
    delta         NUMERIC(14, 3) NOT NULL,
    user_id       UUID NOT NULL REFERENCES users(id),
    at            TIMESTAMPTZ NOT NULL,
    rev           BIGINT NOT NULL
);
CREATE INDEX adjustments_rev_idx ON item_adjustments (household_id, rev);

-- Global (shared by all households) Open Food Facts cache.
CREATE TABLE off_cache (
    barcode     TEXT PRIMARY KEY,
    payload     JSONB,
    found       BOOLEAN NOT NULL,
    fetched_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
