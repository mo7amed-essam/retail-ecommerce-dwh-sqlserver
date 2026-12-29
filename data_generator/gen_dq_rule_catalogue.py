import os
D = "'[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]'"
def baddate(c):  # not null AND not a valid ISO date
    return f"({c} IS NOT NULL AND ({c} NOT LIKE {D} OR TRY_CONVERT(DATE, {c}, 23) IS NULL))"
def dt(c): return f"TRY_CONVERT(DATE, {c}, 23)"
def dec(c, p="18,2"): return f"TRY_CAST({c} AS DECIMAL({p}))"
def dup(tbl, keycols, key_null_guard):
    cond = " AND ".join(f"d.{k} = s.{k}" for k in keycols)
    return f"{key_null_guard} AND EXISTS (SELECT 1 FROM stg.{tbl} d WHERE d.batch_id = s.batch_id AND {cond} AND d.stg_row_id < s.stg_row_id)"
CID = "'C[0-9][0-9][0-9][0-9][0-9][0-9]'"
PID = "'P[0-9][0-9][0-9][0-9][0-9]'"
OID = "'O[0-9][0-9][0-9][0-9][0-9][0-9][0-9][0-9]'"

# (code, entity, dimension, severity, class, phase, description, predicate)
R = []
def add(*a): R.append(a)
E, W = 'ERROR', 'WARNING'; SD, DEP = 'SOURCE_DEFECT', 'DEPENDENCY'
C, V, U, K, A = 'COMPLETENESS', 'VALIDITY', 'UNIQUENESS', 'CONSISTENCY', 'ACCURACY'

# ---------------- customers ----------------
add('CUS_COM_01','customers',C,E,SD,1,'customer_id is mandatory',"s.customer_id IS NULL")
add('CUS_COM_02','customers',C,W,SD,1,'e-mail should be present',"s.email IS NULL")
add('CUS_COM_03','customers',C,E,SD,1,'name, city, country, segment, tier, signup and effective dates are mandatory',
    "s.first_name IS NULL OR s.last_name IS NULL OR s.city IS NULL OR s.country IS NULL OR s.segment IS NULL OR s.loyalty_tier IS NULL OR s.signup_date IS NULL OR s.effective_date IS NULL")
add('CUS_VAL_01','customers',V,E,SD,1,'customer_id format C + 6 digits',f"s.customer_id IS NOT NULL AND s.customer_id NOT LIKE {CID}")
add('CUS_VAL_02','customers',V,E,SD,1,'e-mail format',"s.email IS NOT NULL AND (s.email NOT LIKE '_%@_%._%' OR s.email LIKE '%@%@%' OR s.email LIKE '% %')")
add('CUS_VAL_03','customers',V,E,SD,1,'gender in (M,F,U)',"s.gender IS NOT NULL AND s.gender NOT IN ('M','F','U')")
add('CUS_VAL_04','customers',V,E,SD,1,'birth_date is a real ISO date',baddate("s.birth_date"))
add('CUS_VAL_05','customers',V,E,SD,1,'segment / loyalty tier inside their domains',
    "(s.segment IS NOT NULL AND s.segment NOT IN ('Consumer','Corporate','Small Business')) OR (s.loyalty_tier IS NOT NULL AND s.loyalty_tier NOT IN ('Bronze','Silver','Gold','Platinum'))")
add('CUS_VAL_06','customers',V,E,SD,1,'signup_date / effective_date are real ISO dates',f"{baddate('s.signup_date')} OR {baddate('s.effective_date')}")
add('CUS_ACC_01','customers',A,E,SD,1,'birth_date plausible (1920-01-01 .. 2010-12-31)',
    f"{dt('s.birth_date')} IS NOT NULL AND ({dt('s.birth_date')} > '2010-12-31' OR {dt('s.birth_date')} < '1920-01-01')")
add('CUS_CON_01','customers',K,E,SD,1,'signup_date must not be later than effective_date',f"{dt('s.signup_date')} > {dt('s.effective_date')}")
add('CUS_CON_02','customers',K,E,SD,1,'city must belong to country (reference list)',
    "s.city IS NOT NULL AND s.country IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dq.RefGeo g WHERE g.city = s.city AND g.country = s.country)")
add('CUS_UNQ_01','customers',U,E,SD,1,'one record per customer_id + effective_date in a batch',
    dup('customers',['customer_id','effective_date'],"s.customer_id IS NOT NULL"))
