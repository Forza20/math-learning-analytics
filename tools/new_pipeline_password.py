"""Make a new password for the database role pipeline (migration 0006).

Run on the owner's PC:  python tools/new_pipeline_password.py

- Makes a random password and copies it to the clipboard (Windows clip). It is
  never printed or written to disk.
- Writes only a SCRAM-SHA-256 verifier to %TEMP%\\pipeline-verifier.txt. The
  verifier cannot be used to log in; it is applied with
  ALTER ROLE pipeline PASSWORD '<verifier>' (through the Supabase SQL editor or MCP).
- Prints the user name for the DBT_USER secret. The session pooler needs
  "pipeline.<project ref>", a direct connection needs "pipeline".

Standard library only, so no virtual environment is needed.
"""
import base64
import hashlib
import hmac
import os
import pathlib
import secrets
import subprocess
import sys

PROJECT_REF = "fmyqoyzpafqthksfpdcn"
ITERATIONS = 4096  # Postgres default for scram-sha-256


def b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def scram_verifier(password: str) -> str:
    salt = secrets.token_bytes(16)
    salted = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, ITERATIONS)
    client_key = hmac.new(salted, b"Client Key", hashlib.sha256).digest()
    stored_key = hashlib.sha256(client_key).digest()
    server_key = hmac.new(salted, b"Server Key", hashlib.sha256).digest()
    return f"SCRAM-SHA-256${ITERATIONS}:{b64(salt)}${b64(stored_key)}:{b64(server_key)}"


def main() -> None:
    if os.name != "nt":
        sys.exit("Windows only: the password goes to the clipboard with clip.exe.")
    password = secrets.token_urlsafe(32)  # letters, digits, - and _ only
    subprocess.run(["clip"], input=password.encode("utf-16-le"), check=True)

    out = pathlib.Path(os.environ["TEMP"]) / "pipeline-verifier.txt"
    out.write_text(scram_verifier(password) + "\n", encoding="ascii")

    print("New password for pipeline is on the clipboard (not shown).")
    print(f"Verifier (no password) written to: {out}")
    print()
    host = ""
    env_file = pathlib.Path(__file__).resolve().parent.parent / ".env"
    if env_file.is_file():
        for line in env_file.read_text(encoding="utf-8").splitlines():
            if line.strip().startswith("DBT_HOST="):
                host = line.split("=", 1)[1].strip().strip("'\"")
    if "pooler.supabase.com" in host:
        print("DBT_USER (your DBT_HOST is the session pooler):  pipeline." + PROJECT_REF)
    elif host:
        print("DBT_USER (your DBT_HOST is a direct connection):  pipeline")
    else:
        print("DBT_USER for the session pooler:   pipeline." + PROJECT_REF)
        print("DBT_USER for a direct connection:  pipeline")
    print()
    print("Paste the password as the value of the GitHub secret DBT_PASSWORD:")
    print("  https://github.com/Forza20/math-learning-analytics/settings/secrets/actions")


if __name__ == "__main__":
    main()
