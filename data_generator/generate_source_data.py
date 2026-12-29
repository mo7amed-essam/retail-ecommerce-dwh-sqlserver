#!/usr/bin/env python3
"""
Retail & E-commerce source data generator
=========================================
Produces 12 quarterly CSV batches (2023Q1 ... 2025Q4) that behave like extracts
from operational systems, *including deliberately planted problems*:

  * Data-quality defects for every DQ dimension (completeness, validity,
    uniqueness, consistency, accuracy) + reconciliation breaks.
  * Late-arriving dimensions (orders reference customers/products that arrive
    in a later batch) and late-arriving dimension *versions* (SCD2 changes whose
    effective date lies in a previous quarter).
  * Late-arriving facts (orders / order lines delivered one or two batches late),
    corrections of already delivered lines and re-delivered headers.
  * Dependency problems (orphan lines, orphan events, rows pointing to a store
    or product that does not exist yet) and defects that need a source fix.

A ground-truth file (source_data/_ground_truth/planted_issues.csv) records every
planted issue (batch, file, row position, expected rule), so the DQ framework can
be audited for detection rate after the pipeline has run.

Usage:  python generate_source_data.py [--out ../source_data] [--storm 2024Q3]
Deterministic (seed 42): the same command always produces the same files.
"""
import argparse
import copy
import csv
import os
from bisect import bisect_right
from collections import defaultdict
from datetime import date, datetime, time, timedelta
import random

SEED = 42
RNG = random.Random(SEED)

QUARTERS = [(y, q) for y in (2023, 2024, 2025) for q in (1, 2, 3, 4)]
QCODES = [f"{y}Q{q}" for y, q in QUARTERS]
NB = len(QUARTERS)


def qstart(i):
    y, q = QUARTERS[i]
    return date(y, 3 * q - 2, 1)


def qend(i):
    y, q = QUARTERS[i]
    m = 3 * q
    nxt = date(y + (1 if m == 12 else 0), 1 if m == 12 else m + 1, 1)
    return nxt - timedelta(days=1)


def qidx(d):
    return (d.year - 2023) * 4 + (d.month - 1) // 3


def iso(d):
    return d.strftime("%Y-%m-%d")


def ts(dt):
    return dt.strftime("%Y-%m-%d %H:%M:%S")


# ----------------------------------------------------------------------------
# Reference data
# ----------------------------------------------------------------------------
FILES = {
    "customers": ["customer_id", "first_name", "last_name", "email", "phone", "gender", "birth_date",
                  "signup_date", "city", "country", "segment", "loyalty_tier", "effective_date", "src_rec_id"],
    "products": ["product_id", "sku", "product_name", "category", "subcategory", "brand", "unit_cost",
                 "list_price", "status", "effective_date", "src_rec_id"],
    "stores": ["store_id", "store_name", "store_type", "city", "country", "region", "open_date", "manager", "src_rec_id"],
    "promotions": ["promotion_id", "promotion_name", "promo_type", "discount_pct", "start_date", "end_date", "src_rec_id"],
    "promotion_coverage": ["promotion_id", "product_id", "store_id", "coverage_start", "coverage_end", "src_rec_id"],
    "orders": ["order_id", "customer_id", "store_id", "channel", "payment_method", "promotion_id", "order_date", "src_rec_id"],
    "order_lines": ["order_id", "line_no", "product_id", "quantity", "unit_price", "discount_amount", "src_rec_id"],
    "order_events": ["order_id", "event_type", "event_ts", "src_rec_id"],
}

GEO = [("New York", "United States"), ("Chicago", "United States"), ("Los Angeles", "United States"),
       ("Houston", "United States"), ("Seattle", "United States"), ("Toronto", "Canada"),
       ("Vancouver", "Canada"), ("London", "United Kingdom"), ("Manchester", "United Kingdom"),
       ("Berlin", "Germany"), ("Munich", "Germany"), ("Paris", "France"), ("Lyon", "France"),
       ("Madrid", "Spain"), ("Rome", "Italy")]
EU = {"United Kingdom", "Germany", "France", "Spain", "Italy"}

CATS = {
    "Electronics": ["Phones", "Laptops", "Audio", "Accessories"],
    "Home & Kitchen": ["Cookware", "Appliances", "Furniture", "Decor"],
    "Fashion": ["Men", "Women", "Footwear", "Accessories"],
    "Beauty": ["Skincare", "Makeup", "Haircare"],
    "Sports": ["Fitness", "Outdoor", "Team Sports"],
    "Grocery": ["Snacks", "Beverages", "Pantry"],
}
BRANDS = {
    "Electronics": ["Voltix", "Nexa", "Sonaro", "Pixelon"],
    "Home & Kitchen": ["Hearthly", "Casalux", "Brewmate", "Nordhome"],
    "Fashion": ["Urbane", "Loomtree", "Stridex", "Velora"],
    "Beauty": ["Glowra", "Pureleaf", "Auric", "Silkade"],
    "Sports": ["Peakon", "Fitora", "Trailix", "Gamefit"],
    "Grocery": ["Farmwell", "Goodbite", "Sipsy", "Pantrio"],
}
PRICE_RANGE = {"Electronics": (25, 1400), "Home & Kitchen": (12, 650), "Fashion": (15, 220),
               "Beauty": (6, 95), "Sports": (10, 420), "Grocery": (2, 30)}

FIRST = ["Liam", "Olivia", "Noah", "Emma", "Oliver", "Ava", "Elijah", "Sophia", "Lucas", "Mia", "Mason", "Amelia",
         "Ethan", "Harper", "Logan", "Evelyn", "Jack", "Ella", "Leo", "Grace", "Omar", "Layla", "Karim", "Nour",
         "Hugo", "Chloe", "Felix", "Nina", "Marco", "Giulia", "Pablo", "Lucia", "Jonas", "Hanna", "Yara", "Adam"]
LAST = ["Smith", "Johnson", "Brown", "Taylor", "Wilson", "Davies", "Evans", "Thomas", "Roberts", "Walker", "Muller",
        "Schmidt", "Dubois", "Martin", "Garcia", "Lopez", "Rossi", "Bianchi", "Hassan", "Ali", "Nguyen", "Kim",
        "Clark", "Lewis", "Young", "Hall", "Allen", "King", "Wright", "Scott", "Green", "Baker", "Adams", "Nelson"]
MANAGERS = ["A. Carter", "B. Okafor", "C. Lindqvist", "D. Moreau", "E. Fischer", "F. Rahman", "G. Alvarez", "H. Tanaka"]

CHANNELS = ["In-Store", "Web", "Mobile App", "Marketplace"]
CHANNEL_W = [40, 35, 15, 10]


# ----------------------------------------------------------------------------
# Row / batch plumbing
# ----------------------------------------------------------------------------
_row_counter = [0]