add('CUS_UNQ_02','customers',U,W,SD,1,'e-mail should not be shared by different customers',
    "s.email IS NOT NULL AND EXISTS (SELECT 1 FROM stg.customers d WHERE d.batch_id = s.batch_id AND d.email = s.email AND d.customer_id <> s.customer_id AND d.stg_row_id < s.stg_row_id)")

# ---------------- products ----------------
add('PRD_COM_01','products',C,E,SD,1,'product_id is mandatory',"s.product_id IS NULL")
add('PRD_COM_02','products',C,E,SD,1,'sku, name, category, subcategory, brand, cost, price, effective_date are mandatory',
    "s.sku IS NULL OR s.product_name IS NULL OR s.category IS NULL OR s.subcategory IS NULL OR s.brand IS NULL OR s.unit_cost IS NULL OR s.list_price IS NULL OR s.effective_date IS NULL")
add('PRD_VAL_01','products',V,E,SD,1,'product_id format P + 5 digits',f"s.product_id IS NOT NULL AND s.product_id NOT LIKE {PID}")
add('PRD_VAL_02','products',V,E,SD,1,'category inside its domain',
    "s.category IS NOT NULL AND s.category NOT IN ('Electronics','Home & Kitchen','Fashion','Beauty','Sports','Grocery')")
add('PRD_VAL_03','products',V,E,SD,1,'unit_cost and list_price are numeric',
    f"(s.unit_cost IS NOT NULL AND {dec('s.unit_cost')} IS NULL) OR (s.list_price IS NOT NULL AND {dec('s.list_price')} IS NULL)")
add('PRD_VAL_04','products',V,E,SD,1,'status in (Active, Discontinued)',"s.status IS NOT NULL AND s.status NOT IN ('Active','Discontinued')")
add('PRD_VAL_05','products',V,E,SD,1,'effective_date is a real ISO date',baddate('s.effective_date'))
add('PRD_ACC_01','products',A,E,SD,1,'unit_cost and list_price must be positive',f"{dec('s.unit_cost')} <= 0 OR {dec('s.list_price')} <= 0")
add('PRD_ACC_02','products',A,E,SD,1,'list_price must not be below unit_cost',f"{dec('s.unit_cost')} > 0 AND {dec('s.list_price')} < {dec('s.unit_cost')}")
add('PRD_CON_01','products',K,E,SD,1,'subcategory must belong to category',
    "s.category IS NOT NULL AND s.subcategory IS NOT NULL AND EXISTS (SELECT 1 FROM dq.RefCategory c WHERE c.category = s.category) AND NOT EXISTS (SELECT 1 FROM dq.RefCategory c WHERE c.category = s.category AND c.subcategory = s.subcategory)")
add('PRD_UNQ_01','products',U,E,SD,1,'one record per product_id + effective_date in a batch',dup('products',['product_id','effective_date'],"s.product_id IS NOT NULL"))
add('PRD_UNQ_02','products',U,E,SD,1,'sku must identify one product only',
    "s.sku IS NOT NULL AND (EXISTS (SELECT 1 FROM stg.products d WHERE d.batch_id = s.batch_id AND d.sku = s.sku AND d.product_id <> s.product_id AND d.stg_row_id < s.stg_row_id) OR EXISTS (SELECT 1 FROM dwh.dim_product p WHERE p.sku = s.sku AND p.product_bk <> s.product_id))")

# ---------------- stores ----------------
add('STR_COM_01','stores',C,E,SD,1,'store_id, name, type, city, country, region are mandatory',
    "s.store_id IS NULL OR s.store_name IS NULL OR s.store_type IS NULL OR s.city IS NULL OR s.country IS NULL OR s.region IS NULL")
add('STR_VAL_01','stores',V,E,SD,1,'store_id format S + 3 digits',"s.store_id IS NOT NULL AND s.store_id NOT LIKE 'S[0-9][0-9][0-9]'")
add('STR_VAL_02','stores',V,E,SD,1,'store_type in (Physical, Online)',"s.store_type IS NOT NULL AND s.store_type NOT IN ('Physical','Online')")
add('STR_VAL_03','stores',V,E,SD,1,'region inside its domain',"s.region IS NOT NULL AND s.region NOT IN ('North America','UK','Europe','Digital')")
add('STR_VAL_04','stores',V,E,SD,1,'open_date is a real ISO date',baddate('s.open_date'))
add('STR_CON_01','stores',K,E,SD,1,'Online stores belong to region Digital and vice versa',
    "s.store_type IN ('Physical','Online') AND s.region IN ('North America','UK','Europe','Digital') AND ((s.store_type = 'Online' AND s.region <> 'Digital') OR (s.store_type = 'Physical' AND s.region = 'Digital'))")
