"""Corpora with a laryngograph or EGG channel for laryngograph_pitch.py,
egg_octave.py and egg_voicing.py: download, checks, published references and
trackers. Nothing is redistributed.

PTDB-TUG  https://www2.spsc.tugraz.at/databases/PTDB-TUG/ (ODbL 1.0)
KEELE     doi:10.5281/zenodo.3920591 (non-commercial use)
FDA       https://www.cstr.ed.ac.uk/research/projects/fda/ (no licence stated;
          copyright of the University of Edinburgh)
SVD       doi:10.5281/zenodo.16874898 (CC BY 4.0)
AVID      https://zenodo.org/records/10524873 (CC BY 4.0)

Zip members are checked against their CRC-32 and each archive's listing
against a pinned SHA-256. Downloads are untrusted: keep CACHE outside the
repository and run the scripts with python -I.
"""
import contextlib
import csv
import functools
import hashlib
import http.client
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile
import time
import unicodedata
import urllib.error
import urllib.request
import wave
import zipfile
import zlib
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))

STEP = 0.010
FLOOR, CEILING = 75, 600
USER_AGENT = "openphon-validation (pitch_corpora.py)"
# No OPENPHON_* override reaches the binaries.
ENV = {k: v for k, v in os.environ.items() if not k.startswith("OPENPHON_")}

PTDB_URL = "https://www2.spsc.tugraz.at/databases/PTDB-TUG/SPEECH_DATA_ZIPPED.zip"
KEELE_URL = "https://zenodo.org/records/3920591/files/KEELE.zip?download=1"
KEELE_MD5 = "f5a87014bad14744660b90187de7d43f"
KEELE_SHA256 = "0c0292cf7838cf837bc6515fdbcdced0f725a47d7281e0280afdd87dab9e88c8"
FDA_URL = "https://www.cstr.ed.ac.uk/research/projects/fda/fda_eval.tar.gz"
FDA_SHA256 = "7f619d673c6ac09e698da9c57df76ad28f48638697fbfaf81db9759c6bd8b512"
SVD_RECORD = "https://zenodo.org/api/records/16874898"
AVID_URL = "https://zenodo.org/api/records/10524873/files/AVID.zip/content"
HELDOUT = HERE / "egg_octave_heldout.json"
POSITIONS = HERE / "reference_positions.json"  # written by reference_position.py
ZENODO_PAUSE = 0.6  # Zenodo allows about 133 requests a minute

PTDB_FRAME0 = 0.016   # centre of the 32 ms RAPT window of reference frame 0
KEELE_FRAME0 = 0.005  # centre of the first 10 ms block


def nfc(s):
    return unicodedata.normalize("NFC", s)


# SHA-256 of each archive's listing, "name<TAB>size<TAB>crc32" lines sorted by
# name (listing_digest).
PINS = {nfc(k): v for k, v in {
    "ptdb": "a11cea9a6f79fa6d0ab90e2574af1698538b43a43ebe7f83c1c03fc1e2e6ee3d",
    "avid": "be7840f8ce18846b7a88e5ebbe9977e0f2b10e12ada4ea42a5ec1d9117aa9168",
    "svd/healthy": "d42bc8f07d040c9c19a37d2c0b3f983b4910bfc0c1921e012338bc360dddba0a",
    "svd/Rekurrensparese": "2c637f344663149dba10a3582403e82d1587610e0256fd8934bc2016fa869fa0",
    "svd/Hyperfunktionelle_Dysphonie": "5f61de5e53c729628784b2f27d6fff219d09255ceb3b1a1035f81c5700393def",
    "svd/Laryngitis": "0b3877abe1f8b3f6f1c5dfae2f4850bfc9b5bd1d097e905b09573d388bc891c3",
    "svd/Funktionelle_Dysphonie": "146ee7505e12e79ba4581ec148af506836eedfb297ba26318f2621646b1a485d",
    "svd/Dysphonie": "d2c520b53ce80f59a62ea9c124535f88ae5bf28474273584cbc5ba6452536a33",
    "svd/Psychogene_Dysphonie": "a5987e80153a86e561f0b0631f35ce38d22e63b5b81ec476e452127797d73aa6",
    "svd/Kontaktpachydermie": "47ed8bdd5b6beaa17a6db5a4e05d9260f1569b27061fa3465701a6bd5a0548ab",
    "svd/Reinke_Ödem": "92dcf57cb0e0db5f4800efd86b5b01744e370fe83f905babd12d0203ee5f83d0",
}.items()}

