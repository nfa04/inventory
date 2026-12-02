// SPDX-License-Identifier: AGPL-3.0-or-later
//! End-to-end tests: the real router, driven in-process against a temporary
//! Postgres database per test (`#[sqlx::test]`).

use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};

use axum::{
    Router,
    body::Body,
    http::{Method, Request, StatusCode},
};
use home_inventory_server::{AppState, auth, config::Config, db, router};
use http_body_util::BodyExt;
use serde_json::{Value, json};
use sqlx::PgPool;
use tower::ServiceExt;
use uuid::Uuid;

const T0: &str = "2026-12-02T10:00:00.000Z";
const T1: &str = "2026-12-02T11:00:00.000Z";
const T2: &str = "2026-12-02T12:00:00.000Z";

fn test_config(off_enabled: bool, off_base_url: &str) -> Config {
    Config {
        database_url: String::new(),
        bind: String::new(),
        web_dir: "/nonexistent-web-dir".into(),
        off_enabled,
        off_base_url: off_base_url.into(),
        admin_bootstrap_user: Some("admin".into()),
        admin_bootstrap_password: Some("adminpass1".into()),
        household_name: "Test Home".into(),
        source_url: "https://example.org/src".into(),
    }
}

struct App {
    router: Router,
    pool: PgPool,
}

impl App {
    async fn new(pool: PgPool) -> App {
        Self::with_config(pool, test_config(false, "http://127.0.0.1:1")).await
    }

    async fn with_config(pool: PgPool, config: Config) -> App {
        db::bootstrap_admin(&pool, &config).await.unwrap();
        let state = AppState::new(pool.clone(), config).unwrap();
        App {
            router: router(state),
            pool,
        }
    }

    async fn call(
        &self,
        method: Method,
        uri: &str,
        token: Option<&str>,
        body: Option<Value>,
    ) -> (StatusCode, Value) {
        let mut req = Request::builder().method(method).uri(uri);
        if let Some(t) = token {
            req = req.header("authorization", format!("Bearer {t}"));
        }
        let body = match body {
            Some(b) => {
                req = req.header("content-type", "application/json");
                Body::from(b.to_string())
            }
            None => Body::empty(),
        };
        let resp = self
            .router
            .clone()
            .oneshot(req.body(body).unwrap())
            .await
            .unwrap();
        let status = resp.status();
        let bytes = resp.into_body().collect().await.unwrap().to_bytes();
        let json = serde_json::from_slice(&bytes).unwrap_or(Value::Null);
        (status, json)
    }

    async fn get(&self, uri: &str, token: &str) -> (StatusCode, Value) {
        self.call(Method::GET, uri, Some(token), None).await
    }

    async fn post(&self, uri: &str, token: Option<&str>, body: Value) -> (StatusCode, Value) {
        self.call(Method::POST, uri, token, Some(body)).await
    }

    async fn login(&self, user: &str, pw: &str) -> String {
        let (status, body) = self
            .post(
                "/api/auth/login",
                None,
                json!({"username": user, "password": pw}),
            )
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["token"].as_str().unwrap().to_owned()
    }

    async fn admin(&self) -> String {
        self.login("admin", "adminpass1").await
    }

    /// Push ops and return the results array.
    async fn push(&self, token: &str, ops: Vec<Value>) -> Vec<Value> {
        let (status, body) = self
            .post("/api/sync/push", Some(token), json!({ "ops": ops }))
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body["results"].as_array().unwrap().clone()
    }

    async fn push_one(&self, token: &str, op: Value) -> Value {
        self.push(token, vec![op]).await.remove(0)
    }

    async fn pull(&self, token: &str, since: i64) -> Value {
        let (status, body) = self
            .get(&format!("/api/sync/pull?since={since}"), token)
            .await;
        assert_eq!(status, StatusCode::OK, "{body}");
        body
    }
}

fn op(entity: &str, kind: &str, data: Value) -> Value {
    json!({ "op_id": Uuid::new_v4().to_string(), "entity": entity, "kind": kind, "data": data })
}

