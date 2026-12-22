#!/usr/bin/env python3
"""Prints the newest installed provisioning profile that lets a build of the Mac app
use iCloud: find-profile.py <bundle id> <signing certificate's SHA-1 or name>
Prints nothing when there is none."""
import datetime, glob, hashlib, os, plistlib, re, subprocess, sys

bundle, identity = sys.argv[1:3]
listed = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning"], capture_output=True, text=True).stdout
certs = {m[1] for m in re.finditer(r'\) ([0-9A-F]{40}) "(.*)"', listed) if identity in (m[1], m[2])}
best = None
for d in ("~/Library/Developer/Xcode/UserData/Provisioning Profiles", "~/Library/MobileDevice/Provisioning Profiles"):
    for path in glob.glob(os.path.expanduser(d) + "/*.provisionprofile"):
        raw = subprocess.run(["security", "cms", "-D", "-i", path], capture_output=True).stdout
        try:
            p = plistlib.loads(raw)
        except Exception:
            continue
        ent = p.get("Entitlements", {})
        if not ent.get("com.apple.application-identifier", "").endswith("." + bundle): continue
        if "com.apple.developer.ubiquity-kvstore-identifier" not in ent: continue
        if p["ExpirationDate"] < datetime.datetime.now(): continue
        if not certs & {hashlib.sha1(c).hexdigest().upper() for c in p.get("DeveloperCertificates", [])}: continue
        if best is None or p["CreationDate"] > best[0]: best = (p["CreationDate"], path)
if best: print(best[1])