add('STR_UNQ_01','stores',U,E,SD,1,'one record per store_id in a batch',dup('stores',['store_id'],"s.store_id IS NOT NULL"))

# ---------------- promotions ----------------
add('PRM_COM_01','promotions',C,E,SD,1,'all promotion attributes are mandatory',
    "s.promotion_id IS NULL OR s.promotion_name IS NULL OR s.promo_type IS NULL OR s.discount_pct IS NULL OR s.start_date IS NULL OR s.end_date IS NULL")
add('PRM_VAL_01','promotions',V,E,SD,1,'promotion_id format PR + 4 digits',"s.promotion_id IS NOT NULL AND s.promotion_id NOT LIKE 'PR[0-9][0-9][0-9][0-9]'")
add('PRM_VAL_02','promotions',V,E,SD,1,'start/end dates are real ISO dates',f"{baddate('s.start_date')} OR {baddate('s.end_date')}")
add('PRM_VAL_03','promotions',V,E,SD,1,'promo_type inside its domain',"s.promo_type IS NOT NULL AND s.promo_type NOT IN ('Seasonal','Clearance','Loyalty','Flash')")
add('PRM_VAL_04','promotions',V,E,SD,1,'discount_pct is numeric',f"s.discount_pct IS NOT NULL AND {dec('s.discount_pct','9,2')} IS NULL")
add('PRM_ACC_01','promotions',A,E,SD,1,'discount_pct between 1 and 70',f"{dec('s.discount_pct','9,2')} NOT BETWEEN 1 AND 70")
add('PRM_CON_01','promotions',K,E,SD,1,'end_date must not be before start_date',f"{dt('s.end_date')} < {dt('s.start_date')}")
add('PRM_UNQ_01','promotions',U,E,SD,1,'one record per promotion_id in a batch',dup('promotions',['promotion_id'],"s.promotion_id IS NOT NULL"))

# ---------------- promotion coverage ----------------
add('PCV_COM_01','promotion_coverage',C,E,SD,1,'promotion, product, store and both dates are mandatory',
    "s.promotion_id IS NULL OR s.product_id IS NULL OR s.store_id IS NULL OR s.coverage_start IS NULL OR s.coverage_end IS NULL")
add('PCV_VAL_01','promotion_coverage',V,E,SD,1,'coverage dates are real ISO dates',f"{baddate('s.coverage_start')} OR {baddate('s.coverage_end')}")
add('PCV_CON_02','promotion_coverage',K,E,SD,1,'coverage_end must not be before coverage_start',f"{dt('s.coverage_end')} < {dt('s.coverage_start')}")
add('PCV_UNQ_01','promotion_coverage',U,E,SD,1,'one record per promotion + product + store in a batch',
    dup('promotion_coverage',['promotion_id','product_id','store_id'],"s.promotion_id IS NOT NULL AND s.product_id IS NOT NULL AND s.store_id IS NOT NULL"))
add('PCV_REF_01','promotion_coverage',K,E,DEP,2,'promotion must be known',
    "s.promotion_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dq.vw_known_promotion k WHERE k.promotion_id = s.promotion_id)")
add('PCV_REF_02','promotion_coverage',K,E,DEP,2,'product must be known',
    "s.product_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dq.vw_known_product k WHERE k.product_id = s.product_id)")
add('PCV_REF_03','promotion_coverage',K,E,DEP,2,'store must be known',
    "s.store_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dq.vw_known_store k WHERE k.store_id = s.store_id)")
add('PCV_CON_01','promotion_coverage',K,E,SD,2,'coverage must stay inside the promotion window',
    f"{dt('s.coverage_start')} IS NOT NULL AND {dt('s.coverage_end')} IS NOT NULL AND EXISTS (SELECT 1 FROM dq.vw_known_promotion k WHERE k.promotion_id = s.promotion_id) AND NOT EXISTS (SELECT 1 FROM dq.vw_known_promotion k WHERE k.promotion_id = s.promotion_id AND {dt('s.coverage_start')} >= k.start_date AND {dt('s.coverage_end')} <= k.end_date)")

