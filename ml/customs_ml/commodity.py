"""HS4 corpus preparation. No estimator or external evaluation is run here."""
from collections import Counter, defaultdict
from hashlib import sha256
from pathlib import Path
import json
import re

import pandas as pd
from sklearn.model_selection import GroupShuffleSplit

RAW = Path(__file__).resolve().parents[1] / "data/raw"
OUT = RAW.parents[1] / "artifacts/commodity"
SPLITS = ("train", "validation", "test")
SEED = 42
MIN_GROUPS = 20
HASHES = {
    "hs22_2012.xlsx": "a8bd784e704095b0bfebd645ca3b4b9b6b301f9b40d25711f78781755acdb32e",
    "hs22_2017.xlsx": "51709278bc1df0a4aebff6a33339547f519679a9a59d230774f26cb7c56f9f74",
}


def digest(path):
    return sha256(path.read_bytes()).hexdigest()


from zipfile import ZipFile
from xml.etree import ElementTree as ET
def sheets(path):
    with ZipFile(path) as book:
        shared = [''.join(t.text or '' for t in s.iterfind('.//{*}t')) for s in ET.fromstring(book.read('xl/sharedStrings.xml'))]
        for i, sheet in enumerate(ET.fromstring(book.read('xl/workbook.xml')).find('{*}sheets'),1):
            rows = []
            for r in ET.fromstring(book.read(f'xl/worksheets/sheet{i}.xml')).iterfind('.//{*}row'):
                row = {}
                for c in r:
                    v = c.findtext('{*}v')
                    if v is not None:
                        row[c.get('r')[0]] = shared[int(v)] if c.get('t') == 's' else v
                rows.append(row)
            yield sheet.get('name'), rows


def mappings(year):
    """Invert all correlation edges, retaining only unambiguous HS4 destinations."""
    from research.commodity.audit import allowed
    if year == 2022:
        return {c: c[:4] for c in allowed}
    name, rows = list(sheets(RAW / f"hs22_{year}.xlsx"))[1]
    assert "Correlations" in name and str(year) in rows[1]["B"]
    targets = defaultdict(set)
    for row in rows[2:]:
        targets[row["B"]].add(row["A"])
    return {old: min(new)[:4] for old, new in targets.items()
            if new <= allowed and len({code[:4] for code in new}) == 1}


def normalize(series):
    return series.str.lower().str.replace(r"[\W_]+", " ", regex=True).str.strip()