ZIP_CHECK = "members against the archive's CRC-32; archive listing against PINS"
CORPUS_INFO = {
    "ptdb": {"corpus": "PTDB-TUG", "url": "https://www2.spsc.tugraz.at/databases/PTDB-TUG/",
             "licence": "Open Database License 1.0; contents under the Database Contents License 1.0",
             "check": ZIP_CHECK},
    "keele": {"corpus": "KEELE pitch database, JBOF copy", "url": "https://zenodo.org/records/3920591",
              "doi": "10.5281/zenodo.3920591", "licence": "Zenodo 'other-nc'; free for non-commercial use",
              "check": "KEELE.zip against the record's MD5 and its SHA-256"},
    "fda": {"corpus": "FDA evaluation database", "url": "https://www.cstr.ed.ac.uk/research/projects/fda/",
            "licence": "none stated; fetched for scoring, not redistributed",
            "check": "fda_eval.tar.gz against the SHA-256 of its first download (30 October 2026)"},
    "svd": {"corpus": "Saarbrücken Voice Database", "url": "https://zenodo.org/records/16874898",
            "doi": "10.5281/zenodo.16874898", "licence": "CC BY 4.0", "check": ZIP_CHECK},
    "avid": {"corpus": "Aalto Vocal Intensity Database", "url": "https://zenodo.org/records/10524873",
             "licence": "CC BY 4.0", "check": ZIP_CHECK},
}


def _eco():
    import egg_corpora
    return egg_corpora


def _ec():
    import egg_check
    return egg_check


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 22), b""):
            h.update(b)
    return h.hexdigest()


def crc32(path):
    c = 0
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 22), b""):
            c = zlib.crc32(b, c)
    return c


# HTTP

def _retrying(raw, url, a, b, pause, tries=8):
    for k in range(tries):
        if pause:
            time.sleep(pause)
        try:
            return raw(url, a, b)
        except http.client.IncompleteRead:
            time.sleep(5 * (k + 1))
    raise RuntimeError(f"{url} {a}-{b}: incomplete reads")


def get(url, a=None, b=None, pause=0.0):
    """egg_corpora.get with a pause before each request, and retries when a
    long read ends early."""
    return _retrying(_eco().get, url, a, b, pause)


@contextlib.contextmanager
def paced(pause):
    """egg_corpora.fetch_entries reading through get() above."""
    eco = _eco()
    original = eco.get
    eco.get = lambda url, a=None, b=None, tries=12: _retrying(original, url, a, b, pause)
    try:
        yield
    finally:
        eco.get = original


def download(url, dest, tries=8, user_agent=USER_AGENT):
    delay = 5.0
    for _ in range(tries):
        try:
            request = urllib.request.Request(url, headers={"User-Agent": user_agent})
            with urllib.request.urlopen(request, timeout=300) as r:
                dest.write_bytes(r.read())
            return
        except urllib.error.HTTPError as e:
            if e.code not in (429, 500, 502, 503, 504):
                raise
            wait = float(e.headers.get("Retry-After", delay))
        except (urllib.error.URLError, TimeoutError, OSError, http.client.IncompleteRead):
            wait = delay
        time.sleep(wait)
        delay = min(delay * 2, 120)
    raise RuntimeError(f"{url} failed")


# Zip archives

def parse_central_directory(cd):
    """(name, compressed size, size, local header offset, method, CRC-32) of
    every entry."""
    out, p = [], 0
    while p < len(cd) and cd[p:p + 4] == b"PK\x01\x02":
        method = int.from_bytes(cd[p + 10:p + 12], "little")
        crc = int.from_bytes(cd[p + 16:p + 20], "little")
        csz = int.from_bytes(cd[p + 20:p + 24], "little")
        usz = int.from_bytes(cd[p + 24:p + 28], "little")
        nl, el, cl = (int.from_bytes(cd[p + k:p + k + 2], "little") for k in (28, 30, 32))
        off = int.from_bytes(cd[p + 42:p + 46], "little")
        name = cd[p + 46:p + 46 + nl].decode("utf-8", "replace")
        extra, q = cd[p + 46 + nl:p + 46 + nl + el], 0
        while q + 4 <= len(extra):
            hid, hl = int.from_bytes(extra[q:q + 2], "little"), int.from_bytes(extra[q + 2:q + 4], "little")
            if hid == 1:
                v, k = extra[q + 4:q + 4 + hl], 0
                if usz == 0xFFFFFFFF:
                    usz = int.from_bytes(v[k:k + 8], "little"); k += 8
                if csz == 0xFFFFFFFF:
                    csz = int.from_bytes(v[k:k + 8], "little"); k += 8
                if off == 0xFFFFFFFF:
                    off = int.from_bytes(v[k:k + 8], "little")
            q += 4 + hl
        if not name.startswith("__MACOSX"):
            out.append((name, csz, usz, off, method, crc))
        p += 46 + nl + el + cl
    return out