KEYFN = {
    "customers": lambda r: f"CUS|{r['customer_id']}|{r['effective_date']}",
    "products": lambda r: f"PRD|{r['product_id']}|{r['effective_date']}",
    "stores": lambda r: f"STR|{r['store_id']}|{r['store_type']}|{r['region']}|{r['manager']}",
    "promotions": lambda r: f"PRM|{r['promotion_id']}",
    "promotion_coverage": lambda r: f"PCV|{r['promotion_id']}|{r['product_id']}|{r['store_id']}",
    "orders": lambda r: f"ORD|{r['order_id']}",
    "order_lines": lambda r: f"LIN|{r['order_id']}|{r['line_no']}",
    "order_events": lambda r: f"EVT|{r['order_id']}|{r['event_type']}",
}


def mk(entity, **vals):
    """Create a source row. src_rec_id is the *source system's* stable record id: it is assigned from the
    clean values at creation time and survives later corruption / re-sends (like a CDC key in real extracts)."""
    _row_counter[0] += 1
    row = {c: "" for c in FILES[entity]}
    row.update({k: ("" if v is None else str(v)) for k, v in vals.items()})
    row["src_rec_id"] = KEYFN[entity](row)
    row["_id"] = _row_counter[0]
    return row


class Batch:
    def __init__(self, idx):
        self.idx = idx
        self.rows = {k: [] for k in FILES}
        self.manifest = {}


BATCHES = [Batch(i) for i in range(NB)]
PLANTED = []


def emit(entity, arrival_idx, row):
    if 0 <= arrival_idx < NB:
        BATCHES[arrival_idx].rows[entity].append(row)
        return True
    return False


def plant(bi, entity, row, rule, desc, resolution):
    PLANTED.append(dict(batch_idx=bi, entity=entity, row_id=row["_id"], rule=rule, desc=desc, resolution=resolution))


def cnt(n, rate):
    x = n * rate
    k = int(x)
    return k + (1 if RNG.random() < (x - k) else 0)


def pick(rows, n):
    cand = [r for r in rows if not r.get("_no_touch") and not r.get("_touched")]
    n = min(n, len(cand))
    chosen = RNG.sample(cand, n)
    for r in chosen:
        r["_touched"] = True
    return chosen


def resend_clean(bi, entity, clean):
    if bi + 1 < NB:
        r = copy.copy(clean)
        _row_counter[0] += 1
        r["_id"] = _row_counter[0]
        r["_no_touch"] = True
        r["_touched"] = True
        emit(entity, bi + 1, r)


# ----------------------------------------------------------------------------
# Master data: stores
# ----------------------------------------------------------------------------
STORES = [
    ("S001", "New York Flagship", "Physical", "New York", "United States", "North America", "2015-03-01"),
    ("S002", "Chicago Central", "Physical", "Chicago", "United States", "North America", "2016-06-15"),
    ("S003", "Los Angeles Mall", "Physical", "Los Angeles", "United States", "North America", "2017-09-01"),
    ("S004", "Toronto Downtown", "Physical", "Toronto", "Canada", "North America", "2018-04-12"),
    ("S005", "London Oxford St", "Physical", "London", "United Kingdom", "Europe", "2016-11-20"),
    ("S006", "Manchester Arndale", "Physical", "Manchester", "United Kingdom", "Europe", "2019-02-14"),
    ("S007", "Berlin Mitte", "Physical", "Berlin", "Germany", "Europe", "2017-05-05"),
    ("S008", "Paris Opera", "Physical", "Paris", "France", "Europe", "2018-10-10"),
    ("S009", "Web Store US", "Online", "New York", "United States", "Digital", "2014-01-01"),
    ("S010", "Web Store EU", "Online", "Berlin", "Germany", "Digital", "2016-01-01"),
    ("S011", "Mobile App Store", "Online", "New York", "United States", "Digital", "2019-06-01"),
]
NEW_STORE = ("S012", "Munich Marienplatz", "Physical", "Munich", "Germany", "Europe", "2024-04-15")
STORE_OPEN = {s[0]: date.fromisoformat(s[6]) for s in STORES}
STORE_OPEN["S012"] = date(2024, 4, 15)
STORE_TYPE = {s[0]: s[2] for s in STORES}
STORE_TYPE["S012"] = "Physical"
STORE_CLEAN = {s[0]: s for s in STORES}
STORE_CLEAN["S012"] = NEW_STORE


def build_stores():
    for s in STORES:
        emit("stores", 0, mk("stores", store_id=s[0], store_name=s[1], store_type=s[2], city=s[3], country=s[4],
                             region=s[5], open_date=s[6], manager=RNG.choice(MANAGERS)))
    emit("stores", 5, mk("stores", store_id=NEW_STORE[0], store_name=NEW_STORE[1], store_type=NEW_STORE[2],
                         city=NEW_STORE[3], country=NEW_STORE[4], region=NEW_STORE[5], open_date=NEW_STORE[6],
                         manager="I. Weber"))
    # SCD1 changes: London & Manchester are re-assigned from 'Europe' to the new 'UK' region (2024Q3),
    # and a manager change in 2025Q1.
    for sid in ("S005", "S006"):
        s = STORE_CLEAN[sid]
        emit("stores", 6, mk("stores", store_id=sid, store_name=s[1], store_type=s[2], city=s[3], country=s[4],
                             region="UK", open_date=s[6], manager="J. Whitfield"))
    s = STORE_CLEAN["S002"]
    emit("stores", 8, mk("stores", store_id="S002", store_name=s[1], store_type=s[2], city=s[3], country=s[4],
                         region=s[5], open_date=s[6], manager="K. Brandt"))


# ----------------------------------------------------------------------------
# Master data: products (SCD2: category/subcategory/brand ; SCD1: name/price/status)
# ----------------------------------------------------------------------------
class Product:
    pass


PRODUCTS = []


