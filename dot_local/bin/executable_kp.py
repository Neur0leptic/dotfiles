#!/usr/bin/env python3
import os
import re
import secrets
import string
import sys
import tempfile


def store_key(path, key):
    """Write the derived key to path (mode 600), replacing the old one."""
    try:
        fd, tmp = tempfile.mkstemp(prefix=os.path.basename(path) + ".",
                                   dir=os.path.dirname(path) or ".")
    except OSError:
        return
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(key)
        os.replace(tmp, path)
    except OSError:
        try:
            os.unlink(tmp)
        except OSError:
            pass


def open_db(db, pwd, key_cache):
    """Open the database, reusing the derived key in key_cache when it works.

    Deriving the key (Argon2) is the slow part of opening. It runs only when
    the cached key is missing or no longer opens the database.
    """
    from pykeepass import PyKeePass
    from pykeepass.exceptions import CredentialsError

    if key_cache:
        try:
            with open(key_cache, "rb") as f:
                return PyKeePass(db, password=pwd, transformed_key=f.read())
        except (OSError, CredentialsError):
            pass
    kp = PyKeePass(db, password=pwd)
    if key_cache:
        store_key(key_cache, kp.transformed_key)
    return kp


def save(kp):
    # Saving with the derived key keeps the KDF salt (seeds and IVs still
    # change), so the cached key stays valid and saving skips Argon2.
    kp.save(transformed_key=kp.transformed_key)


def note_deletion(kp, entry):
    """List the entry as deleted, or a phone that merges its older copy brings it back."""
    from datetime import datetime, timezone
    from lxml.builder import E

    root = kp.tree.find("Root")
    if root.find("DeletedObjects") is None:
        root.append(E.DeletedObjects())
    when = kp._encode_time(datetime.now(timezone.utc))
    root.find("DeletedObjects").append(
        E.DeletedObject(E.UUID(entry._element.find("UUID").text), E.DeletionTime(when)))


def main():
    if len(sys.argv) < 2:
        print("Usage: kp.py <cmd> [args]", file=sys.stderr)
        sys.exit(1)

    cmd = sys.argv[1]
    if cmd == "gen":
        # Needs no database.
        length = int(sys.argv[2]) if len(sys.argv) > 2 and sys.argv[2].isdigit() else 24
        chars = string.ascii_letters + string.digits + "!@#$%^&*"
        sys.stdout.write("".join(secrets.choice(chars) for _ in range(length)))
        return

    db = os.environ.get("KPASS_DB")
    pwd = os.environ.get("KPASS_PASSWORD")
    if not db or not pwd:
        print("E: KPASS_DB and KPASS_PASSWORD must be set", file=sys.stderr)
        sys.exit(1)

    kp = open_db(db, pwd, os.environ.get("KPASS_KEY_CACHE"))

    if cmd == "ls":
        for entry in sorted(kp.entries, key=lambda item: item.title or ""):
            if not entry.is_a_history_entry and entry.title:
                print(entry.title)

    elif cmd == "show":
        entry = kp.find_entries(title=" ".join(sys.argv[2:]), first=True)
        if not entry:
            sys.exit(1)
        print(f"Title: {entry.title}")
        print(f"UserName: {entry.username or ''}")
        print(f"Password: {entry.password or ''}")
        print(f"URL: {entry.url or ''}")
        print(f"Notes: {entry.notes or ''}")

    elif cmd == "pass":
        entry = kp.find_entries(title=" ".join(sys.argv[2:]), first=True)
        if entry and entry.password:
            sys.stdout.write(entry.password)

    elif cmd == "search":
        for entry in kp.find_entries(title=" ".join(sys.argv[2:]), regex=True, flags="i") or []:
            print(entry.title)

    elif cmd == "add":
        title = sys.argv[2] if len(sys.argv) > 2 else ""
        args = {"username": None, "password": None, "url": None, "notes": None}
        index = 3
        while index < len(sys.argv):
            arg = sys.argv[index]
            if arg in ("-u", "--username") and index + 1 < len(sys.argv):
                args["username"] = sys.argv[index + 1]
                index += 2
            elif arg in ("-p", "--password") and index + 1 < len(sys.argv):
                args["password"] = sys.argv[index + 1]
                index += 2
            elif arg in ("-l", "--url") and index + 1 < len(sys.argv):
                args["url"] = sys.argv[index + 1]
                index += 2
            elif arg in ("-n", "--notes") and index + 1 < len(sys.argv):
                args["notes"] = sys.argv[index + 1]
                index += 2
            elif arg in ("-g", "--generate"):
                has_length = index + 1 < len(sys.argv) and sys.argv[index + 1].isdigit()
                length = int(sys.argv[index + 1]) if has_length else 24
                chars = string.ascii_letters + string.digits + "!@#$%^&*"
                args["password"] = "".join(secrets.choice(chars) for _ in range(length))
                index += 2 if has_length else 1
            else:
                index += 1
        if title:
            kp.add_entry(kp.root_group, title=title, **args)
            save(kp)

    elif cmd == "rm":
        entry = kp.find_entries(title=" ".join(sys.argv[2:]), first=True)
        if entry:
            entry.delete()
            note_deletion(kp, entry)
            save(kp)

    elif cmd == "apply":
        entry = kp.find_entries(title=" ".join(sys.argv[2:]), first=True)
        if not entry:
            sys.exit(1)
        # The old state stays in the entry's history. The phones' app merges by the time.
        entry.save_history()
        entry.touch(modify=True)
        # "show" prints the notes last, they can have several lines.
        fields, *notes = re.split(r"^Notes: ?", sys.stdin.read(), maxsplit=1, flags=re.M)
        if notes:
            entry.notes = notes[0].rstrip("\n")
        for line in fields.splitlines():
            if ": " not in line:
                continue
            key, value = line.split(": ", 1)
            key = key.lower()
            if key == "title" and value:
                entry.title = value
            elif key == "username":
                entry.username = value or ""
            elif key == "password" and value:
                entry.password = value
            elif key == "url":
                entry.url = value or ""
        save(kp)


if __name__ == "__main__":
    main()