def zip_index(url, pause=0.0):
    _, h = get(url, 0, 0, pause)
    size = int(h["Content-Range"].split("/")[1])
    tail, _ = get(url, max(0, size - 65536 - 22), size - 1, pause)
    e = tail[tail.rfind(b"PK\x05\x06"):]
    n = int.from_bytes(e[10:12], "little")
    cs, co = int.from_bytes(e[12:16], "little"), int.from_bytes(e[16:20], "little")
    if 0xFFFFFFFF in (cs, co) or n == 0xFFFF:
        j = tail.rfind(b"PK\x06\x07")
        z64 = int.from_bytes(tail[j + 8:j + 16], "little")
        z, _ = get(url, z64, z64 + 55, pause)
        cs, co = int.from_bytes(z[40:48], "little"), int.from_bytes(z[48:56], "little")
    cd, _ = get(url, co, co + cs - 1, pause)
    return parse_central_directory(cd)


def listing_digest(entries):
    lines = sorted(f"{e[0]}\t{e[2]}\t{e[5]:08x}" for e in entries)
    return hashlib.sha256("\n".join(lines).encode()).hexdigest()


def checked_index(path, url, pin, pause=0.0):
    """The archive's index, read once into PATH and checked against PIN."""
    path = Path(path)
    if path.exists():
        idx = [tuple(e) for e in json.loads(path.read_text())]
    else:
        idx = zip_index(url, pause)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(idx))
    digest = listing_digest(idx)
    if pin is not None and digest != pin:
        raise ValueError(f"{url}: archive listing {digest} differs from the pinned {pin}")
    return idx


def fetch_members(url, entries, dst_of, pause=0.0, gap=8 << 20, block=256 << 20):
    """Entries into dst_of(name), checked against their CRC-32; a file that
    fails is fetched again once."""
    todo = []
    for e in entries:
        d = dst_of(e[0])
        if d.exists() and d.stat().st_size == e[2] and crc32(d) == e[5]:
            continue
        if d.exists():
            d.unlink()
        todo.append(e)
    if todo:
        with paced(pause):
            _eco().fetch_entries(url, [e[:5] for e in todo], dst_of, gap, block)
        bad = [e[0] for e in todo if crc32(dst_of(e[0])) != e[5]]
        if bad:
            raise ValueError(f"CRC-32 mismatch after download: {bad[:5]}")
    return len(todo)


# PTDB-TUG

def ptdb_index(cache):
    return checked_index(Path(cache) / "ptdb" / "index.json", PTDB_URL, PINS["ptdb"])


def ptdb_entries(idx, kinds, ids=None):
    """Members of the given kinds (MIC, LAR, REF) by utterance id."""
    out = {}
    for e in idx:
        p = Path(e[0])
        if len(p.parts) != 5 or p.parent.parent.name not in kinds or p.suffix not in (".wav", ".f0"):
            continue
        uid = p.stem.split("_", 1)[1]
        if ids is None or uid in ids:
            out.setdefault(uid, {})[p.parent.parent.name] = e
    return out


def ptdb_first30(idx):
    """egg_corpora.py's ptdb pairs: the first 30 laryngograph and microphone
    files of each speaker by sorted member name, where both are present."""
    by = {}
    for e in idx:
        p = Path(e[0])
        if p.suffix == ".wav" and p.parent.parent.name in ("MIC", "LAR"):
            by.setdefault((p.parent.name, p.parent.parent.name), []).append(e[0])
    first = {k: {Path(n).stem.split("_", 1)[1] for n in sorted(v)[:30]} for k, v in by.items()}
    return sorted(i for (spk, kind), s in first.items() if kind == "LAR"
                  for i in s if i in first.get((spk, "MIC"), ()))


