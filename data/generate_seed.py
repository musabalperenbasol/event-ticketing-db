#!/usr/bin/env python3
"""Generates sql/06_seed.sql: the sample data of the Ladin Tickets database.

    python3 data/generate_seed.py            # writes sql/06_seed.sql

The output is deterministic (fixed random seed), so running the script again
gives the same file. Only the standard library is used.

Reference data written here:
  6 venues in 6 cities, 12 halls, sections and > 2,500 seats, 4 ticket
  categories, 10 organizers, 40 events (concerts, theatre plays, film
  screenings), 120 performances in 2026 with full price lists and opened seat
  maps, a few blocked seats, 300 customers, 35 staff.

Transactional data, simulated up to SNAPSHOT (10 Dec 2026 12:00):
  ~1,400 bookings with ~3,500 lines in every status (busiest performance
  months: spring and December, four performances over 90 % sold), 12 promo
  codes with ~200 redemptions, ~1,300 payments, ~85 refunds, ~2,500
  check-ins, 190 usher assignments. Every step goes through the triggers
  (see BOOKING_SQL); sql/08_checks.sql checks the result.

Identity columns are never given: rows refer to each other through their
natural keys (venue_code, hall_code, event_code, ...), so the file does not
depend on the generated id values. Seat maps and blocked seats are inserted as
seat_status_history rows, so they go through trigger 1 like every later change.
"""

import random
import unicodedata
from datetime import date, datetime, timedelta
from pathlib import Path

SEED = 2026
OUT = Path(__file__).resolve().parent.parent / "sql" / "06_seed.sql"

rng = random.Random(SEED)


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def q(value):
    """SQL literal."""
    if value is None:
        return "NULL"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return str(value)
    if isinstance(value, datetime):
        return "'" + value.strftime("%Y-%m-%d %H:%M:%S") + "+03'"
    if isinstance(value, date):
        return "'" + value.isoformat() + "'"
    return "'" + str(value).replace("'", "''") + "'"


def values(rows):
    return ",\n".join("  (" + ", ".join(q(v) for v in row) + ")" for row in rows)


def insert(table, columns, rows):
    return f"INSERT INTO {table} ({', '.join(columns)}) VALUES\n{values(rows)};\n"


def ascii_slug(text):
    """'Çağla Öztürk' -> 'cagla.ozturk' for e-mail addresses."""
    text = text.replace("ı", "i").replace("İ", "I")
    text = unicodedata.normalize("NFKD", text).encode("ascii", "ignore").decode()
    return text.lower().replace(" ", "")


def weighted(pairs):
    items, weights = zip(*pairs)
    return rng.choices(items, weights=weights, k=1)[0]


# ---------------------------------------------------------------------------
# Venues, halls, sections, seats
# ---------------------------------------------------------------------------

CATEGORIES = [
    ("VIP", "VIP", 1),
    ("CAT1", "Category 1", 2),
    ("CAT2", "Category 2", 3),
    ("CAT3", "Category 3", 4),
]

# code, name, city, address, partner
VENUES = [
    ("IST-01", "Ladin Sahne Kadıköy", "İstanbul", "Caferağa Mah. Moda Cad. No:42, Kadıköy", False),
    ("ANK-01", "Ladin Sahne Kızılay", "Ankara", "Kızılay Mah. Atatürk Blv. No:118, Çankaya", False),
    ("IZM-01", "Kordon Kültür Merkezi", "İzmir", "Alsancak Mah. Atatürk Cad. No:210, Konak", True),
    ("BUR-01", "Ladin Sahne Nilüfer", "Bursa", "Konak Mah. Kültür Sok. No:7, Nilüfer", False),
    ("ANT-01", "Konyaaltı Açıkhava ve Sahne", "Antalya", "Liman Mah. Akdeniz Blv. No:55, Konyaaltı", True),
    ("ESK-01", "Porsuk Sanat Merkezi", "Eskişehir", "Arifiye Mah. İsmet İnönü Cad. No:31, Tepebaşı", True),
]

# Two halls per venue. Big halls hold concerts and theatre, small halls theatre
# and film screenings. (section code, name, category, rows, seats per row)
BIG_HALL = [
    ("VIP", "VIP Loca", "VIP", 2, 18),
    ("PAR", "Parter", "CAT1", 8, 20),
    ("BAL", "Balkon", "CAT2", 5, 18),
    ("GAL", "Galeri", "CAT3", 3, 16),
]
SMALL_HALL = [
    ("VIP", "Ön Sıra", "VIP", 1, 12),
    ("PAR", "Parter", "CAT1", 6, 14),
    ("BAL", "Balkon", "CAT2", 3, 12),
]


def build_halls():
    halls = []      # (hall_code, venue_code, name, size)
    sections = []   # (hall_code, section_code, name, category, rows, per_row)
    for vcode, vname, city, *_ in VENUES:
        prefix = vcode.replace("-", "")
        for hno, (size, hname, layout) in enumerate(
                [("BIG", "Büyük Salon", BIG_HALL), ("SMALL", "Küçük Salon", SMALL_HALL)], start=1):
            hcode = f"{prefix}-H{hno}"
            halls.append((hcode, vcode, hname, size))
            for scode, sname, cat, rows, per_row in layout:
                # small, deterministic differences between venues
                rows_here = rows + (1 if rng.random() < 0.35 else 0)
                per_row_here = per_row + rng.choice([0, 0, 2])
                sections.append((hcode, scode, sname, cat, rows_here, per_row_here))
    return halls, sections


# ---------------------------------------------------------------------------
# Organizers and events
# ---------------------------------------------------------------------------

# name, kind, city
ORGANIZERS = [
    ("Boğaz Prodüksiyon", "PRODUCTION", "İstanbul"),
    ("Kavak Tiyatro Topluluğu", "PRODUCTION", "Ankara"),
    ("Ege Sahne Yapım", "PRODUCTION", "İzmir"),
    ("Mavi Nota Organizasyon", "PROMOTER", "İstanbul"),
    ("Anadolu Konser Ajansı", "PROMOTER", "Ankara"),
    ("Akdeniz Etkinlik", "PROMOTER", "Antalya"),
    ("Yeşil Vadi Müzik", "PROMOTER", "Bursa"),
    ("Sinemaköy Dağıtım", "DISTRIBUTOR", "İstanbul"),
    ("Perde Film Dağıtım", "DISTRIBUTOR", "İzmir"),
    ("Porsuk Kültür Sanat", "PRODUCTION", "Eskişehir"),
]

# 16 concerts: title, artist, genre, duration
CONCERTS = [
    ("Bahar Akşamı Konseri", "Anadolu Rüzgârı", "Anadolu Rock", 120),
    ("Caz Gecesi", "Moda Caz Dörtlüsü", "Jazz", 110),
    ("Klasik Senfoni Akşamı", "Ladin Oda Orkestrası", "Classical", 100),
    ("Türk Sanat Müziği Konseri", "Ney ve Ud Topluluğu", "Turkish Classical", 120),
    ("Elektronik Gece", "Kuzey Işıkları", "Electronic", 150),
    ("Akustik Buluşma", "Defne Ekin Trio", "Acoustic", 90),
    ("Rock Festivali Turnesi", "Demir Kanatlar", "Rock", 140),
    ("Halk Müziği Akşamı", "Bozkır Sazları", "Turkish Folk", 110),
    ("Piyano Resitali", "Selin Aydoğan", "Classical", 90),
    ("Pop Yıldızları", "Yaz Yağmuru", "Pop", 120),
    ("Blues Akşamı", "Liman Blues Band", "Blues", 100),
    ("Yılbaşı Gala Konseri", "Ladin Oda Orkestrası", "Classical", 130),
    ("Latin Gecesi", "Salsa Kardeşler", "Latin", 120),
    ("Rap Sahnesi", "Beton Kalem", "Hip-hop", 100),
    ("Gitar Ustaları", "Kerem Tunalı ve Konukları", "Instrumental", 105),
    ("Barok Müzik Akşamı", "Galata Barok Topluluğu", "Classical", 95),
]