fn location(id: Uuid, name: &str, code: Option<&str>, at: &str) -> Value {
    op(
        "location",
        "upsert",
        json!({ "id": id, "parent_id": null, "name": name, "code": code, "sort": 0, "updated_at": at, "deleted_at": null }),
    )
}

fn product(id: Uuid, name: &str, barcode: Option<&str>, at: &str) -> Value {
    op(
        "product",
        "upsert",
        json!({ "id": id, "barcode": barcode, "name": name, "default_unit": "pcs", "source": "manual", "updated_at": at }),
    )
}

fn item(id: Uuid, product_id: Uuid, location_id: Uuid, at: &str) -> Value {
    op(
        "item",
        "upsert",
        json!({ "id": id, "product_id": product_id, "location_id": location_id, "unit": "pcs", "expires_on": "2027-03-01", "updated_at": at }),
    )
}

fn adjust(item_id: Uuid, delta: f64) -> Value {
    op(
        "adjustment",
        "create",
        json!({ "id": Uuid::new_v4(), "item_id": item_id, "delta": delta, "at": T1 }),
    )
}

fn find<'a>(rows: &'a Value, key: &str, id: Uuid) -> &'a Value {
    rows[key]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["id"] == json!(id))
        .unwrap_or_else(|| panic!("{id} not in {key}"))
}

/// A location, a product, and an item joining them.
async fn basic_stock(app: &App, token: &str) -> (Uuid, Uuid, Uuid) {
    let (l, p, i) = (Uuid::new_v4(), Uuid::new_v4(), Uuid::new_v4());
    let res = app
        .push(
            token,
            vec![
                location(l, "Pantry", None, T0),
                product(p, "Beans", Some("111"), T0),
                item(i, p, l, T0),
            ],
        )
        .await;
    assert!(res.iter().all(|r| r["status"] == "ok"), "{res:?}");
    (l, p, i)
}

// ---------------------------------------------------------------- auth

#[sqlx::test]
async fn login_success_failure_and_unauthorized(pool: PgPool) {
    let app = App::new(pool).await;

    let (s, body) = app
        .post(
            "/api/auth/login",
            None,
            json!({"username": "admin", "password": "adminpass1"}),
        )
        .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body["user"]["username"], "admin");
    assert_eq!(body["user"]["role"], "admin");
    assert!(body["household_id"].is_string());
    let token = body["token"].as_str().unwrap().to_owned();

    let (s, body) = app
        .post(
            "/api/auth/login",
            None,
            json!({"username": "admin", "password": "wrong"}),
        )
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    assert_eq!(body["error"]["code"], "unauthorized");
    let (s, _) = app
        .post(
            "/api/auth/login",
            None,
            json!({"username": "nobody", "password": "x"}),
        )
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);

    let (s, body) = app.call(Method::GET, "/api/me", None, None).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    assert_eq!(body["error"]["code"], "unauthorized");
    let (s, _) = app.get("/api/me", "not-a-real-token").await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);

    let (s, body) = app.get("/api/me", &token).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body["user"]["username"], "admin");

    // Logout revokes the token.
    let (s, _) = app.post("/api/auth/logout", Some(&token), json!({})).await;
    assert_eq!(s, StatusCode::NO_CONTENT);
    let (s, _) = app.get("/api/me", &token).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);

    // Bad JSON uses the contract's error shape too.
    let (s, body) = app
        .post("/api/auth/login", None, json!({"username": 5}))
        .await;
    assert_eq!(s, StatusCode::BAD_REQUEST);
    assert_eq!(body["error"]["code"], "validation");
    // Unknown API path is a JSON 404.
    let (s, body) = app.get("/api/nope", &token).await;
    assert_eq!(s, StatusCode::NOT_FOUND);
    assert_eq!(body["error"]["code"], "not_found");
}