def fetch_ptdb(cache, kinds, ids=None):
    """{id: {"speaker", "sex", kind: path}} for every utterance (or the given
    ids) with all the kinds, fetched into CACHE/ptdb/<kind>/<speaker>/."""
    cache = Path(cache)
    sel = ptdb_entries(ptdb_index(cache), kinds, None if ids is None else set(ids))
    sel = {u: k for u, k in sel.items() if all(x in k for x in kinds)}
    if ids is not None and len(sel) != len(set(ids)):
        raise ValueError(f"{len(set(ids)) - len(sel)} PTDB-TUG utterances are not in the archive")

    def dst(n):
        p = Path(n)
        return cache / "ptdb" / p.parent.parent.name / p.parent.name / p.name

    fetch_members(PTDB_URL, [e for k in sel.values() for e in k.values()], dst)
    out = {}
    for uid in sorted(sel):
        spk = uid.split("_")[0]
        out[uid] = {"speaker": spk, "sex": "female" if spk[0] == "F" else "male",
                    **{kind: dst(e[0]) for kind, e in sel[uid].items()}}
    return out


def ptdb_reference(path):
    """(times, F0, code) at the reference frames: F0 and voicing columns of
    RAPT on the laryngograph, frame i centred at i*10 ms + 16 ms."""
    r = np.loadtxt(path, ndmin=2)
    f0, vuv = r[:, 0], r[:, 1]
    if not np.all((f0 > 0) == (vuv > 0.5)):
        raise ValueError(f"{path}: F0 and voicing columns disagree")
    t = PTDB_FRAME0 + STEP * np.arange(len(f0))
    return t, np.where(vuv > 0.5, f0, 0.0), np.where(vuv > 0.5, "V", "U")


# KEELE

KEELE_FILES = ("signal.wav", "laryngograph.wav", "pitch.npy", "_metadata.json")


def fetch_keele(cache):
    """{passage: {"sex", "speech", "egg", "ref", "meta"}} from KEELE.zip."""
    root = Path(cache) / "keele"
    root.mkdir(parents=True, exist_ok=True)
    z = root / "KEELE.zip"
    if not z.exists() or sha256(z) != KEELE_SHA256:
        part = z.with_name(z.name + ".part")
        download(KEELE_URL, part)
        part.replace(z)
    if sha256(z) != KEELE_SHA256:
        raise ValueError("KEELE.zip: SHA-256 mismatch")
    if hashlib.md5(z.read_bytes()).hexdigest() != KEELE_MD5:
        raise ValueError("KEELE.zip: MD5 differs from the Zenodo record's")
    out = {}
    with zipfile.ZipFile(z) as zf:
        for name in zf.namelist():
            m = re.fullmatch(r"KEELE/([fm]\dnw0000)/([^/]+)", name)
            if not m or m.group(2) not in KEELE_FILES:
                continue
            d = root / m.group(1) / m.group(2)
            d.parent.mkdir(exist_ok=True)
            d.write_bytes(zf.read(name))
    for d in sorted(p for p in root.iterdir() if p.is_dir() and re.fullmatch(r"[fm]\dnw0000", p.name)):
        out[d.name] = {"sex": "female" if d.name[0] == "f" else "male", "speech": d / "signal.wav",
                       "egg": d / "laryngograph.wav", "ref": d / "pitch.npy", "meta": d / "_metadata.json"}
    if len(out) != 10:
        raise ValueError(f"KEELE: {len(out)} passages, expected 10")
    return out


def keele_reference(path):
    """(times, F0, code) of the published 10 ms blocks, block k centred at
    k*10 ms + 5 ms: 0 is unvoiced (U), negative values uncertain (X)."""
    v = np.load(path, allow_pickle=False)["pitch"].astype(float)
    t = KEELE_FRAME0 + STEP * np.arange(len(v))
    code = np.full(len(v), "U", dtype="<U1")
    code[v > 0] = "V"
    code[v < 0] = "X"
    return t, np.where(v > 0, v, 0.0), code


def keele_uncertain_kinds(path):
    """Numbers of uncertain blocks: -20000 Hz (voiced, laryngograph corrupted)
    and other negative values (laryngograph periodic, no clear speech)."""
    v = np.load(path, allow_pickle=False)["pitch"].astype(float)
    return int(np.sum(np.isclose(v, -20000.0))), int(np.sum((v < 0) & ~np.isclose(v, -20000.0)))