def build_products():
    pairs = [(c, s) for c, subs in CATS.items() for s in subs]
    n_total = 150
    for n in range(1, n_total + 1):
        p = Product()
        p.id = f"P{n:05d}"
        p.sku = f"SKU-{n:05d}"
        cat, sub = pairs[(n * 7 + RNG.randrange(3)) % len(pairs)]
        p.cat, p.sub, p.brand = cat, sub, RNG.choice(BRANDS[cat])
        lo, hi = PRICE_RANGE[cat]
        price = round(lo + (hi - lo) * (RNG.random() ** 2.2), 2)
        p.name = f"{p.brand} {sub} {n:03d}"
        p.cost = round(price * RNG.uniform(0.45, 0.72), 2)
        p.price = price
        p.status = "Active"
        p.pop = RNG.lognormvariate(0, 0.8)
        if n <= 100:
            p.launch_i, p.launch = 0, date(2023, 1, 1)
        else:
            p.launch_i = 1 + (n - 101) % 11
            p.launch = qstart(p.launch_i) + timedelta(days=RNG.randrange(5, 80))
        p.price_hist = [(p.launch, p.price)]
        p.discontinued = None
        p.late = False
        p.versions = []
        PRODUCTS.append(p)

    def rec(p, eff):
        return dict(product_id=p.id, sku=p.sku, product_name=p.name, category=p.cat, subcategory=p.sub,
                    brand=p.brand, unit_cost=f"{p.cost:.2f}", list_price=f"{p.price:.2f}", status=p.status,
                    effective_date=iso(eff))

    # launches (+ late-arriving products: the record shows up one batch after the first orders)
    for p in PRODUCTS:
        arr = p.launch_i
        if p.launch_i >= 1 and p.launch_i < NB - 1 and RNG.random() < 0.18:
            p.late, arr = True, p.launch_i + 1
        emit("products", arr, mk("products", **rec(p, p.launch)))

    # lifecycle changes
    for i in range(1, NB):
        act = [p for p in PRODUCTS if p.launch_i < i and p.status == "Active"]
        for p in RNG.sample(act, max(1, int(len(act) * 0.04))):     # SCD2 re-classification
            cat = RNG.choice(list(CATS))
            sub = RNG.choice(CATS[cat])
            p.cat, p.sub, p.brand = cat, sub, RNG.choice(BRANDS[cat])
            eff = qstart(i) + timedelta(days=RNG.randrange(0, 80))
            emit("products", i, mk("products", **rec(p, eff)))
        for p in RNG.sample(act, max(1, int(len(act) * 0.08))):     # SCD1 price change
            p.price = round(p.price * RNG.uniform(0.90, 1.12), 2)
            p.cost = round(min(p.cost, p.price * 0.9), 2)
            eff = qstart(i) + timedelta(days=RNG.randrange(0, 80))
            p.price_hist.append((eff, p.price))
            emit("products", i, mk("products", **rec(p, eff)))
        for p in RNG.sample(act, max(1, int(len(act) * 0.02))):     # SCD1 name correction
            p.name = p.name + " v2"
            eff = qstart(i) + timedelta(days=RNG.randrange(0, 80))
            emit("products", i, mk("products", **rec(p, eff)))
        for p in RNG.sample(act, 1):                                # discontinue
            p.status, p.discontinued = "Discontinued", qstart(i) + timedelta(days=RNG.randrange(10, 80))
            emit("products", i, mk("products", **rec(p, p.discontinued)))
    for p in PRODUCTS:
        p.price_hist.sort()


def price_at(p, d):
    pr = p.price_hist[0][1]
    for eff, v in p.price_hist:
        if eff <= d:
            pr = v
    return pr


# ----------------------------------------------------------------------------
# Master data: customers (SCD2: city/country/segment/tier ; SCD1: email/phone/name)
# ----------------------------------------------------------------------------
class Customer:
    pass


CUSTOMERS = []


def build_customers():
    cid = 0
    tiers = ["Bronze", "Silver", "Gold", "Platinum"]

    def rec(c, eff):
        return dict(customer_id=c.id, first_name=c.first, last_name=c.last, email=c.email, phone=c.phone,
                    gender=c.gender, birth_date=iso(c.birth), signup_date=iso(c.signup), city=c.city,
                    country=c.country, segment=c.segment, loyalty_tier=c.tier, effective_date=iso(eff))

    for i in range(NB):
        n_new = 700 if i == 0 else 260 + 12 * i
        for _ in range(n_new):
            cid += 1
            c = Customer()
            c.id = f"C{cid:06d}"
            c.first, c.last = RNG.choice(FIRST), RNG.choice(LAST)
            c.email = f"{c.first}.{c.last}{cid}@example.com".lower()
            c.phone = f"+1-555-{RNG.randrange(1000, 9999)}-{RNG.randrange(100, 999)}"
            c.gender = RNG.choices(["M", "F", "U"], [47, 47, 6])[0]
            c.birth = date(1950, 1, 1) + timedelta(days=RNG.randrange(0, 55 * 365))
            c.signup = qstart(i) + timedelta(days=RNG.randrange(0, (qend(i) - qstart(i)).days + 1))
            c.city, c.country = RNG.choice(GEO)
            c.segment = RNG.choices(["Consumer", "Small Business", "Corporate"], [80, 12, 8])[0]
            c.tier = RNG.choices(tiers, [80, 14, 5, 1])[0]
            c.late = (i < NB - 1) and RNG.random() < 0.03
            c.arrival = i + 1 if c.late else i
            c.last_change_i = i
            CUSTOMERS.append(c)
            emit("customers", c.arrival, mk("customers", **rec(c, c.signup)))
        # changes for existing customers
        old = [c for c in CUSTOMERS if qidx(c.signup) < i and not c.late]
        if not old:
            continue
        for c in RNG.sample(old, int(len(old) * 0.05)):            # SCD2 changes (arrive on time)
            kind = RNG.choice(["move", "tier", "segment"])
            if kind == "move":
                c.city, c.country = RNG.choice(GEO)
            elif kind == "tier" and c.tier != "Platinum":
                c.tier = tiers[tiers.index(c.tier) + 1]
            else:
                c.segment = RNG.choice(["Consumer", "Small Business", "Corporate"])
            eff = qstart(i) + timedelta(days=RNG.randrange(0, 85))
            c.last_change_i = i
            emit("customers", i, mk("customers", **rec(c, eff)))
        for c in RNG.sample(old, int(len(old) * 0.025)):           # SCD1 changes (email / phone)
            c.email = f"{c.first}.{c.last}{c.id[1:]}.{i}@example.com".lower()
            c.phone = f"+1-555-{RNG.randrange(1000, 9999)}-{RNG.randrange(100, 999)}"
            eff = qstart(i) + timedelta(days=RNG.randrange(0, 85))
            emit("customers", i, mk("customers", **rec(c, eff)))
        # LATE-ARRIVING DIMENSION VERSIONS: effective date lies in the previous quarter, delivered now
        cand = [c for c in old if c.last_change_i < i - 1 and qidx(c.signup) < i - 1]
        for c in RNG.sample(cand, min(len(cand), 6)):
            c.tier = tiers[min(3, tiers.index(c.tier) + 1)]
            eff = qstart(i - 1) + timedelta(days=RNG.randrange(5, 80))
            c.last_change_i = i - 1
            emit("customers", i, mk("customers", **rec(c, eff)))


# ----------------------------------------------------------------------------
# Promotions
# ----------------------------------------------------------------------------
class Promo:
    pass


PROMOS = []


def build_promotions():
    n = 0
    types = ["Seasonal", "Clearance", "Loyalty", "Flash"]
    for i in range(NB):
        for _ in range(3):
            n += 1
            p = Promo()
            p.id = f"PR{n:04d}"
            p.type = RNG.choice(types)
            p.pct = RNG.choice([10, 15, 20, 25, 30])
            p.start = qstart(i) + timedelta(days=RNG.randrange(0, 70))
            p.end = p.start + timedelta(days=RNG.randrange(14, 31))
            p.name = f"{p.type} {p.pct}% Off {p.start.strftime('%b %Y')} #{n}"
            p.i = i
            pool = [x for x in PRODUCTS if x.launch <= p.start and x.status == "Active"]
            p.products = set(x.id for x in RNG.sample(pool, min(len(pool), RNG.randrange(6, 11))))
            stores = [s for s in STORE_TYPE if STORE_OPEN[s] <= p.start]
            p.stores = set(RNG.sample(stores, RNG.randrange(3, 5)))
            PROMOS.append(p)
            emit("promotions", i, mk("promotions", promotion_id=p.id, promotion_name=p.name, promo_type=p.type,
                                     discount_pct=p.pct, start_date=iso(p.start), end_date=iso(p.end)))
            for pid in sorted(p.products):
                for sid in sorted(p.stores):
                    emit("promotion_coverage", i, mk("promotion_coverage", promotion_id=p.id, product_id=pid,
                                                     store_id=sid, coverage_start=iso(p.start),
                                                     coverage_end=iso(p.end)))