#[sqlx::test]
async fn admin_only_user_creation_and_disable_revokes_sessions(pool: PgPool) {
    let app = App::new(pool).await;
    let admin = app.admin().await;

    let (s, user) = app
        .post(
            "/api/users",
            Some(&admin),
            json!({"username": "mia", "password": "password123", "role": "member"}),
        )
        .await;
    assert_eq!(s, StatusCode::CREATED);
    assert_eq!(user["role"], "member");
    assert_eq!(user["disabled"], false);
    let mia_id = user["id"].as_str().unwrap().to_owned();

    let (s, body) = app
        .post(
            "/api/users",
            Some(&admin),
            json!({"username": "mia", "password": "password123", "role": "member"}),
        )
        .await;
    assert_eq!(s, StatusCode::CONFLICT);
    assert_eq!(body["error"]["code"], "conflict");

    let mia = app.login("mia", "password123").await;
    // Members cannot create users or change roles.
    let (s, body) = app
        .post(
            "/api/users",
            Some(&mia),
            json!({"username": "x", "password": "password123", "role": "member"}),
        )
        .await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    assert_eq!(body["error"]["code"], "forbidden");
    let (s, _) = app
        .call(
            Method::PATCH,
            &format!("/api/users/{mia_id}"),
            Some(&mia),
            Some(json!({"role": "admin"})),
        )
        .await;
    assert_eq!(s, StatusCode::FORBIDDEN);
    // ...but can list users and change their own password.
    let (s, list) = app.get("/api/users", &mia).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(list.as_array().unwrap().len(), 2);
    let (s, _) = app
        .call(
            Method::PATCH,
            &format!("/api/users/{mia_id}"),
            Some(&mia),
            Some(json!({"password": "newpassword9"})),
        )
        .await;
    assert_eq!(s, StatusCode::OK);
    let (s, _) = app
        .post(
            "/api/auth/login",
            None,
            json!({"username": "mia", "password": "password123"}),
        )
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let mia = app.login("mia", "newpassword9").await;

    // Disabling kills existing sessions and blocks new logins.
    let (s, user) = app
        .call(
            Method::PATCH,
            &format!("/api/users/{mia_id}"),
            Some(&admin),
            Some(json!({"disabled": true})),
        )
        .await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(user["disabled"], true);
    let (s, _) = app.get("/api/me", &mia).await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    let (s, _) = app
        .post(
            "/api/auth/login",
            None,
            json!({"username": "mia", "password": "newpassword9"}),
        )
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
}

#[sqlx::test]
async fn about_returns_license(pool: PgPool) {
    let app = App::new(pool).await;
    let (s, body) = app.call(Method::GET, "/api/about", None, None).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body["license"], "AGPL-3.0-or-later");
    assert_eq!(body["name"], "home-inventory");
    assert_eq!(body["source_url"], "https://example.org/src");
    assert!(body["version"].is_string());
    let resp = app
        .router
        .clone()
        .oneshot(Request::get("/healthz").body(Body::empty()).unwrap())
        .await
        .unwrap();
    assert_eq!(resp.status(), StatusCode::OK);
}

// ---------------------------------------------------------------- sync

#[sqlx::test]
async fn push_pull_round_trip_with_tombstones(pool: PgPool) {
    let app = App::new(pool).await;
    let t = app.admin().await;
    let (l, p, i) = basic_stock(&app, &t).await;

    let page = app.pull(&t, 0).await;
    assert_eq!(page["has_more"], false);
    assert_eq!(find(&page, "locations", l)["name"], "Pantry");
    assert_eq!(find(&page, "products", p)["barcode"], "111");
    let it = find(&page, "items", i);
    assert_eq!(it["expires_on"], "2027-03-01");
    assert_eq!(it["quantity"], 0.0);
    assert_eq!(it["updated_at"], T0);
    assert_eq!(page["users"].as_array().unwrap().len(), 1);
    let since = page["next_since"].as_i64().unwrap();

    // Nothing new after next_since.
    let again = app.pull(&t, since).await;
    assert_eq!(again["items"].as_array().unwrap().len(), 0);
    assert_eq!(again["next_since"], since);

    // Delete the item: it comes back as a tombstone with a higher rev.
    let r = app
        .push_one(&t, op("item", "delete", json!({"id": i, "updated_at": T1})))
        .await;
    assert_eq!(r["status"], "ok");
    let page = app.pull(&t, since).await;
    let it = find(&page, "items", i);
    assert!(it["deleted_at"].is_string());
    assert!(it["rev"].as_i64().unwrap() > since);
    assert_eq!(page["locations"].as_array().unwrap().len(), 0);
}