# ---------------- orders ----------------
add('ORD_COM_01','orders',C,E,SD,1,'order_id is mandatory',"s.order_id IS NULL")
add('ORD_COM_02','orders',C,E,SD,1,'order_date, store, channel and payment method are mandatory',
    "s.order_date IS NULL OR s.store_id IS NULL OR s.channel IS NULL OR s.payment_method IS NULL")
add('ORD_COM_03','orders',C,E,SD,1,'customer is mandatory unless the sale is in-store (walk-in)',
    "s.customer_id IS NULL AND s.channel IS NOT NULL AND s.channel <> 'In-Store'")
add('ORD_COM_04','orders',C,W,SD,1,'order should have at least one line (in this batch or already loaded)',
    "s.order_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM stg.order_lines l WHERE l.order_id = s.order_id) AND NOT EXISTS (SELECT 1 FROM dwh.fact_sales f WHERE f.order_id = s.order_id)")
add('ORD_VAL_01','orders',V,E,SD,1,'order_id format O + 8 digits',f"s.order_id IS NOT NULL AND s.order_id NOT LIKE {OID}")
add('ORD_VAL_02','orders',V,E,SD,1,'order_date is a real ISO date',baddate('s.order_date'))
add('ORD_VAL_03','orders',V,E,SD,1,'channel inside its domain',"s.channel IS NOT NULL AND s.channel NOT IN ('In-Store','Web','Mobile App','Marketplace')")
add('ORD_VAL_04','orders',V,E,SD,1,'payment_method inside its domain',
    "s.payment_method IS NOT NULL AND s.payment_method NOT IN ('Credit Card','Debit Card','PayPal','Cash','Gift Card','Bank Transfer')")
add('ORD_VAL_05','orders',V,E,SD,1,'customer_id format C + 6 digits',f"s.customer_id IS NOT NULL AND s.customer_id NOT LIKE {CID}")
add('ORD_ACC_01','orders',A,E,SD,1,'order_date between 2023-01-01 and the end of the delivery period',
    f"{dt('s.order_date')} IS NOT NULL AND ({dt('s.order_date')} < '2023-01-01' OR {dt('s.order_date')} > (SELECT b.period_end FROM etl.BatchControl b WHERE b.batch_id = s.batch_id))")
add('ORD_UNQ_01','orders',U,E,SD,1,'one header per order_id in a batch',dup('orders',['order_id'],"s.order_id IS NOT NULL"))
add('ORD_UNQ_02','orders',U,W,SD,1,'header already loaded earlier (re-delivery, ignored)',
    "s.order_id IS NOT NULL AND EXISTS (SELECT 1 FROM dwh.fact_order_fulfillment_acc a WHERE a.order_id = s.order_id)")
add('ORD_REF_01','orders',K,E,DEP,2,'store must be known',
    "s.store_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dq.vw_known_store k WHERE k.store_id = s.store_id)")
add('ORD_REF_02','orders',K,E,DEP,2,'promotion (when given) must be known',
    "s.promotion_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dq.vw_known_promotion k WHERE k.promotion_id = s.promotion_id)")
add('ORD_CON_01','orders',K,E,SD,2,'channel In-Store needs a physical store, other channels an online store',
    "s.channel IN ('In-Store','Web','Mobile App','Marketplace') AND EXISTS (SELECT 1 FROM dq.vw_known_store k WHERE k.store_id = s.store_id AND ((s.channel = 'In-Store' AND k.store_type <> 'Physical') OR (s.channel <> 'In-Store' AND k.store_type <> 'Online')))")
add('ORD_CON_02','orders',K,W,SD,2,'customer not known yet (late-arriving dimension: an inferred member will be created)',
    f"s.customer_id LIKE {CID} AND NOT EXISTS (SELECT 1 FROM dq.vw_known_customer k WHERE k.customer_id = s.customer_id)")

# ---------------- order lines ----------------
add('LIN_COM_01','order_lines',C,E,SD,1,'order_id, line_no, product_id, quantity, price and discount are mandatory',
    "s.order_id IS NULL OR s.line_no IS NULL OR s.product_id IS NULL OR s.quantity IS NULL OR s.unit_price IS NULL OR s.discount_amount IS NULL")