def keele_sentences(meta, min_samples):
    """(k, begin, end) in samples of the transcribed sentences of at least
    min_samples."""
    segs = json.loads(Path(meta).read_text())["transcription"]
    return [(k, s["begin"], s["end"]) for k, s in enumerate(segs) if s["end"] - s["begin"] >= min_samples]


# FDA

def fetch_fda(cache):
    """[{"id", "speaker", "sex", "wav", "fx", "lar"}] for the 100 sentences.
    The .sig speech, headerless 16-bit big-endian PCM at 20 kHz, is written as
    WAV."""
    root = Path(cache) / "fda"
    root.mkdir(parents=True, exist_ok=True)
    tgz = root / "fda_eval.tar.gz"
    if not tgz.exists() or sha256(tgz) != FDA_SHA256:
        part = tgz.with_name(tgz.name + ".part")
        download(FDA_URL, part)
        part.replace(tgz)
    if sha256(tgz) != FDA_SHA256:
        raise ValueError("fda_eval.tar.gz: SHA-256 differs from its first download")
    with tarfile.open(tgz) as t:
        for m in t.getmembers():
            if m.isfile() and re.fullmatch(r"(rl|sb)/(rl|sb)\d{3}\.(sig|lar|fx)", m.name):
                d = root / m.name
                d.parent.mkdir(exist_ok=True)
                d.write_bytes(t.extractfile(m).read())
    out = []
    for spk, sex in (("rl", "male"), ("sb", "female")):
        for sig in sorted((root / spk).glob("*.sig")):
            wav = root / "wav" / spk / f"{sig.stem}.wav"
            wav.parent.mkdir(parents=True, exist_ok=True)
            write_wav(wav, np.frombuffer(sig.read_bytes(), dtype=">i2").astype("<i2"), 20000)
            out.append({"id": sig.stem, "speaker": spk, "sex": sex, "wav": wav,
                        "fx": sig.with_suffix(".fx"), "lar": sig.with_suffix(".lar")})
    if len(out) != 100:
        raise ValueError(f"FDA: {len(out)} sentences, expected 100")
    return out


def read_fda_lar(path):
    return np.frombuffer(Path(path).read_bytes(), dtype=">i2").astype(float) / 32768, 20000


def fda_sections(path):
    """Voiced sections of an XMG .fx contour as arrays of (time s, F0 Hz), one
    point per laryngograph period. CTRL-L ends the header; "=" breaks a
    section."""
    body = Path(path).read_bytes().decode("latin-1").split("\x0c", 1)[1]
    sections, cur = [], []
    for line in body.splitlines():
        line = line.strip()
        if not line:
            continue
        if line.startswith("="):
            if cur:
                sections.append(np.array(cur))
            cur = []
            continue
        a, b = line.split()[:2]
        cur.append((float(a) / 1000.0, float(b)))
    if cur:
        sections.append(np.array(cur))
    return sections


def fda_on_grid(sections, grid):
    """Reference F0 and code at grid times, linearly interpolated within
    sections and unvoiced outside them."""
    f0 = np.zeros(len(grid))
    code = np.full(len(grid), "U", dtype="<U1")
    for s in sections:
        ts = s[:, 0]
        inside = (grid >= ts[0]) & (grid <= ts[-1])
        if len(ts) == 1:
            inside = np.isclose(grid, ts[0])
        f0[inside] = np.interp(grid[inside], ts, s[:, 1])
        code[inside] = "V"
    return f0, code


# Saarbrücken Voice Database

SVD_KINDS = {"vowel": "a_n", "sentence": "phrase"}


def svd_tag(key):
    return nfc(key)[:-4].replace(" ", "_")


def svd_links(cache):
    """{NFC file key: URL} of the Zenodo record, read once into CACHE."""
    p = Path(cache) / "svd" / "record_files.json"
    if not p.exists():
        data, _ = get(SVD_RECORD, pause=ZENODO_PAUSE)
        files = {nfc(f["key"]): f["links"]["self"] for f in json.loads(data)["files"]}
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(json.dumps(files, ensure_ascii=False, indent=0))
    return json.loads(p.read_text())