# 14 theatre plays: title, playwright, director, age limit, duration
PLAYS = [
    ("Hamlet", "William Shakespeare", "Aylin Karaca", 12, 170),
    ("Keşanlı Ali Destanı", "Haldun Taner", "Murat Erdem", 7, 150),
    ("Cimri", "Molière", "Zeynep Arslan", 7, 120),
    ("Bir Delinin Hatıra Defteri", "Nikolay Gogol", "Can Yücel Demir", 15, 80),
    ("Martı", "Anton Çehov", "Aylin Karaca", 12, 140),
    ("Ferhat ile Şirin", "Nâzım Hikmet", "Murat Erdem", 7, 135),
    ("Hisseli Harikalar Kumpanyası", "Haldun Taner", "Selda Uçar", 0, 130),
    ("Othello", "William Shakespeare", "Kaan Öztürk", 15, 160),
    ("Yaz Gecesi Rüyası", "William Shakespeare", "Selda Uçar", 7, 140),
    ("Vişne Bahçesi", "Anton Çehov", "Zeynep Arslan", 12, 150),
    ("Godot'yu Beklerken", "Samuel Beckett", "Kaan Öztürk", 12, 120),
    ("Kral Lear", "William Shakespeare", "Murat Erdem", 15, 175),
    ("Pinokyo", "Carlo Collodi (uyarlama)", "Selda Uçar", 0, 75),
    ("Hastalık Hastası", "Molière", "Can Yücel Demir", 7, 110),
]

# 10 film screenings: event title, film title, language, subtitled, duration
FILMS = [
    ("Klasikler Haftası: Metropolis", "Metropolis", "de", True, 150),
    ("Sessiz Sinema Gecesi", "The General", "en", True, 80),
    ("Türk Sineması Klasikleri: Susuz Yaz", "Susuz Yaz", "tr", False, 90),
    ("Fransız Filmleri Haftası", "Les Quatre Cents Coups", "fr", True, 100),
    ("Belgesel Akşamı: Denizler", "Mavi Derinlik", "tr", False, 85),
    ("Animasyon Matinesi", "Küçük Fener", "tr", False, 75),
    ("İtalyan Sineması", "Ladri di biciclette", "it", True, 95),
    ("Kısa Film Seçkisi", "Kısa Filmler 2026", "tr", False, 90),
    ("Japon Sineması Gecesi", "Tokyo Monogatari", "ja", True, 140),
    ("Bilim Kurgu Klasikleri", "Solaris", "ru", True, 170),
]


def build_organizers():
    rows = []
    tax_numbers = set()
    for i, (name, kind, city) in enumerate(ORGANIZERS, start=1):
        while True:
            tax_no = str(rng.randint(1_000_000_000, 9_999_999_999))
            if tax_no not in tax_numbers:
                tax_numbers.add(tax_no)
                break
        commission = {"PRODUCTION": rng.choice([8.00, 10.00, 12.50]),
                      "PROMOTER": rng.choice([12.00, 15.00, 17.50]),
                      "DISTRIBUTOR": rng.choice([5.00, 6.50, 7.50])}[kind]
        fee = rng.choice([24000, 36000, 48000, 60000, 75000, 90000])
        start = date(2025, rng.choice([1, 3, 6, 9]), 1)
        end = date(start.year + 2, start.month, 1) - timedelta(days=1)
        rows.append((name, kind, tax_no, f"iletisim{i}@organizer{i}.example.com",
                     f"+90{rng.choice(['212', '216', '312', '232', '224', '242', '222'])}{rng.randint(1000000, 9999999)}",
                     city, commission, f"{fee}.00", start, end))
    return rows


def build_events():
    """Returns event rows and subtype rows; events are spread over organizers by kind."""
    by_kind = {
        "PRODUCTION": [o[0] for o in ORGANIZERS if o[1] == "PRODUCTION"],
        "PROMOTER": [o[0] for o in ORGANIZERS if o[1] == "PROMOTER"],
        "DISTRIBUTOR": [o[0] for o in ORGANIZERS if o[1] == "DISTRIBUTOR"],
    }
    events, concerts, plays, films = [], [], [], []
    n = 0
    for i, (title, artist, genre, dur) in enumerate(CONCERTS):
        n += 1
        code = f"E-{n:03d}"
        events.append((code, by_kind["PROMOTER"][i % 4], title, "CONCERT", dur,
                       f"{artist} sahnede: {genre.lower()} dinletisi."))
        concerts.append((code, artist, genre))
    for i, (title, writer, director, age, dur) in enumerate(PLAYS):
        n += 1
        code = f"E-{n:03d}"
        events.append((code, by_kind["PRODUCTION"][i % 4], title, "THEATRE", dur,
                       f"{writer} oyunu, yöneten {director}."))
        plays.append((code, writer, director, age))
    for i, (title, film, lang, sub, dur) in enumerate(FILMS):
        n += 1
        code = f"E-{n:03d}"
        events.append((code, by_kind["DISTRIBUTOR"][i % 2], title, "FILM", dur,
                       f"Gösterim: {film}" + (" (Türkçe altyazılı)." if sub else ".")))
        films.append((code, film, lang, sub))
    return events, concerts, plays, films


# ---------------------------------------------------------------------------
# Performances and price lists
# ---------------------------------------------------------------------------

# Relative weight of each month: busier in spring and December.
MONTH_WEIGHT = {1: 6, 2: 7, 3: 11, 4: 13, 5: 13, 6: 8, 7: 5, 8: 5, 9: 8, 10: 9, 11: 10, 12: 15}

# Base price for each category by kind (TRY).
BASE_PRICE = {
    "CONCERT": {"VIP": 2200, "CAT1": 1400, "CAT2": 900, "CAT3": 550},
    "THEATRE": {"VIP": 1200, "CAT1": 800, "CAT2": 550, "CAT3": 350},
    "FILM":    {"VIP": 350, "CAT1": 250, "CAT2": 200, "CAT3": 150},
}

PERFORMANCES_PER_EVENT_TOTAL = 120


def performances_per_event(n_events):
    counts = [2] * n_events                      # every event at least twice
    for _ in range(PERFORMANCES_PER_EVENT_TOTAL - sum(counts)):
        counts[rng.randrange(n_events)] += 1
    return counts