# ----------------------------------------------------------------------------
# Orders, lines, events
# ----------------------------------------------------------------------------
ORDERS = {}          # order_id -> order dict
ORDER_SEQ = [0]
BASE_ORDERS = 1000


def gen_orders(i):
    n = int(BASE_ORDERS * (1.04 ** i) * (1.25 if QUARTERS[i][1] == 4 else 1.0))
    start, end = qstart(i), qend(i)
    days = (end - start).days + 1
    custs = sorted([c for c in CUSTOMERS if c.signup <= end], key=lambda c: c.signup)
    signups = [c.signup for c in custs]
    force_c = [c for c in custs if qidx(c.signup) == i and c.late]
    force_p = [p for p in PRODUCTS if p.launch_i == i and p.late]
    promos = [p for p in PROMOS if p.start <= end and p.end >= start]
    raw = []
    for k in range(n):
        d = start + timedelta(days=RNG.randrange(days))
        raw.append(d)
    raw.sort()
    force_c_i = list(force_c)
    force_p_i = list(force_p)
    for d in raw:
        ch = RNG.choices(CHANNELS, CHANNEL_W)[0]
        k = bisect_right(signups, d)
        cust = None
        if k > 0:
            cust = custs[int(k * (RNG.random() ** 1.6))]
        if force_c_i:
            cust = force_c_i.pop()
            if cust.signup > d:
                d = cust.signup
        if ch == "In-Store" and RNG.random() < 0.25 and not (cust and cust.late):
            cust = None
        if ch == "In-Store":
            physical = [s for s in STORE_TYPE if STORE_TYPE[s] == "Physical" and STORE_OPEN[s] <= d]
            store = RNG.choice(physical)
        elif ch == "Mobile App":
            store = "S011"
        else:
            store = "S010" if (cust and cust.country in EU) else "S009"
            if ch == "Marketplace" and RNG.random() < 0.3:
                store = "S009" if store == "S010" else "S010"
        pay = RNG.choices(["Credit Card", "Debit Card", "PayPal", "Cash", "Gift Card", "Bank Transfer"],
                          [45, 25, 15, 5, 5, 5])[0]
        if ch == "In-Store" and pay in ("PayPal", "Bank Transfer"):
            pay = "Debit Card"
        if ch != "In-Store" and pay == "Cash":
            pay = "Credit Card"
        # lines
        elig = [p for p in PRODUCTS if p.launch <= d and (p.discontinued is None or p.discontinued > d)]
        weights = [p.pop for p in elig]
        nl = RNG.choices([1, 2, 3, 4, 5], [35, 30, 20, 10, 5])[0]
        chosen = []
        for _ in range(nl * 3):
            p = RNG.choices(elig, weights)[0]
            if p not in chosen:
                chosen.append(p)
            if len(chosen) == nl:
                break
        if force_p_i:
            fp = force_p_i.pop()
            if fp.launch <= d and fp not in chosen:
                chosen[0] = fp
            else:
                force_p_i.append(fp)
        lines = []
        for ln, p in enumerate(chosen, 1):
            q = RNG.choices([1, 2, 3, 4], [60, 25, 10, 5])[0]
            lines.append(dict(line_no=ln, product=p, qty=q, price=price_at(p, d), disc=0.0))
        promo = None
        qual = [x for x in promos if x.start <= d <= x.end and store in x.stores
                and any(l["product"].id in x.products for l in lines)]
        if qual and RNG.random() < 0.6:
            promo = qual[0]
            for l in lines:
                if l["product"].id in promo.products:
                    l["disc"] = round(l["qty"] * l["price"] * promo.pct / 100.0, 2)
        ORDER_SEQ[0] += 1
        oid = f"O{ORDER_SEQ[0]:08d}"
        o = dict(id=oid, date=d, cust=cust, store=store, channel=ch, pay=pay, promo=promo, lines=lines, i=i,
                 header_arr=i, lines_arr=i, mode="normal")
        r = RNG.random()
        if i < NB - 1:
            if r < 0.03:
                o["mode"] = "late_order"
                o["header_arr"] = o["lines_arr"] = i + (2 if (i < NB - 2 and RNG.random() < 0.25) else 1)
            elif r < 0.04:
                o["mode"] = "orphan_lines"          # lines delivered now, header one batch later
                o["header_arr"] = i + 1
            elif r < 0.05:
                o["mode"] = "late_lines"            # header now, lines one batch later
                o["lines_arr"] = i + 1
        ORDERS[oid] = o
        make_rows_for_order(o)


def make_rows_for_order(o):
    d = o["date"]
    hrow = mk("orders", order_id=o["id"], customer_id=o["cust"].id if o["cust"] else "", store_id=o["store"],
              channel=o["channel"], payment_method=o["pay"], promotion_id=o["promo"].id if o["promo"] else "",
              order_date=iso(d))
    o["hrow"] = hrow
    emit("orders", o["header_arr"], hrow)
    o["lrows"] = []
    for l in o["lines"]:
        lr = mk("order_lines", order_id=o["id"], line_no=l["line_no"], product_id=l["product"].id,
                quantity=l["qty"], unit_price=f"{l['price']:.2f}", discount_amount=f"{l['disc']:.2f}")
        o["lrows"].append(lr)
        emit("order_lines", o["lines_arr"], lr)
        if o["mode"] == "orphan_lines":
            plant(o["i"], "order_lines", lr, "LIN_REF_01", "line delivered before its order header", "RETRY_AUTO")
    if o["mode"] == "late_lines":
        plant(o["i"], "orders", hrow, "ORD_COM_04", "order header delivered without lines (lines follow next batch)",
              "LINES_NEXT_BATCH")
    # events
    t0 = datetime.combine(d, time(0)) + timedelta(minutes=RNG.randrange(360, 1380))
    ev = [("PLACED", t0)]
    if RNG.random() < 0.03:
        if RNG.random() < 0.5:
            ev.append(("PAID", t0 + timedelta(minutes=RNG.randrange(1, 30))))
        ev.append(("CANCELLED", t0 + timedelta(hours=RNG.randrange(1, 30))))
    else:
        paid = t0 + timedelta(minutes=RNG.randrange(1, 30))
        ev.append(("PAID", paid))
        if o["channel"] == "In-Store":
            deliv = paid + timedelta(minutes=2)
        else:
            shipped = paid + timedelta(hours=RNG.randrange(8, 60))
            ev.append(("SHIPPED", shipped))
            deliv = shipped + timedelta(hours=RNG.randrange(24, 144))
        ev.append(("DELIVERED", deliv))
        if RNG.random() < (0.03 if o["channel"] == "In-Store" else 0.06):
            ev.append(("RETURNED", deliv + timedelta(days=RNG.randrange(5, 26), hours=RNG.randrange(0, 12))))
    o["erows"] = []
    for et, t in ev:
        eb = qidx(t.date())
        if eb >= NB:
            continue
        er = mk("order_events", order_id=o["id"], event_type=et, event_ts=ts(t))
        er["_ts"] = t
        o["erows"].append(er)
        emit("order_events", eb, er)
        if eb < o["header_arr"]:
            plant(eb, "order_events", er, "EVT_REF_01", "event delivered before its order header", "RETRY_AUTO")