add('LIN_VAL_01','order_lines',V,E,SD,1,'line_no is a positive integer',"s.line_no IS NOT NULL AND (TRY_CAST(s.line_no AS INT) IS NULL OR TRY_CAST(s.line_no AS INT) < 1)")
add('LIN_VAL_02','order_lines',V,E,SD,1,'quantity is an integer',"s.quantity IS NOT NULL AND TRY_CAST(s.quantity AS INT) IS NULL")
add('LIN_VAL_03','order_lines',V,E,SD,1,'unit_price and discount are decimals with a dot (no decimal comma)',
    f"(s.unit_price IS NOT NULL AND ({dec('s.unit_price')} IS NULL OR s.unit_price LIKE '%,%')) OR (s.discount_amount IS NOT NULL AND ({dec('s.discount_amount')} IS NULL OR s.discount_amount LIKE '%,%'))")
add('LIN_VAL_04','order_lines',V,E,SD,1,'product_id format P + 5 digits',f"s.product_id IS NOT NULL AND s.product_id NOT LIKE {PID}")
add('LIN_VAL_05','order_lines',V,E,SD,1,'order_id format O + 8 digits',f"s.order_id IS NOT NULL AND s.order_id NOT LIKE {OID}")
add('LIN_ACC_01','order_lines',A,E,SD,1,'quantity between 1 and 50',"TRY_CAST(s.quantity AS INT) IS NOT NULL AND (TRY_CAST(s.quantity AS INT) < 1 OR TRY_CAST(s.quantity AS INT) > 50)")
add('LIN_ACC_02','order_lines',A,E,SD,1,'unit_price must be positive',f"{dec('s.unit_price')} <= 0")
add('LIN_ACC_03','order_lines',A,E,SD,1,'discount between 0 and the gross amount',
    f"{dec('s.discount_amount')} < 0 OR (TRY_CAST(s.quantity AS INT) > 0 AND {dec('s.unit_price')} > 0 AND {dec('s.discount_amount')} > TRY_CAST(s.quantity AS INT) * {dec('s.unit_price')})")
add('LIN_ACC_04','order_lines',A,E,SD,2,'unit_price within 0.5x-2x of the product list price (decimal-shift guard)',
    f"{dec('s.unit_price')} > 0 AND EXISTS (SELECT 1 FROM dq.vw_known_product k WHERE k.product_id = s.product_id) AND NOT EXISTS (SELECT 1 FROM dq.vw_known_product k WHERE k.product_id = s.product_id AND {dec('s.unit_price')} BETWEEN k.list_price * 0.5 AND k.list_price * 2)")
add('LIN_UNQ_01','order_lines',U,E,SD,1,'one record per order_id + line_no in a batch',dup('order_lines',['order_id','line_no'],"s.order_id IS NOT NULL AND s.line_no IS NOT NULL"))
add('LIN_CON_01','order_lines',K,W,SD,2,'product not known yet (late-arriving dimension: an inferred member will be created)',
    f"s.product_id LIKE {PID} AND NOT EXISTS (SELECT 1 FROM dq.vw_known_product k WHERE k.product_id = s.product_id)")
add('LIN_REF_01','order_lines',K,E,DEP,3,'order header must be known (in this batch as VALID or already loaded)',
    "s.order_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dq.vw_known_order k WHERE k.order_id = s.order_id)")

# ---------------- order events ----------------
add('EVT_COM_01','order_events',C,E,SD,1,'order_id, event_type and event_ts are mandatory',"s.order_id IS NULL OR s.event_type IS NULL OR s.event_ts IS NULL")
add('EVT_VAL_01','order_events',V,E,SD,1,'event_type inside its domain',
    "s.event_type IS NOT NULL AND s.event_type NOT IN ('PLACED','PAID','SHIPPED','DELIVERED','RETURNED','CANCELLED')")
add('EVT_VAL_02','order_events',V,E,SD,1,'event_ts is a real timestamp yyyy-mm-dd hh:mi:ss',
    "s.event_ts IS NOT NULL AND (s.event_ts NOT LIKE '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9] [0-9][0-9]:[0-9][0-9]:[0-9][0-9]' OR TRY_CONVERT(DATETIME2, s.event_ts, 120) IS NULL)")
add('EVT_VAL_03','order_events',V,E,SD,1,'order_id format O + 8 digits',f"s.order_id IS NOT NULL AND s.order_id NOT LIKE {OID}")
add('EVT_UNQ_01','order_events',U,E,SD,1,'one event per order_id + event_type in a batch',dup('order_events',['order_id','event_type'],"s.order_id IS NOT NULL AND s.event_type IS NOT NULL"))
add('EVT_CON_01','order_events',K,E,SD,1,'DELIVERED must not be earlier than SHIPPED',
    "s.event_type = 'DELIVERED' AND EXISTS (SELECT 1 FROM stg.order_events e WHERE e.batch_id = s.batch_id AND e.order_id = s.order_id AND e.event_type = 'SHIPPED' AND TRY_CONVERT(DATETIME2, e.event_ts, 120) > TRY_CONVERT(DATETIME2, s.event_ts, 120))")