def build_performances(events, halls):
    big = [h[0] for h in halls if h[3] == "BIG"]
    small = [h[0] for h in halls if h[3] == "SMALL"]
    used = set()                                 # (hall_code, date): one performance per hall per day
    months = list(MONTH_WEIGHT)
    perf_rows, price_rows = [], []
    counts = performances_per_event(len(events))

    plan = []
    for (code, _org, _title, kind, dur, _desc), count in zip(events, counts):
        for _ in range(count):
            plan.append((code, kind, dur))
    rng.shuffle(plan)

    for code, kind, dur in plan:
        halls_ok = {"CONCERT": big, "THEATRE": big + small, "FILM": small}[kind]
        while True:
            hall = rng.choice(halls_ok)
            month = rng.choices(months, weights=[MONTH_WEIGHT[m] for m in months])[0]
            day = rng.randint(1, 28)
            d = date(2026, month, day)
            if (hall, d) not in used:
                used.add((hall, d))
                break
        weekend = d.weekday() >= 5
        hour, minute = {"CONCERT": (21, 0), "THEATRE": (20, 30), "FILM": (19, 0)}[kind]
        if weekend and kind != "CONCERT" and rng.random() < 0.4:
            hour, minute = 15, 0                 # weekend matinee
        starts = datetime(2026, month, day, hour, minute)
        ends = starts + timedelta(minutes=dur)
        perf_rows.append([starts, code, hall, ends, kind])

    perf_rows.sort(key=lambda r: (r[0], r[2]))
    result = []
    for n, (starts, code, hall, ends, kind) in enumerate(perf_rows, start=1):
        pcode = f"P-{n:04d}"
        result.append((pcode, code, hall, starts, ends))
        factor = rng.choice([0.9, 1.0, 1.0, 1.1, 1.2])
        if starts.month == 12 and starts.day >= 20:
            factor += 0.15                       # holiday season
        for cat, base in BASE_PRICE[kind].items():
            price = int(round(base * factor / 10.0)) * 10
            price_rows.append((pcode, cat, f"{price}.00"))
    return result, price_rows


# ---------------------------------------------------------------------------
# People
# ---------------------------------------------------------------------------

FIRST_F = ["Ayşe", "Fatma", "Zeynep", "Elif", "Merve", "Esra", "Büşra", "Selin", "Derya", "Ebru",
           "Gizem", "İrem", "Melis", "Nazlı", "Özge", "Pınar", "Seda", "Tuğba", "Yasemin", "Zehra",
           "Ceren", "Defne", "Ecrin", "Hande", "Damla", "Sevgi", "Gül", "Aslı", "Çağla", "Şeyma"]
FIRST_M = ["Mehmet", "Mustafa", "Ahmet", "Ali", "Hüseyin", "Hasan", "İbrahim", "Murat", "Emre", "Burak",
           "Can", "Cem", "Deniz", "Efe", "Kaan", "Kerem", "Onur", "Oğuz", "Serkan", "Tolga",
           "Uğur", "Volkan", "Yusuf", "Barış", "Berk", "Eren", "Gökhan", "Selim", "Şahin", "Ömer"]
LAST = ["Yılmaz", "Kaya", "Demir", "Şahin", "Çelik", "Yıldız", "Yıldırım", "Öztürk", "Aydın", "Özdemir",
        "Arslan", "Doğan", "Kılıç", "Aslan", "Çetin", "Kara", "Koç", "Kurt", "Özkan", "Şimşek",
        "Polat", "Korkmaz", "Erdoğan", "Güneş", "Aksoy", "Tekin", "Bulut", "Ünal", "Taş", "Uçar",
        "Erdem", "Karaca", "Başaran", "Güler", "Tunç", "Akın", "Sarı", "Coşkun", "Keskin", "Ateş"]

CUSTOMER_CITIES = [("İstanbul", 30), ("Ankara", 16), ("İzmir", 14), ("Bursa", 9), ("Antalya", 8),
                   ("Eskişehir", 7), ("Kocaeli", 5), ("Konya", 4), ("Adana", 3), ("Trabzon", 2),
                   ("Gaziantep", 2)]

MAIL_DOMAINS = ["example.com", "example.org", "example.net", "mail.example.com"]


def person_name():
    first = rng.choice(FIRST_F if rng.random() < 0.5 else FIRST_M)
    return first, rng.choice(LAST)


def build_customers(n=300):
    rows, emails, phones = [], set(), set()
    for _ in range(n):
        first, last = person_name()
        base = f"{ascii_slug(first)}.{ascii_slug(last)}"
        email, k = f"{base}@{rng.choice(MAIL_DOMAINS)}", 1
        while email in emails:
            k += 1
            email = f"{base}{k}@{rng.choice(MAIL_DOMAINS)}"
        emails.add(email)
        phone = None
        if rng.random() < 0.85:
            while True:
                phone = f"+905{rng.choice(['30', '32', '33', '35', '42', '44', '52', '55'])}{rng.randint(1000000, 9999999)}"
                if phone not in phones:
                    phones.add(phone)
                    break
        birth = None
        if rng.random() < 0.9:
            birth = date(1950, 1, 1) + timedelta(days=rng.randint(0, (date(2007, 12, 31) - date(1950, 1, 1)).days))
        registered = datetime(2024, 1, 1, 8, 0) + timedelta(minutes=rng.randint(0, 60 * 24 * 700))
        rows.append((first, last, email, phone, weighted(CUSTOMER_CITIES), birth, registered))
    rows.sort(key=lambda r: r[6])
    return rows


def build_staff():
    """35 staff members: 7 at the head office, 4-5 per venue."""
    rows = []          # staff_no, first, last, email, phone, job, venue_code, supervisor_no, hired_on
    used_emails = set()

    def add(job, venue, supervisor):
        no = f"S-{len(rows) + 1:03d}"
        first, last = person_name()
        email = f"{ascii_slug(first)}.{ascii_slug(last)}@ladin-tickets.example"
        k = 1
        while email in used_emails:
            k += 1
            email = f"{ascii_slug(first)}.{ascii_slug(last)}{k}@ladin-tickets.example"
        used_emails.add(email)
        phone = f"+905{rng.choice(['30', '32', '42', '55'])}{rng.randint(1000000, 9999999)}"
        hired = date(2018, 1, 1) + timedelta(days=rng.randint(0, 365 * 7))
        rows.append((no, first, last, email, phone, job, venue, supervisor, hired))
        return no

    head = add("ADMIN", None, None)
    add("FINANCE_OFFICER", None, head)
    add("FINANCE_OFFICER", None, head)
    add("MARKETING_OFFICER", None, head)
    add("MARKETING_OFFICER", None, head)
    add("EVENT_PLANNER", None, head)
    add("EVENT_PLANNER", None, head)
    for vcode, *_ in VENUES:
        manager = add("MANAGER", vcode, head)
        add("BOX_OFFICE_CLERK", vcode, manager)
        add("DOOR_STAFF", vcode, manager)
        add("USHER", vcode, manager)
        if vcode in ("IST-01", "ANK-01", "IZM-01", "BUR-01"):
            add("USHER", vcode, manager)
    # the head of the company was hired first
    rows[0] = rows[0][:8] + (date(2015, 3, 1),)
    return rows


# ---------------------------------------------------------------------------
# Bookings (transactional data)
#
# The bookings are simulated performance by performance, in the order of their
# hold times, so that a seat is only taken while it is free: a seat becomes
# free again when the booking holding it expires or is cancelled. Every change
# becomes a "step" (HOLD, CONFIRM, EXPIRE, CANCEL, ...) with a time; the SQL
# replays all steps in time order through the triggers, so the seat history
# of every seat is written in the right order.
#
# A separate random generator is used, so the reference data above stays the
# same whatever is changed here.
# ---------------------------------------------------------------------------

trx = random.Random(SEED + 1)

