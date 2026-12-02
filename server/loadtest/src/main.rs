// SPDX-License-Identifier: AGPL-3.0-or-later
//! Load generator for the home inventory server. See README.md.
//!
//! Subcommands: seed, steady, coldpull, login, lookup. Every subcommand accepts
//! `--base URL` and `--pid N` (server pid, for RSS sampling from /proc).

use std::{
    collections::{HashMap, hash_map::DefaultHasher},
    hash::{Hash, Hasher},
    sync::{
        Arc, Mutex,
        atomic::{AtomicBool, AtomicU64, Ordering},
    },
    time::{Duration, Instant},
};

use anyhow::{Context, Result, bail};
use rand::{Rng, SeedableRng, rngs::StdRng, seq::IndexedRandom};
use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use time::{OffsetDateTime, format_description::FormatItem, macros::format_description};
use uuid::Uuid;

const PASSWORD: &str = "loadpass-123";
const TS_FMT: &[FormatItem<'static>] =
    format_description!("[year]-[month]-[day]T[hour]:[minute]:[second].[subsecond digits:3]Z");

fn now_ts() -> String {
    OffsetDateTime::now_utc().format(TS_FMT).unwrap()
}

// ---------------------------------------------------------------- arguments

struct Args {
    cmd: String,
    kv: HashMap<String, String>,
}

impl Args {
    fn parse() -> Result<Args> {
        let mut it = std::env::args().skip(1);
        let cmd = it.next().context(
            "usage: inventory-loadtest <seed|steady|coldpull|login|lookup> [--key value]...",
        )?;
        let mut kv = HashMap::new();
        while let Some(k) = it.next() {
            let k = k
                .strip_prefix("--")
                .with_context(|| format!("unexpected arg {k}"))?
                .to_string();
            let v = it.next().with_context(|| format!("--{k} needs a value"))?;
            kv.insert(k, v);
        }
        Ok(Args { cmd, kv })
    }
    fn str(&self, k: &str, default: &str) -> String {
        self.kv
            .get(k)
            .cloned()
            .unwrap_or_else(|| default.to_string())
    }
    fn num<T: std::str::FromStr>(&self, k: &str, default: T) -> T {
        self.kv
            .get(k)
            .and_then(|v| v.parse().ok())
            .unwrap_or(default)
    }
}

// -------------------------------------------------------------------- stats

#[derive(Default)]
struct Stats {
    lat: HashMap<&'static str, Vec<f64>>, // milliseconds
    errors: HashMap<&'static str, u64>,
    bytes: HashMap<&'static str, u64>,
}

type SharedStats = Arc<Mutex<Stats>>;

impl Stats {
    fn print(&self, wall: Duration) {
        let mut labels: Vec<_> = self.lat.keys().copied().collect();
        labels.sort();
        println!(
            "{:<14}{:>8}{:>8}{:>9}{:>9}{:>9}{:>9}{:>9}{:>12}",
            "endpoint", "n", "err", "req/s", "p50ms", "p95ms", "p99ms", "maxms", "MB recv"
        );
        for l in labels {
            let mut v = self.lat[l].clone();
            v.sort_by(|a, b| a.partial_cmp(b).unwrap());
            let pct = |p: f64| v[(((v.len() - 1) as f64) * p).round() as usize];
            println!(
                "{:<14}{:>8}{:>8}{:>9.1}{:>9.1}{:>9.1}{:>9.1}{:>9.1}{:>12.2}",
                l,
                v.len(),
                self.errors.get(l).copied().unwrap_or(0),
                v.len() as f64 / wall.as_secs_f64(),
                pct(0.5),
                pct(0.95),
                pct(0.99),
                v[v.len() - 1],
                self.bytes.get(l).copied().unwrap_or(0) as f64 / 1e6,
            );
        }
    }
}

// ------------------------------------------------------------- RSS sampling

/// Samples VmRSS / VmHWM of a pid from /proc every 200 ms.
struct RssSampler {
    stop: Arc<AtomicBool>,
    peak_kb: Arc<AtomicU64>,
    start_kb: u64,
    pid: u32,
    handle: tokio::task::JoinHandle<()>,
}

fn proc_kb(pid: u32, key: &str) -> u64 {
    std::fs::read_to_string(format!("/proc/{pid}/status"))
        .ok()
        .and_then(|s| {
            s.lines()
                .find(|l| l.starts_with(key))
                .and_then(|l| l.split_whitespace().nth(1).and_then(|n| n.parse().ok()))
        })
        .unwrap_or(0)
}

impl RssSampler {
    fn start(pid: u32) -> RssSampler {
        let stop = Arc::new(AtomicBool::new(false));
        let start_kb = proc_kb(pid, "VmRSS:");
        let peak_kb = Arc::new(AtomicU64::new(start_kb));
        let (s2, p2) = (stop.clone(), peak_kb.clone());
        let handle = tokio::spawn(async move {
            while !s2.load(Ordering::Relaxed) {
                p2.fetch_max(proc_kb(pid, "VmRSS:"), Ordering::Relaxed);
                tokio::time::sleep(Duration::from_millis(200)).await;
            }
        });
        RssSampler {
            stop,
            peak_kb,
            start_kb,
            pid,
            handle,
        }
    }
    async fn finish(self, label: &str) {
        self.stop.store(true, Ordering::Relaxed);
        let _ = self.handle.await;
        let end = proc_kb(self.pid, "VmRSS:");
        let peak = self.peak_kb.load(Ordering::Relaxed).max(end);
        println!(
            "RSS[{label}] start={:.1} MiB  peak(sampled)={:.1} MiB  end={:.1} MiB  VmHWM(kernel)={:.1} MiB  threads={}",
            self.start_kb as f64 / 1024.0,
            peak as f64 / 1024.0,
            end as f64 / 1024.0,
            proc_kb(self.pid, "VmHWM:") as f64 / 1024.0,
            proc_kb(self.pid, "Threads:"),
        );
    }
}

fn maybe_rss(a: &Args) -> Option<RssSampler> {
    let pid: u32 = a.num("pid", 0);
    (pid != 0).then(|| RssSampler::start(pid))
}

// --------------------------------------------------------------------- http

#[derive(Clone)]
struct Api {
    c: Client,
    base: String,
    stats: SharedStats,
}

impl Api {
    fn new(base: &str, gzip: bool) -> Result<Api> {
        let c = Client::builder()
            .gzip(gzip)
            .pool_max_idle_per_host(64)
            .timeout(Duration::from_secs(60))
            .build()?;
        Ok(Api {
            c,
            base: base.trim_end_matches('/').to_string(),
            stats: Arc::default(),
        })
    }

    async fn call(&self, label: &'static str, rb: reqwest::RequestBuilder) -> Result<Value> {
        let t = Instant::now();
        let res = rb.send().await;
        let (ok, body, len) = match res {
            Ok(r) => {
                let ok = r.status().is_success();
                match r.bytes().await {
                    Ok(b) => (
                        ok,
                        serde_json::from_slice::<Value>(&b).unwrap_or(Value::Null),
                        b.len() as u64,
                    ),
                    Err(_) => (false, Value::Null, 0),
                }
            }
            Err(e) => (false, json!(format!("{e:?}")), 0),
        };
        let ms = t.elapsed().as_secs_f64() * 1000.0;
        let mut s = self.stats.lock().unwrap();
        s.lat.entry(label).or_default().push(ms);
        *s.bytes.entry(label).or_default() += len;
        if !ok {
            *s.errors.entry(label).or_default() += 1;
            drop(s);
            bail!("{label} failed: {body}");
        }
        Ok(body)
    }

    async fn login(&self, user: &str) -> Result<String> {
        let b = self
            .call(
                "login",
                self.c
                    .post(format!("{}/api/auth/login", self.base))
                    .json(&json!({"username": user, "password": PASSWORD})),
            )
            .await?;
        Ok(b["token"].as_str().context("no token")?.to_string())
    }

    async fn push(&self, token: &str, ops: Vec<Value>) -> Result<Value> {
        self.call(
            "push",
            self.c
                .post(format!("{}/api/sync/push", self.base))
                .bearer_auth(token)
                .json(&json!({ "ops": ops })),
        )
        .await
    }

    async fn pull(&self, token: &str, since: i64, limit: i64) -> Result<Value> {
        self.call(
            "pull",
            self.c
                .get(format!(
                    "{}/api/sync/pull?since={since}&limit={limit}",
                    self.base
                ))
                .bearer_auth(token),
        )
        .await
    }
}

// ------------------------------------------------------------- shared state

#[derive(Serialize, Deserialize, Default, Clone)]
struct State {
    locations: Vec<String>,
    products: Vec<(String, String)>, // id, barcode
    items: Vec<String>,
}

fn op(entity: &str, kind: &str, data: Value) -> Value {
    json!({"op_id": Uuid::now_v7().to_string(), "entity": entity, "kind": kind, "data": data})
}

fn check_results(resp: &Value, n: usize, allow_rejected: bool) -> Result<usize> {
    let results = resp["results"].as_array().context("no results")?;
    if results.len() != n {
        bail!("expected {n} results, got {}", results.len());
    }
    let mut rejected = 0;
    for r in results {
        if r["status"] == "rejected" {
            rejected += 1;
            if !allow_rejected {
                bail!("unexpected rejection: {r}");
            }
        }
    }
    Ok(rejected)
}

// --------------------------------------------------------------------- seed

async fn seed(a: &Args) -> Result<()> {
    let api = Api::new(&a.str("base", "http://127.0.0.1:18080"), false)?;
    let user = a.str("user", "h0u0");
    let (nloc, nprod, nitem, nadj): (usize, usize, usize, usize) = (
        a.num("locs", 200),
        a.num("products", 3000),
        a.num("items", 10000),
        a.num("adjs", 50000),
    );
    let hhn: usize = a.num("hh", 0);
    let token = api.login(&user).await?;
    let mut rng = StdRng::from_os_rng();
    let mut st = State::default();
    let mut ops: Vec<Value> = Vec::new();
    let t0 = Instant::now();
    let mut total = 0usize;

    macro_rules! flush {
        ($force:expr) => {
            while ops.len() >= 200 || ($force && !ops.is_empty()) {
                let n = ops.len().min(200);
                let batch: Vec<Value> = ops.drain(..n).collect();
                let r = api.push(&token, batch).await?;
                check_results(&r, n, false)?;
                total += n;
            }
        };
    }

    for i in 0..nloc {
        let id = Uuid::now_v7().to_string();
        let parent = if i < 10 || st.locations.is_empty() {
            Value::Null
        } else {
            json!(st.locations[rng.random_range(0..st.locations.len())])
        };
        ops.push(op("location", "upsert", json!({"id": id, "parent_id": parent, "name": format!("Loc {hhn}-{i}"),
            "code": format!("INVLOC:{hhn}{i:05}"), "sort": i, "updated_at": now_ts(), "deleted_at": null})));
        st.locations.push(id);
        flush!(false);
    }
    for i in 0..nprod {
        let id = Uuid::now_v7().to_string();
        let barcode = format!("{hhn}{i:012}");
        ops.push(op("product", "upsert", json!({"id": id, "barcode": barcode, "name": format!("Product {i} tomatoes canned"),
            "brand": format!("Brand {}", i % 97), "default_unit": "pcs", "source": "manual", "updated_at": now_ts(), "deleted_at": null})));
        st.products.push((id, barcode));
        flush!(false);
    }
    for i in 0..nitem {
        let id = Uuid::now_v7().to_string();
        ops.push(op("item", "upsert", json!({"id": id, "product_id": st.products[rng.random_range(0..st.products.len())].0,
            "location_id": st.locations[rng.random_range(0..st.locations.len())], "unit": "pcs",
            "expires_on": if i % 3 == 0 { json!("2027-03-01") } else { Value::Null },
            "note": if i % 5 == 0 { json!("a note") } else { Value::Null }, "updated_at": now_ts(), "deleted_at": null})));
        st.items.push(id);
        flush!(false);
    }
    flush!(true); // items must exist before adjustments
    for _ in 0..nadj {
        ops.push(op(
            "adjustment",
            "create",
            json!({"id": Uuid::now_v7().to_string(),
            "item_id": st.items[rng.random_range(0..st.items.len())],
            "delta": (rng.random_range(-3..=6) as f64) * 0.5, "at": now_ts()}),
        ));
        flush!(false);
    }
    flush!(true);
    println!(
        "seeded household {hhn} as {user}: {} locs, {} products, {} items, {nadj} adjustments; {total} ops in {:.1}s",
        nloc,
        nprod,
        nitem,
        t0.elapsed().as_secs_f64()
    );
    let mut s = api.stats.lock().unwrap();
    if let Some(v) = s.lat.get_mut("push") {
        v.sort_by(|a, b| a.partial_cmp(b).unwrap());
        println!(
            "push batch(200) latency: p50={:.0}ms p95={:.0}ms max={:.0}ms n={}",
            v[v.len() / 2],
            v[v.len() * 95 / 100],
            v[v.len() - 1],
            v.len()
        );
    }
    drop(s);
    std::fs::write(a.str("state", "state/state.json"), serde_json::to_vec(&st)?)?;
    Ok(())
}

/// Create the two extra members of household 0 through the real admin API.
async fn mkusers(a: &Args) -> Result<()> {
    let api = Api::new(&a.str("base", "http://127.0.0.1:18080"), false)?;
    let token = api.login("h0u0").await?;
    for n in 1..3 {
        let name = format!("h0u{n}");
        let r = api
            .c
            .post(format!("{}/api/users", api.base))
            .bearer_auth(&token)
            .json(&json!({"username": name, "password": PASSWORD, "role": "member"}))
            .send()
            .await?;
        println!("create {name}: {}", r.status());
    }
    Ok(())
}

// ------------------------------------------------------------------- pulls

type Rows = HashMap<(usize, String), (i64, u64)>; // (table, id) -> (rev, content hash)

fn absorb(rows: &mut Rows, page: &Value) -> Result<()> {
    for (ti, key) in ["locations", "products", "items", "adjustments"]
        .iter()
        .enumerate()
    {
        for r in page[key].as_array().context("missing table")? {
            let id = r["id"].as_str().context("no id")?.to_string();
            let rev = r["rev"].as_i64().context("no rev")?;
            let mut h = DefaultHasher::new();
            r.to_string().hash(&mut h);
            rows.insert((ti, id), (rev, h.finish()));
        }
    }
    Ok(())
}

/// Pull until has_more is false. Returns (new since, rows seen).
async fn pull_all(
    api: &Api,
    token: &str,
    mut since: i64,
    limit: i64,
    rows: Option<&mut Rows>,
) -> Result<(i64, usize)> {
    let mut count = 0;
    let mut rows = rows;
    loop {
        let page = api.pull(token, since, limit).await?;
        let next = page["next_since"].as_i64().context("next_since")?;
        if next < since {
            bail!("next_since went backwards");
        }
        for k in ["locations", "products", "items", "adjustments"] {
            count += page[k].as_array().map_or(0, |v| v.len());
            for r in page[k].as_array().into_iter().flatten() {
                if r["rev"].as_i64().unwrap_or(i64::MAX) > next
                    || r["rev"].as_i64().unwrap_or(0) <= since
                {
                    bail!("row rev outside (since, next_since]");
                }
            }
        }
        if let Some(rows) = rows.as_deref_mut() {
            absorb(rows, &page)?;
        }
        since = next;
        if !page["has_more"].as_bool().unwrap_or(false) {
            return Ok((since, count));
        }
    }
}

async fn coldpull(a: &Args) -> Result<()> {
    let api = Api::new(
        &a.str("base", "http://127.0.0.1:18080"),
        a.num("gzip", 0) == 1,
    )?;
    let token = api.login(&a.str("user", "h0u0")).await?;
    let rss = maybe_rss(a);
    for limit in [500i64, 1000] {
        for _ in 0..a.num("rounds", 1) {
            api.stats.lock().unwrap().lat.remove("pull");
            let t = Instant::now();
            let (since, count) = pull_all(&api, &token, 0, limit, None).await?;
            println!(
                "cold pull limit={limit}: {count} rows, final rev {since}, total {:.2}s",
                t.elapsed().as_secs_f64()
            );
        }
    }
    api.stats.lock().unwrap().print(Duration::from_secs(1));
    if let Some(r) = rss {
        r.finish("coldpull").await;
    }
    Ok(())
}

// ------------------------------------------------------------------- steady

struct Device {
    token: String,
    since: i64,
    rows: Rows,
}

async fn steady(a: &Args) -> Result<()> {
    let api = Api::new(
        &a.str("base", "http://127.0.0.1:18080"),
        a.num("gzip", 0) == 1,
    )?;
    let ndev: usize = a.num("devices", 20);
    let secs: u64 = a.num("secs", 60);
    let tracked: usize = a.num("tracked", 4);
    let st: State = serde_json::from_slice(&std::fs::read(a.str("state", "state/state.json"))?)?;
    let users = ["h0u0", "h0u1", "h0u2"];
    let mut tokens = Vec::new();
    for u in users {
        tokens.push(api.login(u).await?);
    }
    // Initial cold sync of every device (not part of the steady measurement).
    let t = Instant::now();
    let mut devices = Vec::new();
    for i in 0..ndev {
        let mut rows = Rows::new();
        let (since, _) = pull_all(
            &api,
            &tokens[i % 3],
            0,
            1000,
            if i < tracked { Some(&mut rows) } else { None },
        )
        .await?;
        devices.push(Device {
            token: tokens[i % 3].clone(),
            since,
            rows,
        });
    }
    println!(
        "initial sync of {ndev} devices: {:.1}s",
        t.elapsed().as_secs_f64()
    );
    api.stats.lock().unwrap().lat.clear();
    api.stats.lock().unwrap().errors.clear();
    api.stats.lock().unwrap().bytes.clear();

    let rss = maybe_rss(a);
    let deadline = Instant::now() + Duration::from_secs(secs);
    let ops_sent = Arc::new(AtomicU64::new(0));
    let rejected = Arc::new(AtomicU64::new(0));
    let wall = Instant::now();
    let mut handles = Vec::new();
    for (i, mut dev) in devices.into_iter().enumerate() {
        let (api, st, ops_sent, rejected) =
            (api.clone(), st.clone(), ops_sent.clone(), rejected.clone());
        let track = i < tracked;
        handles.push(tokio::spawn(async move {
            let mut rng = StdRng::from_os_rng();
            let mut st = st;
            while Instant::now() < deadline {
                let n = rng.random_range(1..=20);
                let mut ops = Vec::new();
                for _ in 0..n {
                    ops.push(random_op(&mut rng, &mut st));
                }
                match api.push(&dev.token, ops).await {
                    Ok(r) => {
                        ops_sent.fetch_add(n as u64, Ordering::Relaxed);
                        rejected.fetch_add(
                            check_results(&r, n, true).unwrap_or(0) as u64,
                            Ordering::Relaxed,
                        );
                    }
                    Err(e) => eprintln!("push error: {e}"),
                }
                let rows = if track { Some(&mut dev.rows) } else { None };
                match pull_all(&api, &dev.token, dev.since, 500, rows).await {
                    Ok((s, _)) => dev.since = s,
                    Err(e) => eprintln!("pull error: {e}"),
                }
                tokio::time::sleep(Duration::from_millis(rng.random_range(0..50))).await;
            }
            dev
        }));
    }
    let mut devices = Vec::new();
    for h in handles {
        devices.push(h.await?);
    }
    let wall = wall.elapsed();
    let ops = ops_sent.load(Ordering::Relaxed);
    println!(
        "steady: {ndev} devices, {:.1}s, {ops} ops pushed ({:.1} ops/s), {} rejected (expected: stale refs/dup codes)",
        wall.as_secs_f64(),
        ops as f64 / wall.as_secs_f64(),
        rejected.load(Ordering::Relaxed)
    );
    api.stats.lock().unwrap().print(wall);
    if let Some(r) = rss {
        r.finish("steady").await;
    }

    // Correctness: converge each tracked device, then compare with a fresh full pull.
    let mut bad = 0;
    for (i, dev) in devices.iter_mut().enumerate().take(tracked) {
        let (s, _) = pull_all(&api, &dev.token, dev.since, 500, Some(&mut dev.rows)).await?;
        dev.since = s;
        let mut fresh = Rows::new();
        pull_all(&api, &dev.token, 0, 1000, Some(&mut fresh)).await?;
        let missing = fresh.keys().filter(|k| !dev.rows.contains_key(*k)).count();
        let extra = dev.rows.keys().filter(|k| !fresh.contains_key(*k)).count();
        let differ = fresh
            .iter()
            .filter(|(k, v)| dev.rows.get(*k).is_some_and(|d| d != *v))
            .count();
        println!(
            "device {i}: continuous rows={} fresh rows={} missing={missing} extra={extra} differing={differ}",
            dev.rows.len(),
            fresh.len()
        );
        bad += missing + extra + differ;
    }
    if bad == 0 {
        println!("PULL CONVERGENCE: OK (no skipped or differing rows)");
    } else {
        println!("PULL CONVERGENCE: FAILED ({bad} discrepancies)");
        std::process::exit(2);
    }
    Ok(())
}

fn random_op(rng: &mut StdRng, st: &mut State) -> Value {
    let r = rng.random_range(0..100);
    match r {
        0..=44 => op(
            "adjustment",
            "create",
            json!({"id": Uuid::now_v7().to_string(),
            "item_id": st.items.choose(rng).unwrap(), "delta": (rng.random_range(-4..=6) as f64) * 0.25, "at": now_ts()}),
        ),
        45..=79 => {
            // upsert: mostly existing items (edit), sometimes a new one
            let new = rng.random_range(0..5) == 0;
            let id = if new {
                Uuid::now_v7().to_string()
            } else {
                st.items.choose(rng).unwrap().clone()
            };
            if new {
                st.items.push(id.clone());
            }
            op(
                "item",
                "upsert",
                json!({"id": id, "product_id": st.products.choose(rng).unwrap().0,
                "location_id": st.locations.choose(rng).unwrap(), "unit": "pcs", "expires_on": "2027-06-01",
                "note": "edited under load", "updated_at": now_ts(), "deleted_at": null}),
            )
        }
        80..=86 => {
            let new = rng.random_range(0..3) == 0;
            let id = if new {
                Uuid::now_v7().to_string()
            } else {
                st.locations.choose(rng).unwrap().clone()
            };
            if new {
                st.locations.push(id.clone());
            }
            op(
                "location",
                "upsert",
                json!({"id": id, "parent_id": null, "name": format!("Loc edit {}", rng.random_range(0..1000)),
                "code": null, "sort": rng.random_range(0..50), "updated_at": now_ts(), "deleted_at": null}),
            )
        }
        87..=93 => {
            let new = rng.random_range(0..3) == 0;
            let (id, bc) = if new {
                let id = Uuid::now_v7().to_string();
                let bc = format!("L{}", &id[24..]);
                st.products.push((id.clone(), bc.clone()));
                (id, bc)
            } else {
                st.products.choose(rng).unwrap().clone()
            };
            op(
                "product",
                "upsert",
                json!({"id": id, "barcode": bc, "name": format!("Product edit {}", rng.random_range(0..1000)),
                "brand": "LoadBrand", "default_unit": "pcs", "source": "manual", "updated_at": now_ts(), "deleted_at": null}),
            )
        }
        _ => op(
            "item",
            "delete",
            json!({"id": st.items.choose(rng).unwrap(), "updated_at": now_ts()}),
        ),
    }
}

// -------------------------------------------------------------------- login

async fn login_burst(a: &Args) -> Result<()> {
    let api = Api::new(&a.str("base", "http://127.0.0.1:18080"), false)?;
    let n: usize = a.num("n", 20);
    let rounds: usize = a.num("rounds", 3);
    let rss = maybe_rss(a);
    // Probe /healthz every 10 ms: it shows whether the async runtime stalls.
    let stop = Arc::new(AtomicBool::new(false));
    let probe_lat: Arc<Mutex<Vec<f64>>> = Arc::default();
    let (p_api, p_stop, p_lat) = (api.clone(), stop.clone(), probe_lat.clone());
    let probe = tokio::spawn(async move {
        while !p_stop.load(Ordering::Relaxed) {
            let t = Instant::now();
            let _ = p_api
                .c
                .get(format!("{}/healthz", p_api.base))
                .send()
                .await
                .and_then(|r| r.error_for_status());
            p_lat
                .lock()
                .unwrap()
                .push(t.elapsed().as_secs_f64() * 1000.0);
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    });
    let wall = Instant::now();
    for _ in 0..rounds {
        let mut hs = Vec::new();
        for i in 0..n {
            let api = api.clone();
            let user = format!("h{}u{}", (i / 3) % 5, i % 3);
            hs.push(tokio::spawn(async move { api.login(&user).await }));
        }
        for h in hs {
            h.await??;
        }
        tokio::time::sleep(Duration::from_millis(500)).await;
    }
    let wall = wall.elapsed();
    stop.store(true, Ordering::Relaxed);
    let _ = probe.await;
    println!("login burst: {n} concurrent x {rounds} rounds");
    api.stats.lock().unwrap().print(wall);
    let mut v = probe_lat.lock().unwrap().clone();
    v.sort_by(|a, b| a.partial_cmp(b).unwrap());
    println!(
        "healthz probe during bursts: n={} p50={:.1}ms p99={:.1}ms max={:.1}ms",
        v.len(),
        v[v.len() / 2],
        v[v.len() * 99 / 100],
        v[v.len() - 1]
    );
    if let Some(r) = rss {
        r.finish("login").await;
    }
    Ok(())
}

// ------------------------------------------------------------------- lookup

async fn lookup(a: &Args) -> Result<()> {
    let api = Api::new(&a.str("base", "http://127.0.0.1:18080"), false)?;
    let st: State = serde_json::from_slice(&std::fs::read(a.str("state", "state/state.json"))?)?;
    let token = api.login("h0u0").await?;
    api.stats.lock().unwrap().lat.clear();
    let secs: u64 = a.num("secs", 10);
    let conc: usize = a.num("conc", 20);
    let rss = maybe_rss(a);
    let deadline = Instant::now() + Duration::from_secs(secs);
    let wall = Instant::now();
    let mut hs = Vec::new();
    for _ in 0..conc {
        let (api, st, token) = (api.clone(), st.clone(), token.clone());
        hs.push(tokio::spawn(async move {
            let mut rng = StdRng::from_os_rng();
            while Instant::now() < deadline {
                let (_, bc) = st.products.choose(&mut rng).unwrap();
                match api
                    .call(
                        "lookup",
                        api.c
                            .get(format!("{}/api/products/lookup/{bc}", api.base))
                            .bearer_auth(&token),
                    )
                    .await
                {
                    Ok(v) if v["found"] == true => {}
                    Ok(v) => eprintln!("lookup miss: {v}"),
                    Err(e) => eprintln!("{e}"),
                }
            }
        }));
    }
    for h in hs {
        h.await?;
    }
    println!("lookup (household hits), {conc} concurrent, {secs}s");
    api.stats.lock().unwrap().print(wall.elapsed());
    if let Some(r) = rss {
        r.finish("lookup").await;
    }
    Ok(())
}

#[tokio::main]
async fn main() -> Result<()> {
    let a = Args::parse()?;
    match a.cmd.as_str() {
        "seed" => seed(&a).await,
        "mkusers" => mkusers(&a).await,
        "steady" => steady(&a).await,
        "coldpull" => coldpull(&a).await,
        "login" => login_burst(&a).await,
        "lookup" => lookup(&a).await,
        other => bail!("unknown command {other}"),
    }
}
