#!/usr/bin/env python3
"""Firma de Bodega 3D para TestFlight sin Mac ni certificados guardados.

Con la clave de App Store Connect (variables ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH) y BUNDLE_ID:
  setup   -> se asegura de que el identificador exista (no necesita capacidades especiales),
             comprueba que la app exista en App Store Connect, crea un certificado "Apple Distribution"
             nuevo y un perfil App Store, y los instala en un llavero temporal.
             Escribe BODEGA_APP_PROFILE en $GITHUB_ENV.
  cleanup -> revoca ese certificado y borra ese perfil (lo subido a TestFlight no se ve afectado).
Solo usa Python y herramientas del sistema (openssl, security).
"""
import base64, json, os, plistlib, re, subprocess, sys, tempfile, time, urllib.parse, urllib.request, urllib.error

API = "https://api.appstoreconnect.apple.com/v1"
STATE = os.path.join(os.environ.get("RUNNER_TEMP", tempfile.gettempdir()), "asc_signing_state.json")
CAPABILITIES = {}  # la cámara y el LiDAR no requieren capacidades en el identificador


def b64url(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw(sig: bytes) -> bytes:
    # ECDSA DER (30 .. 02 r 02 s) -> r||s de 32 bytes cada uno (formato JWT ES256)
    i = 2 if sig[1] < 0x80 else 2 + (sig[1] & 0x7F)
    out = b""
    for _ in range(2):
        assert sig[i] == 0x02
        n = sig[i + 1]
        v = sig[i + 2:i + 2 + n].lstrip(b"\x00")
        out += v.rjust(32, b"\x00")
        i += 2 + n
    return out


def key_id() -> str:
    return os.environ["ASC_KEY_ID"].strip()


def issuer_id() -> str:
    return os.environ["ASC_ISSUER_ID"].strip()


def check_ids():
    """Revisa el formato de los secretos sin mostrarlos."""
    problems = []
    if not re.fullmatch(r"[A-Z0-9]{10}", key_id()):
        problems.append(f"ASC_KEY_ID debería tener 10 letras mayúsculas o números (tiene {len(key_id())} caracteres).")
    if not re.fullmatch(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", issuer_id().lower()):
        problems.append(f"ASC_ISSUER_ID debería verse como xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx (tiene {len(issuer_id())} caracteres).")
    for p in problems:
        print("::warning::" + p)


def token() -> str:
    header = {"alg": "ES256", "kid": key_id(), "typ": "JWT"}
    now = int(time.time())
    payload = {"iss": issuer_id(), "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1"}
    signing_input = (b64url(json.dumps(header).encode()) + "." + b64url(json.dumps(payload).encode())).encode()
    sig = subprocess.run(["openssl", "dgst", "-sha256", "-sign", os.environ["ASC_KEY_PATH"]],
                         input=signing_input, capture_output=True, check=True).stdout
    return signing_input.decode() + "." + b64url(der_to_raw(sig))


def call(method, path, body=None):
    req = urllib.request.Request(API + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None,
                                 headers={"Authorization": "Bearer " + token(), "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        detail = e.read().decode(errors="replace")
        if e.code == 401:
            detail += ("\nApple no reconoce la clave. Revisa en GitHub → Settings → Secrets → Actions que:\n"
                       "  · ASC_KEY_ID sea el ID de la MISMA clave cuyo .p8 pegaste en ASC_KEY_P8,\n"
                       "  · ASC_ISSUER_ID sea el Issuer ID de «Claves de equipo» (no de «Claves individuales»),\n"
                       "  · la clave siga activa (no revocada) en App Store Connect → Integraciones.")
        raise SystemExit(f"Error de la API de Apple ({method} {path}): HTTP {e.code}\n{detail}")


def run(*cmd, **kw):
    return subprocess.run(list(cmd), check=True, **kw)


def q(value):
    return urllib.parse.quote(value, safe="")


def bundle_id(identifier):
    found = call("GET", f"/bundleIds?filter[identifier]={q(identifier)}&limit=50").get("data", [])
    for b in found:
        if b["attributes"]["identifier"] == identifier:
            return b["id"]
    print(f"Creando el identificador {identifier}")
    data = call("POST", "/bundleIds", {"data": {"type": "bundleIds", "attributes": {
        "identifier": identifier, "name": "Bodega 3D", "platform": "IOS"}}})
    return data["data"]["id"]


def ensure_capabilities(bid):
    current = call("GET", f"/bundleIds/{bid}/bundleIdCapabilities").get("data", [])
    have = {c["attributes"]["capabilityType"] for c in current}
    for cap, settings in CAPABILITIES.items():
        if cap in have:
            continue
        attrs = {"capabilityType": cap}
        if settings:
            attrs["settings"] = settings
        call("POST", "/bundleIdCapabilities", {"data": {"type": "bundleIdCapabilities", "attributes": attrs,
             "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}}}}})
        print("Capacidad activada:", cap)


def ensure_app_record(identifier):
    apps = call("GET", f"/apps?filter[bundleId]={q(identifier)}&limit=5").get("data", [])
    if not any(a["attributes"].get("bundleId") == identifier for a in apps):
        raise SystemExit(
            f"Falta crear la app en App Store Connect (paso único, desde el navegador):\n"
            f"  appstoreconnect.apple.com → Apps → + → Nueva app → iOS, nombre «Bodega 3D» (o el que quieras),\n"
            f"  idioma Español, ID de paquete {identifier}, SKU cualquiera (p. ej. bodega3d).\n"
            f"Luego vuelve a ejecutar este flujo.")


def profile_entitlements(path):
    out = subprocess.run(["security", "cms", "-D", "-i", path], capture_output=True, check=True).stdout
    return plistlib.loads(out).get("Entitlements", {})


def install_profile(content_b64, uuid):
    data = base64.b64decode(content_b64)
    paths = []
    for d in ["~/Library/MobileDevice/Provisioning Profiles", "~/Library/Developer/Xcode/UserData/Provisioning Profiles"]:
        path = os.path.expanduser(d)
        os.makedirs(path, exist_ok=True)
        p = os.path.join(path, uuid + ".mobileprovision")
        with open(p, "wb") as f:
            f.write(data)
        paths.append(p)
    return paths[0]


def setup():
    check_ids()
    app_id = os.environ["BUNDLE_ID"]
    run_id = os.environ.get("GITHUB_RUN_NUMBER", str(int(time.time())))

    bid = bundle_id(app_id)
    ensure_capabilities(bid)
    ensure_app_record(app_id)

    work = tempfile.mkdtemp()
    key, csr = os.path.join(work, "key.pem"), os.path.join(work, "csr.pem")
    run("openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-keyout", key,
        "-subj", "/CN=Bodega CI/C=CL", "-out", csr, capture_output=True)
    csr_text = open(csr).read()
    cert = call("POST", "/certificates", {"data": {"type": "certificates", "attributes": {
        "certificateType": "DISTRIBUTION", "csrContent": csr_text}}})["data"]
    state = {"certificate": cert["id"], "profiles": []}
    json.dump(state, open(STATE, "w"))
    print("Certificado de distribución creado:", cert["attributes"].get("name"), cert["attributes"].get("expirationDate"))

    cer = os.path.join(work, "cert.cer")
    open(cer, "wb").write(base64.b64decode(cert["attributes"]["certificateContent"]))
    pem = os.path.join(work, "cert.pem")
    run("openssl", "x509", "-inform", "der", "-in", cer, "-out", pem)
    p12, password = os.path.join(work, "cert.p12"), "bodega-ci"
    # /usr/bin/openssl (LibreSSL) arma un .p12 que el llavero de macOS acepta.
    run("/usr/bin/openssl", "pkcs12", "-export", "-inkey", key, "-in", pem, "-out", p12, "-passout", "pass:" + password)
    kc = os.path.join(os.environ.get("RUNNER_TEMP", work), "bodega-ci.keychain-db")
    run("security", "create-keychain", "-p", password, kc)
    run("security", "set-keychain-settings", "-lut", "3600", kc)
    run("security", "unlock-keychain", "-p", password, kc)
    run("security", "import", p12, "-k", kc, "-P", password, "-T", "/usr/bin/codesign", "-T", "/usr/bin/security")
    run("security", "set-key-partition-list", "-S", "apple-tool:,apple:,codesign:", "-s", "-k", password, kc, capture_output=True)
    current = subprocess.run(["security", "list-keychains", "-d", "user"], capture_output=True, text=True).stdout.split()
    run("security", "list-keychains", "-d", "user", "-s", kc, *[c.strip('"') for c in current])
    state["keychain"] = kc
    json.dump(state, open(STATE, "w"))

    name = f"Bodega CI {run_id}"
    prof = call("POST", "/profiles", {"data": {"type": "profiles",
        "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
        "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": bid}},
                          "certificates": {"data": [{"type": "certificates", "id": cert["id"]}]}}}})["data"]
    state["profiles"].append(prof["id"])
    json.dump(state, open(STATE, "w"))
    path = install_profile(prof["attributes"]["profileContent"], prof["attributes"]["uuid"])
    print("Perfil creado:", name)

    with open(os.environ["GITHUB_ENV"], "a") as f:
        f.write(f"BODEGA_APP_PROFILE={name}\n")


def cleanup():
    if not os.path.exists(STATE):
        print("Nada que limpiar")
        return
    state = json.load(open(STATE))
    for pid in state.get("profiles", []):
        try:
            call("DELETE", f"/profiles/{pid}")
            print("Perfil borrado")
        except SystemExit as e:
            print(e)
    if state.get("certificate"):
        try:
            call("DELETE", f"/certificates/{state['certificate']}")
            print("Certificado revocado (lo ya subido a TestFlight no se ve afectado)")
        except SystemExit as e:
            print(e)
    if state.get("keychain"):
        subprocess.run(["security", "delete-keychain", state["keychain"]])


if __name__ == "__main__":
    {"setup": setup, "cleanup": cleanup}[sys.argv[1]]()