# The data is a picture of the system at this moment: nothing happens later,
# performances after it are still on sale.
SNAPSHOT = datetime(2026, 12, 10, 12, 0)
FOREVER = datetime(9999, 1, 1)

HOLD_MINUTES = 10
BOOKING_SIZE = [(1, 20), (2, 40), (3, 14), (4, 16), (5, 5), (6, 5)]
CATEGORY_WISH = {"VIP": 10, "CAT1": 40, "CAT2": 30, "CAT3": 20}

# Step order for steps at the same moment: a seat released at 12:00 can be
# held by another booking at 12:00.
STEP_ORDER = {"EXPIRE": 1, "CANCEL": 1, "HOLD": 2, "PAY": 3, "CONFIRM": 4, "REFUND": 5, "CHECK_IN": 6}


def seconds(a, b):
    return int((b - a).total_seconds())


def at_least(t, lower):
    return t if t >= lower else lower


def seat_layout(sections):
    """hall_code -> list of seats (section_code, category, row_label, seat_number)."""
    layout = {}
    for hall, scode, _name, cat, n_rows, per_row in sections:
        for r in range(1, n_rows + 1):
            for n in range(1, per_row + 1):
                layout.setdefault(hall, []).append((scode, cat, chr(64 + r), n))
    return layout


def blocked_seats(layout, hall):
    """The mixing-desk seats blocked for concerts (same rule as in the seed SQL)."""
    par = [s for s in layout[hall] if s[0] == "PAR"]
    last_row = max(s[2] for s in par)
    return {s for s in par if s[2] == last_row and 9 <= s[3] <= 12}


def pick_seats(free, n):
    """n seats from the free ones: next to each other in one row if possible."""
    wish = trx.choices(list(CATEGORY_WISH), weights=list(CATEGORY_WISH.values()))[0]
    by_row = {}
    for s in free:
        if s[1] == wish:
            by_row.setdefault((s[0], s[2]), []).append(s)
    rows = list(by_row.values())
    trx.shuffle(rows)
    for row in rows:
        row.sort(key=lambda s: s[3])
        for i in range(len(row) - n + 1):
            run = row[i:i + n]
            if run[-1][3] - run[0][3] == n - 1:
                return run
    for row in rows:
        if len(row) >= n:
            return row[:n]
    return sorted(free, key=lambda s: (s[1], s[0], s[2], s[3]))[:n]


class Customers:
    """Customer choice: some customers book much more often than others, and
    most bookings come from customers living in the venue's city."""

    def __init__(self, rows):
        self.rows = [(r[2], r[4], r[6], trx.paretovariate(1.6)) for r in rows]   # email, city, registered, weight

    def pick(self, city, when):
        ok = [r for r in self.rows if r[2] < when]
        local = [r for r in ok if r[1] == city]
        pool = local if local and trx.random() < 0.7 else ok
        return trx.choices(pool, weights=[r[3] for r in pool])[0][0]


def hold_time(starts, channel):
    """When a booking for a performance starting at `starts` is made.
    Most bookings come in the last weeks; sales opened 90 days before."""
    days = 88 * trx.random() ** 1.7
    t = starts - timedelta(days=days)
    if channel == "BOX_OFFICE":                        # box office: open 10:00-20:00
        t = t.replace(hour=trx.randint(10, 19), minute=trx.randint(0, 59))
    t = t.replace(second=trx.randint(0, 59), microsecond=0)
    if t > starts - timedelta(minutes=40):
        t = starts - timedelta(minutes=trx.randint(40, 120), seconds=trx.randint(0, 59))
    return at_least(t, starts - timedelta(days=88))


def build_bookings(performances, events, halls, sections, customers, staff):
    kind_of = {e[0]: e[3] for e in events}
    month_weight = MONTH_WEIGHT
    venue_of = {h[0]: h[1] for h in halls}
    city_of = {v[0]: v[2] for v in VENUES}
    clerk_of = {s[6]: s[0] for s in staff if s[5] == "BOX_OFFICE_CLERK"}
    layout = seat_layout(sections)
    people = Customers(customers)

    past = [p for p in performances if p[3] < SNAPSHOT]
    # Sold-out performances: three in small halls and one concert in a big hall.
    small_past = [p[0] for p in past if p[2].endswith("H2")]
    big_concerts = [p[0] for p in past if kind_of[p[1]] == "CONCERT"]
    sold_out = set(trx.sample(small_past, 3)) | {trx.choice(big_concerts)}

    bookings = []        # dicts, numbered later in hold-time order
    for pcode, ecode, hall, starts, _ends in performances:
        kind = kind_of[ecode]
        seats = list(layout[hall])
        if kind == "CONCERT":
            blocked = blocked_seats(layout, hall)
            seats = [s for s in seats if s not in blocked]
        free_from = {s: starts - timedelta(days=90) for s in seats}
        venue = venue_of[hall]

        if pcode in sold_out:
            target = int(len(seats) * trx.uniform(0.93, 0.97))
        else:
            target = int(len(seats) * trx.uniform(0.03, 0.12) * (month_weight[starts.month] / 10) ** 1.8)

        # Enough tries to reach the target, as about one booking in eight
        # expires or is cancelled. Tries after the snapshot are dropped (the
        # performance is still on sale); a sold-out hall stops the loop.
        # A sold-out performance gets extra tries, so that the seats of failed
        # holds are booked again.
        tries, planned = [], 0
        while planned < target / (0.7 if pcode in sold_out else 0.88):
            channel = "BOX_OFFICE" if trx.random() < 0.25 else "ONLINE"
            size = trx.choices(*zip(*BOOKING_SIZE))[0]
            tries.append((hold_time(starts, channel), channel, size))
            planned += size
        tries.sort()
        if starts > SNAPSHOT and trx.random() < 0.5:   # a few holds running right now
            tries.append((SNAPSHOT - timedelta(minutes=trx.randint(1, 8), seconds=trx.randint(0, 59)), "ONLINE", 2))

        sold = 0
        for t, channel, size in tries:
            if t > SNAPSHOT or (sold >= target and t < SNAPSHOT - timedelta(minutes=20)):
                continue
            free = [s for s, f in free_from.items() if f <= t]
            n = min(size, len(free), max(target - sold, 1))
            if n == 0:
                continue
            chosen = pick_seats(free, n)
            b = {"pcode": pcode, "hall": hall, "starts": starts, "hold": t, "channel": channel,
                 "clerk": clerk_of[venue] if channel == "BOX_OFFICE" else None,
                 "email": people.pick(city_of[venue], t), "seats": chosen}

            r = trx.random()
            if t > SNAPSHOT - timedelta(minutes=20):
                b["status"] = "HELD"
                until = FOREVER
            elif r < 0.06:
                b["status"] = "EXPIRED"
                b["closed"] = t + timedelta(minutes=HOLD_MINUTES, seconds=trx.randint(0, 300))
                until = b["closed"]
            elif r < 0.10:
                b["status"] = "CANCELLED"
                b["closed"] = t + timedelta(seconds=trx.randint(60, 540))
                until = b["closed"]
            else:
                b["status"] = "CONFIRMED"
                b["confirmed"] = t + timedelta(seconds=trx.randint(90, 540))
                until = FOREVER
                # A few confirmed bookings are cancelled later (and refunded).
                latest = min(starts - timedelta(hours=2), SNAPSHOT)
                earliest = b["confirmed"] + timedelta(hours=1)
                if pcode not in sold_out and r > 0.93 and latest > earliest:
                    b["status"] = "CANCELLED"
                    b["closed"] = earliest + timedelta(seconds=trx.randint(0, seconds(earliest, latest)))
                    until = b["closed"]
                else:
                    sold += n
            for s in chosen:
                free_from[s] = until
            bookings.append(b)

    bookings.sort(key=lambda b: (b["hold"], b["pcode"]))
    for i, b in enumerate(bookings, start=1):
        b["code"] = f"B-{i:06d}"
    return bookings, sold_out