# ----------------------------------------------------------------------------
# Corrections / re-deliveries (valid data, exercised by MERGE logic)
# ----------------------------------------------------------------------------
def gen_corrections(i):
    """Called while batch i is final-ish: schedules corrections for batch i+1."""
    if i + 1 >= NB:
        return
    lines = [r for r in BATCHES[i].rows["order_lines"] if not r.get("_no_touch") and not r.get("_touched")]
    for r in RNG.sample(lines, cnt(len(lines), 0.007)):
        c = copy.copy(r)
        _row_counter[0] += 1
        c["_id"] = _row_counter[0]
        c["_no_touch"] = c["_touched"] = True
        if RNG.random() < 0.5:
            c["quantity"] = str(int(c["quantity"]) + 1)
        else:
            c["unit_price"] = f"{float(c['unit_price']) * 1.1:.2f}"
        c["_correction"] = True
        emit("order_lines", i + 1, c)
    hdrs = [r for r in BATCHES[i].rows["orders"] if not r.get("_no_touch") and not r.get("_touched")]
    for r in RNG.sample(hdrs, cnt(len(hdrs), 0.004)):
        c = copy.copy(r)
        _row_counter[0] += 1
        c["_id"] = _row_counter[0]
        c["_no_touch"] = c["_touched"] = True
        emit("orders", i + 1, c)
        plant(i + 1, "orders", c, "ORD_UNQ_02", "header re-delivered (already in DWH)", "IGNORED_IDEMPOTENT")


# ----------------------------------------------------------------------------
# Defect injection
# ----------------------------------------------------------------------------
def insert_later(rows, src_row, copy_row):
    pos = rows.index(src_row)
    rows.insert(RNG.randrange(pos + 1, len(rows) + 1), copy_row)


