"""App Store Connect API calls for the workflows, with nothing to install: the
token is signed with openssl, so no downloaded package ever runs next to the
API key.

Workflow logs can be read by anyone who can see the repository, so nothing an
answer contains is printed here, only Apple's error codes.

Needs KEY_ID, ISSUER_ID and the key: KEY_PATH (a .p8 file) or KEY_P8 (its text).
"""
import atexit, base64, json, os, re, subprocess, tempfile, time
import urllib.error, urllib.parse, urllib.request

API = "https://api.appstoreconnect.apple.com"


def pem(text):
    """The key as proper PEM, also when a paste collapsed it onto one line."""
    body = re.sub(r"-----(BEGIN|END) PRIVATE KEY-----", "", text)
    body = re.sub(r"\s", "", body)
    lines = [body[i:i + 64] for i in range(0, len(body), 64)]
    return "\n".join(["-----BEGIN PRIVATE KEY-----", *lines, "-----END PRIVATE KEY-----", ""])


def _key_path():
    if os.environ.get("KEY_PATH"):
        return os.environ["KEY_PATH"]
    # mkstemp makes a file only this user can read.
    handle, path = tempfile.mkstemp(suffix=".p8")
    atexit.register(lambda: os.path.exists(path) and os.remove(path))
    with os.fdopen(handle, "w") as f:
        f.write(pem(os.environ["KEY_P8"]))
    os.environ["KEY_PATH"] = path
    return path


def _raw_signature(der):
    """openssl writes the two numbers of a signature as DER; a JWT wants them
    as 32 bytes each. A P-256 signature is short, so every length is one byte."""
    numbers, at = [], 2
    for _ in range(2):
        length = der[at + 1]
        numbers.append(int.from_bytes(der[at + 2:at + 2 + length], "big"))
        at += 2 + length
    return b"".join(n.to_bytes(32, "big") for n in numbers)


def token():
    def part(value):
        return base64.urlsafe_b64encode(value).rstrip(b"=")

    trim = lambda name: re.sub(r"\s", "", os.environ[name])
    now = int(time.time())
    header = {"alg": "ES256", "kid": trim("KEY_ID"), "typ": "JWT"}
    claims = {"iss": trim("ISSUER_ID"), "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"}
    signed = part(json.dumps(header).encode()) + b"." + part(json.dumps(claims).encode())
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", _key_path()],
                         input=signed, stdout=subprocess.PIPE, check=True).stdout
    return (signed + b"." + part(_raw_signature(der))).decode()


def call(method, path, body=None, **query):
    """Apple's answer, or None (after printing the error) if it refused.
    Query names with brackets go in as **{"filter[bundleId]": value}."""
    url = API + path + ("?" + urllib.parse.urlencode(query) if query else "")
    request = urllib.request.Request(url, method=method, headers={
        "Authorization": "Bearer " + token(), "Content-Type": "application/json",
    }, data=json.dumps(body).encode() if body is not None else None)
    try:
        with urllib.request.urlopen(request, timeout=60) as answer:
            return json.load(answer)
    except urllib.error.HTTPError as error:
        try:
            reasons = ", ".join(str(e.get("code")) for e in json.load(error)["errors"])
        except (ValueError, KeyError, TypeError):
            reasons = "no reason given"
        # Only which kind of thing was asked for: ids in the path are left out.
        print(f"{method} {'/'.join(path.split('/')[:3])}: HTTP {error.code} ({reasons})")
        return None
