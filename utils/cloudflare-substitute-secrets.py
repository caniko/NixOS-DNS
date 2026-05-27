import json
import os
import pathlib
import subprocess
import sys

config_dir = pathlib.Path(sys.argv[1])
source_zones_dir = pathlib.Path(sys.argv[2])
runtime_zones_dir = pathlib.Path(sys.argv[3])
requested_zone_files = {
    f"{zone[:-1] if zone.endswith('.') else zone}.yaml"
    for zone in sys.argv[4:]
    if zone and not zone.startswith("-")
}
source_zone_paths = {
    str(source_zones_dir),
    str(source_zones_dir.resolve()),
}
replacements = json.loads(pathlib.Path(sys.argv[5]).read_text())
secret_dir = os.environ.get("CANIX_DNS_SECRET_DIR")
age_identities = [
    identity
    for identity in os.environ.get("CANIX_DNS_AGE_IDENTITIES", "").split(":")
    if identity
]

def read_secret(replacement):
    runtime_path = replacement.get("path")
    if runtime_path is not None:
        path = pathlib.Path(runtime_path)
        if path.exists():
            return path.read_text().strip()
        if secret_dir is not None:
            path = pathlib.Path(secret_dir) / pathlib.Path(runtime_path).name
            if path.exists():
                return path.read_text().strip()

    agenix_file = replacement.get("agenixFile")
    if agenix_file is not None:
        path = pathlib.Path(agenix_file)
        if not path.exists():
            print(f"missing DNS agenix source file: {path}", file=sys.stderr)
            sys.exit(1)
        readable_identities = [
            identity
            for identity in age_identities
            if pathlib.Path(identity).is_file() and os.access(identity, os.R_OK)
        ]
        if readable_identities:
            cmd = [os.environ["RAGE_BIN"], "--decrypt"]
            for identity in readable_identities:
                cmd.extend(["--identity", identity])
            cmd.append(str(path))
            result = subprocess.run(cmd, check=False, text=True, capture_output=True)
            if result.returncode == 0:
                return result.stdout.strip()
            print(result.stderr, file=sys.stderr, end="")
            print(f"failed to decrypt DNS agenix source file: {path}", file=sys.stderr)
            sys.exit(result.returncode)

    missing = runtime_path or agenix_file
    print(f"missing DNS secret file: {missing}", file=sys.stderr)
    if agenix_file is not None and not age_identities:
        print("set CANIX_DNS_AGE_IDENTITIES to colon-separated age/ssh identity paths to decrypt the agenix source locally", file=sys.stderr)
    sys.exit(1)

for path in config_dir.rglob("*.yaml"):
    text = path.read_text()
    for source_zone_path in source_zone_paths:
        text = text.replace(source_zone_path, str(runtime_zones_dir))
    should_substitute_secrets = (
        not requested_zone_files
        or path.parent.name != "zones"
        or path.name in requested_zone_files
    )
    if not should_substitute_secrets:
        path.write_text(text)
        continue
    for replacement in replacements:
        if replacement["placeholder"] not in text:
            continue
        value = json.dumps(read_secret(replacement))[1:-1]
        text = text.replace(replacement["placeholder"], value)
    path.write_text(text)
