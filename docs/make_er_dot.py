#!/usr/bin/env python3
"""Writes docs/ER.dot (ER diagram v2) from the BUILT schema.

The attributes of every entity are read from the catalog of the database
(columns, primary keys, foreign keys, single-column UNIQUE constraints), so
the diagram always matches sql/01_schema.sql. The relationships, their
(min,max) pairs and the drawing rules are written below.

    ./build.sh
    python3 docs/make_er_dot.py [database]          # default: ticketing
    dot -Tpdf docs/ER.dot -o docs/ER.pdf
    dot -Tpng -Gdpi=110 docs/ER.dot -o docs/ER.png
"""
import subprocess
import sys
from collections import defaultdict
from pathlib import Path

DB = sys.argv[1] if len(sys.argv) > 1 else "ticketing"
OUT = Path(__file__).with_name("ER.dot")


def query(sql):
    res = subprocess.run(["psql", "-X", "-At", "-F", "\t", "-d", DB, "-c", sql],
                         check=True, capture_output=True, text=True)
    return [line.split("\t") for line in res.stdout.splitlines() if line]


columns = defaultdict(list)
for table, col in query("""
    SELECT c.table_name, c.column_name FROM information_schema.columns c
    JOIN information_schema.tables t USING (table_schema, table_name)
    WHERE c.table_schema = 'ticket' AND t.table_type = 'BASE TABLE'
    ORDER BY c.table_name, c.ordinal_position"""):
    columns[table].append(col)

pk, fk, uk = defaultdict(set), defaultdict(set), defaultdict(set)
for table, kind, cols in query("""
    SELECT rel.relname, con.contype,
           string_agg(att.attname, ',' ORDER BY k.ord)
    FROM pg_constraint con
    JOIN pg_class rel ON rel.oid = con.conrelid
    JOIN pg_namespace n ON n.oid = rel.relnamespace AND n.nspname = 'ticket'
    CROSS JOIN LATERAL unnest(con.conkey) WITH ORDINALITY k(attnum, ord)
    JOIN pg_attribute att ON att.attrelid = rel.oid AND att.attnum = k.attnum
    WHERE con.contype IN ('p', 'f', 'u')
    GROUP BY rel.relname, con.oid, con.contype"""):
    cols = cols.split(",")
    if kind == "p":
        pk[table].update(cols)
    elif kind == "f":
        fk[table].update(cols)
    elif len(cols) == 1:
        uk[table].update(cols)
# expression indexes that are candidate keys (lower(email))
for table, in query("""
    SELECT t.relname FROM pg_index i
    JOIN pg_class x ON x.oid = i.indexrelid JOIN pg_class t ON t.oid = i.indrelid
    JOIN pg_namespace n ON n.oid = t.relnamespace AND n.nspname = 'ticket'
    WHERE i.indisunique AND i.indexprs IS NOT NULL"""):
    uk[table].add("email")

NOTES = {
    ("organizer", "commission_rate"): "conf.", ("organizer", "contract_fee"): "conf.",
    ("performance", "seats_remaining"): "derived", ("booking", "total_amount"): "derived",
}
WEAK = {"seat", "booking_line"}
SUBTYPES = {"concert", "theatre_play", "film_screening"}
RELATIONSHIP_TABLES = {"price_list", "usher_assignment"}     # drawn as M:N diamonds


def entity(table):
    rows = []
    for col in columns[table]:
        tags = []
        if col in fk[table]:
            tags.append("FK")
        if col in uk[table] and col not in pk[table]:
            tags.append("UK")
        if (table, col) in NOTES:
            tags.append(NOTES[(table, col)])
        text = col + (" (" + ", ".join(tags) + ")" if tags else "")
        if col in pk[table]:
            text = "<U>" + text + "</U>"
        rows.append(f'<TR><TD ALIGN="LEFT">{text}</TD></TR>')
    title = f"<B>{table.upper()}</B>" + (" (weak)" if table in WEAK else "")
    color = "#e6e6e6" if table == "audit_log" else "#dbe7f5"
    label = (f'<TABLE BORDER="0" CELLBORDER="0" CELLSPACING="0" CELLPADDING="2">'
             f'<TR><TD BGCOLOR="{color}">{title}</TD></TR>{"".join(rows)}</TABLE>')
    peripheries = 2 if table in WEAK else 1
    return f'"{table.upper()}" [shape=box, peripheries={peripheries}, margin=0, label=<{label}>];'


def rel(a, b, ta, hb, name, identifying=False, dashed=False):
    style = ', penwidth=2.2, color="black:black"' if identifying else ""
    style += ", style=dashed" if dashed else ""
    return f'"{a}" -> "{b}" [taillabel="{ta}", headlabel="{hb}", label="{name}"{style}];'