def fetch_svd(cache):
    """{(tag, session): {"vowel"/"sentence": (speech, egg)}, ...} and {(tag,
    session): sex} of the nine groups that egg_corpora.py reads."""
    cache = Path(cache)
    links = svd_links(cache)
    pairs, sex = {}, {}
    for g in _eco().SVD_GROUPS:
        tag = svd_tag(g)
        url = links[nfc(g)]
        idx = checked_index(cache / "svd" / f"index_{tag}.json", url, PINS[f"svd/{tag}"], ZENODO_PAUSE)
        names = {Path(e[0]).name: e for e in idx}
        sel = [e for e in idx if e[0].endswith(("-a_n.nsp", "-a_n-egg.egg", "-phrase.nsp", "-phrase-egg.egg"))
               or e[0] == "overview.csv"]
        dst = lambda n, t=tag: cache / "svd" / t / Path(n).name  # noqa: E731
        fetch_members(url, sel, dst, ZENODO_PAUSE)
        with open(dst("overview.csv"), encoding="utf-8", errors="replace") as f:
            for r in csv.DictReader(f):
                sex[(tag, r["AufnahmeID"])] = {"w": "female", "m": "male"}.get(r["Geschlecht"], "?")
        for n in sorted(names):
            for kind, pre in SVD_KINDS.items():
                if n.endswith(f"-{pre}.nsp") and f"{n[:-4]}-egg.egg" in names:
                    session = n.split("-")[0]
                    pairs.setdefault((tag, session), {})[kind] = (dst(n), dst(f"{n[:-4]}-egg.egg"))
    return pairs, sex


def heldout_selection():
    return json.loads(HELDOUT.read_text())


def fetch_heldout(cache, selection):
    """[(pair record, speech path, EGG path)] for every held-out pair, checked
    against the manifest's SHA-256 and fetched if missing."""
    root = Path(cache) / "svd_heldout"
    dst = lambda tag, member: root / tag / Path(member).name  # noqa: E731
    missing = {}
    for r in selection["pairs"]:
        for part in ("speech", "egg"):
            f = r[part]
            p = dst(r["zip"], f["member"])
            if not (p.exists() and p.stat().st_size == f["size"] and sha256(p) == f["sha256"]):
                missing.setdefault(r["zip_file"], []).append(f)
    if missing:
        links = svd_links(cache)
        for key, files in missing.items():
            tag = svd_tag(key)
            idx = {e[0]: e for e in zip_index(links[nfc(key)], ZENODO_PAUSE)}
            sel = []
            for f in files:
                e = idx[f["member"]]
                if (e[2], e[5]) != (f["size"], f["crc32"]):
                    raise ValueError(f"{key} {f['member']}: size or CRC-32 differs from the manifest")
                sel.append(e)
            fetch_members(links[nfc(key)], sel, lambda n, t=tag: dst(t, n), ZENODO_PAUSE, gap=1 << 20, block=4 << 20)
            for f in files:
                if sha256(dst(tag, f["member"])) != f["sha256"]:
                    raise ValueError(f"{f['member']}: SHA-256 differs from the manifest")
    return [(r, dst(r["zip"], r["speech"]["member"]), dst(r["zip"], r["egg"]["member"]))
            for r in selection["pairs"]]


# AVID

def fetch_avid(cache):
    """[(path, sex)] of every raw recording (egg_check.fetch with --all),
    each checked against the archive's CRC-32."""
    root = Path(cache) / "avid"
    chosen = _ec().fetch(root, every=True)
    idx = {Path(e[0]).name: e for e in checked_index(root / "index.json", AVID_URL, PINS["avid"], ZENODO_PAUSE)}
    for path, _ in chosen:
        e = idx[path.name]
        if path.stat().st_size != e[2] or crc32(path) != e[5]:
            raise ValueError(f"{path.name}: size or CRC-32 differs from the archive")
    return chosen


# Audio and trackers

def read_wav(path):
    """Samples of channel 0 as floats in [-1, 1), and the rate."""
    with wave.open(str(path)) as w:
        sr, ch, sw = w.getframerate(), w.getnchannels(), w.getsampwidth()
        raw = w.readframes(w.getnframes())
    if sw != 2:
        raise ValueError(f"{path}: {8 * sw}-bit samples")
    x = np.frombuffer(raw, dtype="<i2").astype(float) / 32768
    return (x.reshape(-1, ch)[:, 0] if ch > 1 else x), sr


def write_wav(path, samples, sr):
    """16-bit mono WAV of integer samples."""
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sr)
        w.writeframes(np.asarray(samples, dtype="<i2").tobytes())


def wav_frames(path):
    with wave.open(str(path)) as w:
        return w.getnframes(), w.getframerate()


