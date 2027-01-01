#!/usr/bin/env python3
"""Verilen klasörlerdeki genişletilmiş öznitelikleri yazar; bağlar izlenmez.
Prints the extended attributes in the given folders; links are not followed.

Arşiv açılırken macOS'un kendi eklediği iki öznitelik yazılmaz. Adlar sistemden NUL
ile ayrılmış olarak okunur, çünkü bir ad satır sonu da taşıyabilir. `xattr` komutu
bunları satır satır yazar.
The two attributes macOS adds by itself when it unpacks an archive are not printed.
The names are read from the system separated by NUL, because a name may hold a line
break. The `xattr` command prints them line by line.
"""

import ctypes
import os
import sys

# `com.apple.quarantine` yalnızca indirilmiş bir arşivden gelir / comes from a downloaded archive only
ADDED_BY_MACOS = {b"com.apple.provenance", b"com.apple.quarantine"}
NO_FOLLOW = 0x0001

library = ctypes.CDLL(None, use_errno=True)
library.listxattr.restype = ctypes.c_ssize_t
library.listxattr.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_size_t, ctypes.c_int]


def names_of(path):
    def ask(buffer, size):
        length = library.listxattr(os.fsencode(path), buffer, size, NO_FOLLOW)
        if length < 0:
            raise OSError(ctypes.get_errno(), "attributes could not be listed", str(path))
        return length

    size = ask(None, 0)
    buffer = ctypes.create_string_buffer(size)
    # Tampon ancak çağrıdan sonra okunur / The buffer is read only after the call has filled it
    length = ask(buffer, size)
    return [name for name in buffer.raw[:length].split(b"\0") if name]


def stop(error):
    raise error


def attributes_in(root):
    """`(yol, ad)` çiftleri; kök, klasörler, dosyalar ve bağlar
    Pairs of `(path, name)`: the root, folders, files and links"""
    paths = [os.fspath(root)]
    # Okunamayan bir klasör sessizce atlanmaz / A folder that cannot be read is not skipped in silence
    for folder, folder_names, file_names in os.walk(root, onerror=stop):
        paths += [os.path.join(folder, name) for name in folder_names + file_names]
    return [(path, name) for path in paths for name in names_of(path) if name not in ADDED_BY_MACOS]


def main():
    if len(sys.argv) < 2:
        sys.exit("usage: check_attributes.py <folder>...")
    for root in sys.argv[1:]:
        for path, name in attributes_in(root):
            shown = os.path.relpath(path, os.path.dirname(root))
            print(f"{name.decode('utf-8', 'replace')!r} on {shown!r}")


if __name__ == "__main__":
    main()