# ---------------------------------------------------------------------------
# Promo codes, payments, refunds
# ---------------------------------------------------------------------------

# code, description, discount %, valid from, valid to (exclusive), max redemptions, created by
PROMO_CODES = [
    ("ACILIS25", "Opening of online sales", 25, datetime(2025, 10, 1), datetime(2026, 1, 1), 40, "S-004"),
    ("KIS26", "Winter discount", 10, datetime(2026, 1, 1), datetime(2026, 3, 1), 60, "S-004"),
    ("SEVGILI26", "Valentine's week, two tickets", 15, datetime(2026, 2, 7), datetime(2026, 2, 16), 12, "S-005"),
    ("BAHAR26", "Spring season", 15, datetime(2026, 3, 1), datetime(2026, 6, 1), 90, "S-004"),
    ("CAZ20", "Jazz and blues nights", 20, datetime(2026, 3, 1), datetime(2026, 5, 1), 15, "S-005"),
    ("YAZ26", "Summer evenings", 12, datetime(2026, 6, 1), datetime(2026, 9, 1), 40, "S-005"),
    ("ERKEN15", "Early booking for the autumn season", 15, datetime(2026, 9, 1), datetime(2026, 12, 1), 60, "S-004"),
    ("EKIM25", "October weekend campaign", 25, datetime(2026, 10, 1), datetime(2026, 11, 1), 20, "S-005"),
    ("YILBASI26", "New Year's season", 20, datetime(2026, 12, 1), datetime(2027, 1, 1), 25, "S-004"),
    ("OGRENCI26", "Students, whole year", 20, datetime(2026, 1, 1), datetime(2027, 1, 1), 150, "S-005"),
    ("SADAKAT5", "Loyal customers", 5, datetime(2025, 10, 1), datetime(2027, 1, 1), 300, "S-004"),
    ("GALA50", "New Year's Eve gala", 50, datetime(2026, 12, 31), datetime(2027, 1, 1), 10, "S-004"),
]

REDEEM_AFTER = timedelta(seconds=30)        # the code is typed in 30 s after the hold starts


def add_promos(bookings):
    """About one booking in seven uses a promo code valid at that moment,
    never more often than the code allows (counted over all redemptions,
    also those of bookings that later expired or were cancelled, BR5).
    Short campaigns are advertised more, so codes with few redemptions are
    picked more often and some of them are used up."""
    used = {c[0]: 0 for c in PROMO_CODES}
    for b in bookings:                      # in hold-time order
        b["promo"] = None
        at = b["hold"] + REDEEM_AFTER
        if at > SNAPSHOT or trx.random() > 0.15:
            continue
        ok = [c for c in PROMO_CODES if c[3] <= at < c[4] and used[c[0]] < c[5]]
        if ok:
            code = trx.choices(ok, weights=[40 / c[5] for c in ok])[0][0]
            used[code] += 1
            b["promo"] = code
    return used


def trx_weighted(pairs):
    items, weights = zip(*pairs)
    return trx.choices(items, weights=weights, k=1)[0]


def card_reference():
    return f"AUTH{trx.randint(100000, 999999)}"


def add_payments(bookings):
    """Every booking that was confirmed is paid in full just before the
    confirmation, in one part or (sometimes) two. share = part of the total;
    the last part (share None) pays what is left."""
    for b in bookings:
        b["payments"] = []
        if "confirmed" not in b:
            continue
        last = b["confirmed"] - timedelta(seconds=trx.randint(5, 50))
        if b["channel"] == "ONLINE":
            plan = trx_weighted([((("CARD", None),), 88), ((("GIFT_VOUCHER", None),), 4),
                             ((("GIFT_VOUCHER", 0.3), ("CARD", None)), 8)])
        else:
            plan = trx_weighted([((("CASH", None),), 45), ((("CARD", None),), 45),
                             ((("CASH", 0.4), ("CARD", None)), 10)])
        for part, (method, share) in enumerate(plan, start=1):
            ref = {"CARD": card_reference(), "GIFT_VOUCHER": f"GV-{trx.randint(10000000, 99999999)}",
                   "CASH": None}[method]
            at = last - timedelta(seconds=20 * (len(plan) - part))
            b["payments"].append((part, share, method, ref, at, b["clerk"]))


def add_refunds(bookings):
    """Confirmed bookings cancelled later are refunded: in full if cancelled at
    least a week before the performance, else 90 % (10 % cancellation fee).
    One refund in five is paid in two parts. Refunds happen after the
    cancellation and not after the snapshot."""
    for b in bookings:
        b["refunds"] = []
        if not (b["status"] == "CANCELLED" and "confirmed" in b):
            continue
        rate = 1.0 if b["starts"] - b["closed"] >= timedelta(days=7) else 0.9
        reason = trx.choice(["customer cancelled", "date conflict", "illness", "travel plans changed"])
        if rate < 1:
            reason += " (10 % cancellation fee)"
        staff = b["clerk"] or trx.choice(["S-002", "S-003"])
        first = min(b["closed"] + timedelta(minutes=trx.randint(30, 3 * 24 * 60)), SNAPSHOT)
        if trx.random() < 0.2:
            second = min(first + timedelta(days=trx.randint(1, 5)), SNAPSHOT)
            b["refunds"] = [(1, round(rate / 2, 2), reason, first, staff),
                            (2, None, reason + ", second part", second, staff)]
        else:
            b["refunds"] = [(1, None, reason, first, staff)]
        b["refund_rate"] = rate


# ---------------------------------------------------------------------------
# Check-in and ushers
# ---------------------------------------------------------------------------

def add_check_ins(bookings, halls, staff):
    """For performances before the snapshot most confirmed bookings come to
    the door (some are no-shows and stay CONFIRMED). A group arrives together;
    now and then one ticket of a group is not used. Most arrive in the hour
    before the start, some come late."""
    venue_of = {h[0]: h[1] for h in halls}
    door_of = {s[6]: s[0] for s in staff if s[5] == "DOOR_STAFF"}
    for b in bookings:
        b["check_ins"] = []
        if b["status"] != "CONFIRMED" or b["starts"] >= SNAPSHOT or trx.random() < 0.06:
            continue
        if trx.random() < 0.08:
            arrive = b["starts"] + timedelta(minutes=trx.randint(1, 25), seconds=trx.randint(0, 59))
        else:
            arrive = b["starts"] - timedelta(minutes=trx.randint(5, 60), seconds=trx.randint(0, 59))
        arrive = max(arrive, b["confirmed"] + timedelta(minutes=1))
        gate = f"G{trx.randint(1, 4)}"
        door = door_of[venue_of[b["hall"]]]
        lines = list(range(1, len(b["seats"]) + 1))
        if len(lines) > 1 and trx.random() < 0.1:
            lines.remove(trx.choice(lines))
        for k, line in enumerate(lines):
            b["check_ins"].append((line, door, gate, arrive + timedelta(seconds=4 * k)))
        b["status"] = "CHECKED_IN"