#[sqlx::test]
async fn lww_older_update_is_ignored_but_ok(pool: PgPool) {
    let app = App::new(pool).await;
    let t = app.admin().await;
    let l = Uuid::new_v4();
    app.push_one(&t, location(l, "Newer", None, T2)).await;
    let r = app.push_one(&t, location(l, "Older", None, T1)).await;
    assert_eq!(r["status"], "ok");
    let page = app.pull(&t, 0).await;
    assert_eq!(find(&page, "locations", l)["name"], "Newer");

    // An older delete cannot kill a newer edit either.
    let r = app
        .push_one(
            &t,
            op("location", "delete", json!({"id": l, "updated_at": T0})),
        )
        .await;
    assert_eq!(r["status"], "ok");
    let page = app.pull(&t, 0).await;
    assert!(find(&page, "locations", l)["deleted_at"].is_null());

    // A newer edit wins and an equal timestamp also overwrites.
    app.push_one(&t, location(l, "Newest", None, T2)).await;
    let page = app.pull(&t, 0).await;
    assert_eq!(find(&page, "locations", l)["name"], "Newest");
}

#[sqlx::test]
async fn item_quantity_is_ignored_on_upsert(pool: PgPool) {
    let app = App::new(pool).await;
    let t = app.admin().await;
    let (l, p, i) = basic_stock(&app, &t).await;
    app.push_one(&t, adjust(i, 3.0)).await;

    // Sneak a quantity into both an update and a fresh insert.
    let r = app.push_one(&t, op("item", "upsert", json!({"id": i, "product_id": p, "location_id": l, "quantity": 99, "updated_at": T2, "note": "hi"}))).await;
    assert_eq!(r["status"], "ok");
    let i2 = Uuid::new_v4();
    app.push_one(
        &t,
        op(
            "item",
            "upsert",
            json!({"id": i2, "product_id": p, "location_id": l, "quantity": 50, "updated_at": T2}),
        ),
    )
    .await;

    let page = app.pull(&t, 0).await;
    assert_eq!(find(&page, "items", i)["quantity"], 3.0);
    assert_eq!(find(&page, "items", i)["note"], "hi");
    assert_eq!(find(&page, "items", i2)["quantity"], 0.0);
}

#[sqlx::test]
async fn adjustments_from_two_devices_sum_and_are_idempotent(pool: PgPool) {
    let app = App::new(pool).await;
    let t1 = app.admin().await;
    app.post(
        "/api/users",
        Some(&t1),
        json!({"username": "mia", "password": "password123", "role": "member"}),
    )
    .await;
    let t2 = app.login("mia", "password123").await;
    let (_, _, i) = basic_stock(&app, &t1).await;

    let a1 = adjust(i, 1.0);
    let a2 = adjust(i, 1.5);
    assert_eq!(app.push_one(&t1, a1.clone()).await["status"], "ok");
    assert_eq!(app.push_one(&t2, a2).await["status"], "ok");
    // Retrying the same adjustment (lost response) has no effect.
    assert_eq!(app.push_one(&t1, a1).await["status"], "ok");

    let page = app.pull(&t1, 0).await;
    assert_eq!(find(&page, "items", i)["quantity"], 2.5);
    assert_eq!(page["adjustments"].as_array().unwrap().len(), 2);
    // The adjustment is attributed to the pushing user.
    let users: Vec<&str> = page["adjustments"]
        .as_array()
        .unwrap()
        .iter()
        .map(|a| a["user_id"].as_str().unwrap())
        .collect();
    assert_ne!(users[0], users[1]);

    // Negative deltas may take the quantity below zero (deltas commute).
    app.push_one(&t2, adjust(i, -4.0)).await;
    let page = app.pull(&t1, 0).await;
    assert_eq!(find(&page, "items", i)["quantity"], -1.5);
}

