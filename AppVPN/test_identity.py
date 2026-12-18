# SPDX-License-Identifier: GPL-3.0-only
import hashlib
import unittest

from identity import select


def profile(*certs):
    return {"DeveloperCertificates": list(certs)}


def entry(cert, name):
    return '  1) ' + hashlib.sha1(cert).hexdigest().upper() + ' "' + name + '"'


class IdentityTests(unittest.TestCase):
    def test_select_common_certificate(self):
        name = "Developer ID Application: Example"
        identities = entry(b"a", name) + "\n" + entry(b"b", "Developer ID Application: Other")
        self.assertEqual(select([profile(b"a", b"b"), profile(b"a")], identities), name)

    def test_no_guessing(self):
        name = "Developer ID Application: Example"
        one = entry(b"a", name)
        for profiles, identities in [
            ([profile(b"a"), profile(b"b")], one),
            ([profile(b"a")] * 2, entry(b"a", "Apple Development: Example")),
            ([profile(b"a", b"b")] * 2, one + "\n" + entry(b"b", name + " 2")),
            ([profile(b"a")] * 2, one + "\n" + entry(b"b", name)),
        ]:
            with self.assertRaises(ValueError):
                select(profiles, identities)