def build_ushers(performances, halls, sections, staff):
    """Every usher of the venue works at each of its performances, each in a
    different section of the hall."""
    venue_of = {h[0]: h[1] for h in halls}
    sections_of = {}
    for hall, scode, *_ in sections:
        sections_of.setdefault(hall, []).append(scode)
    ushers = {}
    for st in staff:
        if st[5] == "USHER":
            ushers.setdefault(st[6], []).append(st[0])
    rows = []
    for pcode, _ecode, hall, _starts, _ends in performances:
        team = ushers[venue_of[hall]]
        for staff_no, scode in zip(team, trx.sample(sections_of[hall], len(team))):
            rows.append((pcode, staff_no, scode))
    return rows


def booking_steps(bookings):
    steps = []
    for b in bookings:
        steps.append((b["hold"], "HOLD", b["code"], None))
        for part, *_rest, at, _clerk in b["payments"]:
            steps.append((at, "PAY", b["code"], part))
        if "confirmed" in b:
            steps.append((b["confirmed"], "CONFIRM", b["code"], None))
        if b["status"] in ("EXPIRED", "CANCELLED"):
            steps.append((b["closed"], {"EXPIRED": "EXPIRE", "CANCELLED": "CANCEL"}[b["status"]], b["code"], None))
        for part, _share, _reason, at, _staff in b["refunds"]:
            steps.append((at, "REFUND", b["code"], part))
        if b["check_ins"]:
            steps.append((b["check_ins"][0][3], "CHECK_IN", b["code"], None))
    steps.sort(key=lambda s: (s[0], STEP_ORDER[s[1]], s[2], s[3] or 0))
    return [(t, i, action, code, part) for i, (t, action, code, part) in enumerate(steps, start=1)]


BOOKING_SQL = """\
-- Replay of all booking steps in time order. Every step goes through the
-- triggers: holding a seat is a history row (trigger 1), the line price comes
-- from the price list (trigger 3), confirming / expiring / cancelling is a
-- status update (trigger 2), which sells or releases the seats.
UPDATE seed_line sl
SET seat_id = s.seat_id
FROM seed_booking sb
JOIN performance p ON p.performance_code = sb.performance_code
JOIN section sc ON sc.hall_id = p.hall_id
JOIN seat s ON s.section_id = sc.section_id
WHERE sb.booking_code = sl.booking_code
  AND sc.section_code = sl.section_code
  AND s.row_label = sl.row_label
  AND s.seat_number = sl.seat_number;

DO $$
DECLARE
  s     record;
  b_id  integer;
  p_id  integer;
BEGIN
  FOR s IN SELECT * FROM seed_step ORDER BY at, step_no LOOP
    CASE s.action
      WHEN 'HOLD' THEN
        INSERT INTO booking (booking_code, customer_id, performance_id, channel, clerk_id, hold_started_at)
        SELECT sb.booking_code, c.customer_id, p.performance_id, sb.channel, st.staff_id, s.at
        FROM seed_booking sb
        JOIN customer c ON lower(c.email) = lower(sb.customer_email)
        JOIN performance p ON p.performance_code = sb.performance_code
        LEFT JOIN staff st ON st.staff_no = sb.clerk_no
        WHERE sb.booking_code = s.booking_code
        RETURNING booking_id, performance_id INTO STRICT b_id, p_id;

        INSERT INTO seat_status_history (performance_id, seat_id, new_status, booking_id, changed_at, changed_by, reason)
        SELECT p_id, sl.seat_id, 'HELD', b_id, s.at, 'seed', 'seat held'
        FROM seed_line sl
        WHERE sl.booking_code = s.booking_code
        ORDER BY sl.seat_id;

        INSERT INTO booking_line (booking_id, line_no, seat_id)
        SELECT b_id, sl.line_no, sl.seat_id
        FROM seed_line sl
        WHERE sl.booking_code = s.booking_code
        ORDER BY sl.line_no;

        -- discount_pct is copied from the code at redemption time (BR4, BR5)
        INSERT INTO promo_redemption (booking_id, promo_code_id, discount_pct, redeemed_at)
        SELECT b_id, pc.promo_code_id, pc.discount_pct, s.at + interval '30 seconds'
        FROM seed_booking sb
        JOIN promo_code pc ON pc.code = sb.promo_code
        WHERE sb.booking_code = s.booking_code;

      WHEN 'PAY' THEN
        -- a part with a share pays that share of the stored total (BR9);
        -- the last part pays what is still open
        INSERT INTO payment (booking_id, amount, method, reference, paid_at, clerk_id)
        SELECT b.booking_id,
               CASE WHEN sp.share IS NULL
                    THEN b.total_amount - coalesce((SELECT sum(amount) FROM payment x WHERE x.booking_id = b.booking_id), 0)
                    ELSE round(b.total_amount * sp.share, 2)
               END,
               sp.method, sp.reference, s.at, st.staff_id
        FROM seed_payment sp
        JOIN booking b ON b.booking_code = sp.booking_code
        LEFT JOIN staff st ON st.staff_no = sp.clerk_no
        WHERE sp.booking_code = s.booking_code AND sp.part_no = s.part_no;

      WHEN 'CONFIRM' THEN
        UPDATE booking SET status = 'CONFIRMED', confirmed_at = s.at
        WHERE booking_code = s.booking_code;

      WHEN 'EXPIRE' THEN
        UPDATE booking SET status = 'EXPIRED', closed_at = s.at
        WHERE booking_code = s.booking_code;

      WHEN 'CANCEL' THEN
        UPDATE booking SET status = 'CANCELLED', closed_at = s.at
        WHERE booking_code = s.booking_code;

      WHEN 'REFUND' THEN
        -- share = part of the amount paid; the last part refunds the rest of
        -- refund_rate * paid (BR8: never more than was paid)
        INSERT INTO refund (booking_id, amount, reason, refunded_at, staff_id)
        SELECT b.booking_id,
               CASE WHEN sr.share IS NULL
                    THEN round(paid.amount * sr.refund_rate, 2)
                         - coalesce((SELECT sum(amount) FROM refund x WHERE x.booking_id = b.booking_id), 0)
                    ELSE round(paid.amount * sr.share, 2)
               END,
               sr.reason, s.at, st.staff_id
        FROM seed_refund sr
        JOIN booking b ON b.booking_code = sr.booking_code
        CROSS JOIN LATERAL (SELECT sum(amount) AS amount FROM payment p WHERE p.booking_id = b.booking_id) paid
        LEFT JOIN staff st ON st.staff_no = sr.staff_no
        WHERE sr.booking_code = s.booking_code AND sr.part_no = s.part_no;

      WHEN 'CHECK_IN' THEN
        -- one row per ticket used; the first check-in moves the booking to
        -- CHECKED_IN (BR3)
        INSERT INTO check_in (booking_id, line_no, door_staff_id, gate, checked_in_at)
        SELECT b.booking_id, sc.line_no, st.staff_id, sc.gate, sc.at
        FROM seed_check_in sc
        JOIN booking b ON b.booking_code = sc.booking_code
        JOIN staff st ON st.staff_no = sc.door_staff_no
        WHERE sc.booking_code = s.booking_code
        ORDER BY sc.line_no;

        UPDATE booking SET status = 'CHECKED_IN'
        WHERE booking_code = s.booking_code;
    END CASE;
  END LOOP;
END;
$$;
"""


