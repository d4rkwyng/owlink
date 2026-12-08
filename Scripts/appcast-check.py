#!/usr/bin/env python3
"""Scripts/appcast-check.py FEED VERSION PUBLIC_KEY_B64 [ZIP]

The tag job's structural and signature check of the candidate's appcast.xml
(Scripts/release-candidate.sh calls it). Exit 0 only if ALL hold:
  - the feed ends with Sparkle's "sparkle-signatures" comment, whose length is
    the signed part's length, and the Ed25519 signature over the bytes before
    it verifies with PUBLIC_KEY_B64 (our SUPublicEDKey: Scripts/sparkle-defaults.sh);
  - it is an <rss> with one <channel> holding exactly one <item>, with exactly
    one <enclosure> whose url is exactly
    https://github.com/d4rkwyng/owlink/releases/download/v<VERSION>/Owlink-<base>.zip;
  - every url/href attribute and every link element's text is under
    https://github.com/d4rkwyng/owlink/releases/download/v<VERSION>/, and there
    are no delta updates;
  - the item has a non-empty <description> (the release notes) and
    sparkle:version / shortVersionString equal <base>;
  - with ZIP, the enclosure's sparkle:edSignature verifies over the ZIP's bytes.
Ed25519 is checked with an OpenSSL 3+ (`openssl pkeyutl -verify -rawin`), found
as $OPENSSL, openssl on PATH, or /opt/homebrew/bin/openssl; none -> exit 1.
"""
import base64, os, re, shutil, subprocess, sys, tempfile
import xml.etree.ElementTree as ET

SP = "http://www.andymatuschak.org/xml-namespaces/sparkle"

def die(msg):
    print(f"appcast-check: {msg}", file=sys.stderr)
    sys.exit(1)

def find_openssl():
    for c in [os.environ.get("OPENSSL"), shutil.which("openssl"), "/opt/homebrew/bin/openssl", "/usr/local/bin/openssl"]:
        if not c or not os.path.exists(c):
            continue
        v = subprocess.run([c, "version"], capture_output=True, text=True).stdout
        if re.match(r"OpenSSL [3-9]", v):
            return c
    die("no OpenSSL 3+ found (needed for Ed25519); set OPENSSL")

def ed_verify(ossl, pub, msg, sig):
    with tempfile.TemporaryDirectory() as d:
        for n, b in (("m", msg), ("s", sig), ("k", bytes.fromhex("302a300506032b6570032100") + pub)):
            open(os.path.join(d, n), "wb").write(b)
        r = subprocess.run([ossl, "pkeyutl", "-verify", "-pubin", "-inkey", f"{d}/k", "-keyform", "DER",
                            "-rawin", "-in", f"{d}/m", "-sigfile", f"{d}/s"], capture_output=True)
        return r.returncode == 0

def main():
    if len(sys.argv) not in (4, 5):
        die("usage: FEED VERSION PUBLIC_KEY_B64 [ZIP]")
    feed, version, pubb64 = sys.argv[1:4]
    zipf = sys.argv[4] if len(sys.argv) == 5 else None
    base = version.split("-")[0]
    prefix = f"https://github.com/d4rkwyng/owlink/releases/download/v{version}/"
    want = prefix + f"Owlink-{base}.zip"
    try:
        pub = base64.b64decode(pubb64, validate=True)
    except Exception:
        die("the public key is not base64")
    if len(pub) != 32:
        die("the public key is not 32 bytes")
    data = open(feed, "rb").read()
    i = data.rfind(b"<!-- sparkle-signatures:")
    if i < 0:
        die("the feed has no sparkle-signatures comment (not feed-signed)")
    # Match the tail as BYTES: sign_update writes "-->" and one "\n", and nothing else may follow
    # (a str match let \s take Unicode whitespace such as U+00A0, which the signed part never covers).
    body, tail = data[:i], data[i:]
    m = re.fullmatch(rb"<!-- sparkle-signatures:\nedSignature: ([A-Za-z0-9+/=]+)\nlength: ([0-9]+)\n-->\n?", tail)
    if not m:
        die("the signature comment is not in Sparkle's form")
    if int(m.group(2)) != len(body):
        die(f"the signature covers {m.group(2).decode()} bytes, the feed's signed part is {len(body)}")
    ossl = find_openssl()
    if not ed_verify(ossl, pub, body, base64.b64decode(m.group(1))):
        die("the feed's signature does NOT verify with the committed public key (SUPublicEDKey)")
    if b"<!DOCTYPE" in body or b"<!ENTITY" in body:
        die("the feed has a DOCTYPE or entity")
    try:
        root = ET.fromstring(body)
    except ET.ParseError as e:
        die(f"the feed is not well-formed XML: {e}")
    if root.tag != "rss" or len(root.findall("channel")) != 1:
        die("the feed is not an <rss> with exactly one <channel>")
    items = list(root.iter("item"))
    if len(items) != 1 or len(root.findall("./channel/item")) != 1:
        die(f"the feed has {len(items)} items, not exactly one (a direct child of the channel)")
    item = items[0]
    encs = item.findall("enclosure")
    if len(encs) != 1:
        die("the item does not have exactly one enclosure")
    enc = encs[0]
    if enc.get("url") != want:
        die(f"the enclosure url is {enc.get('url')!r}, not exactly {want!r}")
    for el in root.iter():
        for k, v in el.attrib.items():
            if k.split("}")[-1] in ("url", "href") and not v.startswith(prefix):
                die(f"a {k} attribute points outside {prefix}: {v!r}")
        name = el.tag.split("}")[-1]
        if name in ("link", "releaseNotesLink", "fullReleaseNotesLink") and not (el.text or "").strip().startswith(prefix):
            die(f"<{name}> points outside {prefix}: {el.text!r}")
        if name == "deltas":
            die("the feed has delta updates")
    desc = item.find("description")
    if desc is None or not (desc.text or "").strip():
        die("the item has no <description> (release notes)")
    for f in ("version", "shortVersionString"):
        e = item.find(f"{{{SP}}}{f}")
        if e is None or (e.text or "").strip() != base:
            die(f"sparkle:{f} is not {base}")
    if zipf:
        sig = enc.get(f"{{{SP}}}edSignature")
        if not sig:
            die("the enclosure has no sparkle:edSignature")
        if not ed_verify(ossl, pub, open(zipf, "rb").read(), base64.b64decode(sig)):
            die("the enclosure's edSignature does NOT verify over the zip with the committed public key")
    print(f"appcast-check: ok (feed signature, one item, enclosure {want}, notes present)")

main()
