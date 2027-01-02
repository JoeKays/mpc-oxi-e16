#!/usr/bin/env python3
"""Fetches the parts that OXIE16Setup installs but that are projects of their own, in fixed versions, into build/parts/<part>/:
    package/   what their release has in its zip, unpacked: this goes into the setup as it is
    source/    their repository at that version, for the tests and for tools/embed-libs.py

    python3 scripts/get-parts.py

What is there already is not fetched again. To take a newer release: change its line here (the sha256 is on the page of the release), run this,
tools/embed-libs.py and the tests.
"""
import hashlib
import io
import pathlib
import shutil
import tarfile
import urllib.request
import zipfile

HUB = "https://github.com/JoeKays/"
PARTS = {  # part: repository, version, its commit, zip of the release, sha256 of the zip
    "live-library": ("mpc-live-library", "0.4.0", "3be1a6df7dd750ec4c6191a773a54403d7832d14", "Live-Library",
                     "ade407029e75d4c46d7e43ebd9465f32be54a1f857cc86adf3b722d2bc7aaf2a"),
    "live-web-server": ("mpc-live-web-server", "0.3.0", "dce4f20b2faf9472ade153f15cd7943b3d14b30f", "Live-Web-Server",
                        "ef21a2f264618dd424fa258cd924602b18275f52cba0c8be3f51d604499851b4"),
    "e16layout": ("mpc-live-web-e16", "0.3.0", "4478dab5aa7171123468a47e131c07114ca874d2", "Live-Web-E16", "782efd56cf08edfe04a271887a658b977f86731d3b8b3a7572a78c758661f189"),
    "track-recorder": ("mpc-live-track-recorder", "0.3.1", "2c8f684f512b5a30c539ee614a58c39d69669bb3", "Live-Track-Recorder", "abc83cf6f6ae11383b292808e1aca1122e6e3d3a91025d543e06fd5f0a509774"),
    "output-recorder": ("mpc-live-output-recorder", "0.4.2", "fde48ea4afcd7bf3bc0e6964e3cbf89e12a81e59", "Live-Output-Recorder", "fa377aa32d971858c1be8cb9eb2e3093102c359fe0aade8fec226e5d2c0545dd"),
}
OUT = pathlib.Path(__file__).resolve().parent.parent / "build/parts"


def get(url):
    with urllib.request.urlopen(url, timeout=60) as r:
        return r.read()


def put(folder, name, data, program):                # name without its first folder
    name = name.split("/", 1)[1]
    if not name or ".." in name.split("/"):
        return
    f = folder / name
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_bytes(data)
    f.chmod(0o755 if program else 0o644)


for part, (repo, version, commit, name, want) in PARTS.items():
    d, stamp = OUT / part, "%s %s %s %s\n" % (repo, version, commit, want)
    if (d / "version").is_file() and (d / "version").read_text() == stamp:
        continue
    print("get-parts: %s %s" % (repo, version), flush=True)
    data = get("%s%s/releases/download/v%s/%s-%s-mpc-aarch64.zip" % (HUB, repo, version, name, version))
    have = hashlib.sha256(data).hexdigest()
    if have != want:
        raise SystemExit("get-parts: the zip of %s %s has another checksum: %s" % (repo, version, have))
    source = get("%s%s/archive/%s.tar.gz" % (HUB, repo, commit))
    shutil.rmtree(d, ignore_errors=True)
    with zipfile.ZipFile(io.BytesIO(data)) as z:
        for i in z.infolist():
            if not i.is_dir():
                put(d / "package", i.filename, z.read(i), i.external_attr >> 16 & 0o100)
    with tarfile.open(fileobj=io.BytesIO(source)) as t:
        for i in t:
            if i.isfile():
                put(d / "source", i.name, t.extractfile(i).read(), i.mode & 0o100)
    (d / "version").write_bytes(stamp.encode())
print("get-parts: " + ", ".join("%s %s" % (r[0], r[1]) for r in PARTS.values()))