def booking_sql(bookings, steps):
    out = []
    w = out.append
    w("-- Bookings, simulated by data/generate_seed.py up to %s.\n" % SNAPSHOT.strftime("%Y-%m-%d %H:%M"))
    w("-- Promo codes (BR5)\n")
    w("INSERT INTO promo_code (code, description, discount_pct, valid_from, valid_to, max_redemptions, created_by)\n"
      "SELECT x.code, x.description, x.discount_pct, x.valid_from::timestamptz, x.valid_to::timestamptz,\n"
      "       x.max_redemptions, s.staff_id\n"
      "FROM (VALUES\n" + values(PROMO_CODES) +
      "\n) AS x (code, description, discount_pct, valid_from, valid_to, max_redemptions, staff_no)\n"
      "JOIN staff s USING (staff_no)\nORDER BY x.valid_from, x.code;\n\n")
    w("CREATE TEMP TABLE seed_booking (booking_code text PRIMARY KEY, customer_email text, performance_code text,\n"
      "                                channel text, clerk_no text, promo_code text) ON COMMIT DROP;\n")
    w("CREATE TEMP TABLE seed_line (booking_code text, line_no smallint, section_code text, row_label text,\n"
      "                             seat_number smallint, seat_id integer,\n"
      "                             PRIMARY KEY (booking_code, line_no)) ON COMMIT DROP;\n")
    w("CREATE TEMP TABLE seed_payment (booking_code text, part_no smallint, share numeric, method text,\n"
      "                                reference text, clerk_no text,\n"
      "                                PRIMARY KEY (booking_code, part_no)) ON COMMIT DROP;\n")
    w("CREATE TEMP TABLE seed_refund (booking_code text, part_no smallint, share numeric, refund_rate numeric,\n"
      "                               reason text, staff_no text,\n"
      "                               PRIMARY KEY (booking_code, part_no)) ON COMMIT DROP;\n")
    w("CREATE TEMP TABLE seed_check_in (booking_code text, line_no smallint, door_staff_no text, gate text,\n"
      "                                 at timestamptz, PRIMARY KEY (booking_code, line_no)) ON COMMIT DROP;\n")
    w("CREATE TEMP TABLE seed_step (at timestamptz, step_no integer PRIMARY KEY, action text, booking_code text,\n"
      "                             part_no smallint) ON COMMIT DROP;\n\n")
    w(insert("seed_booking", ["booking_code", "customer_email", "performance_code", "channel", "clerk_no", "promo_code"],
             [(b["code"], b["email"], b["pcode"], b["channel"], b["clerk"], b["promo"]) for b in bookings]) + "\n")
    w(insert("seed_line", ["booking_code", "line_no", "section_code", "row_label", "seat_number"],
             [(b["code"], i, s[0], s[2], s[3]) for b in bookings for i, s in enumerate(b["seats"], start=1)]) + "\n")
    w(insert("seed_payment", ["booking_code", "part_no", "share", "method", "reference", "clerk_no"],
             [(b["code"], part, share, method, ref, clerk)
              for b in bookings for part, share, method, ref, _at, clerk in b["payments"]]) + "\n")
    w(insert("seed_refund", ["booking_code", "part_no", "share", "refund_rate", "reason", "staff_no"],
             [(b["code"], part, share, b["refund_rate"], reason, staff)
              for b in bookings for part, share, reason, _at, staff in b["refunds"]]) + "\n")
    w(insert("seed_check_in", ["booking_code", "line_no", "door_staff_no", "gate", "at"],
             [(b["code"], line, door, gate, at)
              for b in bookings for line, door, gate, at in b["check_ins"]]) + "\n")
    w(insert("seed_step", ["at", "step_no", "action", "booking_code", "part_no"],
             [(t, i, a, c, part) for t, i, a, c, part in steps]) + "\n")
    w(BOOKING_SQL + "\n")
    return "".join(out)


# ---------------------------------------------------------------------------
# SQL output
# ---------------------------------------------------------------------------