#[sqlx::test]
async fn item_missing_rejection_does_not_abort_batch(pool: PgPool) {
    let app = App::new(pool).await;
    let t = app.admin().await;
    let (l, p, i) = basic_stock(&app, &t).await;
    let l2 = Uuid::new_v4();

    let results = app
        .push(&t, vec![
            adjust(i, 2.0),
            adjust(Uuid::new_v4(), 5.0), // unknown item
            location(l2, "Fridge", None, T1),
            op("item", "upsert", json!({"id": Uuid::new_v4(), "product_id": p, "location_id": Uuid::new_v4(), "updated_at": T1})), // unknown location
            adjust(i, 1.0),
        ])
        .await;
    let statuses: Vec<&str> = results
        .iter()
        .map(|r| r["status"].as_str().unwrap())
        .collect();
    assert_eq!(statuses, ["ok", "rejected", "ok", "rejected", "ok"]);
    assert_eq!(results[1]["code"], "item_missing");
    assert!(results[1]["message"].is_string());

    let page = app.pull(&t, 0).await;
    assert_eq!(find(&page, "items", i)["quantity"], 3.0);
    find(&page, "locations", l2);
    let _ = l;
}

#[sqlx::test]
async fn duplicate_location_code_is_code_conflict(pool: PgPool) {
    let app = App::new(pool).await;
    let t = app.admin().await;
    let (a, b) = (Uuid::new_v4(), Uuid::new_v4());
    let res = app
        .push(
            &t,
            vec![
                location(a, "Shelf A", Some("INVLOC:7K3QX"), T0),
                location(b, "Shelf B", Some("INVLOC:7K3QX"), T0),
                location(Uuid::new_v4(), "Shelf C", Some("INVLOC:OTHER"), T0),
            ],
        )
        .await;
    assert_eq!(res[0]["status"], "ok");
    assert_eq!(res[1]["status"], "rejected");
    assert_eq!(res[1]["code"], "code_conflict");
    assert_eq!(res[2]["status"], "ok");

    // Re-pushing the owner of the code is fine; once it is deleted the code is free.
    assert_eq!(
        app.push_one(&t, location(a, "Shelf A2", Some("INVLOC:7K3QX"), T1))
            .await["status"],
        "ok"
    );
    app.push_one(
        &t,
        op("location", "delete", json!({"id": a, "updated_at": T2})),
    )
    .await;
    assert_eq!(
        app.push_one(&t, location(b, "Shelf B", Some("INVLOC:7K3QX"), T2))
            .await["status"],
        "ok"
    );
}

#[sqlx::test]
async fn location_parent_validation(pool: PgPool) {
    let app = App::new(pool).await;
    let t = app.admin().await;
    let (a, b) = (Uuid::new_v4(), Uuid::new_v4());
    app.push_one(&t, location(a, "Kitchen", None, T0)).await;
    let child = |id: Uuid, parent: Uuid, at: &str| {
        op(
            "location",
            "upsert",
            json!({"id": id, "parent_id": parent, "name": "n", "updated_at": at}),
        )
    };
    assert_eq!(app.push_one(&t, child(b, a, T0)).await["status"], "ok");
    assert_eq!(
        app.push_one(&t, child(Uuid::new_v4(), Uuid::new_v4(), T0))
            .await["code"],
        "validation"
    );
    // Making Kitchen a child of its own child is a cycle.
    assert_eq!(
        app.push_one(&t, child(a, b, T1)).await["status"],
        "rejected"
    );
}