add('EVT_REF_01','order_events',K,E,DEP,3,'order must be known (in this batch as VALID or already loaded)',
    "s.order_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM dq.vw_known_order k WHERE k.order_id = s.order_id)")
add('EVT_CON_02','order_events',K,E,SD,3,'event must not be earlier than the order date',
    "EXISTS (SELECT 1 FROM dq.vw_known_order k WHERE k.order_id = s.order_id AND CAST(TRY_CONVERT(DATETIME2, s.event_ts, 120) AS DATE) < k.order_date)")

def q(x): return "N'" + x.replace("'", "''") + "'"
out = ["""/* =====================================================================
   04_data_quality / 03_seed_dq_config.sql
   Entity thresholds, dimension thresholds, reference lists and the full
   rule catalogue (%d rules). Rules are DATA: add / disable a rule by
   editing dq.Rule - no code change needed.
   Generated from tools/gen_rules.py - edit the catalogue there if you
   want to regenerate, or edit dq.Rule directly in the database.
   ===================================================================== */
USE RetailDWH;
GO
""" % len(R)]
out.append("""INSERT dq.EntityConfig (entity, max_reject_pct, max_retry_attempts) VALUES
 ('stores', 50, 3), ('products', 25, 3), ('customers', 25, 3), ('promotions', 50, 3),
 ('promotion_coverage', 40, 3), ('orders', 25, 3), ('order_lines', 25, 3), ('order_events', 25, 3);

INSERT dq.DimensionThreshold (dq_dimension, threshold_pct, warn_band_pct) VALUES
 ('COMPLETENESS', 98.0, 1.5), ('VALIDITY', 98.0, 1.5), ('UNIQUENESS', 99.0, 1.5),
 ('CONSISTENCY', 97.0, 1.5), ('ACCURACY', 98.0, 1.5), ('OVERALL', 95.0, 1.5);

INSERT dq.RefGeo (city, country) VALUES
 (N'New York',N'United States'),(N'Chicago',N'United States'),(N'Los Angeles',N'United States'),(N'Houston',N'United States'),
 (N'Seattle',N'United States'),(N'Toronto',N'Canada'),(N'Vancouver',N'Canada'),(N'London',N'United Kingdom'),
 (N'Manchester',N'United Kingdom'),(N'Berlin',N'Germany'),(N'Munich',N'Germany'),(N'Paris',N'France'),
 (N'Lyon',N'France'),(N'Madrid',N'Spain'),(N'Rome',N'Italy');

INSERT dq.RefCategory (category, subcategory) VALUES
 (N'Electronics',N'Phones'),(N'Electronics',N'Laptops'),(N'Electronics',N'Audio'),(N'Electronics',N'Accessories'),
 (N'Home & Kitchen',N'Cookware'),(N'Home & Kitchen',N'Appliances'),(N'Home & Kitchen',N'Furniture'),(N'Home & Kitchen',N'Decor'),
 (N'Fashion',N'Men'),(N'Fashion',N'Women'),(N'Fashion',N'Footwear'),(N'Fashion',N'Accessories'),
 (N'Beauty',N'Skincare'),(N'Beauty',N'Makeup'),(N'Beauty',N'Haircare'),
 (N'Sports',N'Fitness'),(N'Sports',N'Outdoor'),(N'Sports',N'Team Sports'),
 (N'Grocery',N'Snacks'),(N'Grocery',N'Beverages'),(N'Grocery',N'Pantry');
GO
""")
out.append("INSERT dq.Rule (rule_code, entity, dq_dimension, severity, error_class, phase, rule_description, violation_predicate) VALUES")
rows = []
for code, ent, dim, sev, cls, ph, desc, pred in R:
    rows.append(f" ('{code}', '{ent}', '{dim}', '{sev}', '{cls}', {ph}, {q(desc)},\n   {q(pred)})")
out.append(",\n".join(rows) + ";\nGO\n")
open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','sql','04_data_quality','03_seed_dq_config.sql'),'w').write("\n".join(out))
import collections
print(len(R), collections.Counter(r[2] for r in R))
# export codes for audit