lines = [
    "digraph ER {",
    ' graph [rankdir=TB, nodesep=0.5, ranksep=0.8, fontname="Helvetica", pad=0.3, splines=true, '
    'labelloc=t, label=<<B>ER diagram v2 - S4 Event Ticketing (schema ticket), matches sql/01_schema.sql</B>'
    '<BR/><FONT POINT-SIZE="11">(min,max) next to an entity = how many related rows each instance of THAT '
    'entity has; min 1 = total participation, min 0 = partial. Double border = weak entity; thick double line = '
    'identifying relationship; underlined = primary key; FK = foreign key; UK = other candidate key; '
    'conf. = confidential (BR12); derived = kept by a trigger; orange diamond = M:N relationship with '
    'attributes; d = disjoint specialization. Attributes are read from the built database.</FONT>>, fontsize=18];',
    ' node [fontname="Helvetica", fontsize=9];',
    ' edge [fontname="Helvetica", fontsize=8, dir=none, labelfontsize=8, labeldistance=2.2, labelangle=0];',
]
for table in sorted(columns):
    if table not in RELATIONSHIP_TABLES:
        lines.append(entity(table))

# specialization
lines += [
    '"ISA" [shape=circle, label="d", width=0.3, fixedsize=true, fontsize=10];',
    '"EVENT" -> "ISA" [penwidth=2, color="black:black", taillabel="(1,1)", labeldistance=1.8, '
    'label="specialization\\n(disjoint, total)"];',
] + [f'"ISA" -> "{s.upper()}" [headlabel="(1,1)", labeldistance=1.8];' for s in sorted(SUBTYPES)]


def diamond(table, title):
    attrs = [c for c in columns[table] if c not in ("performance_id", "category_code", "staff_id")]
    return (f'"{table.upper()}" [shape=diamond, style=filled, fillcolor="#fde9c9", '
            f'label="{title}\\nM:N\\n{", ".join(attrs)}", fontsize=8];')


lines += [
    diamond("price_list", "PRICE_LIST"),
    '"PERFORMANCE" -> "PRICE_LIST" [taillabel="(1,N)"];',
    '"TICKET_CATEGORY" -> "PRICE_LIST" [taillabel="(0,N)"];',
    diamond("usher_assignment", "USHER_ASSIGNMENT"),
    '"STAFF" -> "USHER_ASSIGNMENT" [taillabel="(0,N)"];',
    '"PERFORMANCE" -> "USHER_ASSIGNMENT" [taillabel="(0,N)"];',
    '"USHER_ASSIGNMENT" -> "SECTION" [style=dashed, headlabel="(0,N)", label="in section"];',
]

R = [
    ("VENUE", "HALL", "(1,N)", "(1,1)", "has"),
    ("HALL", "SECTION", "(1,N)", "(1,1)", "divided into"),
    ("TICKET_CATEGORY", "SECTION", "(0,N)", "(1,1)", "classifies"),
    ("ORGANIZER", "EVENT", "(0,N)", "(1,1)", "puts on"),
    ("EVENT", "PERFORMANCE", "(0,N)", "(1,1)", "has"),
    ("HALL", "PERFORMANCE", "(0,N)", "(1,1)", "hosts"),
    ("PERFORMANCE", "PERFORMANCE_SEAT", "(0,N)", "(1,1)", "has status rows"),
    ("SEAT", "PERFORMANCE_SEAT", "(0,N)", "(1,1)", "has status in"),
    ("PERFORMANCE_SEAT", "SEAT_STATUS_HISTORY", "(1,N)", "(1,1)", "logged in"),
    ("BOOKING", "PERFORMANCE_SEAT", "(0,N)", "(0,1)", "holds / bought"),
    ("BOOKING", "SEAT_STATUS_HISTORY", "(0,N)", "(0,1)", "caused"),
    ("CUSTOMER", "BOOKING", "(0,N)", "(1,1)", "makes"),
    ("STAFF", "BOOKING", "(0,N)", "(0,1)", "records (clerk)"),
    ("PERFORMANCE", "BOOKING", "(0,N)", "(1,1)", "booked for"),
    ("SEAT", "BOOKING_LINE", "(0,N)", "(1,1)", "reserved by"),
    ("BOOKING", "PROMO_REDEMPTION", "(0,1)", "(1,1)", "uses"),
    ("PROMO_CODE", "PROMO_REDEMPTION", "(0,N)", "(1,1)", "redeemed as"),
    ("STAFF", "PROMO_CODE", "(0,N)", "(0,1)", "creates"),
    ("BOOKING", "PAYMENT", "(0,N)", "(1,1)", "paid by"),
    ("STAFF", "PAYMENT", "(0,N)", "(0,1)", "takes (clerk)"),
    ("BOOKING", "REFUND", "(0,N)", "(1,1)", "refunded by"),
    ("STAFF", "REFUND", "(0,N)", "(0,1)", "approves"),
    ("BOOKING_LINE", "CHECK_IN", "(0,1)", "(1,1)", "checked in as"),
    ("STAFF", "CHECK_IN", "(0,N)", "(1,1)", "performs (door)"),
    ("VENUE", "STAFF", "(0,N)", "(0,1)", "works at"),
]
lines += [rel(*r) for r in R]
lines += [
    rel("SECTION", "SEAT", "(1,N)", "(1,1)", "contains", identifying=True),
    rel("BOOKING", "BOOKING_LINE", "(0,N)", "(1,1)", "consists of", identifying=True),
    '"STAFF" -> "STAFF" [taillabel="(0,N) supervisor", headlabel="(0,1) subordinate", '
    'label="supervises (recursive)", labeldistance=2.2];',
    "}",
]
OUT.write_text("\n".join(lines) + "\n")
print(f"wrote {OUT} ({len(columns)} tables)")