#[sqlx::test]
async fn barcode_merge_repoints_items_and_remaps_later_upserts(pool: PgPool) {
    let app = App::new(pool).await;
    let t = app.admin().await;
    let (l, p1, p2) = (Uuid::new_v4(), Uuid::new_v4(), Uuid::new_v4());
    app.push(
        &t,
        vec![
            location(l, "Pantry", None, T0),
            product(p1, "Tomatoes", Some("4012345678901"), T0),
        ],
    )
    .await;

    // A second device creates the same barcode under another id.
    let r = app
        .push_one(&t, product(p2, "Tomatoes (dup)", Some("4012345678901"), T1))
        .await;
    assert_eq!(r["status"], "merged");
    assert_eq!(r["merged_into"], json!(p1));

    // Its follow-up item upsert (still using p2) is remapped to p1.
    let i = Uuid::new_v4();
    assert_eq!(app.push_one(&t, item(i, p2, l, T1)).await["status"], "ok");
    let page = app.pull(&t, 0).await;
    assert_eq!(find(&page, "items", i)["product_id"], json!(p1));
    let merged = find(&page, "products", p2);
    assert_eq!(merged["merged_into"], json!(p1));
    assert!(merged["deleted_at"].is_string());
    assert!(find(&page, "products", p1)["deleted_at"].is_null());

    // Re-pushing the merged product stays merged (no resurrection).
    let r = app
        .push_one(&t, product(p2, "Tomatoes (dup)", Some("4012345678901"), T2))
        .await;
    assert_eq!(r["status"], "merged");

    // Items that already pointed at a product are re-pointed when that product
    // is merged (here: p3 gets an item, then its barcode is edited to a taken one).
    let (p3, i3) = (Uuid::new_v4(), Uuid::new_v4());
    app.push(
        &t,
        vec![product(p3, "Maybe tomatoes", None, T0), item(i3, p3, l, T0)],
    )
    .await;
    let r = app
        .push_one(&t, product(p3, "Maybe tomatoes", Some("4012345678901"), T1))
        .await;
    assert_eq!(r["status"], "merged");
    let page = app.pull(&t, 0).await;
    assert_eq!(find(&page, "items", i3)["product_id"], json!(p1));
    assert_eq!(find(&page, "products", p3)["merged_into"], json!(p1));
}

#[sqlx::test]
async fn pull_paging_across_tables(pool: PgPool) {
    let app = App::new(pool).await;
    let t = app.admin().await;
    let (l, p, i) = basic_stock(&app, &t).await;
    app.push_one(&t, adjust(i, 1.0)).await;
    let l2 = Uuid::new_v4();
    app.push_one(&t, location(l2, "Fridge", None, T1)).await;
    // Rows now: l, p, i (rev bumped by the adjustment), adjustment, l2 = 5 rows.

    let mut since = 0;
    let mut seen: Vec<Uuid> = vec![];
    let mut pages = 0;
    loop {
        let (s, page) = app
            .get(&format!("/api/sync/pull?since={since}&limit=2"), &t)
            .await;
        assert_eq!(s, StatusCode::OK);
        let mut revs: Vec<i64> = vec![];
        for key in ["locations", "products", "items", "adjustments"] {
            for row in page[key].as_array().unwrap() {
                revs.push(row["rev"].as_i64().unwrap());
                seen.push(row["id"].as_str().unwrap().parse().unwrap());
            }
        }
        assert!(revs.len() <= 2);
        assert!(
            revs.iter()
                .all(|r| *r > since && *r <= page["next_since"].as_i64().unwrap())
        );
        assert_eq!(
            page["users"].as_array().unwrap().len(),
            1,
            "users are always included"
        );
        since = page["next_since"].as_i64().unwrap();
        pages += 1;
        if !page["has_more"].as_bool().unwrap() {
            break;
        }
        assert!(pages < 10);
    }
    assert_eq!(pages, 3);
    assert_eq!(seen.len(), 5);
    for id in [l, p, i, l2] {
        assert!(seen.contains(&id));
    }
    let mut dedup = seen.clone();
    dedup.sort();
    dedup.dedup();
    assert_eq!(dedup.len(), 5, "no row delivered twice");
}

// --------------------------------------------------------------- isolation

async fn second_household(pool: &PgPool) {
    let hh = Uuid::new_v4();
    sqlx::query("INSERT INTO households (id, name) VALUES ($1, 'Other')")
        .bind(hh)
        .execute(pool)
        .await
        .unwrap();
    let hash = auth::hash_password("otherpass12".into()).await.unwrap();
    sqlx::query("INSERT INTO users (id, household_id, username, password_hash, role) VALUES ($1, $2, 'eve', $3, 'admin')")
        .bind(Uuid::new_v4())
        .bind(hh)
        .bind(hash)
        .execute(pool)
        .await
        .unwrap();
}