def main():
    halls, sections = build_halls()
    organizers = build_organizers()
    events, concerts, plays, films = build_events()
    performances, prices = build_performances(events, halls)
    customers = build_customers()
    staff = build_staff()
    bookings, sold_out = build_bookings(performances, events, halls, sections, customers, staff)
    promo_uses = add_promos(bookings)
    add_payments(bookings)
    add_refunds(bookings)
    add_check_ins(bookings, halls, staff)
    steps = booking_steps(bookings)
    ushers = build_ushers(performances, halls, sections, staff)

    out = []
    w = out.append
    w("-- 06_seed.sql\n")
    w("-- Sample data for 1 January - 31 December 2026.\n")
    w("-- GENERATED by data/generate_seed.py (random seed %d). Do not edit by hand:\n" % SEED)
    w("-- change the generator and run it again.\n\n")
    w("SET search_path = ticket;\n")
    w("SET timezone = 'Europe/Istanbul';\n\n")
    w("BEGIN;\n\n")

    w("-- Ticket categories\n")
    w(insert("ticket_category", ["category_code", "name", "rank_order"], CATEGORIES) + "\n")

    w("-- Venues and halls\n")
    w(insert("venue", ["venue_code", "name", "city", "address", "is_partner"], VENUES) + "\n")
    w("INSERT INTO hall (venue_id, hall_code, name)\n"
      "SELECT v.venue_id, x.hall_code, x.name\n"
      "FROM (VALUES\n" + values([(h[0], h[1], h[2]) for h in halls]) +
      "\n) AS x (hall_code, venue_code, name)\nJOIN venue v USING (venue_code)\nORDER BY x.hall_code;\n\n")

    w("-- Sections, and their seats: rows A, B, ... with seats 1..n\n")
    w("CREATE TEMP TABLE seed_section (hall_code text, section_code text, name text, category_code text,\n"
      "                                n_rows int, per_row int) ON COMMIT DROP;\n")
    w(insert("seed_section", ["hall_code", "section_code", "name", "category_code", "n_rows", "per_row"], sections))
    w("INSERT INTO section (hall_id, section_code, name, category_code)\n"
      "SELECT h.hall_id, s.section_code, s.name, s.category_code\n"
      "FROM seed_section s JOIN hall h USING (hall_code)\n"
      "ORDER BY h.hall_id, s.section_code;\n\n")
    w("INSERT INTO seat (section_id, row_label, seat_number)\n"
      "SELECT sc.section_id, chr(64 + r), n\n"
      "FROM seed_section s\n"
      "JOIN hall h USING (hall_code)\n"
      "JOIN section sc ON sc.hall_id = h.hall_id AND sc.section_code = s.section_code\n"
      "CROSS JOIN generate_series(1, s.n_rows) AS r\n"
      "CROSS JOIN generate_series(1, s.per_row) AS n\n"
      "ORDER BY sc.section_id, r, n;\n\n")

    w("-- Organizers (commission rate and yearly fee are confidential, BR12)\n")
    w(insert("organizer", ["name", "kind", "tax_no", "email", "phone", "city", "commission_rate",
                           "contract_fee", "contract_start", "contract_end"], organizers) + "\n")

    w("-- Events and their subtype rows\n")
    w("INSERT INTO event (event_code, organizer_id, title, kind, duration_min, description)\n"
      "SELECT x.event_code, o.organizer_id, x.title, x.kind::event_kind, x.duration_min, x.description\n"
      "FROM (VALUES\n" + values(events) +
      "\n) AS x (event_code, organizer, title, kind, duration_min, description)\n"
      "JOIN organizer o ON o.name = x.organizer\nORDER BY x.event_code;\n\n")
    w("INSERT INTO concert (event_id, artist, genre)\n"
      "SELECT e.event_id, x.artist, x.genre FROM (VALUES\n" + values(concerts) +
      "\n) AS x (event_code, artist, genre) JOIN event e USING (event_code);\n\n")
    w("INSERT INTO theatre_play (event_id, playwright, director, age_limit)\n"
      "SELECT e.event_id, x.playwright, x.director, x.age_limit FROM (VALUES\n" + values(plays) +
      "\n) AS x (event_code, playwright, director, age_limit) JOIN event e USING (event_code);\n\n")
    w("INSERT INTO film_screening (event_id, film_title, language, subtitled)\n"
      "SELECT e.event_id, x.film_title, x.language, x.subtitled FROM (VALUES\n" + values(films) +
      "\n) AS x (event_code, film_title, language, subtitled) JOIN event e USING (event_code);\n\n")

    w("-- Performances in 2026 (busier in spring and December)\n")
    w("INSERT INTO performance (performance_code, event_id, hall_id, starts_at, ends_at)\n"
      "SELECT x.performance_code, e.event_id, h.hall_id, x.starts_at::timestamptz, x.ends_at::timestamptz\n"
      "FROM (VALUES\n" + values(performances) +
      "\n) AS x (performance_code, event_code, hall_code, starts_at, ends_at)\n"
      "JOIN event e USING (event_code)\nJOIN hall h USING (hall_code)\nORDER BY x.performance_code;\n\n")

    w("-- Full price list: one price per category for every performance\n")
    w("INSERT INTO price_list (performance_id, category_code, price)\n"
      "SELECT p.performance_id, x.category_code, x.price::numeric\n"
      "FROM (VALUES\n" + values(prices) +
      "\n) AS x (performance_code, category_code, price)\n"
      "JOIN performance p USING (performance_code)\nORDER BY p.performance_id, x.category_code;\n\n")

    w("-- Seat maps: sales open 90 days before the performance. One creation row\n"
      "-- per seat in seat_status_history; trigger 1 creates the current status\n"
      "-- (AVAILABLE) and counts seats_remaining.\n")
    w("INSERT INTO seat_status_history (performance_id, seat_id, new_status, changed_at, changed_by, reason)\n"
      "SELECT p.performance_id, s.seat_id, 'AVAILABLE', p.starts_at - interval '90 days', 'seed', 'sales opened'\n"
      "FROM performance p\n"
      "JOIN section sc ON sc.hall_id = p.hall_id\n"
      "JOIN seat s ON s.section_id = sc.section_id\n"
      "ORDER BY p.performance_id, s.seat_id;\n\n")

    w("-- Blocked seats: the mixing desk takes the middle of the last stalls row in\n"
      "-- big halls for concerts (blocked one day after sales open).\n")
    w("INSERT INTO seat_status_history (performance_id, seat_id, new_status, changed_at, changed_by, reason)\n"
      "SELECT p.performance_id, s.seat_id, 'BLOCKED', p.starts_at - interval '89 days', 'seed', 'mixing desk'\n"
      "FROM performance p\n"
      "JOIN event e ON e.event_id = p.event_id AND e.kind = 'CONCERT'\n"
      "JOIN section sc ON sc.hall_id = p.hall_id AND sc.section_code = 'PAR'\n"
      "JOIN seat s ON s.section_id = sc.section_id\n"
      "WHERE s.row_label = (SELECT max(row_label) FROM seat WHERE section_id = sc.section_id)\n"
      "  AND s.seat_number BETWEEN 9 AND 12\n"
      "ORDER BY p.performance_id, s.seat_id;\n\n")

    w("-- Customers\n")
    w(insert("customer", ["first_name", "last_name", "email", "phone", "city", "birth_date", "registered_at"],
             customers) + "\n")

    w("-- Staff: insert everyone, then link supervisors by staff number\n")
    w("INSERT INTO staff (staff_no, first_name, last_name, email, phone, job, venue_id, hired_on)\n"
      "SELECT x.staff_no, x.first_name, x.last_name, x.email, x.phone, x.job, v.venue_id, x.hired_on::date\n"
      "FROM (VALUES\n" + values([(r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[8]) for r in staff]) +
      "\n) AS x (staff_no, first_name, last_name, email, phone, job, venue_code, hired_on)\n"
      "LEFT JOIN venue v USING (venue_code)\nORDER BY x.staff_no;\n\n")
    w("UPDATE staff s SET supervisor_id = b.staff_id\n"
      "FROM (VALUES\n" + values([(r[0], r[7]) for r in staff if r[7]]) +
      "\n) AS x (staff_no, supervisor_no)\n"
      "JOIN staff b ON b.staff_no = x.supervisor_no\n"
      "WHERE s.staff_no = x.staff_no;\n\n")
    # The two demo login users of 05_security.sql work at ESK-01 (the venue of
    # the procedures demo); check_in_ticket finds the door staff by db_user.
    logins = [(r[0], "demo_box_office" if r[5] == "BOX_OFFICE_CLERK" else "demo_door")
              for r in staff if r[6] == "ESK-01" and r[5] in ("BOX_OFFICE_CLERK", "DOOR_STAFF")]
    w("-- Staff members with a login (05_security.sql)\n")
    w("UPDATE staff s SET db_user = x.db_user\n"
      "FROM (VALUES\n" + values(logins) +
      "\n) AS x (staff_no, db_user)\n"
      "WHERE s.staff_no = x.staff_no;\n\n")

    w(booking_sql(bookings, steps))

    w("-- Usher assignments: every usher of the venue, one section each\n")
    w("INSERT INTO usher_assignment (performance_id, staff_id, section_id, hall_id)\n"
      "SELECT p.performance_id, s.staff_id, sc.section_id, p.hall_id\n"
      "FROM (VALUES\n" + values(ushers) +
      "\n) AS x (performance_code, staff_no, section_code)\n"
      "JOIN performance p USING (performance_code)\n"
      "JOIN staff s USING (staff_no)\n"
      "JOIN section sc ON sc.hall_id = p.hall_id AND sc.section_code = x.section_code\n"
      "ORDER BY p.performance_id, s.staff_id;\n\n")

    w("COMMIT;\n\n")
    w("ANALYZE;\n")

    OUT.write_text("".join(out), encoding="utf-8")
    n_seats = sum(s[4] * s[5] for s in sections)
    print(f"wrote {OUT.relative_to(OUT.parent.parent)}: {len(halls)} halls, {n_seats} seats, "
          f"{len(events)} events, {len(performances)} performances, {len(customers)} customers, "
          f"{len(staff)} staff")
    print(f"  {len(bookings)} bookings, {sum(len(b['seats']) for b in bookings)} lines, "
          f"{len(steps)} steps, sold out: {', '.join(sorted(sold_out))}")
    print(f"  {sum(len(b['payments']) for b in bookings)} payments, {sum(len(b['refunds']) for b in bookings)} refunds, "
          f"{sum(promo_uses.values())} redemptions: "
          + ", ".join(f"{c[0]} {promo_uses[c[0]]}/{c[5]}" for c in PROMO_CODES))
    print(f"  {sum(len(b['check_ins']) for b in bookings)} check-ins, {len(ushers)} usher assignments")


if __name__ == "__main__":
    main()
