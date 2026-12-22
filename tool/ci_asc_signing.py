#!/usr/bin/env python3
"""Create an Apple Distribution certificate + App Store provisioning
profile through the App Store Connect API, for CI cloud signing.

Adapted from the BestHubs pipeline: Xcode automatic signing wants an
iOS App Development profile, which Apple cannot generate for a team
with no registered devices, so CI mints a distribution certificate and
an App Store profile via the ASC API (Admin key) and archives with
manual signing. No stored .p12 / .mobileprovision secrets needed;
only APPLE_TEAM_ID + the three ASC API secrets.

Outputs (into $RUNNER_TEMP): distribution.p12, main.mobileprovision;
profile name/UUID and the p12 password are appended to $GITHUB_ENV.
The Bundle ID net.workbao.snapcal is registered via the API if missing.
Previous distribution certificates are revoked first: an individual
account may hold only one, and CI is the only signer on this account
(the same behaviour as the BestHubs/OpenHubs pipelines; installed
TestFlight builds are unaffected). No secret values are printed.
"""
import base64
import json
import os
import secrets as pysecrets
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com"
CERT_NAME = "SnapCal CI"
BUNDLE_ID = "net.workbao.snapcal"
PROFILE_NAME = "SnapCal CI App"


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def make_jwt(key_path: str, key_id: str, issuer_id: str) -> str:
    header = {"alg": "ES256", "kid": key_id, "typ": "JWT"}
    now = int(time.time())
    payload = {"iss": issuer_id, "iat": now, "exp": now + 1200,
               "aud": "appstoreconnect-v1"}
    signing_input = (b64url(json.dumps(header).encode()) + "." +
                     b64url(json.dumps(payload).encode()))
    der = subprocess.check_output(
        ["openssl", "dgst", "-sha256", "-sign", key_path],
        input=signing_input.encode())
    assert der[0] == 0x30
    idx = 2
    if der[1] & 0x80:
        idx += der[1] & 0x7F
    parts = []
    for _ in range(2):
        assert der[idx] == 0x02
        length = der[idx + 1]
        value = der[idx + 2: idx + 2 + length].lstrip(b"\x00")
        parts.append(value.rjust(32, b"\x00"))
        idx += 2 + length
    return signing_input + "." + b64url(b"".join(parts))


class ASC:
    def __init__(self, token: str):
        self.token = token

    def call(self, method: str, path: str, body=None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(API + path, data=data, method=method)
        req.add_header("Authorization", "Bearer " + self.token)
        if data is not None:
            req.add_header("Content-Type", "application/json")
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                raw = resp.read()
                return json.loads(raw) if raw else {}
        except urllib.error.HTTPError as e:
            detail = e.read().decode("utf-8", "replace")[:2000]
            raise SystemExit(f"ASC API {method} {path} failed: HTTP {e.code}\n{detail}")


def main() -> None:
    tmp = os.environ["RUNNER_TEMP"]
    token = make_jwt(os.environ["ASC_KEY_PATH"], os.environ["ASC_KEY_ID"],
                     os.environ["ASC_ISSUER_ID"])
    asc = ASC(token)

    found = asc.call("GET", f"/v1/bundleIds?filter[identifier]={BUNDLE_ID}")
    rows = [r for r in found.get("data", [])
            if r["attributes"]["identifier"] == BUNDLE_ID]
    if rows:
        bundle_id = rows[0]["id"]
        print(f"Bundle ID {BUNDLE_ID} already registered.")
    else:
        created = asc.call("POST", "/v1/bundleIds", {"data": {
            "type": "bundleIds",
            "attributes": {"identifier": BUNDLE_ID, "name": "SnapCal",
                           "platform": "IOS"},
        }})
        bundle_id = created["data"]["id"]
        print(f"Bundle ID {BUNDLE_ID} registered via ASC API.")

    certs = asc.call("GET", "/v1/certificates?filter[certificateType]=DISTRIBUTION&limit=200")
    revoked = 0
    for cert in certs.get("data", []):
        attrs = cert.get("attributes", {})
        label = attrs.get("name") or attrs.get("displayName") or cert["id"]
        asc.call("DELETE", f"/v1/certificates/{cert['id']}")
        revoked += 1
        print(f"Revoked previous distribution certificate ({label}).")
    if revoked:
        time.sleep(10)

    key_pem = os.path.join(tmp, "ci-distribution.key")
    csr_pem = os.path.join(tmp, "ci-distribution.csr")
    subprocess.check_call(["openssl", "genrsa", "-out", key_pem, "2048"],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    subprocess.check_call(["openssl", "req", "-new", "-key", key_pem,
                           "-out", csr_pem, "-subj",
                           f"/CN={CERT_NAME}/O=SnapCal/C=CN"],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    csr = open(csr_pem).read()
    created = None
    for attempt in range(4):
        try:
            created = asc.call("POST", "/v1/certificates", {"data": {
                "type": "certificates",
                "attributes": {"certificateType": "DISTRIBUTION", "csrContent": csr},
            }})
            break
        except SystemExit as error:
            if "HTTP 409" not in str(error) or attempt == 3:
                raise
            print("Certificate create hit 409; waiting for revocation.")
            time.sleep(20)
    cert = created["data"]
    cert_id = cert["id"]
    cert_der = os.path.join(tmp, "ci-distribution.der")
    cert_pem = os.path.join(tmp, "ci-distribution.pem")
    open(cert_der, "wb").write(base64.b64decode(cert["attributes"]["certificateContent"]))
    subprocess.check_call(["openssl", "x509", "-inform", "DER", "-in", cert_der,
                           "-out", cert_pem])
    print("Distribution certificate created.")

    p12_password = pysecrets.token_urlsafe(24)
    print(f"::add-mask::{p12_password}")
    subprocess.check_call([
        "openssl", "pkcs12", "-export",
        "-inkey", key_pem, "-in", cert_pem,
        "-out", os.path.join(tmp, "distribution.p12"),
        "-passout", f"pass:{p12_password}",
        "-name", CERT_NAME,
    ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    existing = asc.call("GET", f"/v1/profiles?filter[name]={urllib.parse.quote(PROFILE_NAME)}&limit=200")
    for prof in existing.get("data", []):
        if prof["attributes"].get("name") == PROFILE_NAME:
            asc.call("DELETE", f"/v1/profiles/{prof['id']}")
            print(f"Deleted previous profile {PROFILE_NAME}.")
    created = asc.call("POST", "/v1/profiles", {"data": {
        "type": "profiles",
        "attributes": {"name": PROFILE_NAME, "profileType": "IOS_APP_STORE"},
        "relationships": {
            "bundleId": {"data": {"type": "bundleIds", "id": bundle_id}},
            "certificates": {"data": [{"type": "certificates", "id": cert_id}]},
        },
    }})
    prof = created["data"]
    open(os.path.join(tmp, "main.mobileprovision"), "wb").write(
        base64.b64decode(prof["attributes"]["profileContent"]))
    print(f"Profile {PROFILE_NAME} created for {BUNDLE_ID}.")

    with open(os.environ["GITHUB_ENV"], "a") as fh:
        fh.write(f"CERT_P12_PASSWORD={p12_password}\n")
        fh.write(f"MAIN_PROFILE_NAME={PROFILE_NAME}\n")
        fh.write(f"MAIN_PROFILE_UUID={prof['attributes']['uuid']}\n")
    for leftover in (key_pem, csr_pem, cert_der, cert_pem):
        try:
            os.remove(leftover)
        except OSError:
            pass
    print("CI signing material ready in RUNNER_TEMP.")


if __name__ == "__main__":
    main()