#[sqlx::test]
async fn households_are_isolated(pool: PgPool) {
    let app = App::new(pool.clone()).await;
    second_household(&pool).await;
    let alice = app.admin().await;
    let eve = app.login("eve", "otherpass12").await;
    let (l, p, i) = basic_stock(&app, &alice).await;

    // Eve sees nothing of Alice's, not even the user list.
    let page = app.pull(&eve, 0).await;
    for key in ["locations", "products", "items", "adjustments"] {
        assert_eq!(page[key].as_array().unwrap().len(), 0, "{key}");
    }
    assert_eq!(page["users"].as_array().unwrap().len(), 1);
    let (_, users) = app.get("/api/users", &eve).await;
    assert_eq!(users.as_array().unwrap().len(), 1);

    // She cannot modify them, reference them, adjust them, or delete them.
    assert_eq!(
        app.push_one(&eve, location(l, "Hijack", None, T2)).await["status"],
        "rejected"
    );
    assert_eq!(
        app.push_one(&eve, product(p, "Hijack", None, T2)).await["status"],
        "rejected"
    );
    assert_eq!(
        app.push_one(&eve, adjust(i, 100.0)).await["code"],
        "item_missing"
    );
    assert_eq!(
        app.push_one(
            &eve,
            op("item", "delete", json!({"id": i, "updated_at": T2}))
        )
        .await["status"],
        "rejected"
    );
    let her_loc = Uuid::new_v4();
    app.push_one(&eve, location(her_loc, "Mine", None, T0))
        .await;
    assert_eq!(
        app.push_one(&eve, item(Uuid::new_v4(), p, her_loc, T2))
            .await["code"],
        "validation"
    );

    // She may reuse the same barcode and location code without a merge/conflict.
    assert_eq!(
        app.push_one(&eve, product(Uuid::new_v4(), "Her beans", Some("111"), T0))
            .await["status"],
        "ok"
    );

    // Alice's data is untouched.
    let page = app.pull(&alice, 0).await;
    assert_eq!(find(&page, "locations", l)["name"], "Pantry");
    assert_eq!(find(&page, "items", i)["quantity"], 0.0);
    assert!(find(&page, "items", i)["deleted_at"].is_null());
    // Eve cannot patch Alice's users either.
    let (_, ul) = app.get("/api/users", &alice).await;
    let alice_id = ul[0]["id"].as_str().unwrap();
    let (s, _) = app
        .call(
            Method::PATCH,
            &format!("/api/users/{alice_id}"),
            Some(&eve),
            Some(json!({"disabled": true})),
        )
        .await;
    assert_eq!(s, StatusCode::NOT_FOUND);
}

// ------------------------------------------------------------------ lookup

/// A tiny stand-in for Open Food Facts that counts requests.
async fn off_stub() -> (String, Arc<AtomicUsize>) {
    let hits = Arc::new(AtomicUsize::new(0));
    let counter = hits.clone();
    let stub = Router::new().route(
        "/api/v2/product/{code}",
        axum::routing::get(
            move |axum::extract::Path(code): axum::extract::Path<String>| {
                let counter = counter.clone();
                async move {
                    counter.fetch_add(1, Ordering::SeqCst);
                    if code == "5000000000001" {
                        axum::Json(json!({"status": 1, "product": {
                        "product_name": "Baked Beans", "brands": "Heinz, Other",
                        "image_front_small_url": "http://img/x.jpg", "quantity": "415 g"}}))
                    } else {
                        axum::Json(json!({"status": 0, "status_verbose": "product not found"}))
                    }
                }
            },
        ),
    );
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let url = format!("http://{}", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, stub).await.unwrap() });
    (url, hits)
}