def builds(specs):
    """{name: path} from NAME=PATH arguments."""
    out = {}
    for s in specs:
        name, _, path = s.partition("=")
        if not name or not path or name == "Praat" or name in out:
            raise SystemExit(f"--cli {s}: give NAME=PATH, each name once, not 'Praat'")
        if not Path(path).is_file():
            raise SystemExit(f"{path} not found; build it with cargo build --locked --release "
                             f"--manifest-path cli/Cargo.toml in the tree of that build")
        out[name] = Path(path)
    return out


def cli_pitch(binary, wav):
    """(times, F0) of `openphon pitch` at its defaults; 0 = unvoiced."""
    out = subprocess.run([str(binary), "pitch", str(wav)], check=True, capture_output=True,
                         text=True, env=ENV).stdout
    rows = [line.split(",") for line in out.strip().splitlines()[1:]]
    a = np.array(rows, dtype=float) if rows else np.zeros((0, 2))
    return a[:, 0], a[:, 1]


def praat_pitch(wav):
    """Praat To Pitch (ac) at 10 ms and 75-600 Hz, with times and F0 rounded to
    1 us and 1 mHz."""
    import parselmouth
    p = parselmouth.Sound(str(wav)).to_pitch(time_step=STEP, pitch_floor=FLOOR, pitch_ceiling=CEILING)
    t = np.array([float(f"{x:.6f}") for x in p.xs()])
    f = np.array([float(f"{x:.3f}") for x in p.selected_array["frequency"]])
    return t, f


def tracks(binaries, wav):
    """Each build's track and Praat's; the builds must share frame times."""
    out = {name: cli_pitch(b, wav) for name, b in binaries.items()}
    first = next(iter(out.values()))[0]
    for name, (t, _) in out.items():
        if not np.array_equal(t, first):
            raise ValueError(f"{wav}: {name} frame times differ from the other builds'")
    out["Praat"] = praat_pitch(wav)
    return out


def track_at(tracker, samples, sr, times, wav):
    """F0 of a tracker exactly at `times`, which are STEP apart; NaN where it
    has no frame. The start of the recording is cut until a frame falls on
    them. The length stays the same, since Praat's first frame depends on it."""
    step = int(round(STEP * sr))
    n = len(samples) - step
    write_wav(wav, samples[:n], sr)
    first = tracker(wav)[0]
    out = np.full(len(times), np.nan)
    if not len(first) or not len(times):
        return out
    cut = int(round(((times[0] - first[0]) % STEP) * sr)) % step
    write_wav(wav, samples[cut:cut + n], sr)
    t, f = tracker(wav)
    t = t + cut / sr
    i = np.round((times - t[0]) / STEP).astype(int)
    inside = (i >= 0) & (i < len(t))
    if np.any(np.abs(t[i[inside]] - times[inside]) > 1.6e-4):
        raise ValueError(f"{wav}: no frames at the requested times")
    out[inside] = f[i[inside]]
    return out


def tracks_at(binaries, wav, times):
    """{name: F0 at `times`} of each build and of Praat."""
    x, sr = read_wav(wav)
    samples = np.round(x * 32768).astype("<i2")
    trackers = {name: functools.partial(cli_pitch, b) for name, b in binaries.items()}
    with tempfile.TemporaryDirectory(prefix="openphon_tracks_at_") as tmp:
        return {name: track_at(tracker, samples, sr, times, Path(tmp) / "cut.wav")
                for name, tracker in {**trackers, "Praat": praat_pitch}.items()}


def reference_positions(corpus):
    """{speaker: (lag, position)} in s to add to the documented times: on the
    laryngograph and on the speech signal."""
    measured = json.loads(POSITIONS.read_text())["corpora"][corpus]
    return {s: (d["lag_used_ms"] / 1000, d["position_ms"] / 1000) for s, d in measured.items()}


# Reports

def validation_sources(*names):
    return [HERE / n for n in ("pitch_corpora.py", "gridalign.py", "period_doubling.py") + names]


def header(binaries, sources):
    """Provenance as in period_doubling.py, with the build paths."""
    from period_doubling import provenance
    out = provenance(sources, binaries)
    out["builds"] = {name: str(path) for name, path in binaries.items()}
    return out


def check_sources(before):
    if before != {p: sha256(p) for p in before}:
        raise RuntimeError("Sources changed during the run; no report written")


def write_report(path, report):
    from period_doubling import json_safe
    Path(path).write_text(json.dumps(json_safe(report), indent=1, allow_nan=False, ensure_ascii=False) + "\n")