def inject_customers(b):
    rows = b.rows["customers"]
    bi = b.idx

    def mod(n_rate, rule, desc, fn, resolution="FIXED_NEXT", minimum=0):
        for r in pick(rows, max(minimum, cnt(len(rows), n_rate))):
            clean = copy.copy(r)
            fn(r)
            plant(bi, "customers", r, rule, desc, resolution)
            if resolution == "FIXED_NEXT":
                resend_clean(bi, "customers", clean)

    mod(0.006, "CUS_COM_01", "customer_id blank", lambda r: r.update(customer_id=""), "NEVER_FIXED")
    mod(0.010, "CUS_VAL_01", "malformed customer_id",
        lambda r: r.update(customer_id=RNG.choice(["CUST-" + r["customer_id"][1:], "C" + r["customer_id"][2:], "C0" + r["customer_id"][1:]])))
    mod(0.012, "CUS_VAL_02", "invalid e-mail address",
        lambda r: r.update(email=RNG.choice([r["email"].replace("@", "@@"), r["email"].replace("@", ""), "john doe@mail.com"])))
    mod(0.008, "CUS_VAL_03", "gender outside domain", lambda r: r.update(gender=RNG.choice(["Male", "X", "female"])))
    mod(0.010, "CUS_VAL_04", "birth_date not ISO / impossible date",
        lambda r: r.update(birth_date=RNG.choice(["15/03/1990", "1990-13-45", "03-15-1990", "1990-02-30"])))
    mod(0.008, "CUS_ACC_01", "implausible birth_date (future / > 100 years)",
        lambda r: r.update(birth_date=RNG.choice(["2031-05-05", "1890-01-01", "2016-08-09"])))
    mod(0.006, "CUS_VAL_05", "segment / loyalty tier outside domain",
        lambda r: r.update(segment="VIP") if RNG.random() < 0.5 else r.update(loyalty_tier="Diamond"))
    mod(0.010, "CUS_CON_02", "city does not belong to country",
        lambda r: r.update(city="Paris", country="Germany") if r["city"] != "Paris" else r.update(city="Berlin", country="France"))

    def signup_after(r):
        eff = date.fromisoformat(r["effective_date"])
        r["signup_date"] = iso(eff + timedelta(days=20))
    mod(0.006, "CUS_CON_01", "signup_date later than effective_date", signup_after, "NEVER_FIXED")
    mod(0.010, "CUS_COM_02", "e-mail missing (warning only)", lambda r: r.update(email=""), "LOADED_WITH_WARNING")
    # shared e-mail with a different customer (victim must come after source)
    cand = [r for r in rows if not r.get("_no_touch") and not r.get("_touched") and r["email"]]
    for _ in range(cnt(len(rows), 0.006)):
        if len(cand) < 10:
            break
        j = RNG.randrange(0, len(cand) // 2)
        k = RNG.randrange(len(cand) // 2, len(cand))
        src, vic = cand[j], cand[k]
        if src["customer_id"] == vic["customer_id"] or vic.get("_touched") or src.get("_touched"):
            continue
        vic["email"] = src["email"]
        vic["_touched"] = True
        plant(bi, "customers", vic, "CUS_UNQ_02", "e-mail already used by another customer (warning only)", "LOADED_WITH_WARNING")

    for r in pick(rows, max(1, cnt(len(rows), 0.008))):                     # transit duplicates
        c = copy.copy(r)
        _row_counter[0] += 1
        c["_id"] = _row_counter[0]
        c["_no_touch"] = c["_touched"] = True
        plant(bi, "customers", c, "CUS_UNQ_01", "record delivered twice", "NEVER_FIXED")
        b.transit.append(("customers", r, c))


def inject_products(b):
    rows = b.rows["products"]
    bi = b.idx

    def mod(rate, rule, desc, fn, resolution="FIXED_NEXT"):
        for r in pick(rows, cnt(len(rows), rate)):
            clean = copy.copy(r)
            fn(r)
            plant(bi, "products", r, rule, desc, resolution)
            if resolution == "FIXED_NEXT":
                resend_clean(bi, "products", clean)

    mod(0.020, "PRD_COM_01", "product_id blank", lambda r: r.update(product_id=""), "NEVER_FIXED")
    mod(0.020, "PRD_VAL_01", "malformed product_id", lambda r: r.update(product_id="PRD-" + r["product_id"][1:]))
    mod(0.020, "PRD_COM_02", "category missing", lambda r: r.update(category=""))
    mod(0.020, "PRD_VAL_02", "category outside domain", lambda r: r.update(category="Toys"))
    mod(0.020, "PRD_CON_01", "subcategory does not belong to category",
        lambda r: r.update(subcategory="Fitness" if r["category"] != "Sports" else "Phones"))
    mod(0.020, "PRD_ACC_01", "negative unit cost", lambda r: r.update(unit_cost="-" + r["unit_cost"]))
    mod(0.020, "PRD_ACC_02", "list price below unit cost",
        lambda r: r.update(list_price=f"{float(r['unit_cost']) * 0.6:.2f}"))
    mod(0.010, "PRD_VAL_04", "status outside domain", lambda r: r.update(status="Retired"))
    mod(0.010, "PRD_VAL_03", "unit cost not numeric", lambda r: r.update(unit_cost="N/A"))
    # duplicated SKU (victim after source)
    cand = [r for r in rows if not r.get("_no_touch") and not r.get("_touched")]
    for _ in range(cnt(len(rows), 0.02)):
        if len(cand) < 6:
            break
        j = RNG.randrange(0, len(cand) // 2)
        k = RNG.randrange(len(cand) // 2, len(cand))
        src, vic = cand[j], cand[k]
        if src["product_id"] == vic["product_id"] or vic.get("_touched") or src.get("_touched"):
            continue
        clean = copy.copy(vic)
        vic["sku"] = src["sku"]
        vic["_touched"] = True
        plant(bi, "products", vic, "PRD_UNQ_02", "SKU already used by another product", "FIXED_NEXT")
        resend_clean(bi, "products", clean)

    for r in pick(rows, max(1, cnt(len(rows), 0.02))):                     # transit duplicates
        c = copy.copy(r)
        _row_counter[0] += 1
        c["_id"] = _row_counter[0]
        c["_no_touch"] = c["_touched"] = True
        plant(bi, "products", c, "PRD_UNQ_01", "record delivered twice", "NEVER_FIXED")
        b.transit.append(("products", r, c))



def plant_store_children(b, sid, rule_desc):
    bi = b.idx
    for h in b.rows["orders"]:
        if h["store_id"] == sid:
            plant(bi, "orders", h, "ORD_REF_01", rule_desc, "RETRY_AUTO")
            ls, es = children_of(b, h["order_id"])
            for lr in ls:
                plant(bi, "order_lines", lr, "LIN_REF_01", "parent order waits for its store", "RETRY_AUTO")
            for er in es:
                plant(bi, "order_events", er, "EVT_REF_01", "parent order waits for its store", "RETRY_AUTO")

def inject_stores_promos(b):
    bi = b.idx
    srows, prows = b.rows["stores"], b.rows["promotions"]
    byid = {r["store_id"]: r for r in srows}
    if bi == 0:      # Toronto's region is wrong => its orders become DEPENDENCY rejects until corrected
        r = byid["S004"]
        clean = copy.copy(r)
        r["region"] = "Americas"
        plant(bi, "stores", r, "STR_VAL_03", "region outside domain", "FIXED_NEXT")
        resend_clean(bi, "stores", clean)
        plant_store_children(b, "S004", "store rejected, order waits for store")
    if bi == 6:      # duplicated store row in the delivery
        r = byid.get("S006")
        if r:
            c = copy.copy(r)
            _row_counter[0] += 1
            c["_id"] = _row_counter[0]
            c["_no_touch"] = c["_touched"] = True
            srows.append(c)
            plant(bi, "stores", c, "STR_UNQ_01", "store row delivered twice", "NEVER_FIXED")
    if bi == 5:      # new Munich store arrives with a bad type
        r = byid["S012"]
        clean = copy.copy(r)
        r["store_type"] = "Retail"
        plant(bi, "stores", r, "STR_VAL_02", "store_type outside domain", "FIXED_NEXT")
        resend_clean(bi, "stores", clean)
        plant_store_children(b, "S012", "store rejected, order waits for store")
    if bi == 8:      # online store flagged with a physical region
        r = [x for x in srows if x["store_id"] == "S002"]
        if r:
            r = r[0]
            clean = copy.copy(r)
            r["store_type"] = "Online"
            plant(bi, "stores", r, "STR_CON_01", "Online store type without Digital region", "FIXED_NEXT")
            resend_clean(bi, "stores", clean)
    # promotions
    if prows and bi % 2 == 1:
        kind = (bi // 2) % 4
        r = RNG.choice([x for x in prows if not x.get("_touched")])
        clean = copy.copy(r)
        r["_touched"] = True
        if kind == 0:
            r["discount_pct"] = "150"
            plant(bi, "promotions", r, "PRM_ACC_01", "discount percentage out of range", "FIXED_NEXT")
        elif kind == 1:
            r["end_date"] = iso(date.fromisoformat(r["start_date"]) - timedelta(days=3))
            plant(bi, "promotions", r, "PRM_CON_01", "end_date before start_date", "FIXED_NEXT")
        elif kind == 2:
            r["promo_type"] = "Mega"
            plant(bi, "promotions", r, "PRM_VAL_03", "promo_type outside domain", "FIXED_NEXT")
        else:
            c = copy.copy(r)
            _row_counter[0] += 1
            c["_id"] = _row_counter[0]
            c["_no_touch"] = c["_touched"] = True
            c["_transit"] = True
            plant(bi, "promotions", c, "PRM_UNQ_01", "promotion row delivered twice", "NEVER_FIXED")
            b.transit.append(("promotions", r, c))
            return
        resend_clean(bi, "promotions", clean)
        # coverage rows of a rejected promotion become orphans => dependency
        for cr in b.rows["promotion_coverage"]:
            if cr["promotion_id"] == clean["promotion_id"]:
                plant(bi, "promotion_coverage", cr, "PCV_REF_01", "parent promotion rejected", "RETRY_AUTO")


def inject_coverage(b):
    rows = b.rows["promotion_coverage"]
    bi = b.idx
    if not rows:
        return
    future = [p for p in PRODUCTS if p.launch_i > bi]
    for r in pick(rows, 2):                       # product that does not exist yet
        if not future:
            break
        fp = RNG.choice(future)
        r["product_id"] = fp.id
        plant(bi, "promotion_coverage", r, "PCV_REF_02", "product not yet known (arrives later)", "RETRY_AUTO")
    for r in pick(rows, 1):                       # promotion id that never exists
        r["promotion_id"] = "PR9999"
        plant(bi, "promotion_coverage", r, "PCV_REF_01", "unknown promotion id", "NEVER_FIXED")
    for r in pick(rows, 2):                       # coverage outside the promotion window
        clean = copy.copy(r)
        r["coverage_end"] = iso(date.fromisoformat(r["coverage_end"]) + timedelta(days=45))
        plant(bi, "promotion_coverage", r, "PCV_CON_01", "coverage extends beyond promotion window", "FIXED_NEXT")
        resend_clean(bi, "promotion_coverage", clean)
    for r in pick(rows, 1):
        clean = copy.copy(r)
        r["coverage_end"] = iso(date.fromisoformat(r["coverage_start"]) - timedelta(days=2))
        plant(bi, "promotion_coverage", r, "PCV_CON_02", "coverage_end before coverage_start", "FIXED_NEXT")
        resend_clean(bi, "promotion_coverage", clean)
    for r in pick(rows, 2):                       # transit duplicates
        c = copy.copy(r)
        _row_counter[0] += 1
        c["_id"] = _row_counter[0]
        c["_no_touch"] = c["_touched"] = True
        plant(bi, "promotion_coverage", c, "PCV_UNQ_01", "coverage row delivered twice", "NEVER_FIXED")
        b.transit.append(("promotion_coverage", r, c))


def children_of(b, oid):
    ls = [r for r in b.rows["order_lines"] if r["order_id"] == oid]
    es = [r for r in b.rows["order_events"] if r["order_id"] == oid]
    return ls, es


def inject_orders(b, storm):
    rows = b.rows["orders"]
    bi = b.idx
    order_of = {}
    for o in ORDERS.values():
        order_of[o["id"]] = o

    def reject(r, rule, desc, fn, resolution="FIXED_NEXT", children=True):
        clean = copy.copy(r)
        orig = clean["order_id"]
        fn(r)
        plant(bi, "orders", r, rule, desc, resolution)
        if resolution == "FIXED_NEXT":
            resend_clean(bi, "orders", clean)
        if children and orig:
            ls, es = children_of(b, orig)
            for lr in ls:
                plant(bi, "order_lines", lr, "LIN_REF_01", f"parent order rejected ({rule})",
                      "RETRY_AUTO" if resolution == "FIXED_NEXT" else "NEVER_FIXED")
            for er in es:
                plant(bi, "order_events", er, "EVT_REF_01", f"parent order rejected ({rule})",
                      "RETRY_AUTO" if resolution == "FIXED_NEXT" else "NEVER_FIXED")

    nxt = qstart(bi + 1) + timedelta(days=3) if bi + 1 < NB else None

    def grp(rate, rule, desc, fn, resolution="FIXED_NEXT", children=True, minimum=1):
        for r in pick(rows, max(minimum, cnt(len(rows), rate))):
            reject(r, rule, desc, fn, resolution, children)

    grp(0.003, "ORD_COM_01", "order_id blank", lambda r: r.update(order_id=""))
    grp(0.003, "ORD_VAL_01", "malformed order_id", lambda r: r.update(order_id="ORD-" + r["order_id"][1:]))
    grp(0.003, "ORD_VAL_02", "order_date not a valid date",
        lambda r: r.update(order_date=RNG.choice(["2023-02-30", "31/12/2023", "2023-13-01"])))
    if nxt:
        grp(0.003, "ORD_ACC_01", "order_date later than the end of the delivery period (future dated)",
            lambda r: r.update(order_date=iso(nxt)))
    grp(0.003, "ORD_ACC_01", "order_date before the business start (too old)", lambda r: r.update(order_date="2019-05-17"))
    grp(0.003, "ORD_VAL_03", "channel outside domain", lambda r: r.update(channel=RNG.choice(["Website", "Phone", "web-app"])))
    grp(0.003, "ORD_VAL_04", "payment method outside domain", lambda r: r.update(payment_method=RNG.choice(["Crypto", "Cheque"])))
    grp(0.003, "ORD_REF_01", "store_id does not exist", lambda r: r.update(store_id="S999"), "NEVER_FIXED")
    grp(0.002, "ORD_REF_02", "promotion_id does not exist", lambda r: r.update(promotion_id="PR9999"), "NEVER_FIXED")

    def guest_web(r):
        r["channel"] = "Web"
        r["customer_id"] = ""
        r["store_id"] = "S009"
    grp(0.004, "ORD_COM_03", "customer missing on a non in-store order", guest_web)

    def mismatch(r):
        r["channel"] = "In-Store"
        r["store_id"] = "S009"
    cand = [r for r in rows if r["channel"] != "In-Store" and not r.get("_touched") and not r.get("_no_touch")]
    for r in RNG.sample(cand, min(len(cand), max(1, cnt(len(rows), 0.003)))):
        r["_touched"] = True
        reject(r, "ORD_CON_01", "channel In-Store on an online store", mismatch)

    for r in pick(rows, max(1, cnt(len(rows), 0.003))):         # transit duplicate headers
        c = copy.copy(r)
        _row_counter[0] += 1
        c["_id"] = _row_counter[0]
        c["_no_touch"] = c["_touched"] = True
        plant(bi, "orders", c, "ORD_UNQ_01", "order header delivered twice", "NEVER_FIXED")
        b.transit.append(("orders", r, c))

    if storm == QCODES[bi]:
        for r in RNG.sample(b.rows["order_lines"], int(len(b.rows["order_lines"]) * 0.40)):
            if not r.get("_touched"):
                r["quantity"] = "-" + r["quantity"]
                r["_touched"] = True
                plant(bi, "order_lines", r, "LIN_ACC_01", "STORM: upstream outage corrupted quantities", "NEVER_FIXED")


def inject_lines(b):
    rows = b.rows["order_lines"]
    bi = b.idx

    def mod(rate, rule, desc, fn, resolution="FIXED_NEXT", transit=False):
        for r in pick(rows, max(1, cnt(len(rows), rate))):
            clean = copy.copy(r)
            fn(r)
            plant(bi, "order_lines", r, rule, desc, resolution)
            if resolution == "FIXED_NEXT":
                resend_clean(bi, "order_lines", clean)
            if transit:
                r["_transit_fmt"] = True

    mod(0.002, "LIN_ACC_01", "negative quantity", lambda r: r.update(quantity="-" + r["quantity"]))
    mod(0.001, "LIN_ACC_01", "zero quantity", lambda r: r.update(quantity="0"))
    mod(0.001, "LIN_ACC_01", "implausible quantity (999)", lambda r: r.update(quantity="999"))
    mod(0.001, "LIN_ACC_02", "zero unit price", lambda r: r.update(unit_price="0.00"))
    mod(0.001, "LIN_ACC_02", "negative unit price", lambda r: r.update(unit_price="-" + r["unit_price"]))
    mod(0.002, "LIN_ACC_04", "decimal shift: price x10 vs list price",
        lambda r: r.update(unit_price=f"{float(r['unit_price']) * 10:.2f}", discount_amount="0.00"))
    mod(0.002, "LIN_ACC_03", "discount larger than gross amount",
        lambda r: r.update(discount_amount=f"{float(r['unit_price']) * int(r['quantity']) + 25:.2f}"))
    mod(0.001, "LIN_COM_01", "product_id blank", lambda r: r.update(product_id=""))
    mod(0.001, "LIN_VAL_01", "line_no not numeric", lambda r: r.update(line_no="A"))
    mod(0.001, "LIN_VAL_04", "malformed product_id", lambda r: r.update(product_id="PRD-" + r["product_id"][1:]))
    # format / transit defects are applied AFTER the manifest has been computed
    for kind, rule, desc in (("qty_text", "LIN_VAL_02", "quantity not an integer ('2.5')"),
                             ("price_comma", "LIN_VAL_03", "decimal comma in unit_price ('129,00')")):
        for r in pick(rows, max(1, cnt(len(rows), 0.002 if kind == "price_comma" else 0.001))):
            clean = copy.copy(r)
            b.format_defects.append((kind, r))
            plant(bi, "order_lines", r, rule, desc, "FIXED_NEXT")
            resend_clean(bi, "order_lines", clean)
    for r in pick(rows, max(1, cnt(len(rows), 0.002))):
        c = copy.copy(r)
        _row_counter[0] += 1
        c["_id"] = _row_counter[0]
        c["_no_touch"] = c["_touched"] = True
        plant(bi, "order_lines", c, "LIN_UNQ_01", "line delivered twice", "NEVER_FIXED")
        b.transit.append(("order_lines", r, c))


def inject_events(b):
    rows = b.rows["order_events"]
    bi = b.idx

    def mod(rate, rule, desc, fn, resolution="FIXED_NEXT", filt=None):
        pool = [r for r in rows if (filt is None or filt(r))]
        pool = [r for r in pool if not r.get("_no_touch") and not r.get("_touched")]
        for r in RNG.sample(pool, min(len(pool), max(1, cnt(len(rows), rate)))):
            clean = copy.copy(r)
            fn(r)
            r["_touched"] = True
            plant(bi, "order_events", r, rule, desc, resolution)
            if resolution == "FIXED_NEXT":
                resend_clean(bi, "order_events", clean)

    mod(0.002, "EVT_VAL_01", "event_type outside domain", lambda r: r.update(event_type=RNG.choice(["SHIP", "DELIVER", "Packed"])))
    mod(0.002, "EVT_VAL_02", "event_ts not a valid timestamp", lambda r: r.update(event_ts="2023-13-40 25:61:00"))

    def before_order(r):
        o = ORDERS.get(r["order_id"])
        if o:
            r["event_ts"] = ts(datetime.combine(o["date"] - timedelta(days=3), time(10, 0)))
    mod(0.002, "EVT_CON_02", "event earlier than the order date", before_order,
        filt=lambda r: r["event_type"] == "PAID" and r["order_id"] in ORDERS and
        ORDERS[r["order_id"]]["header_arr"] <= bi and not ORDERS[r["order_id"]].get("_hdr_rejected"))

    # delivered before shipped (both in the same batch)
    ship = {r["order_id"]: r for r in rows if r["event_type"] == "SHIPPED" and not r.get("_touched")}
    pool = [r for r in rows if r["event_type"] == "DELIVERED" and r["order_id"] in ship
            and not r.get("_touched") and not r.get("_no_touch")]
    for r in RNG.sample(pool, min(len(pool), max(1, cnt(len(rows), 0.002)))):
        clean = copy.copy(r)
        sh = datetime.strptime(ship[r["order_id"]]["event_ts"], "%Y-%m-%d %H:%M:%S")
        r["event_ts"] = ts(sh - timedelta(hours=5))
        r["_touched"] = True
        plant(bi, "order_events", r, "EVT_CON_01", "DELIVERED earlier than SHIPPED", "FIXED_NEXT")
        resend_clean(bi, "order_events", clean)

    # events for an order that never existed
    for _ in range(max(1, cnt(len(rows), 0.002))):
        src = RNG.choice(rows)
        c = copy.copy(src)
        _row_counter[0] += 1
        c["_id"] = _row_counter[0]
        c["order_id"] = "O99999999"
        c["src_rec_id"] = f"EVT|O99999999|{c['event_type']}|{c['_id']}"
        c["_no_touch"] = c["_touched"] = True
        rows.append(c)
        plant(bi, "order_events", c, "EVT_REF_01", "event for an order that does not exist", "NEVER_FIXED")

    for r in pick(rows, max(1, cnt(len(rows), 0.003))):
        c = copy.copy(r)
        _row_counter[0] += 1
        c["_id"] = _row_counter[0]
        c["_no_touch"] = c["_touched"] = True
        plant(bi, "order_events", c, "EVT_UNQ_01", "event delivered twice", "NEVER_FIXED")
        b.transit.append(("order_events", r, c))


# ----------------------------------------------------------------------------
# Manifest + writing
# ----------------------------------------------------------------------------
def control_total(rows):
    tot = 0.0
    for r in rows:
        try:
            tot += int(r["quantity"]) * float(r["unit_price"]) - float(r["discount_amount"])
        except ValueError:
            pass
    return round(tot, 2)


def write_batch(b, out):
    folder = os.path.join(out, f"batch_{QCODES[b.idx]}")
    os.makedirs(folder, exist_ok=True)
    positions = {}
    for ent, cols in FILES.items():
        rows = b.rows[ent]
        with open(os.path.join(folder, f"{ent}.csv"), "w", newline="", encoding="utf-8") as f:
            w = csv.writer(f, quoting=csv.QUOTE_MINIMAL, lineterminator="\n")
            w.writerow(cols)
            for n, r in enumerate(rows, 1):
                positions[(ent, r["_id"])] = n
                w.writerow([r[c] for c in cols])
    with open(os.path.join(folder, "_manifest.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(["file_name", "expected_rows", "expected_control_total"])
        for ent in FILES:
            ct = b.manifest[ent][1]
            w.writerow([f"{ent}.csv", b.manifest[ent][0], "" if ct is None else f"{ct:.2f}"])
    return positions


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "source_data"))
    ap.add_argument("--storm", default="", help="batch code (e.g. 2024Q3) that gets an upstream-outage defect storm")
    args = ap.parse_args()
    out = os.path.abspath(args.out)
    os.makedirs(out, exist_ok=True)

    build_stores()
    build_products()
    build_customers()
    build_promotions()
    for b in BATCHES:
        b.transit = []
        b.format_defects = []
    for i in range(NB):
        gen_orders(i)

    # sequential processing so that re-sends land in the next batch before it is processed
    for b in BATCHES:
        inject_customers(b)
        inject_products(b)
        inject_stores_promos(b)
        inject_coverage(b)
        inject_orders(b, args.storm)
        inject_lines(b)
        inject_events(b)
        gen_corrections(b.idx)

    # manifest = what the source system says it sent (before format / transit defects)
    for b in BATCHES:
        for ent in FILES:
            b.manifest[ent] = (len(b.rows[ent]), control_total(b.rows[ent]) if ent == "order_lines" else None)
        for kind, r in b.format_defects:
            if kind == "qty_text":
                r["quantity"] = r["quantity"] + ".5"
            else:
                r["unit_price"] = r["unit_price"].replace(".", ",")
        for ent, src, dup in b.transit:
            insert_later(b.rows[ent], src, dup)

    positions = {}
    for b in BATCHES:
        positions[b.idx] = write_batch(b, out)

    gt = os.path.join(out, "_ground_truth")
    os.makedirs(gt, exist_ok=True)
    with open(os.path.join(gt, "planted_issues.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(["batch_code", "entity", "file_row_seq", "expected_rule_code", "issue_description", "resolution_plan"])
        for p in PLANTED:
            pos = positions[p["batch_idx"]].get((p["entity"], p["row_id"]))
            if pos is None:
                continue
            w.writerow([QCODES[p["batch_idx"]], p["entity"], pos, p["rule"], p["desc"], p["resolution"]])
    with open(os.path.join(gt, "batch_summary.csv"), "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(["batch_code", "entity", "rows_in_file"])
        for b in BATCHES:
            for ent in FILES:
                w.writerow([QCODES[b.idx], ent, len(b.rows[ent])])
    print("Generated batches in", out)


if __name__ == "__main__":
    main()