def groups(frame, external):
    """Connect common rulings, identical texts and token-set Jaccard >= 0.85."""
    parent = list(range(len(frame)))

    def root(i):
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    def union(i, j):
        parent[root(i)] = root(j)

    keys = {}
    for i, ruling in enumerate(frame.ruling_number):
        union(i, keys.setdefault(ruling, i))
    unique = {}
    for i, text in enumerate(frame.norm):
        union(i, unique.setdefault(text, i))
    freq = Counter(word for text in unique for word in set(text.split()))
    index, tokens = defaultdict(list), {}
    edges, hits = 0, set()

    def candidates(words):
        # With Jaccard >= 17/20, each set must share at least ceil(17*n/20)
        # tokens. Therefore the rarest-first prefixes share their first common token.
        prefix = sorted(words, key=lambda w: (freq[w], w))[:len(words)*3//20+1]
        ids = {j for word in prefix for j in index[word]}
        matches = []
        for j in ids:
            other = tokens[j]
            if 20*min(len(words), len(other)) < 17*max(len(words), len(other)):
                continue
            if 37*len(words & other) >= 17*(len(words)+len(other)):
                matches.append(j)
        return prefix, matches

    for text, i in unique.items():
        words = set(text.split())
        prefix, matches = candidates(words)
        for j in matches:
            union(i, j)
        edges += len(matches)
        tokens[i] = words
        for word in prefix:
            index[word].append(i)
    for text in external:
        if text:
            hits.update(candidates(set(text.split()))[1])
    roots = [root(i) for i in range(len(frame))]
    return roots, edges, {root(i) for i in hits}, len(hits)


def partition(frame):
    def split(data, size):
        g = GroupShuffleSplit(n_splits=1, random_state=SEED, test_size=size)
        a, b = next(g.split(data, groups=data.group))
        return data.iloc[a], data.iloc[b]

    dev, test = split(frame, .15)
    train, val = split(dev, .15/.85)
    support = train.groupby("hs4").group.nunique()
    labels = sorted(support[support >= MIN_GROUPS].index)
    parts = [p.assign(split=s, supported=p.hs4.isin(labels))
             for p, s in zip([train, val, test], SPLITS)]
    return pd.concat(parts, ignore_index=True), labels


def sample_for_review(data):
    # Cover source periods and both head and long-tail headings, one product per decision.
    x = data.copy()
    x["frequency"] = x.groupby("hs4").hs4.transform("size")
    x["band"] = x.frequency.ge(100).map({True: "frequent", False: "tail"})
    pool = x.sample(frac=1, random_state=SEED).drop_duplicates("ruling_number")
    sample = pool.groupby(["edition", "band"], group_keys=False).sample(n=20, random_state=SEED)
    fields = ["row_id", "edition", "band", "ruling_number", "ruling_date", "model",
              "product_name", "product_description", "hs_code_digits", "hs4", "source_url"]
    return sample[fields].assign(official_status="pending", evidence="", reviewer_notes="")


def prepare():
    from research.commodity.audit import CODE, MARKER
    prior = json.loads((RAW.parents[1]/"research/commodity/audit.json").read_text())
    inputs = {f: prior["sha256"][f] for f in ("cbp_products.csv", "hs_reference.csv", "hscomp.jsonl")}
    inputs.update(HASHES)
    for name, value in inputs.items():
        if digest(RAW/name) != value:
            raise ValueError(f"Input changed: {name}")
    d = pd.read_csv(RAW/"cbp_products.csv", dtype=str, keep_default_na=False)
    d["row_id"] = d.index
    d["norm"] = normalize(d.product_description)
    dates = pd.to_datetime(d.ruling_date, errors="raise")
    d["year"] = dates.dt.year
    d["edition"] = pd.cut(d.year, [2011, 2016, 2021, 2026], labels=[2012, 2017, 2022]).astype(int)
    d["hs6_source"] = d.hs_code_digits.str[:6]
    d["hs4"] = ""
    for year in (2012, 2017, 2022):
        mask = d.edition == year
        d.loc[mask, "hs4"] = d.loc[mask, "hs6_source"].map(mappings(year)).fillna("")
    reasons = pd.Series("eligible", index=d.index)
    checks = [
        ("invalid_code", ~d.hs_code_digits.str.fullmatch(r"[0-9]{6}(?:[0-9]{2}){0,2}") |
         d.hs_code.str.replace(".", "", regex=False).ne(d.hs_code_digits)),
        ("special", d.hs6_source.str[:2].isin(["98","99"])),
        ("transition_buffer", d.year.isin([2012,2017,2022]) & dates.dt.month.le(2)),
        ("no_unique_heading", d.hs4.eq("")),
        ("metadata", d.in_metadata.ne("1")),
        ("blank", d.norm.eq("")),
        ("suspect", d.product_description.str.contains(CODE) | d.product_description.str.contains(MARKER) |
         d.product_description.str.contains(r"(?<!\d)\d{2}\.\d{2}(?!\d)") |
         pd.Series([bool(h and re.search(r"(?<!\d)"+h+r"(?!\d)", t))
                    for h,t in zip(d.hs6_source.str[:4], d.product_description)])),
    ]
    for reason, mask in checks:
        reasons.loc[mask & reasons.eq("eligible")] = reason
    x = d[reasons.eq("eligible")].reset_index(drop=True)
    conflict = x.groupby("norm").hs4.transform("nunique").gt(1)
    x = x[~conflict].reset_index(drop=True)
    # Read only unlabelled text for overlap checks. Never use external class information.
    names, full = [], []
    with (RAW/"hscomp.jsonl").open(encoding="utf8") as f:
        for line in f:
            record = json.loads(line)
            names.append(record["product_name"])
            attrs = json.loads(record["product_attributes"])
            full.append(names[-1]+" "+" ".join(map(str, attrs.values())))
    ext = set(normalize(pd.Series(names+full)))
    x["group"], near, blocked, hits = groups(x, ext)
    overlap = x.group.isin(blocked) | normalize(x.product_name).isin(set(normalize(pd.Series(names))))
    overlap = x.group.isin(x.loc[overlap, "group"])
    x = x[~overlap]
    repeats = int(x.norm.duplicated().sum())
    x = x.drop_duplicates("norm")
    data, labels = partition(x)
    summary = dict(inputs=inputs, seed=SEED, minimum_train_groups=MIN_GROUPS,
                   annotation_status="unverified", training_authorized=False,
                   raw=len(d), exclusions=reasons.value_counts().to_dict(),
                   conflicts=int(conflict.sum()), near_pairs=near, external_records=len(names),
                   external_description_hits=hits, overlap_rows=int(overlap.sum()), repeats=repeats,
                   rows=len(data), groups=int(data.group.nunique()), classes=int(data.hs4.nunique()),
                   remapped_headings=int((data.hs6_source.str[:4] != data.hs4).sum()),
                   supported_classes=len(labels), splits={})
    return data, labels, summary, pd.crosstab(d.year, reasons)

def freeze():
    data, labels, summary, counts = prepare()
    if (OUT/"manifest.json").exists():
        raise FileExistsError("Preserve the frozen snapshot. Use a new version directory.")
    OUT.mkdir(parents=True, exist_ok=True)
    train = data[data.split == "train"]
    support = train.groupby("hs4").group.nunique()
    coverage = pd.crosstab(data.hs4, data.split)
    coverage["train_groups"] = support.reindex(coverage.index, fill_value=0)
    coverage["supported"] = coverage.index.isin(labels)
    coverage.to_csv(OUT/"coverage.csv")
    counts.to_csv(OUT/"year_screening.csv")
    review = sample_for_review(data)
    review.to_csv(OUT/"review_120.csv", index=False)
    (OUT/"labels.json").write_text(json.dumps(labels, indent=2))
    for name in SPLITS:
        p = data[data.split == name]
        fields = ["row_id","group","ruling_number","year","hs6_source","hs4","supported","product_description"]
        p[fields].to_csv(OUT/f"{name}.csv", index=False)
        summary["splits"][name] = dict(rows=len(p), groups=p.group.nunique(),
              covered=int(p.supported.sum()), unsupported=int((~p.supported).sum()),
              unseen=int((~p.hs4.isin(support.index)).sum()))
    summary["files"] = {f.name:digest(f) for f in OUT.iterdir() if f.suffix in (".csv",".json")}
    (OUT/"manifest.json").write_text(json.dumps(summary, indent=2))
    print(summary["splits"])


class TemperaturePipeline:
    """A fitted raw-text pipeline with one validation-fitted temperature."""
    def __init__(self, pipeline, temperature):
        self.pipeline = pipeline
        self.temperature = temperature
        self.classes_ = pipeline.classes_

    def predict_proba(self, texts):
        return scale_probabilities(self.pipeline.predict_proba(texts), self.temperature)


def scale_probabilities(probabilities, temperature):
    import numpy as np
    from scipy.special import softmax
    return softmax(np.log(np.maximum(probabilities.astype(float), 1e-30))/temperature, axis=1)


def choose_policy(probs, gold, classes):
    """Maximize retained rows with at least 90% correct on validation, counting unknowns as errors."""
    import numpy as np
    ranked = np.argsort(-probs, axis=1, kind="stable")
    first, second = np.take_along_axis(probs, ranked[:, :2], axis=1).T
    correct = classes[ranked[:, 0]] == gold
    candidates = []
    for cutoff in range(0, 101, 2):
        for margin in (0, .05, .10, .20, .30):
            accept = (first >= cutoff/100) & (first-second >= margin)
            if accept.sum() >= 30 and correct[accept].mean() >= .90:
                candidates.append((int(accept.sum()), float(correct[accept].mean()), cutoff/100, margin))
    if not candidates:
        return 0, None, 1.01, 0
    return max(candidates)


def predict_one(package, description, declared_hs, top_k=5):
    """Compare a calibrated text prediction to a separately supplied declaration."""
    if not isinstance(description, str) or not description.strip():
        raise ValueError("A non-empty product description is required")
    if not isinstance(declared_hs, str) or not re.fullmatch(
            r"[0-9]{4}(?:[0-9]{2}){0,3}", declared_hs):
        raise ValueError("Supply a digit string of length 4, 6, 8 or 10")
    if not isinstance(top_k, int) or top_k < 1:
        raise ValueError("top_k must be positive")
    pipeline = package["calibrated_pipeline"]
    scores = pipeline.predict_proba([description])[0]
    ranked = sorted(zip(pipeline.classes_, scores, strict=True), key=lambda pair: -pair[1])
    code, confidence = ranked[0]
    supported = declared_hs[:4] in pipeline.classes_
    uncertain = (confidence < package["min_confidence"] or
                 confidence - ranked[1][1] < package["min_margin"])
    abstain = not supported or uncertain
    return dict(model_version=package["model_version"], classification_level="HS4",
                declared_hs_code=declared_hs, predicted_hs_code=str(code),
                top_k_predictions=[dict(hs4=str(k), confidence=float(p)) for k, p in ranked[:top_k]],
                confidence=float(confidence), abstained=bool(abstain),
                is_mismatch=None if abstain else bool(str(code) != declared_hs[:4]))


if __name__ == "__main__":
    freeze()