#[sqlx::test]
async fn lookup_household_hit_and_off_disabled(pool: PgPool) {
    // OFF disabled, and pointed at a dead port: must never be contacted.
    let app = App::new(pool).await;
    let t = app.admin().await;
    app.push_one(&t, product(Uuid::new_v4(), "Beans", Some("111"), T0))
        .await;

    let (s, body) = app.get("/api/products/lookup/111", &t).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body["found"], true);
    assert_eq!(body["source"], "household");
    assert_eq!(body["product"]["name"], "Beans");
    assert_eq!(body["product"]["barcode"], "111");

    let (s, body) = app.get("/api/products/lookup/5000000000001", &t).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body, json!({"found": false}));
    let (s, _) = app
        .call(Method::GET, "/api/products/lookup/111", None, None)
        .await;
    assert_eq!(s, StatusCode::UNAUTHORIZED);
    // Lookup never creates a product.
    let page = app.pull(&t, 0).await;
    assert_eq!(page["products"].as_array().unwrap().len(), 1);
}

#[sqlx::test]
async fn lookup_off_is_cached(pool: PgPool) {
    let (url, hits) = off_stub().await;
    let app = App::with_config(pool, test_config(true, &url)).await;
    let t = app.admin().await;

    for _ in 0..2 {
        let (_, body) = app.get("/api/products/lookup/5000000000001", &t).await;
        assert_eq!(body["found"], true);
        assert_eq!(body["source"], "off");
        assert_eq!(body["product"]["name"], "Baked Beans");
        assert_eq!(body["product"]["brand"], "Heinz");
        assert_eq!(body["product"]["default_unit"], "g");
    }
    assert_eq!(
        hits.load(Ordering::SeqCst),
        1,
        "second lookup is served from off_cache"
    );

    // Misses are cached too.
    for _ in 0..2 {
        let (_, body) = app.get("/api/products/lookup/5999999999999", &t).await;
        assert_eq!(body, json!({"found": false}));
    }
    assert_eq!(hits.load(Ordering::SeqCst), 2);

    // An unreachable OFF gives found:false and caches nothing.
    let n: i64 = sqlx::query_scalar("SELECT count(*) FROM off_cache")
        .fetch_one(&app.pool)
        .await
        .unwrap();
    assert_eq!(n, 2);
}

#[sqlx::test]
async fn lookup_off_unreachable_is_not_cached(pool: PgPool) {
    let app = App::with_config(pool, test_config(true, "http://127.0.0.1:1")).await;
    let t = app.admin().await;
    let (s, body) = app.get("/api/products/lookup/5000000000001", &t).await;
    assert_eq!(s, StatusCode::OK);
    assert_eq!(body, json!({"found": false}));
    let n: i64 = sqlx::query_scalar("SELECT count(*) FROM off_cache")
        .fetch_one(&app.pool)
        .await
        .unwrap();
    assert_eq!(n, 0);
}

#[sqlx::test]
async fn adjustment_does_not_move_item_updated_at(pool: PgPool) {
    let app = App::new(pool).await;
    let token = app.admin().await;
    let (l, p, i) = basic_stock(&app, &token).await;

    // The adjustment bumps the item's rev, but not its client updated_at.
    let before = app.pull(&token, 0).await;
    let rev_before = find(&before, "items", i)["rev"].as_i64().unwrap();
    let res = app.push_one(&token, adjust(i, 2.0)).await;
    assert_eq!(res["status"], "ok");
    let after = app.pull(&token, 0).await;
    let stored = find(&after, "items", i);
    assert!(stored["rev"].as_i64().unwrap() > rev_before);
    assert_eq!(stored["updated_at"], json!(T0));

    // An edit stamped after the item's last client edit but long before the
    // server's wall clock must still win (no clock-skew drops).
    let mut edit = item(i, p, l, T1);
    edit["data"]["note"] = json!("edited after adjustment");
    assert_eq!(app.push_one(&token, edit).await["status"], "ok");
    let pulled = app.pull(&token, 0).await;
    let stored = find(&pulled, "items", i);
    assert_eq!(stored["note"], "edited after adjustment");
    assert_eq!(stored["updated_at"], json!(T1));
    assert_eq!(stored["quantity"].as_f64(), Some(2.0));
}
